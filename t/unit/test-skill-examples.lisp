(in-package #:nshell/test)

(defun skill-example (path)
  (let* ((lines (uiop:read-file-lines
                 (merge-pathnames path (asdf:system-source-directory :nshell))))
         (start (position "```nshell" lines :test #'string=))
         (end (and start (position "```" lines :test #'string= :start (1+ start)))))
    (unless (and start end (> end (1+ start))
                 (null (position "```nshell" lines :test #'string= :start end)))
      (error "Expected one nonempty nshell example in ~A" path))
    (format nil "~{~A~^~%~}" (subseq lines (1+ start) end))))

(describe "skill examples"
  (it "executes the nshell example"
    (:tags '(:skill-examples))
    (let ((envelope (json-command (skill-example "skills/nshell/SKILL.md"))))
      (expect 0 :to-equal (gethash "status" envelope))
      (expect (format nil "hello~%") :to-equal (json-at envelope "stdout" "text"))))
  (it "executes the configuration example"
    (:tags '(:skill-examples))
    (let ((nshell.application:*bind-table-handler* #'nshell.presentation::bind-dispatch-handler)
          (nshell.application::*shell-hook-table* (make-hash-table :test #'eq))
          (nshell.presentation::*input-dispatch-bindings* (make-hash-table :test #'eq))
          (nshell.presentation::*input-dispatch-user-keys* (make-hash-table :test #'eq)))
      (nshell.presentation::input-dispatch-reset-bindings)
      (with-builtins-source (output code context
                             (list (skill-example "skills/nshell-config/SKILL.md")))
        (declare (ignore context))
        (expect 0 :to-equal code)
        (expect (format nil "hello~%") :to-equal output)
        (expect :command :to-equal (%dispatch-action-kind-for-key :ctrl-o))
        (expect "greet" :to-equal (%dispatch-action-value-for-key :ctrl-o))
        (expect (format nil "Running: example~%") :to-equal
                (with-output-to-string (*standard-output*)
                  (nshell.application:run-shell-hooks :preexec "example")))))))
