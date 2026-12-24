;;;; Fail on any warning raised while compiling and loading the "nshell" system.
;;;; Usage: sbcl --script scripts/check-warnings.lisp
;;;;
;;;; Dependencies are loaded before the count starts, so their warnings do not
;;;; fail this gate. `sbcl --script' neither prints style warnings nor reflects
;;;; them in the values of COMPILE-FILE, and undefined names are reported only
;;;; when the outermost compilation unit ends, so the ASDF warning behaviours
;;;; cannot fail on them. The handler below sees every condition and prints it.
;;;; Only the types SBCL itself muffles by default are not counted.

(require :asdf)

(let* ((script-directory
         (uiop:pathname-directory-pathname
          (or *load-truename* *load-pathname*)))
       (root (uiop:pathname-parent-directory-pathname script-directory))
       (parent (uiop:pathname-parent-directory-pathname root)))
  (load (merge-pathnames #P"asdf-runtime.lisp" script-directory))
  (nshell-configure-writable-asdf-output)
  (asdf:initialize-source-registry
   (if (uiop:getenv "CL_SOURCE_REGISTRY")
       `(:source-registry
         (:directory ,root)
         :inherit-configuration)
       `(:source-registry
         (:directory ,root)
         (:tree ,parent)
         :inherit-configuration)))
  (mapc #'asdf:load-system
        (asdf:system-depends-on (asdf:find-system "nshell")))
  (let ((warning-count 0))
    (handler-bind
        ((warning
           (lambda (condition)
             (unless (typep condition sb-ext:*muffled-warnings*)
               (incf warning-count)
               (format t "~&NSHELL_WARNING ~A: ~A~%"
                       (or *compile-file-truename* "end of compilation unit")
                       condition)))))
      (with-compilation-unit (:override t)
        (asdf:load-system "nshell" :force t)))
    (format t "~&NSHELL_WARNINGS count=~D~%" warning-count)
    (finish-output)
    (sb-ext:exit :code (if (zerop warning-count) 0 1))))
