(in-package #:nshell/test)

(defmacro with-fresh-input-dispatch-bindings (&body body)
  `(let ((nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test 'eq))
         (nshell.presentation::*fzf-available-p* nil)
         (nshell.presentation::*input-dispatch-bindings*
           (let ((table (make-hash-table :test 'eq)))
             (dolist (entry nshell.presentation::+default-input-dispatch-bindings+ table)
               (setf (gethash (car entry) table) (cdr entry))))))
     ,@body))

(defmacro with-bind-builtin-context ((context) &body body)
  `(with-fresh-input-dispatch-bindings
     (let ((nshell.application:*bind-table-handler*
             (function nshell.presentation::bind-dispatch-handler)))
       (with-builtins-context (,context)
         ,@body))))

(defun %dispatch-action-kind-for-key (key-type)
  (nshell.presentation::input-dispatch-action-kind
   (nshell.presentation::input-dispatch-action-for-key-event
    (nshell.domain.input:make-key-event key-type))))

(defun %dispatch-action-value-for-key (key-type)
  (nshell.presentation::input-dispatch-action-value
   (nshell.presentation::input-dispatch-action-for-key-event
    (nshell.domain.input:make-key-event key-type))))

(describe "input-dispatch-table-tests"
  (it "ctrl-o-can-be-decoded-and-bound"
    (with-bind-builtin-context (context)
      (expect :ctrl-o :to-equal
              (nshell.domain.input:key-event-type
               (first (read-key-events-from-string (string (code-char 15))))))
      (assert-builtin-call (context "bind" '("ctrl-o" "echo marker")) :code 0)
      (expect :command :to-equal (%dispatch-action-kind-for-key :ctrl-o))))

  (it "seeded-table-matches-the-historical-action-for-ctrl-r"
    (with-fresh-input-dispatch-bindings
      (expect :start-history-search :to-equal (%dispatch-action-kind-for-key :ctrl-r))))

  (it "seeded-table-matches-the-historical-action-for-tab"
    (with-fresh-input-dispatch-bindings
      (expect :cycle-completion :to-equal (%dispatch-action-kind-for-key :tab))
      (expect 1 :to-equal (%dispatch-action-value-for-key :tab))))

  (it "seeded-table-keeps-alt-e-and-unbinds-alt-word-actions"
    (with-fresh-input-dispatch-bindings
      (expect :emit :to-equal (%dispatch-action-kind-for-key :alt-e))
      (expect :edit-command :to-equal (%dispatch-action-value-for-key :alt-e))
      (expect :file-picker :to-be
              (nshell.presentation::input-dispatch-binding-action-name :alt-t))
      (dolist (key '(:alt-c :alt-l :alt-u))
        (expect :none :to-be
                (nshell.presentation::input-dispatch-binding-action-name key)))))

  (it "seeded-table-matches-the-historical-action-for-right"
    (with-fresh-input-dispatch-bindings
      (expect :accept-suggestion :to-equal (%dispatch-action-kind-for-key :right))))

  (it "seeded-table-matches-the-historical-action-for-ctrl-u"
    (with-fresh-input-dispatch-bindings
      (expect :kill-to-bol :to-equal (%dispatch-action-kind-for-key :ctrl-u))))

  (it "an-unbound-key-dispatches-none"
    (with-fresh-input-dispatch-bindings
      (expect :none :to-equal (%dispatch-action-kind-for-key :unknown))))

  (it "rebinding-a-key-changes-its-action"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-equal
              (nshell.presentation::input-dispatch-set-binding "ctrl-t" "clear-input"))
      (expect :clear-input :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "erasing-a-binding-falls-back-to-none"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-equal (nshell.presentation::input-dispatch-erase-binding "ctrl-t"))
      (expect :none :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "reset-restores-the-default-bindings"
    (with-fresh-input-dispatch-bindings
      (nshell.presentation::input-dispatch-set-binding "ctrl-t" "clear-input")
      (nshell.presentation::input-dispatch-reset-bindings)
      (expect :transpose-chars :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "the-listing-includes-a-known-binding"
    (with-fresh-input-dispatch-bindings
      (let ((row (assoc "ctrl-r" (nshell.presentation::input-dispatch-bindings-listing)
                        :test #'string=)))
        (expect row :to-be-truthy)
        (expect "start-history-search" :to-equal (cdr row))))))

(describe "builtin-bind-tests"
  (it "bind-without-a-handler-reports-interactive-mode-unavailable"
    (with-builtins-context (context)
      (let ((nshell.application:*bind-table-handler* nil))
        (assert-builtin-call (context "bind" '())
          :code 2
          :contains '("interactive mode is unavailable")))))

  (it "bind-lists-every-binding-including-a-known-one"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '())
        :code 0
        :contains '("ctrl-r" "start-history-search"))))

  (it "bind-prints-a-single-binding-for-a-known-key"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("ctrl-r"))
        :code 0
        :contains '("ctrl-r" "start-history-search"))))

  (it "bind-rebinds-a-key-to-a-different-action"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("ctrl-t" "clear-input"))
        :code 0)
      (expect :clear-input :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "bind-erases-a-binding-falling-back-to-none"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("-e" "ctrl-t"))
        :code 0)
      (expect :none :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "bind-reset-restores-the-defaults"
    (with-bind-builtin-context (context)
      (call-builtin context "bind" '("ctrl-t" "clear-input"))
      (assert-builtin-call (context "bind" '("--reset"))
        :code 0)
      (expect :transpose-chars :to-equal (%dispatch-action-kind-for-key :ctrl-t))))

  (it "bind-rejects-an-unknown-key-with-exit-2"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("nosuchkey" "clear-input"))
        :code 2
        :contains '("unknown key" "nosuchkey"))))

  (it "bind-assigns-command-lines-and-lists-them"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("ctrl-t" "cd /tmp")) :code 0)
      (assert-builtin-call (context "bind" '("ctrl-t"))
        :code 0 :contains '("command" "cd /tmp"))
      (expect :command :to-equal (%dispatch-action-kind-for-key :ctrl-t))
      (expect "cd /tmp" :to-equal (%dispatch-action-value-for-key :ctrl-t))
      (multiple-value-bind (state output)
          (reduce-once (input-state :buffer "draft" :cursor-pos 2) :ctrl-t)
        (expect "draft" :to-equal (nshell.presentation:input-state-buffer state))
        (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos state))
        (expect '(:command . "cd /tmp") :to-equal output))))

  (it "bind-explicit-command-overrides-an-action-name"
    (with-bind-builtin-context (context)
      (assert-builtin-call (context "bind" '("ctrl-t" "--command" "clear-input")) :code 0)
      (expect :command :to-equal (%dispatch-action-kind-for-key :ctrl-t))
      (expect "clear-input" :to-equal (%dispatch-action-value-for-key :ctrl-t))
      (assert-builtin-call (context "bind" '("-e" "ctrl-t")) :code 0)
      (expect :none :to-equal (%dispatch-action-kind-for-key :ctrl-t))
      (assert-builtin-call (context "bind" '("ctrl-t" "--command" "clear-input")) :code 0)
      (assert-builtin-call (context "bind" '("--reset")) :code 0)
      (expect :transpose-chars :to-equal (%dispatch-action-kind-for-key :ctrl-t)))))
(describe "p06-bind-scenario-tests"
  (it "P06 binds ctrl-k and clears input before execution"
    (with-bind-builtin-context (context)
      (with-repl-test-state
        (assert-builtin-call (context "bind" '("ctrl-k" "clear-input")) :code 0)
        (let ((count 0))
          (with-temporary-function
              ('nshell.application:evaluate-reader-result-in-context
               (lambda (context result) (declare (ignore context result)) (incf count) 0))
            (setf nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state :buffer "touch p06_should_not_run" :cursor-pos 24))
            (multiple-value-bind (state event) (reduce-once nshell.presentation::*input-state* :ctrl-k)
              (declare (ignore event))
              (setf nshell.presentation::*input-state* state)
              (expect "" :to-equal (nshell.presentation:input-state-buffer state))
              (expect 0 :to-equal (nshell.presentation:input-state-cursor-pos state)))
            (multiple-value-bind (state event) (reduce-once nshell.presentation::*input-state* :enter)
              (setf nshell.presentation::*input-state* state)
              (capture-process-output-event event)
              (expect 0 :to-equal count))
            (setf nshell.presentation::*input-state*
                  (nshell.presentation::make-repl-input-state :buffer "echo P06_BIND_OK"))
            (multiple-value-bind (state event) (reduce-once nshell.presentation::*input-state* :enter)
              (setf nshell.presentation::*input-state* state)
              (capture-process-output-event event)
              (expect 1 :to-equal count))))))))
