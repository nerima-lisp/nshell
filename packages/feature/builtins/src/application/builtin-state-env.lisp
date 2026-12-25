(in-package #:nshell.application)
(defvar *vi-mode-handler* nil)

(defun %update-shell-environment (context update-fn &rest args)
  (setf (shell-context-environment context)
        (apply update-fn (shell-context-environment context) args)))

(defun %erase-set-variables (context names)
  (dolist (name names)
    (%update-shell-environment context
                               #'nshell.domain.environment:env-unset
                               name))
  (values nil 0))

(defun %query-set-variables (context names)
  (let ((missing 0)
        (env (shell-context-environment context)))
    (dolist (name names)
      (unless (nshell.domain.environment:env-get env name)
        (incf missing)))
    (values nil (min missing 255))))

(defun %shell-variable-name-p (name)
  (when (stringp name)
    (let ((length (length name)))
      (and (plusp length)
           (let ((first (char name 0)))
             (or (alpha-char-p first)
                 (char= first #\_)))
           (loop for index from 1 below length
                 always (let ((character (char name index)))
                          (or (alphanumericp character)
                              (char= character #\_))))))))

(defun %export-assignment (argument)
  (let ((separator (position #\= argument)))
    (if separator
        (values (subseq argument 0 separator)
                (subseq argument (1+ separator))
                t)
        (values argument nil nil))))

(defun %set-usage ()
  (%builtin-usage
   "set"
   "set [-x|--export] [-l|--local|-g|--global] name value... | set [-e|--erase] name... | set [-q|--query] name... | set [-o|+o] pipefail | set [-o|+o] vi"))

(defun %set-export-option-p (arg)
  (%builtin-option-p arg '("-x" "--export")))

(defun %set-erase-option-p (arg)
  (%builtin-option-p arg '("-e" "--erase")))

(defun %set-query-option-p (arg)
  (%builtin-option-p arg '("-q" "--query")))

(defun %set-local-option-p (arg)
  (%builtin-option-p arg '("-l" "--local")))

(defun %set-global-option-p (arg)
  (%builtin-option-p arg '("-g" "--global")))

(defun %set-local-export-option-p (arg)
  (%builtin-option-p arg '("-lx")))

(defun %set-global-export-option-p (arg)
  (%builtin-option-p arg '("-gx")))

(defun %set-universal-option-p (arg)
  (%builtin-option-p arg '("-U" "--universal")))

(defun %format-set-variable (var)
  (format nil "set ~:[~;-x ~]~a ~a~%"
          (nshell.domain.environment:env-binding-exported-p var)
          (nshell.domain.environment:env-binding-name var)
          (nshell.domain.environment:env-binding-value var)))

(defun %format-set-variables (env)
  (with-output-to-string (out)
    (dolist (var (nshell.domain.environment:env-bindings env))
      (write-string (%format-set-variable var) out))))

(defun %builtin-set (context args)
  (macrolet ((with-set-name-argument (option &body body)
               `(%with-required-argument (%builtin-set args "set" ,option "a name" 2)
                  ,@body)))
    (let ((names (cond ((null args) nil)
                       ((%set-query-option-p (first args)) nil)
                       ((%set-erase-option-p (first args)) (rest args))
                       ((%builtin-option-like-p (first args)) (and (second args) (list (second args))))
                       (t (list (first args))))))
      (when (intersection names '("status" "pipestatus" "argv") :test #'string=)
        (return-from %builtin-set (values (format nil "set: variable is read-only~%") 1))))
    (cond
      ((null args)
       (values (%format-set-variables (shell-context-environment context)) 0))
      ((%set-export-option-p (first args))
       (unless (second args)
         (return-from %builtin-set (values (%set-usage) 1)))
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (second args)
                                  (cddr args)
                                  t)
       (values nil 0))
      ((%set-universal-option-p (first args))
       (values (format nil "set: universal variables are not supported~%") 2))
      ((%set-local-export-option-p (first args))
       (unless (second args)
         (return-from %builtin-set (values (%set-usage) 1)))
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (second args)
                                  (cddr args)
                                  t
                                  :scope :local)
       (values nil 0))
      ((%set-global-export-option-p (first args))
       (unless (second args)
         (return-from %builtin-set (values (%set-usage) 1)))
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (second args)
                                  (cddr args)
                                  t
                                  :scope :global)
       (values nil 0))
      ((%set-local-option-p (first args))
       (unless (second args)
         (return-from %builtin-set (values (%set-usage) 1)))
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (second args)
                                  (cddr args)
                                  nil
                                  :scope :local)
       (values nil 0))
      ((%set-global-option-p (first args))
       (unless (second args)
         (return-from %builtin-set (values (%set-usage) 1)))
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (second args)
                                  (cddr args)
                                  nil
                                  :scope :global)
       (values nil 0))
      ((%set-erase-option-p (first args))
       (with-set-name-argument "-e"
         (%erase-set-variables context (rest args))))
      ((%set-query-option-p (first args))
       (with-set-name-argument "-q"
         (%query-set-variables context (rest args))))
      ((and (member (first args) (list "-o" "+o") :test (function string=))
            (second args)
            (string= (second args) "vi")
            (null (cddr args)))
       (when (functionp *vi-mode-handler*)
         (funcall *vi-mode-handler* (string= (first args) "-o")))
       (values nil 0))
      ((and (member (first args) (list "-o" "+o") :test (function string=))
            (string= (second args) "pipefail")
            (null (cddr args)))
       (setf (shell-context-pipefail-p context)
             (string= (first args) "-o"))
       (values nil 0))
      ((%builtin-option-like-p (first args))
       (values (%set-usage) 1))
      (t
       (%update-shell-environment context
                                  (function nshell.domain.environment:env-set-values)
                                  (first args)
                                  (rest args)
                                  nil)
       (values nil 0)))))

(defun %persistent-write-scope (environment name)
  "The SCOPE for a write that must outlive a function call: the binding NAME
already has, or the global scope for a new name."
  (unless (nshell.domain.environment:env-defined-p environment name)
    :global))

(defun %builtin-export (context args)
  (%with-option-terminator-removed (arguments args)
    (when (some (lambda (argument)
                  (member (nth-value 0 (%export-assignment argument))
                          '("status" "pipestatus" "argv") :test #'string=))
                arguments)
      (return-from %builtin-export (values (format nil "export: variable is read-only~%") 1)))
    (if arguments
        (dolist (argument arguments (values nil 0))
          (multiple-value-bind (name value assignment-p)
              (%export-assignment argument)
            (unless (%shell-variable-name-p name)
              (return-from %builtin-export
                (values (format nil "export: invalid identifier: ~a~%" argument) 2)))
            (cond
              (assignment-p
               (%update-shell-environment context
                                          #'nshell.domain.environment:env-set
                                          name
                                          value
                                          t
                                          :scope (%persistent-write-scope
                                                  (shell-context-environment context)
                                                  name)))
              ((nshell.domain.environment:env-defined-p
                (shell-context-environment context)
                name)
               (%update-shell-environment context
                                          #'nshell.domain.environment:env-export
                                          name))
              (t
               (%update-shell-environment context
                                          #'nshell.domain.environment:env-set
                                          name
                                          ""
                                          t
                                          :scope :global)))))
        (%builtin-usage "export" "export name[=value] ..."))))

(defun %builtin-unset (context args)
  (%with-option-terminator-removed (arguments args)
    (when (and arguments
               (%builtin-option-like-p (first arguments)))
      (return-from %builtin-unset
        (%builtin-usage "unset" "unset [name ...]" 2)))
    (dolist (name arguments (values nil 0))
      (unless (%shell-variable-name-p name)
        (return-from %builtin-unset
          (values (format nil "unset: invalid identifier: ~a~%" name) 2)))
      (%update-shell-environment context
                                 #'nshell.domain.environment:env-unset
                                 name))))

(defun %builtin-read (context args)
  (let ((prompt nil)
        (variable nil)
        (remaining args))
    (when (and remaining (string= (first remaining) "-p"))
      (%with-required-argument (%builtin-read remaining "read" "-p" "a prompt" 2)
        (setf prompt (second remaining)
              remaining (cddr remaining))))
    (setf variable (first remaining))
    (unless variable
      (return-from %builtin-read
        (%builtin-usage "read" "read [-p prompt] variable")))
    (when prompt
      (write-string prompt)
      (finish-output))
    (let ((line (nshell.infrastructure.terminal:read-input-line)))
      (if line
          (progn
            (%update-shell-environment context
                                       #'nshell.domain.environment:env-set
                                       variable
                                       line
                                       nil)
            (values nil 0))
          (values nil 1)))))
