(in-package #:nshell.infrastructure.acl)

(defvar *exported-environment* nil
  "List of \"KEY=VALUE\" strings for exported environment variables.
Set by the REPL from the current shell environment.")

(defparameter +fallback-environment-names+
  '("HOME" "PATH" "USER" "SHELL" "TERM")
  "Environment names available on implementations without POSIX environ access.")

(defun current-environment-entries ()
  "Return the current process environment as \"KEY=VALUE\" strings."
  #+sbcl
  (copy-list (sb-ext:posix-environ))
  #-sbcl
  (remove nil
          (mapcar (lambda (name)
                    (let ((value (host-kit:getenv name)))
                      (when value
                        (format nil "~a=~a" name value))))
                  +fallback-environment-names+)))

(defun current-environment-value (name)
  "Return the current process value of environment variable NAME."
  (check-type name string)
  (host-kit:getenv name))

(defvar *lisp-files-follow-working-directory-p* nil
  "True in the nshell program: relative names in Lisp's file functions follow
cd.  SBCL otherwise resolves them where the process started.")

(defun %native-directory-pathname (directory)
  (sb-ext:parse-native-namestring directory nil #P"" :as-directory t))

(defun %pattern-characters-p (name)
  "True when NAME holds a character that Lisp's pathname syntax gives a meaning."
  (find-if (lambda (character) (find character "*?[\\")) name))

(defun current-working-directory ()
  "Return the current process working directory as a pathname."
  (let ((name (ignore-errors (sb-posix:getcwd))))
    (if (and name (%pattern-characters-p name))
        (%native-directory-pathname name)
        (host-kit:getcwd))))

(defun follow-working-directory ()
  "Resolve relative names in Lisp's file functions in the working directory."
  (when *lisp-files-follow-working-directory-p*
    (let ((directory (ignore-errors (%native-directory-pathname (sb-posix:getcwd)))))
      (when directory
        ;; This thread may have a binding of its own; later threads see the
        ;; global value.
        (setf *default-pathname-defaults* directory
              (sb-ext:symbol-global-value '*default-pathname-defaults*) directory)))))

(defun change-working-directory (directory)
  "Make DIRECTORY, a name in which * ? [ and \\ stand for themselves, the
working directory."
  (handler-case
      (host-kit:chdir (if (%pattern-characters-p directory)
                          (%native-directory-pathname directory)
                          directory))
    (host-kit:host-operation-failed (condition)
      (let ((reason (host-kit:host-operation-failed-reason condition)))
        (error "~A: ~A" directory
               (if (typep reason 'sb-posix:syscall-error)
                   (sb-int:strerror (sb-posix:syscall-errno reason))
                   reason)))))
  (follow-working-directory))

(defun external-command-environment ()
  "The environment a child process should receive: the shell's exported
variables when it has any, otherwise this process's own environment."
  (%get-environment))

(defun %get-environment ()
  "Return the environment list for subprocess execution. When the shell has
exported variables, use them; otherwise inherit the real process environment so
child processes still receive a PATH (and can be found via :search)."
  (or *exported-environment*
      (current-environment-entries)))
