(in-package #:nshell/test)

;;; Property-test helpers for token-reduction tests.  File-prefixed to avoid
;;; collisions with other agents editing the shared test package.

(defun %tok-pbt-policy (value)
  (nshell.domain.parsing::%token-reduction-error-policy-from-token
   (nshell.domain.parsing:make-token :error value 0 (length value))))

(defun %tok-pbt-policy-kind (value)
  (nshell.domain.parsing::%token-reduction-diagnostic-policy-kind
   (%tok-pbt-policy value)))

(defun %tok-pbt-policy-kind-model (value)
  "Independent model: inspect characters, not the two literal prefixes."
  (let ((length (length value)))
    (cond
      ((and (= length 1) (char= (char value 0) #\\)) :trailing-escape)
      ((and (>= length 2)
            (or (char= (char value 0) #\<)
                (char= (char value 0) #\>))
            (char= (char value 1) #\())
       :unterminated-process-substitution)
      (t :unterminated-quote))))

(defun %tok-pbt-process-substitution-boundary-p (value)
  "Independent model: a two-character opener whose second char is a paren."
  (and (>= (length value) 2)
       (char= (char value 1) #\()
       (or (char= (char value 0) #\<)
           (char= (char value 0) #\>))))

(defun %tok-pbt-word-and-redirect-p (command-head command-tail arg-head arg-tail)
  "Drive the reducer's word/redirect transitions and check the typed result."
  (let* ((command-head-start 0)
         (command-tail-start (length command-head))
         (arg-start (+ command-tail-start (length command-tail) 1))
         (arg-tail-start (+ arg-start (length arg-head)))
         (redirect-start (+ arg-tail-start (length arg-tail) 1))
         (targetless-start (1+ redirect-start))
         (error-start (+ targetless-start 4))
         (command-head-token
           (nshell.domain.parsing:make-token
            :word command-head command-head-start
            (+ command-head-start (length command-head))))
         (command-tail-token
           (nshell.domain.parsing:make-token
            :word command-tail command-tail-start
            (+ command-tail-start (length command-tail))))
         (arg-head-token
           (nshell.domain.parsing:make-token
            :word arg-head arg-start (+ arg-start (length arg-head))))
         (arg-tail-token
           (nshell.domain.parsing:make-token
            :word arg-tail arg-tail-start (+ arg-tail-start (length arg-tail))))
         (redirect-token
           (nshell.domain.parsing:make-token
            :redirect ">" redirect-start (1+ redirect-start)))
         (targetless-token
           (nshell.domain.parsing:make-token
            :redirect "2>&1" targetless-start (+ targetless-start 4)))
         (error-token
           (nshell.domain.parsing:make-token
            :error "unterminated" error-start (+ error-start 12)))
         (state (nshell.domain.parsing::%make-token-reduction-state)))
    (nshell.domain.parsing::%token-reduction-word state command-head-token)
    (nshell.domain.parsing::%token-reduction-word state command-tail-token)
    (nshell.domain.parsing::%token-reduction-word state arg-head-token)
    (nshell.domain.parsing::%token-reduction-word state arg-tail-token)
    (nshell.domain.parsing::%token-reduction-redirect state redirect-token)
    (let ((pending-after-redirect
            (nshell.domain.parsing::%token-reduction-state-pending-redirect-token
             state)))
      (nshell.domain.parsing::%token-reduction-redirect state targetless-token)
      (let ((pending-after-targetless
              (nshell.domain.parsing::%token-reduction-state-pending-redirect-token
               state)))
        (nshell.domain.parsing::%token-reduction-error state error-token)
        (and (eq pending-after-redirect redirect-token)
             (null pending-after-targetless)
             (string= (concatenate 'string command-head command-tail)
                      (nshell.domain.parsing::%token-reduction-state-current-cmd state))
             ;; Raw reducer order is newest first; check it before the AST
             ;; projection below destructively reverses the argument list.
             (equal (list "2>&1" ">" (concatenate 'string arg-head arg-tail))
                    (mapcar
                     #'nshell.domain.parsing:arg-value
                     (nshell.domain.parsing::%token-reduction-state-current-args
                      state)))
             (equal (list (concatenate 'string arg-head arg-tail) ">" "2>&1")
                    (mapcar
                     #'nshell.domain.parsing:arg-value
                     (nshell.domain.parsing:command-node-args
                      (nshell.domain.parsing::%command-node-from-token-reduction-state
                       state))))
             (= 2
                (length
                 (nshell.domain.parsing::%token-reduction-state-errors state))))))))

(defun %tok-pbt-word-chunks-generator ()
  "Draw two words and split each into two adjacent non-empty chunks."
  (let ((producer
          (cl-weave::property-generator-produce
           (pbt-weave-generator (gen-shell-word :min-length 2)))))
    (make-pbt-generator
     (lambda (rng)
       (flet ((split-word ()
                (let* ((word (funcall producer rng))
                       (cut (1+ (pbt-random-below rng (1- (length word))))))
                  (list (subseq word 0 cut) (subseq word cut)))))
         (append (split-word) (split-word))))
     :name :tok-word-chunks)))

(defun %tok-pbt-pipe-and-stderr-p (word value)
  (let* ((state (nshell.domain.parsing::%make-token-reduction-state))
         (word-token (nshell.domain.parsing:make-token
                      :word word 0 (length word)))
         (pipe-start (1+ (length word)))
         (pipe-token (nshell.domain.parsing:make-token
                      :pipe value pipe-start (+ pipe-start (length value))))
         (expected-args (if (string= value "|&") '("2>&1") nil)))
    (nshell.domain.parsing::%token-reduction-word state word-token)
    (nshell.domain.parsing::%token-reduction-separator state pipe-token)
    (let* ((entries (nshell.domain.parsing::%token-reduction-state-all-cmds state))
           (entry (first entries))
           (command (first entry)))
      (and (= 1 (length entries))
           (nshell.domain.parsing:command-node-p command)
           (string= word (nshell.domain.parsing:command-node-command command))
           (equal expected-args
                  (mapcar #'nshell.domain.parsing:arg-value
                          (nshell.domain.parsing:command-node-args command)))
           (eq :pipe (second entry))))))

(defun %tok-pbt-standalone-expected-kind (type)
  (case type
    (:newline nil)
    ((:pipe :and :or :semicolon :ampersand) :missing-command)
    (t :unexpected-token)))

(defun %tok-pbt-standalone-token-p (type value)
  (let* ((state (nshell.domain.parsing::%make-token-reduction-state))
         (token (nshell.domain.parsing:make-token type value 0 (length value))))
    (nshell.domain.parsing::%token-reduction-separator state token)
    (let ((errors (nshell.domain.parsing::%token-reduction-state-errors state))
          (expected (%tok-pbt-standalone-expected-kind type)))
      (and (null (nshell.domain.parsing::%token-reduction-state-current-cmd state))
           (if expected
               (and (= 1 (length errors))
                    (eq expected
                        (nshell.domain.parsing:parse-diagnostic-kind
                         (first errors))))
               (null errors))))))

(describe "parser-token-reduction-tests"
  ;; Retained: no isolated mutation comparison was run for
  ;; %token-reduction-error-policy-from-token within the lane's 6-run cap, so
  ;; deleting this example has no evidence.
  (it "token-reduction-error-policy-classifies-terminal-errors"
    "Terminal token forms map to stable domain diagnostic kinds."
    (flet ((policy-for (value)
             (nshell.domain.parsing::%token-reduction-error-policy-from-token
              (nshell.domain.parsing:make-token :error value 0 (length value)))))
      (let ((escape-policy (policy-for "\\"))
            (input-policy (policy-for "<("))
            (output-policy (policy-for ">("))
            (quote-policy (policy-for "unterminated")))
        (expect :trailing-escape
                :to-be
                (nshell.domain.parsing::%token-reduction-diagnostic-policy-kind
                 escape-policy))
        (expect :unterminated-process-substitution
                :to-be
                (nshell.domain.parsing::%token-reduction-diagnostic-policy-kind
                 input-policy))
        (expect :unterminated-process-substitution
                :to-be
                (nshell.domain.parsing::%token-reduction-diagnostic-policy-kind
                 output-policy))
        (expect :unterminated-quote
                :to-be
                (nshell.domain.parsing::%token-reduction-diagnostic-policy-kind
                 quote-policy)))))

  ;; Property: error tokens classify by the literal terminal grammar: the lone
  ;; backslash, one of the two process-substitution prefixes, else a quote.
  (it "pbt-token-reduction-error-policy-kind-model"
    "Terminal token forms map to stable domain diagnostic kinds."
    (dolist (entry '(("\\" . :trailing-escape)
                     ("<(" . :unterminated-process-substitution)
                     (">(" . :unterminated-process-substitution)
                     ("unterminated" . :unterminated-quote)))
      (expect (cdr entry) :to-be (%tok-pbt-policy-kind (car entry))))
    (check-property (:trials 50)
        ((value (gen-string :min-length 0 :max-length 8
                            :characters "\\<>()$abc")))
      (eq (%tok-pbt-policy-kind-model value)
          (%tok-pbt-policy-kind value))))

  ;; Property: the process-substitution predicate is exactly "at least two
  ;; characters and the first two are <( or >(".
  (it "pbt-unterminated-process-substitution-boundary"
    "Only the two process-substitution prefixes are classified as such."
    (dolist (value '("<(" ">(" "<" "$("))
      (expect (%tok-pbt-process-substitution-boundary-p value) :to-be
              (and (nshell.domain.parsing::%unterminated-process-substitution-token-p
                    value)
                   t)))
    (check-property (:trials 50)
        ((value (gen-string :min-length 0 :max-length 8
                            :characters "\\<>()$abc")))
      (eq (%tok-pbt-process-substitution-boundary-p value)
          (and (nshell.domain.parsing::%unterminated-process-substitution-token-p
                value)
               t))))

  ;; Retained: raw current-args order (newest first), the pending-token
  ;; identity, and the AST argument order are the fixed transition regression.
  ;; Property: adjacent word tokens merge into the command or current argument;
  ;; a redirect followed by a targetless redirect records one missing target.
  (it "token-reduction-covers-direct-state-transitions"
    "Reducer transitions preserve command, argument, redirect, and diagnostic invariants."
    (expect t :to-be (%tok-pbt-word-and-redirect-p "ec" "ho" "ok" "!")))

  ;; Property: adjacent word tokens merge into the command or current argument;
  ;; a redirect followed by a targetless redirect records one missing target.
  (property "pbt-token-reduction-word-and-redirect-transitions"
      "Adjacent word tokens merge, a targetless redirect clears the pending target, and the reducer records two diagnostics."
      ((chunks (%tok-pbt-word-chunks-generator)))
    (destructuring-bind (command-head command-tail arg-head arg-tail) chunks
      (%tok-pbt-word-and-redirect-p command-head command-tail arg-head arg-tail)))

  ;; Property: a token without a command is diagnosed by its type: :NEWLINE is
  ;; ignored, known separator types are missing commands, others are unexpected.
  (it "pbt-token-reduction-standalone-token-diagnostics"
    "Tokens without a command are diagnosed without creating command entries."
    (expect t :to-be
            (%tok-pbt-standalone-token-p :unknown "@"))
    (check-property (:trials 50)
        ((type-index (gen-in-range 0 7))
         (value (gen-string :min-length 0 :max-length 6)))
      (%tok-pbt-standalone-token-p
       (nth type-index '(:unknown :literal :pipe :and :or :semicolon
                         :ampersand :newline))
       value)))

  ;; Retained: the raw (COMMAND SEPARATOR TOKEN) entry shape and the :PIPE
  ;; separator are the fixed regression for |& normalization.
  ;; Property: |& appends "2>&1" and maps to the :PIPE separator; a bare |
  ;; maps to :PIPE without appending a redirect argument.
  (it "token-reduction-normalizes-pipe-and-stderr"
    "Pipe-and-stderr shares the ordinary pipeline AST with an explicit redirect."
    (expect t :to-be (%tok-pbt-pipe-and-stderr-p "echo" "|&"))
    (expect t :to-be (%tok-pbt-pipe-and-stderr-p "echo" "|")))

  ;; Property: |& appends "2>&1" and maps to :PIPE; | maps to :PIPE without
  ;; appending a redirect argument, for every generated command word.
  (property "pbt-token-reduction-pipe-and-stderr-normalization"
      "|& normalizes to the ordinary pipe AST with an explicit 2>&1 argument."
      ((word (gen-shell-word))
       (pipe-index (gen-in-range 0 1)))
    (%tok-pbt-pipe-and-stderr-p word (nth pipe-index '("|" "|&")))))
