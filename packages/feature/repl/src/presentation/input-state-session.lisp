;;; Session-level state transitions for the pure REPL input reducer.

(in-package #:nshell.presentation)

(defun input-session-reduction (state output)
  (%make-input-session-reduction state output))

(defmacro define-session-clear (name kind slots)
  `(progn
     (defun ,(intern (format nil "%~A-OVERRIDES" name)) ()
       ',(loop for slot in slots append (list (intern (symbol-name slot) :keyword) nil)))
     (defun ,name ()
       (%make-transient-session-clear
        ,kind
        (,(intern (format nil "%~A-OVERRIDES" name)))))))

(defun %assert-transient-session-clear-kind (clear kind)
  (unless (and (%transient-session-clear-p clear)
               (eq kind (%transient-session-clear-kind clear)))
    (error "Expected transient session clear kind ~S, got ~S"
           kind
           clear))
  clear)

(define-session-clear yank-session-clear :yank
  (last-yank-start last-yank-end last-yank-index))

(define-session-clear argument-session-clear :argument
  (last-argument-start last-argument-end last-argument-index))

(defun apply-transient-session-clear (state clear)
  (check-type clear %transient-session-clear)
  (apply #'copy-input-state-with
         state
         (%transient-session-clear-overrides clear)))

(defun apply-yank-session-clear (state clear)
  (apply-transient-session-clear
   state
   (%assert-transient-session-clear-kind clear :yank)))

(defun apply-argument-session-clear (state clear)
  (apply-transient-session-clear
   state
   (%assert-transient-session-clear-kind clear :argument)))

(defun reduce-ai-panel-input-state (state key-event)
  (case (nshell.domain.input:key-event-type key-event)
    (:tab (values (copy-input-state-with state :mode (if (eq (input-state-mode state) :ai-panel) :ai-panel-details :ai-panel)) :panel-explain))
    (:enter (values state :panel-execute))
    (:alt-e (values state :panel-edit))
    (:escape (values state :panel-discard))
    (:ctrl-c (values state :panel-cancel))
    (otherwise (values state :none))))
(defun %command-palette-filter (entries query)
  (remove-if-not
   (lambda (entry)
     (let ((text (getf entry :text))
           (start 0))
       (and (stringp text)
            (loop for character across query
                  for found = (position character text :start start :test (function char-equal))
                  always (and found (progn (setf start (1+ found)) t))))))
   entries))
(progn
  (defun %start-command-palette (state)
    (values (copy-input-state-clearing-completion
             state :mode (if (eq (input-state-mode state) :vi-command)
                             :vi-palette :palette)
             :search-query "" :search-index 0 :suggestion :clear)
            :palette-start))
  (defun %reduce-command-palette (state key-event)
    (let ((type (nshell.domain.input:key-event-type key-event))
          (query (input-state-search-query state)))
      (flet ((update (text)
               (values (copy-input-state-with state :search-query text :search-index 0)
                       :palette-update)))
        (case type
          (:char
           (let ((character (nshell.domain.input:key-event-char key-event)))
             (if (and character (graphic-char-p character)
                      (< (length query) +max-input-buffer-size+))
                 (update (concatenate (quote string) query (string character)))
                 (values state :none))))
          (:backspace (if (plusp (length query))
                          (update (subseq query 0 (1- (length query))))
                          (values state :none)))
          ((:up :down)
           (values (copy-input-state-with
                    state :search-index (max 0 (+ (input-state-search-index state)
                                                  (if (eq type :up) -1 1))))
                   :palette-update))
          (:enter (values state :palette-accept))
          ((:escape :ctrl-g :ctrl-c)
           (values (copy-input-state-with
                    state :mode (if (eq (input-state-mode state) :vi-palette)
                                    :vi-command :insert)
                    :search-query "" :search-index 0)
                   :palette-close))
          (otherwise (values state :none)))))))

(defun input-session-reduction-for-key-event (state key-event)
  (multiple-value-bind (new-state output)
      (cond
        ((and (member (input-state-mode state) (quote (:insert :vi-command)))
              (eq (nshell.domain.input:key-event-type key-event) :alt-p))
         (%start-command-palette state))
        ((member (input-state-mode state) (quote (:palette :vi-palette)))
         (%reduce-command-palette state key-event))
        ((and (eq (input-state-mode state) :insert)
              (eq (nshell.domain.input:key-event-type key-event) :alt-enter)
              (input-state-pending-fix state))
         (values state :apply-diagnostic-fix))
        ((member (input-state-mode state) (quote (:ai-panel :ai-panel-details)))
         (reduce-ai-panel-input-state state key-event))
        ((and (%tab-pager-p (input-state-completion-pager state))
              (gethash (nshell.domain.input:key-event-type key-event) *input-dispatch-user-keys*))
         (reduce-insert-input-state-action (clear-completion-session-state state)
                                           (input-dispatch-action-for-key-event key-event)))
        ((input-state-completion-pager state)
         (reduce-completion-pager-input-state state key-event))
        ((and (member (input-state-mode state) (quote (:insert :vi-command :vi-visual)))
              (member (nshell.domain.input:key-event-type key-event) (quote (:tab :shift-tab)))
              (or (eq (input-state-mode state) :insert)
                  (and (null (%vi-pending-kind state)) (null (input-state-vi-count state)))))
         (let ((type (nshell.domain.input:key-event-type key-event)))
           (if (gethash type *input-dispatch-user-keys*)
               (reduce-insert-input-state-action state (input-dispatch-action-for-key-event key-event))
               (values state (if (eq type :tab) :complete :complete-search)))))
        (t (case (input-state-mode state)
             (:search (if *vi-mode-enabled*
                          (%vi-reduce-search state key-event)
                          (reduce-search-input-state state key-event)))
             (:ask (reduce-ask-input-state state key-event))
             (:ask-waiting (reduce-ask-waiting-input-state state key-event))
             ((:vi-command :vi-visual :vi-d :vi-c)
              (reduce-vi-input-state state key-event))
             (:vi-replace (reduce-vi-replace-input-state state key-event))
             (t (reduce-insert-input-state state key-event)))))
    (input-session-reduction new-state output)))

(defun %completion-session-preserved-p (old-state state key-event-type)
  (or (and (%tab-pager-p (input-state-completion-pager old-state))
           (%tab-pager-p (input-state-completion-pager state))
           (eq (input-state-mode old-state) (input-state-mode state)))
      (and (eq (input-state-mode old-state) :insert)
           (eq (input-state-mode state) :insert)
           (or (not (null (input-state-completion-pager old-state)))
               (and (not (member key-event-type +completion-session-resetting-key-event-types+ :test (function eq)))
                    (or (not (null (member key-event-type +completion-session-preserving-key-event-types+ :test (function eq))))
                        (let ((suggestion (input-state-suggestion state)))
                          (and (stringp suggestion) (plusp (length suggestion))))))))))

(defun input-session-transition-policy-for-key-event (old-state state key-event)
  (let ((key-event-type (nshell.domain.input:key-event-type key-event)))
    (%make-input-session-transition-policy
     :preserve-all-p (eq key-event-type :ctrl-l)
     :preserve-completion-p (%completion-session-preserved-p old-state
                                                              state
                                                              key-event-type)
     :preserve-yank-session-p
     (or (not (null (member key-event-type
                               +yank-session-preserving-key-event-types+
                               :test #'eq)))
         (and (eq key-event-type :char)
              (eq (input-state-mode old-state) :vi-command)
              (let ((character (nshell.domain.input:key-event-char key-event))
                    (pending (%vi-pending-kind old-state)))
                (or (and (null pending) (not (null (member character '(#\p #\P #\g)))))
                    (and (eq pending :g) (eql character #\p))))))
     :preserve-argument-session-p
     (not (null (member key-event-type
                        +argument-session-preserving-key-event-types+
                        :test #'eq))))))

(defun %clear-transient-session-when (state clear-p clear apply-clear)
  (if clear-p
      (funcall apply-clear state clear)
      state))

(defmacro define-session-policy-applier
    (name preserve-accessor clear-constructor clear-applier)
  `(defun ,name (state policy)
     (%clear-transient-session-when
      state
      (not (,preserve-accessor policy))
      (,clear-constructor)
      #',clear-applier)))

(define-session-policy-applier
    %apply-yank-session-policy
    input-session-transition-policy-preserve-yank-session-p
    yank-session-clear
    apply-yank-session-clear)

(define-session-policy-applier
    %apply-argument-session-policy
    input-session-transition-policy-preserve-argument-session-p
    argument-session-clear
    apply-argument-session-clear)

(defun %clear-transient-session-state (state policy)
  (%apply-argument-session-policy (%apply-yank-session-policy state policy)
                                  policy))

(defun finalize-input-state-transition (old-state new-state key-event)
  (let ((policy (input-session-transition-policy-for-key-event old-state
                                                               new-state
                                                               key-event)))
    (when (input-session-transition-policy-preserve-all-p policy)
      (return-from finalize-input-state-transition new-state))
    (let ((state (%clear-transient-session-state new-state policy)))
      (if (input-session-transition-policy-preserve-completion-p policy)
          state
          (clear-completion-session-state state)))))

(defun %carried-suggestion (old-state reduced-state final-state output)
  "fish keeps offering the autosuggestion across mode changes and keys that do
nothing. It stays while the line is unchanged; an acceptance leaves what is
still to be taken. A key that acts within insert mode decides for itself."
  (let* ((vi-modes '(:vi-command :vi-visual :vi-d :vi-c :vi-replace))
         (from (input-state-mode old-state))
         (to (input-state-mode final-state)))
    (if (or (and (member to vi-modes) (or (eq from :insert) (member from vi-modes)))
            (and (eq to :insert) (member from vi-modes))
            (and (eq to :insert) (eq from :insert) (eq output :none)))
        (copy-input-state-with
         final-state
         :suggestion (or (cond ((string= (input-state-buffer old-state)
                                         (input-state-buffer final-state))
                                (input-state-suggestion old-state))
                               ((eq output :suggest-update)
                                (input-state-suggestion reduced-state)))
                         :clear))
        final-state)))

(defun reduce-input-state (state key-event)
  "Apply KEY-EVENT to INPUT-STATE and return two values.

The first value is a fresh INPUT-STATE. The second value is an OUTPUT-EVENT
keyword for the outer, effectful REPL shell to interpret. This function performs
no I/O and mutates neither STATE nor KEY-EVENT."
  (with-normalized-input-state (state state)
    (let* ((reduction (input-session-reduction-for-key-event state key-event))
           (output (input-session-reduction-output reduction))
           (final-state
             (%carried-suggestion
              state
              (input-session-reduction-state reduction)
              (finalize-input-state-transition
               state
               (input-session-reduction-state reduction)
               key-event)
              output))
           (undo-state (record-undo-transition state final-state output key-event))
           (vi-tracking-p
             (or (member (input-state-mode state)
                         (list :vi-command :vi-visual :vi-d :vi-c)
                         :test (function eq))
                 (member (input-state-mode undo-state)
                         (list :vi-command :vi-visual :vi-d :vi-c)
                         :test (function eq))
                 (%vi-session-value state :recording-change)
                 (%vi-session-value state :count-events))))
      (values (let ((recorded (if vi-tracking-p
                                  (record-vi-input-transition
                                   state undo-state key-event output)
                                  undo-state)))
                (when (and (%vi-session-value recorded :recalled)
                           (not (%vi-history-walk-key-p key-event))
                           ;; A digit only counts the next k or j.
                           (not (input-state-vi-count recorded)))
                  (setf recorded (%vi-session-with recorded :recalled nil)))
                (if (and *vi-mode-enabled* (not (eq output :execute)))
                    (record-vi-undo-step
                     state recorded
                     :cancelled-line-p
                     (and (eq (nshell.domain.input:key-event-type key-event) :ctrl-c)
                          (zerop (length (input-state-buffer recorded)))
                          (plusp (length (input-state-buffer state)))))
                    recorded))
              output))))
