(in-package #:nshell/test)

(describe "display width"
  (it "counts ASCII, wide, combining and emoji clusters in one table"
    (expect 5 :to-equal (nshell.infrastructure.terminal:string-display-width "hello"))
    (expect 4 :to-equal (nshell.infrastructure.terminal:string-display-width "あい"))
    (expect 1 :to-equal (nshell.infrastructure.terminal:string-display-width
                         (format nil "e~C" (code-char #x301))))
    (expect 2 :to-equal (nshell.infrastructure.terminal:string-display-width
                         (format nil "~C~C" (code-char #x2764) (code-char #xFE0F))))
    (expect 2 :to-equal (nshell.infrastructure.terminal:char-display-width #\あ)))

  (it "is the only caller of the cl-tty-kit width classifiers"
    (let ((offenders '())
          (owner "packages/platform/src/infrastructure/terminal/display-width.lisp")
          (root (static-check-project-root)))
      (dolist (directory '("packages/" "src/"))
        (dolist (file (static-check-lisp-files-under
                       (merge-pathnames directory root)))
          (let ((relative (static-check-relative-path file root)))
            (unless (string= relative owner)
              (with-open-file (in file :external-format :utf-8)
                (loop for line = (read-line in nil nil)
                      while line
                      when (or (search "cl-tty-kit:char-width" line)
                               (search "cl-tty-kit:grapheme-width" line)
                               (search "cl-tty-kit:string-width" line))
                        do (push relative offenders)))))))
      (expect '() :to-equal (remove-duplicates offenders :test #'string=)))))
