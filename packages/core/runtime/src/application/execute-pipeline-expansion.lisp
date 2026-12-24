(in-package #:nshell.application)

;;; Argument expansion and command substitution
;;; All functions deal with expanding shell arguments and running command substitutions.
;;; %execute-command-substitution-fields is forward-referenced here; it lives in
;;; execute-pipeline-control.lisp (after execute-ast-in-context is defined).

(defvar *command-substitution-timeout*
  nshell.infrastructure.acl:+default-command-substitution-timeout+
  "Maximum seconds for a command substitution to complete before signalling an
error.")

(defparameter +here-doc-escaped-dollar+ (code-char #xe000))
(defparameter +here-doc-escaped-backtick+ (code-char #xe001))
(defparameter +here-doc-escaped-backslash+ (code-char #xe002))
(defparameter +here-doc-escaped-command-open+ (code-char #xe003))

(defun %make-pipeline-shell-context (&key filesystem)
  (make-shell-context
   :filesystem filesystem
   :environment (nshell.domain.environment:inject-os-environment
                 (nshell.domain.environment:make-default-environment)
                 (nshell.infrastructure.acl:current-environment-entries)
                 #'nshell.infrastructure.acl:current-working-directory)))

(defun execute-command-line (line history)
  (nshell.domain.parsing:with-complete-command-line (result ast line)
    (history-kit:history-add history line)
    (values ast result)))

(defun %source-arg-fragments (arg)
  (or (nshell.domain.parsing:command-arg-fragments arg)
      (list
       (nshell.domain.parsing:make-command-fragment
        (nshell.domain.parsing:arg-value arg)
        (nshell.domain.parsing:arg-quote-style arg)))))

(defun %expand-source-arg (arg &optional environment filesystem)
  (let ((value (nshell.domain.parsing:arg-value arg)))
    (if (nshell.domain.parsing:arg-here-doc-literal-p arg)
        (list value)
        (let ((fields (list ""))
              (nshell.domain.expansion::*fragment-escape-context*
                (nshell.domain.expansion::%make-fragment-escape-context)))
          (dolist (fragment (%source-arg-fragments arg)
                    (if environment
                        (%expand-complete-fragment-fields fields filesystem)
                        (mapcar #'%restore-command-fragment-escapes fields)))
            (setf fields
                  (%append-expanded-fragment-fields
                   fields
                   (%protect-quoted-fragment-globs
                    (%expand-source-fragment-fields
                     fragment environment filesystem nil)
                    (nshell.domain.parsing:command-fragment-quote-style
                     fragment)))))))))

(defun %command-node-command-fragments (command-node)
  (or (nshell.domain.parsing:command-node-command-fragments command-node)
      (list
       (nshell.domain.parsing:make-command-fragment
        (nshell.domain.parsing:command-node-command command-node)
        (nshell.domain.parsing:command-node-command-quote-style
         command-node)))))

(defun %expand-command-name-fields-from-fragments
    (command-node environment &optional filesystem)
  (let ((fields (list ""))
        (nshell.domain.expansion::*fragment-escape-context*
          (nshell.domain.expansion::%make-fragment-escape-context)))
    (dolist (fragment (%command-node-command-fragments command-node)
              (%expand-complete-fragment-fields fields filesystem))
      (let* ((value (nshell.domain.parsing:command-fragment-value fragment))
             (protected
               (%protect-command-fragment-escapes
                value
                (nshell.domain.parsing:command-fragment-escaped-positions
                 fragment)))
             (fragment-fields
               (nshell.domain.expansion:expand-command-name-fields-by-quote-style
                protected
                (nshell.domain.parsing:command-fragment-quote-style
                 fragment)
                environment
                filesystem nil
                #'nshell.infrastructure.acl:check-evaluation-interrupt)))
        (setf fields
              (%append-expanded-fragment-fields
               fields
               (%protect-quoted-fragment-globs
                fragment-fields
                (nshell.domain.parsing:command-fragment-quote-style fragment))))))))

(defun %expand-command-name-from-fragments
    (command-node environment &optional filesystem)
  (nshell.domain.expansion:%single-command-name-or-error
   (nshell.domain.parsing:command-node-command command-node)
   (%expand-command-name-fields-from-fragments
    command-node environment filesystem)))

(defun %expand-unquoted-source-arg-in-context
    (context value environment &optional (glob-p t))
  (multiple-value-bind (fields argv-reference-p)
      (nshell.domain.expansion:argv-reference-fields value)
    (if argv-reference-p
        (mapcar #'nshell.domain.expansion::%encode-fragment-data fields)
        (loop for expanded in (%expand-command-substitutions context value)
              append (nshell.domain.expansion:expand-all
                      expanded
                      environment
                      (shell-context-filesystem context)
                      glob-p
                      #'nshell.infrastructure.acl:check-evaluation-interrupt)))))

(defun %expand-double-quoted-source-arg-in-context (context value environment)
  (list (apply #'concatenate 'string
               (loop for expanded in
                         (%expand-command-substitutions context value nil nil)
                     collect (nshell.domain.expansion:expand-double-quoted
                              expanded environment
                              #'nshell.infrastructure.acl:check-evaluation-interrupt)))))

(defun %expand-source-fragment-fields-in-context (context fragment &optional (glob-p t) (environment (shell-context-environment context))) (let* ((value (nshell.domain.parsing:command-fragment-value fragment)) (protected (%protect-command-fragment-escapes value (nshell.domain.parsing:command-fragment-escaped-positions fragment)))) (nshell.domain.expansion:expand-by-quote-style (nshell.domain.parsing:command-fragment-quote-style fragment) (%expand-unquoted-source-arg-in-context context protected environment glob-p) (list protected) (%expand-double-quoted-source-arg-in-context context protected environment))))

(defun %expand-source-arg-in-context (context arg &optional (environment (shell-context-environment context)) no-match)
  (let ((value (nshell.domain.parsing:arg-value arg)))
    (if (nshell.domain.parsing:arg-here-doc-literal-p arg)
        (list value)
        (let ((fields (list ""))
              (nshell.domain.expansion::*fragment-escape-context*
                (nshell.domain.expansion::%make-fragment-escape-context)))
          (dolist (fragment (%source-arg-fragments arg)
                   (%expand-complete-fragment-fields fields (shell-context-filesystem context) no-match))
            (setf fields
                  (%append-expanded-fragment-fields
                   fields (%protect-quoted-fragment-globs
                           (%expand-source-fragment-fields-in-context context fragment nil environment)
                           (nshell.domain.parsing:command-fragment-quote-style fragment)))))))))

(defun %line-command-args (command-node &optional environment)
  (loop for arg in (nshell.domain.parsing:command-node-args command-node)
        append (%expand-source-arg arg environment)))

(defun %line-command-args-in-context (context command-node)
  (loop for arg in (nshell.domain.parsing:command-node-args command-node)
        append (%expand-source-arg-in-context context arg)))
