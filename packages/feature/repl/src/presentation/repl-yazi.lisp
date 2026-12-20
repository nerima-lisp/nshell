(in-package #:nshell.presentation)

(defun %yazi-command (context arguments position)
  (declare (ignore position))
  (let ((program (%repl-external-command-available-p "yazi")))
    (unless program
      (return-from %yazi-command (values "yazi is unavailable~%" 127)))
    (host-kit:with-temporary-file (stream path :suffix ".yazi")
      (close stream)
      (multiple-value-bind (output status)
          (nshell.application::%run-external-command-in-context
           context (namestring program)
           (append (mapcar #'nshell.domain.parsing:evaluated-command-arg-value arguments)
                   (list (format nil "--cwd-file=~a" (namestring path)))))
        (if (not (zerop status))
            (values output status)
            (let* ((text (uiop:read-file-string path))
                   (end (length text)))
              (when (and (plusp end) (char= (char text (1- end)) (code-char 0)))
                (decf end))
              (when (and (plusp end) (char= (char text (1- end)) #\Newline))
                (decf end))
              (let ((directory (subseq text 0 end)))
                (if (and (plusp (length directory))
                         (not (find (code-char 0) directory))
                         (host-kit:directory-exists-p directory))
                    (nshell.application::%builtin-cd context (list directory))
                    (values output status)))))))))

(defparameter *yazi-command-binding*
  (nshell.application:make-shell-function-binding
   #'%yazi-command '(&rest arguments) "y" nil nil))

(defun %yazi-prompt-hook (directory status)
  (declare (ignore directory status))
  (let* ((registry (%repl-shell-function-registry))
         (binding (nshell.application:peek-shell-function registry "y"))
         (available (%repl-external-command-available-p "yazi")))
    (cond
      ((and available (null binding))
       (nshell.application:register-shell-function registry "y" *yazi-command-binding*))
      ((and (null available) (eq binding *yazi-command-binding*))
       (remhash (nshell.application::%shell-function-canonical-key "y" nil)
                (nshell.application:shell-function-registry-global-table registry))))))
