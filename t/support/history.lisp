(in-package #:nshell/test)

(defun add-history-record (history text &rest initargs)
  (apply #'nshell.infrastructure.persistence:history-record-add
         history text initargs)
  history)

(defun history-with-lines (&rest lines)
  (let ((history (history-kit:make-history :capacity 100)))
    (dolist (line lines history)
      (add-history-record history line))))

(defun history-with-records (&rest records)
  (let ((history (history-kit:make-history :capacity 100)))
    (dolist (record records history)
      (apply #'add-history-record
             history
             (getf record :text)
             (loop for (key value) on record by #'cddr
                   unless (eq key :text)
                     append (list key value))))))

(defmacro with-history ((name &rest lines) &body body)
  `(let ((,name (history-with-lines ,@lines)))
     ,@body))

(defmacro with-repl-history-lines ((&rest lines) &body body)
  `(with-repl-test-state
     (with-history (history ,@lines)
       (setf nshell.presentation::*history* history)
       ,@body)))

(defun make-temporary-history-directory (prefix)
  "Create a unique directory named after PREFIX and return its name without a trailing slash."
  (sb-posix:mkdtemp
   (sb-ext:native-namestring
    (merge-pathnames (format nil "~a-XXXXXX" prefix)
                     (host-kit:temporary-directory)))))

(defmacro with-temporary-history-directory ((directory prefix) &body body)
  "Bind DIRECTORY to a fresh directory name without a trailing slash and delete the tree after BODY."
  `(let ((,directory (make-temporary-history-directory ,prefix)))
     (unwind-protect
          (progn ,@body)
       (host-kit:delete-directory-tree
        (host-kit:ensure-directory-pathname ,directory)
        :validate t))))

(defmacro with-temporary-history-file ((path) &body body)
  "Bind PATH to a history file name in a fresh directory and select it as the store."
  (let ((directory (gensym "DIRECTORY")))
    `(host-kit:with-temporary-directory (,directory)
       (let* ((,path (namestring (merge-pathnames "history" ,directory)))
              (nshell.infrastructure.persistence:*history-file-path-override*
                (pathname ,path)))
         ,@body))))
