(in-package #:nshell/test)

(describe "fzf terminal restoration"
  (it "preserves the original terminal snapshot when fzf signals an error"
    (let ((snapshot :original) (terminal :raw) (events nil))
      (with-temporary-functions
          (('nshell.presentation::%repl-external-command-available-p (lambda (&rest args) (declare (ignore args)) #p"/tmp/fzf"))
           ('nshell.presentation::sync-exported-environment (lambda () nil))
           ('nshell.infrastructure.terminal:ansi-disable-sgr-mouse (lambda () nil))
           ('nshell.infrastructure.terminal:ansi-disable-bracketed-paste (lambda () nil))
           ('nshell.infrastructure.terminal:ansi-disable-focus-reporting (lambda () nil))
           ('nshell.infrastructure.terminal:ansi-enable-bracketed-paste (lambda () nil))
           ('nshell.infrastructure.terminal:ansi-enable-focus-reporting (lambda () nil))
           ('nshell.infrastructure.terminal:restore-terminal-mode
            (lambda (&optional (fd 0) &key preserve-snapshot-p)
              (push (list :restore fd preserve-snapshot-p) events)
              (setf terminal snapshot)
              (unless preserve-snapshot-p (setf snapshot nil))))
           ('nshell.infrastructure.terminal:enable-raw-mode
            (lambda (&optional (fd 0))
              (push (list :raw fd) events)
              (unless snapshot (setf snapshot terminal))
              (setf terminal :raw)))
           ('nshell.infrastructure.acl:run-external-exec
            (lambda (&rest args) (declare (ignore args))
              (setf terminal :modified)
              (error "fzf failed"))))
        (handler-case (nshell.presentation::%fzf-selections nil) (error () nil))
        (expect :original :to-be snapshot)
        (expect '((:restore 0 t) (:restore 0 t) (:raw 0)) :to-equal (reverse events))
        (nshell.infrastructure.terminal:restore-terminal-mode)
        (expect :original :to-be terminal)))))

(describe "fzf key integration"
  (it "uses fzf for default keys and preserves explicit bindings"
    (with-fresh-input-dispatch-bindings
      (let ((nshell.presentation::*fzf-available-p* t)
            (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test 'eq)))
        (multiple-value-bind (state event) (reduce-once (input-state) :ctrl-t)
          (declare (ignore state))
          (expect :fzf-file :to-equal event))
        (multiple-value-bind (state event) (reduce-once (input-state) :alt-c)
          (declare (ignore state))
          (expect :fzf-directory :to-equal event))
        (nshell.presentation::input-dispatch-set-binding "ctrl-t" "clear-input")
        (multiple-value-bind (state event)
            (reduce-once (input-state :buffer "abc" :cursor-pos 3) :ctrl-t)
          (expect "" :to-equal (nshell.presentation:input-state-buffer state))
          (expect :redraw :to-equal event))
        (nshell.presentation::input-dispatch-erase-binding "alt-c")
        (multiple-value-bind (state event) (reduce-once (input-state) :alt-c)
          (declare (ignore state))
          (expect :none :to-equal event))
        (nshell.presentation::input-dispatch-reset-bindings)
        (multiple-value-bind (state event) (reduce-once (input-state) :ctrl-t)
          (declare (ignore state))
          (expect :fzf-file :to-equal event))))))
