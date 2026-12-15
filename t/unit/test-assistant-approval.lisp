(in-package #:nshell/test)

(describe "AI panel approval integration"
  (it "opens the same panel when confirmation is needed"
    (with-repl-test-state
      (with-repl-input-state (:mode :insert :buffer "echo panel-test" :cursor-pos 15)
        (let ((rendered nil))
          (with-temporary-functions
              (((quote nshell.presentation::clear-rendered-transient-panel) (lambda () nil))
               ((quote nshell.presentation::%render-ai-panel) (lambda () (setf rendered t))))
            (nshell.presentation::%confirm-assistant-proposal :pending))
          (expect :ai-panel :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
          (expect t :to-be rendered))))))

;;; D-P1-5 3.1: the proposal origin travels with the input state, and an
;;; approval is a one-shot (TEXT . LEVEL) record checked again at the gate.

(defun %approval-origin (state)
  (nshell.presentation::input-state-proposal-origin state))

(defun %approval-reduce-keys (state &rest events)
  (dolist (event events state)
    (setf state (nth-value 0 (nshell.presentation:reduce-input-state state event)))))

(defun %approval-proposal-state (buffer &rest initargs)
  (apply #'input-state
         (append initargs
                 (list :buffer buffer :cursor-pos (length buffer)
                       :proposal-origin t))))

(defun %approval-type-text (text)
  "Return the :CHAR key events that type TEXT."
  (map 'list (lambda (character) (input-key-event :char character)) text))

(defun %approval-send-keys (&rest events)
  (with-temporary-function
      ('nshell.presentation::process-output-event
       (lambda (event) (declare (ignore event)) nil))
    (dolist (event events)
      (nshell.presentation::%process-input-event event))))

(defun %approval-add-history (text origin)
  (nshell.infrastructure.persistence:history-record-add
   nshell.presentation::*history* text :origin origin))

(defmacro with-approval-execution ((executed-var &key panel-var) &body body)
  "Run BODY with each evaluated submission recorded in EXECUTED-VAR, newest
first, as (SOURCE ORIGIN APPROVAL)."
  (let ((panel (or panel-var (gensym "PANEL"))))
    `(let ((,executed-var nil)
           (,panel nil)
           (nshell.presentation::*history-persistence-enabled-p* nil)
           (nshell.presentation::*history-loading-enabled-p* nil))
       (declare (ignorable ,panel))
       (with-temporary-functions
           (('nshell.application:evaluate-reader-result-in-context
             (lambda (context reader-result)
               (declare (ignore context))
               (push (list (nshell.domain.parsing:reader-result-source reader-result)
                           nshell.application:*execution-origin*
                           nshell.application:*execution-approval*)
                     ,executed-var)
               (values nil 0)))
            ('nshell.presentation::render-transient-panel
             (lambda (content &rest arguments)
               (declare (ignore arguments))
               (setf ,panel content)))
            ('nshell.presentation::render-prompt-cont
             (lambda () nil)))
         ,@body))))

(defmacro with-approval-gate-execution ((&key panel-var) &body body)
  "Run BODY with the real evaluator, so the execution gate sees the expanded line."
  (let ((panel (or panel-var (gensym "PANEL"))))
    `(let ((,panel nil)
           (nshell.presentation::*history-persistence-enabled-p* nil)
           (nshell.presentation::*history-loading-enabled-p* nil))
       (declare (ignorable ,panel))
       (with-temporary-functions
           (('nshell.presentation::render-transient-panel
             (lambda (content &rest arguments)
               (declare (ignore arguments))
               (setf ,panel content)))
            ('nshell.presentation::render-prompt-cont
             (lambda () nil)))
         ,@body))))

(defun %approval-press-enter () (capture-standard-output (nshell.presentation::%process-input-event (input-key-event :enter))))

(defun %approval-buffer ()
  (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))

(describe "assistant-proposal-origin-transitions"
  ;; The fixed regression and generated text share the insertion/deletion predicate.
  ;; Property: insertion and deletion keep the proposal origin while the line
  ;; keeps text; the origin is not recomputed from the buffer contents.
  (it "keeps-the-origin-through-insertion-and-deletion"
    (flet ((keeps-p (text)
             (let* ((state (%approval-proposal-state text))
                    (edited (%approval-reduce-keys state
                                                  (input-key-event :char #\x)
                                                  (input-key-event :backspace)
                                                  (input-key-event :backspace))))
               (and (equal (subseq text 0 (1- (length text)))
                           (nshell.presentation:input-state-buffer edited))
                    (%approval-origin edited)))))
      (expect t :to-be (keeps-p "ls"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 1 :max-length 12)))
        (keeps-p text))))

  ;; Property: control-U that empties the line clears the origin, for every
  ;; generated proposal line.
  (it "clears-the-origin-when-ctrl-u-empties-the-buffer"
    (flet ((clears-p (text)
             (let ((state (%approval-reduce-keys (%approval-proposal-state text)
                                                 (input-key-event :ctrl-u))))
               (and (equal "" (nshell.presentation:input-state-buffer state))
                    (null (%approval-origin state))))))
      (expect t :to-be (clears-p "rm -rf target"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 1 :max-length 12)))
        (clears-p text))))

  ;; Property: control-U keeps the origin exactly when the generated tail after
  ;; the cursor is non-empty, and leaves that tail in the buffer.
  (it "keeps-the-origin-when-ctrl-u-leaves-text-after-the-cursor"
    (flet ((keeps-p (text cursor)
             (let* ((cursor (min cursor (1- (length text))))
                    (state (%approval-reduce-keys
                            (%approval-proposal-state text :cursor-pos cursor)
                            (input-key-event :ctrl-u))))
               (and (equal (subseq text cursor)
                           (nshell.presentation:input-state-buffer state))
                    (%approval-origin state)))))
      (expect t :to-be (keeps-p "rm -rf target" 3))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 1 :max-length 12))
           (cursor (gen-in-range 0 12)))
        (keeps-p text cursor))))

  ;; Property: control-U then yank restores the killed proposal text and its
  ;; origin, for generated proposal text.
  (it "restores-the-origin-of-a-killed-proposal-on-yank"
    (flet ((restores-p (text)
             (let* ((killed (%approval-reduce-keys (%approval-proposal-state text)
                                                   (input-key-event :ctrl-u)))
                    (state (%approval-reduce-keys killed
                                                  (input-key-event :char #\l)
                                                  (input-key-event :char #\s)
                                                  (input-key-event :char #\Space)
                                                  (input-key-event :ctrl-y))))
               (and (null (%approval-origin killed))
                    (equal (concatenate 'string "ls " text)
                           (nshell.presentation:input-state-buffer state))
                    (%approval-origin state)))))
      (expect t :to-be (restores-p "rm -rf target"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 1 :max-length 12)))
        (restores-p text))))

  ;; Property: killing and yanking on a typed line preserves the text and never
  ;; introduces the proposal origin.
  (it "keeps-a-typed-origin-when-yanking-typed-text"
    (flet ((check-kill-yank (prefix word)
             (let* ((text (concatenate 'string prefix " " word))
                    (state (input-state :buffer text :cursor-pos (length text)))
                    (killed (%approval-reduce-keys state (input-key-event :ctrl-w)))
                    (cycled (%approval-reduce-keys killed (input-key-event :ctrl-y))))
               (and (equal (concatenate 'string prefix " ")
                           (nshell.presentation:input-state-buffer killed))
                    (null (%approval-origin killed))
                    (equal text (nshell.presentation:input-state-buffer cycled))
                    (null (%approval-origin cycled))))))
      (expect t :to-be (check-kill-yank "echo" "hi"))
      (check-property (:trials 50)
          ((prefix (gen-shell-variable-name))
           (word (gen-shell-variable-name)))
        (check-kill-yank prefix word))))

  ;; Property: yanking typed kill-ring text into a proposal keeps the proposal
  ;; origin, whatever the two generated texts are.
  (it "keeps-a-proposal-origin-when-yanking-typed-text-into-it"
    (flet ((keeps-p (text foreign)
             (let* ((state (input-state :buffer text :cursor-pos (length text)
                                        :proposal-origin t :kill-ring (list foreign)))
                    (yanked (%approval-reduce-keys state (input-key-event :ctrl-y))))
               (and (equal (concatenate 'string text foreign)
                           (nshell.presentation:input-state-buffer yanked))
                    (%approval-origin yanked)))))
      (expect t :to-be (keeps-p "ls" " -l"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 0 :max-length 10))
           (foreign (gen-shell-variable-name)))
        (keeps-p text foreign))))

  ;; Property: control-C clears the origin, and undo restores the proposal text
  ;; that was in the line before the cleared edit.
  (it "clears-the-origin-on-ctrl-c-and-restores-it-on-undo"
    (flet ((restores-p (text)
             (let* ((cleared (%approval-reduce-keys (%approval-proposal-state text)
                                                    (input-key-event :char #\x)
                                                    (input-key-event :ctrl-c)))
                    (undone (%approval-reduce-keys cleared
                                                   (input-key-event :ctrl-underscore))))
               (and (equal "" (nshell.presentation:input-state-buffer cleared))
                    (null (%approval-origin cleared))
                    (equal text (nshell.presentation:input-state-buffer undone))
                    (%approval-origin undone)))))
      (expect t :to-be (restores-p "rm -rf target"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 1 :max-length 12)))
        (restores-p text))))

  ;; Property: undo of an installed proposal returns the typed line with no
  ;; origin, and redo returns the proposal with its origin.
  (it "restores-a-typed-origin-on-undo-and-the-proposal-origin-on-redo"
    (with-repl-test-state
      (flet ((restores-p (typed proposal)
               (with-repl-input-state (:mode :insert :buffer typed :cursor-pos (length typed))
                 (nshell.presentation::%install-assistant-proposal proposal)
                 (let* ((installed nshell.presentation::*input-state*)
                        (undone (%approval-reduce-keys installed
                                                       (input-key-event :ctrl-underscore)))
                        (redone (%approval-reduce-keys undone (input-key-event :alt-r))))
                   (and (%approval-origin installed)
                        (equal typed (nshell.presentation:input-state-buffer undone))
                        (null (%approval-origin undone))
                        (equal proposal (nshell.presentation:input-state-buffer redone))
                        (%approval-origin redone))))))
        (expect t :to-be (restores-p "question" "rm file"))
        (check-property (:trials 50)
            ((typed (gen-prompt-text :min-length 1 :max-length 10))
             (proposal (gen-prompt-text :min-length 1 :max-length 10)))
          (restores-p typed proposal)))))

  ;; The fixed vi undo regression and generated text share the same restoration predicate.
  ;; Property: deleting a character then control-C then vi undo restores the
  ;; generated proposal line and its origin.
  (it "restores-the-origin-on-vi-undo-after-ctrl-c"
    (flet ((restores-p (text)
             (with-vi-command-state (state (%approval-proposal-state text :cursor-pos 0))
               (let* ((cleared (%approval-reduce-keys state
                                                      (input-key-event :char #\x)
                                                      (input-key-event :ctrl-c)))
                      (undone (let ((nshell.presentation::*vi-mode-enabled* t))
                                (%approval-reduce-keys cleared
                                                       (input-key-event :escape)
                                                       (input-key-event :char #\u)))))
                 (and (null (%approval-origin cleared))
                      (equal text (nshell.presentation:input-state-buffer undone))
                      (%approval-origin undone))))))
      (expect t :to-be (restores-p "rm -rf target"))
      (check-property (:trials 50)
          ((text (gen-prompt-text :min-length 2 :max-length 12)))
        (restores-p text))))

  ;; Fixed and generated vi deletions share the put and origin predicate.
  (it "restores-the-origin-of-a-vi-deleted-proposal-on-put"
    (flet ((restores-p (text expected)
             (with-vi-command-state (state (%approval-proposal-state text :cursor-pos 0))
               (let ((put (let ((nshell.presentation::*vi-mode-enabled* t))
                            (%approval-reduce-keys state
                                                   (input-key-event :char #\d)
                                                   (input-key-event :char #\w)
                                                   (input-key-event :ctrl-c)
                                                   (input-key-event :escape)
                                                   (input-key-event :char #\P)))))
                 (and (equal expected (nshell.presentation:input-state-buffer put))
                      (%approval-origin put))))))
      (expect t :to-be (restores-p "rm -rf target" "rm "))
      (check-property (:trials 50)
          ((word (gen-shell-variable-name)))
        ;; dw stops at punctuation, so keep to one vi word.
        (let ((clean (remove-if-not #'alphanumericp word)))
          (or (zerop (length clean))
              (restores-p (format nil "~a tail" clean)
                          (format nil "~a " clean)))))))

  ;; Property: history navigation installs the origin recorded for the chosen
  ;; entry, for generated typed and proposal entries.
  (it "takes-the-origin-of-the-history-entry-on-history-navigation"
    (with-repl-test-state
      (flet ((navigates-p (proposal-entry typed-entry)
               (let ((nshell.presentation::*history-loading-enabled-p* nil)
                     (nshell.presentation::*history* (history-kit:make-history)))
                 (%approval-add-history proposal-entry :proposal)
                 (%approval-add-history typed-entry :typed)
                 (with-repl-input-state (:mode :insert :buffer "" :cursor-pos 0)
                   (capture-standard-output
                     (nshell.presentation::%process-history-prev-output-event))
                   (let ((typed-buffer (%approval-buffer))
                         (typed-origin (%approval-origin
                                        nshell.presentation::*input-state*)))
                     (capture-standard-output
                       (nshell.presentation::%process-history-prev-output-event))
                     (and (equal typed-entry typed-buffer)
                          (null typed-origin)
                          (equal proposal-entry (%approval-buffer))
                          (%approval-origin nshell.presentation::*input-state*)))))))
        (expect t :to-be (navigates-p "rm proposed-file" "rm typed-file"))
        (check-property (:trials 50)
            ((typed-word (gen-shell-variable-name))
             (proposal-word (gen-shell-variable-name)))
          (navigates-p (format nil "rm target-~a" proposal-word)
                       (format nil "echo typed-~a" typed-word))))))

  ;; Fixed and generated history entries share the in-progress origin round-trip predicate.
  (it "restores-the-in-progress-origin-when-history-navigation-returns"
    (with-repl-test-state
      (flet ((round-trip-p (entry)
               (let ((nshell.presentation::*history-loading-enabled-p* nil)
                     (nshell.presentation::*history* (history-kit:make-history)))
                 (%approval-add-history entry :typed)
                 ;; History navigation matches entries by the line as a prefix.
                 (let ((nshell.presentation::*input-state* (%approval-proposal-state "rm")))
                   (capture-standard-output
                     (nshell.presentation::%process-history-prev-output-event))
                   (let ((recalled (and (equal entry (%approval-buffer))
                                        (null (%approval-origin nshell.presentation::*input-state*)))))
                     (capture-standard-output
                       (nshell.presentation::%process-history-next-output-event))
                     (and recalled
                          (equal "rm" (%approval-buffer))
                          (%approval-origin nshell.presentation::*input-state*)))))))
        (expect t :to-be (round-trip-p "rm typed-file"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (round-trip-p (format nil "rm target-~a" word))))))

  ;; Ctrl-C from history search clears the line without inventing an origin.
  (it "clears-the-origin-when-canceling-history-search"
    (with-repl-test-state
      (let ((nshell.presentation::*history-loading-enabled-p* nil))
        (flet ((check-cancel (text)
                 (let ((nshell.presentation::*history* (history-kit:make-history)))
                   (with-repl-input-state (:mode :insert :buffer text
                                           :cursor-pos (length text))
                     (%approval-send-keys (input-key-event :ctrl-r))
                     (let ((searching-p
                             (eq :search
                                 (nshell.presentation:input-state-mode
                                  nshell.presentation::*input-state*))))
                       (%approval-send-keys (input-key-event :ctrl-c))
                       (and searching-p
                            (eq :insert
                                (nshell.presentation:input-state-mode
                                 nshell.presentation::*input-state*))
                            (equal "" (%approval-buffer))
                            (null (%approval-origin nshell.presentation::*input-state*))))))))
          (expect t :to-be (check-cancel "echo work"))
          (check-property (:trials 50)
              ((text (gen-shell-variable-name)))
            (check-cancel text))))))

  ;; Property: accepting a generated search hit installs the origin of that
  ;; history entry.
  (it "takes-the-origin-of-the-history-entry-chosen-by-history-search"
    (with-repl-test-state
      (let ((nshell.presentation::*history-loading-enabled-p* nil))
        (flet ((accepts-p (entry)
                 (let ((nshell.presentation::*history* (history-kit:make-history)))
                   (%approval-add-history entry :proposal)
                   (let ((nshell.presentation::*input-state*
                           (input-state :mode :search :buffer entry
                                        :cursor-pos (length entry)
                                        :search-query "rm"
                                        :search-original-buffer ""
                                        :search-original-cursor 0)))
                     (%approval-send-keys (input-key-event :right))
                     (and (equal entry (%approval-buffer))
                          (eq :insert
                              (nshell.presentation:input-state-mode
                               nshell.presentation::*input-state*))
                          (%approval-origin nshell.presentation::*input-state*))))))
          (expect t :to-be (accepts-p "rm proposed-file"))
          (check-property (:trials 50)
              ((word (gen-shell-variable-name)))
            (accepts-p (format nil "rm target-~a" word)))))))

  ;; Fixed and generated editor results share the buffer and origin predicate.
  (it "keeps-the-origin-when-the-buffer-goes-through-the-external-editor"
    (with-repl-test-state
      (flet ((round-trip-p (text edited)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-temporary-functions
                     (('nshell.presentation::%run-external-editor
                       (lambda (argv path) (declare (ignore argv path)) 0))
                      ('nshell.presentation::%read-editor-buffer
                       (lambda (path) (declare (ignore path)) edited))
                      ('nshell.presentation::render-prompt-cont (lambda () nil)))
                   (capture-standard-output
                     (nshell.presentation::%process-edit-command-output-event)))
                 (and (equal edited (%approval-buffer))
                      (%approval-origin nshell.presentation::*input-state*)))))
        (expect t :to-be (round-trip-p "rm file" "rm file"))
        (check-property (:trials 50)
            ((text (gen-prompt-text :min-length 1 :max-length 12)))
          (round-trip-p text (concatenate 'string text "-edited")))))))

(describe "assistant-approval-record"
  ;; Fixed and generated installations share the buffer, origin and approval predicate.
  (it "does-not-approve-a-proposal-when-it-is-installed"
    (with-repl-test-state
      (flet ((install-p (text initial)
               (with-repl-input-state (:mode :insert :buffer initial :cursor-pos (length initial))
                 (nshell.presentation::%install-assistant-proposal text)
                 (and (equal text (%approval-buffer))
                      (= (length text)
                         (nshell.presentation:input-state-cursor-pos
                          nshell.presentation::*input-state*))
                      (%approval-origin nshell.presentation::*input-state*)
                      (null nshell.presentation::*assistant-command-approval*)))))
        (expect t :to-be (install-p "ls" "question"))
        (check-property (:trials 50)
            ((text (gen-prompt-text :min-length 1 :max-length 12)))
          (install-p text "")))))

  ;; Fixed and generated safe proposals share the execution and consumption predicate.
  (it "runs-a-safe-proposal-on-one-enter-and-consumes-the-record"
    (with-repl-test-state
      (flet ((runs-p (text)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (and (equal (list (list text :proposal :safe)) executed)
                        (null nshell.presentation::*assistant-command-approval*)
                        (null (%approval-origin nshell.presentation::*input-state*)))))))
        (expect t :to-be (runs-p "ls"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (runs-p (format nil "echo ~a" word))))))

  ;; Fixed and generated proposals share the panel and two-Enter predicate.
  (it "asks-for-a-second-enter-and-approves-at-the-confirm-level"
    (with-repl-test-state
      (flet ((gated-p (text)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-approval-execution (executed :panel-var panel)
                   (%approval-press-enter)
                   (let ((pending (and (null executed)
                                       (equal (cons text :pending)
                                              nshell.presentation::*assistant-command-approval*)
                                       (search "confirm" (first panel)))))
                     (%approval-press-enter)
                     (and pending
                          (equal (list (list text :proposal :confirm)) executed)
                          (null nshell.presentation::*assistant-command-approval*)))))))
        (expect t :to-be (gated-p "rm file"))
        (check-property (:trials 50)
          ((word (gen-shell-variable-name)))
          (gated-p (format nil "rm target-~a" word))))))

  ;; Fixed and generated proposals share the consumed approval predicate.
  (it "does-not-reuse-an-approval-for-the-same-text-proposed-again"
    (with-repl-test-state
      (flet ((fresh-p (text)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (%approval-press-enter)
                   (let ((once (copy-list executed)))
                     (nshell.presentation::%install-assistant-proposal text)
                     (%approval-press-enter)
                     (and (equal (list (list text :proposal :confirm)) once)
                          (= 1 (length executed))
                          (equal (cons text :pending)
                                 nshell.presentation::*assistant-command-approval*)))))))
        (expect t :to-be (fresh-p "rm file"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (fresh-p (format nil "rm target-~a" word))))))

  ;; Retained: `rm -rf /` is refused on every Enter, keeps the buffer, and the
  ;; panel reports "blocked"; no approval record exists between Enters.
  (it "refuses-a-blocked-ai-line-at-every-enter"
    (with-repl-test-state
      (let ((nshell.presentation::*input-state* (%approval-proposal-state "rm -rf /")))
        (with-approval-execution (executed :panel-var panel)
          (%approval-press-enter)
          (%approval-press-enter)
          (expect nil :to-be executed)
          (expect nil :to-be nshell.presentation::*assistant-command-approval*)
          (expect (search "blocked" (first panel)) :to-be-truthy)
          (expect "rm -rf /" :to-equal (%approval-buffer))))))

  ;; Fixed and generated edits share the pending approval invalidation predicate.
  (it "drops-a-pending-approval-when-the-text-changes"
    (with-repl-test-state
      (flet ((drops-p (text)
               (let ((changed (concatenate 'string text "2"))
                     (nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (nshell.presentation::%process-ai-panel-output-event :panel-edit) (%approval-send-keys (input-key-event :char (code-char 50)))
                   (let ((cleared-p (null nshell.presentation::*assistant-command-approval*)))
                     (when cleared-p (%approval-press-enter))
                     (and cleared-p
                          (null executed)
                          (equal (cons changed :pending)
                                 nshell.presentation::*assistant-command-approval*)))))))
        (expect t :to-be (drops-p "rm file"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (drops-p (format nil "rm target-~a" word))))))

  ;; The alias target is a missing command: classified confirm, and running
  ;; it only reports "command not found" (exit 127).
  ;; Enter classifies in the context the line runs in, so it sees the alias
  ;; as the gate does and asks for the second Enter before running anything.
  ;; Fixed and generated alias operands share the two-Enter execution predicate.
  (it "asks-for-confirmation-when-an-alias-turns-a-safe-proposal-into-confirm"
    (flet ((gated-p (text)
             (with-repl-test-state
               (repl-test-define-alias "ls" "nshell-approval-test-missing-command -r somedir")
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (with-approval-gate-execution ()
                   (setf nshell.presentation::*last-exit-code* 0)
                   (%approval-press-enter)
                   (let ((pending (and (= 0 nshell.presentation::*last-exit-code*)
                                       (equal (cons text :pending)
                                              nshell.presentation::*assistant-command-approval*)
                                       (equal text (%approval-buffer))
                                       (%approval-origin nshell.presentation::*input-state*))))
                     (%approval-press-enter)
                     (and pending (= 127 nshell.presentation::*last-exit-code*)
                          (null nshell.presentation::*assistant-command-approval*)
                          (equal "" (%approval-buffer)))))))))
      (expect t :to-be (gated-p "ls"))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (gated-p (format nil "ls ~a" word)))))

  ;; The alias target is a fixture script that drains its input and exits 42.
  ;; A missing command would not do: a pipeline that spawns one fails, and
  ;; whether the echo stage or the spawn fails first depends on timing.
  ;; Retained: the real /bin/sh pipeline fixture and its 42 exit code are the
  ;; only way to pin the stage-order contract.
  (it "asks-for-confirmation-when-an-alias-in-a-pipeline-turns-confirm"
    (host-kit:with-temporary-directory (directory)
      (let ((target (merge-pathnames "approval-test-pipeline-target" directory)))
        (with-open-file (stream target :direction :output :if-exists :supersede)
          (format stream "#!/bin/sh~%while read -r _; do :; done~%exit 42~%"))
        (sb-posix:chmod (namestring target) #o700)
        (with-repl-test-state
          (repl-test-define-alias "ls" (namestring target))
          (let ((nshell.presentation::*input-state*
                  (%approval-proposal-state "echo hi | ls")))
            (with-approval-gate-execution ()
              (setf nshell.presentation::*last-exit-code* 0)
              (%approval-press-enter)
              (expect 0 :to-equal nshell.presentation::*last-exit-code*)
              (expect '("echo hi | ls" . :pending) :to-equal
                      nshell.presentation::*assistant-command-approval*)
              (%approval-press-enter)
              (expect 42 :to-equal nshell.presentation::*last-exit-code*)
              (expect nil :to-be
                      nshell.presentation::*assistant-command-approval*)))))))

  ;; Passes once the closed-world ls spec allows --color=auto (D-P1-5 2.6).
  ;; Retained: the real ls command exit after alias expansion is a host observation.
  (it "does-not-stop-a-safe-proposal-at-the-gate-for-an-ls-color-alias"
    (with-repl-test-state
      (repl-test-define-alias "ls" "ls --color=auto")
      (let ((nshell.presentation::*input-state* (%approval-proposal-state "ls")))
        (with-approval-gate-execution ()
          (%approval-press-enter)
          (expect 0 :to-equal nshell.presentation::*last-exit-code*)
          (expect nil :to-be nshell.presentation::*assistant-command-approval*)
          (expect "" :to-equal (%approval-buffer))))))

  ;; Fixed and generated typed commands share the post-clear execution predicate.
  (it "runs-a-typed-command-on-one-enter-after-ctrl-u-empties-a-proposal"
    (with-repl-test-state
      (flet ((runs-p (typed)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state "rm -rf target")))
                 (with-approval-execution (executed)
                   (%approval-send-keys (input-key-event :ctrl-u))
                   (apply #'%approval-send-keys (%approval-type-text typed))
                   (%approval-press-enter)
                   (equal (list (list typed :typed nil)) executed)))))
        (expect t :to-be (runs-p "rm x"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (runs-p (format nil "rm target-~a" word))))))

  ;; Fixed and generated typed history entries share the execution predicate.
  (it "runs-a-typed-history-entry-on-one-enter-after-leaving-a-proposal"
    (with-repl-test-state
      (flet ((runs-p (entry)
               (let ((nshell.presentation::*history-loading-enabled-p* nil)
                     (nshell.presentation::*history* (history-kit:make-history))
                     (nshell.presentation::*input-state* (%approval-proposal-state "rm")))
                 (%approval-add-history entry :typed)
                 (capture-standard-output
                   (nshell.presentation::%process-history-prev-output-event))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (equal (list (list entry :typed nil)) executed)))))
        (expect t :to-be (runs-p "rm typed-file"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (runs-p (format nil "rm target-~a" word))))))

  ;; Fixed and generated history proposals share the same approval predicate.
  (it "gates-a-proposal-recalled-from-history"
    (with-repl-test-state
      (flet ((gated-p (entry)
               (let ((nshell.presentation::*history-loading-enabled-p* nil)
                     (nshell.presentation::*history* (history-kit:make-history))
                     (nshell.presentation::*input-state* (input-state :buffer "" :cursor-pos 0)))
                 (%approval-add-history entry :proposal)
                 (capture-standard-output
                   (nshell.presentation::%process-history-prev-output-event))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (let ((pending (and (null executed)
                                       (equal (cons entry :pending)
                                              nshell.presentation::*assistant-command-approval*))))
                     (%approval-press-enter)
                     (and pending
                          (equal (list (list entry :proposal :confirm)) executed)))))))
        (expect t :to-be (gated-p "rm proposed-file"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (gated-p (format nil "rm target-~a" word))))))

  ;; Fixed and generated kill/yank proposals share the same approval predicate.
  (it "gates-a-killed-proposal-yanked-back-after-ctrl-u"
    (with-repl-test-state
      (flet ((gated-p (text)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (%approval-send-keys (input-key-event :ctrl-u) (input-key-event :ctrl-y))
                 (with-approval-execution (executed)
                   (%approval-press-enter)
                   (let ((pending (and (null executed)
                                       (equal (cons text :pending)
                                              nshell.presentation::*assistant-command-approval*))))
                     (%approval-press-enter)
                     (and pending
                          (equal (list (list text :proposal :confirm)) executed)))))))
        (expect t :to-be (gated-p "rm -rf target"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (gated-p (format nil "rm target-~a" word))))))

  ;; Fixed and generated undo restorations share the same approval predicate.
  (it "gates-a-proposal-restored-by-undo-after-ctrl-c"
    (with-repl-test-state
      (flet ((gated-p (text)
               (let ((nshell.presentation::*input-state* (%approval-proposal-state text)))
                 (%approval-send-keys (input-key-event :char #\x)
                                      (input-key-event :ctrl-c)
                                      (input-key-event :ctrl-underscore))
                 (let ((restored (equal text (%approval-buffer))))
                   (with-approval-execution (executed)
                     (%approval-press-enter)
                     (let ((pending (and (null executed)
                                         (equal (cons text :pending)
                                                nshell.presentation::*assistant-command-approval*))))
                       (%approval-press-enter)
                       (and restored pending
                            (equal (list (list text :proposal :confirm)) executed))))))))
        (expect t :to-be (gated-p "rm -rf target"))
        (check-property (:trials 50)
            ((word (gen-shell-variable-name)))
          (gated-p (format nil "rm target-~a" word)))))))

(describe "assistant-execution-gate-approval-levels"
  ;; Retained: the exact gate status 3, the "requires confirmation" message,
  ;; :EXECUTION-GATE-STOPPED-P, and the safe/confirm matrix are the contract.
  (it "stops-a-confirm-command-approved-only-at-the-safe-level"
    (let ((context (nshell.application:make-shell-context
                    :environment (nshell.domain.environment:make-environment)))
          (ast (nshell.domain.parsing:make-command-node "rm" (list "file")))
          (executed 0))
      (with-temporary-function
          ('nshell.application::execute-command-node-in-context
           (lambda (ignored-context ignored-ast)
             (declare (ignore ignored-context ignored-ast))
             (incf executed)
             (values "executed" 0)))
        (let ((nshell.application:*execution-origin* :proposal)
              (nshell.application:*execution-approval* :safe)
              (nshell.application:*execution-gate-stopped-p* nil))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect 3 :to-equal code)
            (expect (search "requires confirmation" output) :to-be-truthy)
            (expect t :to-be nshell.application:*execution-gate-stopped-p*)))
        (let ((nshell.application:*execution-origin* :proposal)
              (nshell.application:*execution-approval* :confirm)
              (nshell.application:*execution-gate-stopped-p* nil))
          (multiple-value-bind (output code)
              (nshell.application:execute-ast-in-context context ast)
            (expect "executed" :to-equal output)
            (expect 0 :to-equal code)
            (expect nil :to-be nshell.application:*execution-gate-stopped-p*)))
        (expect 1 :to-equal executed)))))

;;; The interactive REPL runs submissions through the reader executor, so the
;;; gate has to run there too, after words, aliases and functions are expanded.
;;; The commands below do not exist: confirm by classification, and running one
;;; only reports "command not found" (127).

(defparameter +approval-missing-command+ "nshell-approval-test-missing-command")

(defun %approval-stage (kind word)
  "Return a safe stage when KIND is zero, otherwise a confirm stage."
  (if (zerop kind)
      (format nil "echo ~a" word)
      (format nil "rm target-~a" word)))

(defun %approval-reader-run (context source reader-context
                             &key (origin :proposal) approval)
  "Evaluate SOURCE on the reader path; return its status and whether the gate stopped."
  (let ((nshell.application:*execution-origin* origin)
        (nshell.application:*execution-approval* approval)
        (nshell.application:*execution-gate-stopped-p* nil)
        (status nil))
    (capture-standard-output
      (let ((*error-output* (make-string-output-stream)))
        (dolist (reader-result (nshell.domain.parsing:read-submission
                                source :reader-context reader-context))
          (setf status
                (nth-value 1 (nshell.presentation:call-with-command-failure-restarts
                              (lambda ()
                                (nshell.application:evaluate-reader-result-in-context
                                 context reader-result))))))))
    (values status nshell.application:*execution-gate-stopped-p*)))

(describe "reader-path-execution-gate"
  ;; Fixed and generated arguments share the typed-origin gate predicate.
  (it "does-not-gate-typed-commands"
    (flet ((runs-p (source)
             (multiple-value-bind (status stopped-p)
                 (%approval-reader-run (make-test-shell-context) source :bare-line :origin :typed)
               (and (= 127 status) (null stopped-p)))))
      (expect t :to-be (runs-p +approval-missing-command+))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (runs-p (format nil "~a ~a" +approval-missing-command+ word)))))

  ;; Fixed and generated arguments share the two-level gate predicate.
  (it "runs-a-confirm-command-only-with-a-confirm-approval"
    (flet ((gated-p (source)
             (let ((context (make-test-shell-context)))
               (multiple-value-bind (safe-status safe-stopped)
                   (%approval-reader-run context source :bare-line :approval :safe)
                 (multiple-value-bind (confirm-status confirm-stopped)
                     (%approval-reader-run context source :bare-line :approval :confirm)
                   (and (= 3 safe-status) safe-stopped
                        (= 127 confirm-status) (null confirm-stopped)))))))
      (expect t :to-be (gated-p +approval-missing-command+))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (gated-p (format nil "~a ~a" +approval-missing-command+ word)))))

  ;; Fixed and generated pipelines share the gate status and stop predicate.
  (it "gates-every-stage-of-a-pipeline"
    (flet ((gated-p (source confirm-p)
             (multiple-value-bind (status stopped-p)
                 (%approval-reader-run (make-test-shell-context) source
                                       :bare-line :approval :safe)
               (if confirm-p
                   (and (= 3 status) stopped-p)
                   (and (zerop status) (null stopped-p))))))
      (expect t :to-be (gated-p (format nil "echo hi | ~a" +approval-missing-command+) t))
      (check-property (:trials 50)
          ((first-kind (gen-in-range 0 1))
           (second-kind (gen-in-range 0 1))
           (first-word (gen-shell-variable-name))
           (second-word (gen-shell-variable-name)))
        (gated-p (format nil "~a | ~a"
                         (%approval-stage first-kind first-word)
                         (%approval-stage second-kind second-word))
                 (or (plusp first-kind) (plusp second-kind))))))

  ;; Fixed and generated forced commands share the two-level reader predicate.
  (it "gates-forced-external-sexp-commands"
    (flet ((gated-p (source)
             (let ((context (make-test-shell-context)))
               (multiple-value-bind (safe-status safe-stopped)
                   (%approval-reader-run context source :sexp :approval :safe)
                 (multiple-value-bind (confirm-status confirm-stopped)
                     (%approval-reader-run context source :sexp :approval :confirm)
                   (and (= 3 safe-status) safe-stopped
                        (= 127 confirm-status) (null confirm-stopped)))))))
      (expect t :to-be (gated-p (format nil "(^~a)" +approval-missing-command+)))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (gated-p (format nil "(^~a \"~a\")" +approval-missing-command+ word)))))

  ;; Fixed and generated substitutions share the outer-approval refusal predicate.
  (it "does-not-let-the-outer-approval-run-a-substituted-command"
    (flet ((stops-p (source)
             (multiple-value-bind (status stopped-p)
                 (%approval-reader-run (make-test-shell-context) source
                                       :bare-line :approval :confirm)
               (declare (ignore status))
               stopped-p)))
      (expect t :to-be (stops-p (format nil "echo $(~a)" +approval-missing-command+)))
      (check-property (:trials 50)
          ((word (gen-shell-variable-name)))
        (stops-p (format nil "echo $(rm target-~a)" word)))))

  ;; Fixed and generated function-body operands share the nested gate predicate.
  (it "does-not-let-the-outer-approval-run-a-function-body"
    (flet ((stops-p (arguments)
             (let ((context (make-test-shell-context))
                   (body-status nil))
               (nshell.application::register-shell-function
                (nshell.application:context-shell-function-registry context)
                "approval-test-function"
                (nshell.application:make-shell-function-binding
                 (lambda (&rest ignored)
                   (declare (ignore ignored))
                   (setf body-status
                         (nth-value 1 (nshell.application:execute-reader-ast-in-context
                                       context
                                       (nshell.domain.parsing:make-command-node
                                        +approval-missing-command+ arguments)
                                       (lambda (stage-context command-node)
                                         (nshell.application::evaluate-command-stage-in-context
                                          stage-context command-node)))))
                   (values nil 0))
                 nil "approval-test-function" nil nil))
               (multiple-value-bind (status stopped-p)
                   (%approval-reader-run context "approval-test-function" :bare-line :approval :confirm)
                 (declare (ignore status))
                 (and (eql 3 body-status) stopped-p)))))
      (expect t :to-be (stops-p nil))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (stops-p (list word))))))

(describe "reader-path-execution-gate-user-functions"
  ;; Fixed and generated defun-body operands share the reader gate predicate.
  (it "does-not-let-the-outer-approval-run-the-body-of-a-called-defun"
    (flet ((stops-p (argument)
             (let ((context (make-test-shell-context)))
               (%approval-reader-run
                context
                ;; The status comparison keeps a refused or missing command from
                ;; signalling a command failure out of the body.
                (format nil "(defun approval-test-defun () (= (^~a~a) 0))"
                        +approval-missing-command+
                        (if argument (format nil " ~s" argument) ""))
                :sexp :origin :typed)
               (multiple-value-bind (status stopped-p)
                   (%approval-reader-run context "(approval-test-defun)" :sexp :approval :confirm)
                 (declare (ignore status))
                 stopped-p))))
      (expect t :to-be (stops-p nil))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (stops-p word)))))

(defun %approval-marker-form (marker)
  "A Lisp form that creates the file MARKER, as reader text."
  (format nil "(CLOSE (OPEN ~S :DIRECTION :OUTPUT :IF-EXISTS :SUPERSEDE))"
          (namestring marker)))

(describe "reader-path-execution-gate-value-forms"
  ;; Retained: the three value-form templates must refuse before evaluating
  ;; Lisp, proved by the untouched real marker file.
  (it "refuses a value form that calls Lisp before evaluating it"
    (host-kit:with-temporary-directory (directory)
      (let ((marker (merge-pathnames "marker" directory)))
        (dolist (template '("echo ,~a" "echo ,@(LIST ~a)" "echo ok | cat ,~a"))
          (let ((source (format nil template (%approval-marker-form marker))))
            (multiple-value-bind (status stopped-p)
                (%approval-reader-run (make-test-shell-context) source :bare-line
                                      :approval :safe)
              (expect (list source status stopped-p (probe-file marker))
                      :to-equal (list source 3 t nil))))))))

  ;; Retained: the line's own confirm approval does cover its value form, so
  ;; the real marker file must be created with status 0.
  (it "lets a confirm approval of the line cover its own value forms"
    (host-kit:with-temporary-directory (directory)
      (let* ((marker (merge-pathnames "marker" directory))
             (source (format nil "echo ,~a" (%approval-marker-form marker))))
        (multiple-value-bind (status stopped-p)
            (%approval-reader-run (make-test-shell-context) source :bare-line
                                  :approval :confirm)
          (expect (list status stopped-p) :to-equal (list 0 nil))
          (expect (probe-file marker) :to-be-truthy)))))

  ;; Retained: four reader/form combinations must refuse nested value forms
  ;; on the outer confirm approval, proved by real markers staying absent.
  (it "refuses a nested value form on the outer confirm approval before it runs"
    (host-kit:with-temporary-directory (directory)
      (let ((context (make-test-shell-context))
            (body-marker (merge-pathnames "body" directory))
            (procsub-marker (merge-pathnames "procsub" directory))
            (substitution-marker (merge-pathnames "substitution" directory)))
        (%approval-reader-run
         context
         (format nil "(defun approval-test-value-form () (= (^echo ,~a) 0))"
                 (%approval-marker-form body-marker))
         :sexp :origin :typed)
        (dolist (case (list (list "(approval-test-value-form)" :sexp body-marker)
                            (list "approval-test-value-form" :bare-line body-marker)
                            (list (format nil "cat <(echo ,~a)"
                                          (%approval-marker-form procsub-marker))
                                  :bare-line procsub-marker)
                            (list (format nil "echo $(echo ,~a)"
                                          (%approval-marker-form substitution-marker))
                                  :bare-line substitution-marker)))
          (destructuring-bind (source reader-context marker) case
            (multiple-value-bind (status stopped-p)
                (%approval-reader-run context source reader-context
                                      :approval :confirm)
              (declare (ignore status))
              (expect (list source stopped-p (probe-file marker))
                      :to-equal (list source t nil)))))))))

(defun %approval-env (context name)
  (nshell.domain.environment:env-get
   (nshell.application:shell-context-environment context) name))

(defparameter +approval-dangerous-names+
  '("PATH" "HOME" "LD_PRELOAD" "IFS" "BASH_ENV")
  "Environment names outside the classifier's harmless table.")

(defparameter +approval-harmless-names+
  '("LANG" "TZ" "NO_COLOR" "TERM" "COLUMNS" "LC_ALL" "LC_CTYPE")
  "Environment names the classifier treats as harmless assignments.")

(describe "execution-gate-assignment-only-nodes"
  ;; Fixed and generated dangerous assignments share the reader refusal predicate.
  (it "does-not-run-an-eval-assignment-on-the-outer-approval-on-the-reader-path"
    (flet ((refused-p (name value &optional require-distinct)
             (let* ((context (make-test-shell-context))
                    (before (%approval-env context name))
                    (source (format nil "eval '~a=~a'" name value)))
               (multiple-value-bind (status stopped-p)
                   (%approval-reader-run context source :bare-line :approval :confirm)
                 (declare (ignore status))
                 (and stopped-p (equal before (%approval-env context name))
                      (or (not require-distinct) (not (equal before value))))))))
      (expect t :to-be (refused-p "PATH" "/tmp/x" t))
      (check-property (:trials 50)
          ((index (gen-in-range 0 4))
           (value (gen-shell-variable-name)))
        (refused-p (nth index +approval-dangerous-names+) value))))

  ;; Fixed and generated dangerous assignments share the AST refusal predicate.
  (it "does-not-run-an-eval-assignment-on-the-outer-approval-on-the-ast-path"
    (flet ((refused-p (name value &optional require-distinct)
             (let* ((context (make-test-shell-context))
                    (before (%approval-env context name))
                    (ast (nshell.domain.parsing:parse-result-ast
                          (nshell.domain.parsing:parse-command-line
                           (format nil "eval '~a=~a'" name value)))))
               (let ((nshell.application:*execution-origin* :proposal)
                     (nshell.application:*execution-approval* :confirm)
                     (nshell.application:*execution-gate-stopped-p* nil))
                 (nshell.application:execute-ast-in-context context ast)
                 (and nshell.application:*execution-gate-stopped-p*
                      (equal before (%approval-env context name))
                      (or (not require-distinct) (not (equal before value))))))))
      (expect t :to-be (refused-p "PATH" "/tmp/x" t))
      (check-property (:trials 50)
          ((index (gen-in-range 0 4))
           (value (gen-shell-variable-name)))
        (refused-p (nth index +approval-dangerous-names+) value))))

  ;; Fixed and generated harmless assignments share the AST execution predicate.
  (it "runs-an-eval-assignment-of-a-harmless-name-on-the-ast-path"
    (flet ((runs-p (name value)
             (let* ((context (make-test-shell-context))
                    (ast (nshell.domain.parsing:parse-result-ast
                          (nshell.domain.parsing:parse-command-line
                           (format nil "eval '~a=~a'" name value)))))
               (let ((nshell.application:*execution-origin* :proposal)
                     (nshell.application:*execution-approval* :confirm)
                     (nshell.application:*execution-gate-stopped-p* nil))
                 (nshell.application:execute-ast-in-context context ast)
                 (and (null nshell.application:*execution-gate-stopped-p*)
                      (equal value (%approval-env context name)))))))
      (expect t :to-be (runs-p "TZ" "UTC"))
      (check-property (:trials 50)
          ((index (gen-in-range 0 6))
           (value (gen-shell-variable-name)))
        (runs-p (nth index +approval-harmless-names+) value))))

  ;; Fixed and generated harmless assignments share the reader execution predicate.
  (it "runs-an-eval-assignment-of-a-harmless-name"
    (flet ((runs-p (name value)
             (let ((context (make-test-shell-context))
                   (source (format nil "eval '~a=~a'" name value)))
               (multiple-value-bind (status stopped-p)
                   (%approval-reader-run context source :bare-line :approval :confirm)
                 (and (zerop status)
                      (null stopped-p)
                      (equal value (%approval-env context name)))))))
      (expect t :to-be (runs-p "TZ" "UTC"))
      (check-property (:trials 50)
          ((index (gen-in-range 0 6))
           (value (gen-shell-variable-name)))
        (runs-p (nth index +approval-harmless-names+) value)))))

;;; A quoted word, a forced (^...) command, and a quoted word after an
;;; assignment all run a command: none of them is an assignment-only line.
(describe "assignment-only-lines-are-decided-by-the-ast"
  (it "treats-quoted-and-forced-assignment-words-as-commands"
    (flet ((gated-p (source)
             (and (not (eq :safe (nshell.presentation::%assistant-proposal-level source)))
                  (multiple-value-bind (status stopped-p)
                      (%approval-reader-run (make-test-shell-context) source
                                            (nshell.presentation::%repl-reader-context-for-source source)
                                            :approval :safe)
                    (and (= 3 status) stopped-p)))))
      (dolist (source '("\"LANG=C\"" "'LANG=C'" "(^LANG=C)" "(^LANG=C \"TZ=UTC\")"
                        "LANG=C \"TZ=UTC\""))
        (expect (list source t) :to-equal (list source (gated-p source))))
      (check-property (:trials 50)
        ((value (gen-shell-variable-name)))
        (and (gated-p (format nil "\"LANG=~a\"" value))
             (gated-p (format nil "'LANG=~a'" value))
             (gated-p (format nil "(^LANG=~a)" value)))))))

;;; An alias that expands to a NAME=value word still runs that word as a
;;; command, so the gate must not read the expanded node as an assignment.
;;; (On the reader path the same alias fails in stage evaluation for any
;;; origin, so nothing runs there.)
(describe "alias-expanded-assignment-words-are-commands"
  ;; Fixed and generated alias expansions share the AST gate predicate.
  (it "stops-a-safe-approval-on-the-ast-path"
    (flet ((stops-p (value)
             (let ((context (make-test-shell-context)))
               (setf (gethash "ls" (nshell.application:shell-context-alias-table context))
                     (format nil "LANG=~a" value))
               (let ((nshell.application:*execution-origin* :proposal)
                     (nshell.application:*execution-approval* :safe)
                     (nshell.application:*execution-gate-stopped-p* nil))
                 (multiple-value-bind (output code)
                     (nshell.application:execute-ast-in-context
                      context (nshell.domain.parsing:make-command-node "ls" nil))
                   (declare (ignore output))
                   (and (= 3 code) nshell.application:*execution-gate-stopped-p*))))))
      (expect t :to-be (stops-p "C"))
      (check-property (:trials 50)
          ((value (gen-shell-variable-name)))
        (stops-p value)))))
