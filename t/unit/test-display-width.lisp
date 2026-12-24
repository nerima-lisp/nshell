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

(describe "control character classes"
  (it "splits the terminal controls into C0/C1 codes and directional controls"
    (let ((offenders '()))
      (loop for code below #x3000
            for char = (code-char code)
            for c0-c1 = (not (null (or (< code #x20) (<= #x7f code #x9f))))
            for directional = (not (null (member code '(#x061c #x200e #x200f #x2028 #x2029
                                                        #x202a #x202b #x202c #x202d #x202e
                                                        #x2066 #x2067 #x2068 #x2069))))
            unless (and (eq c0-c1 (not (null (nshell.infrastructure.terminal:c0-c1-control-char-p char))))
                        (eq directional (not (null (nshell.infrastructure.terminal:directional-control-char-p char))))
                        (eq (or c0-c1 directional)
                            (not (null (nshell.infrastructure.terminal:terminal-control-char-p char)))))
              do (push code offenders))
      (expect '() :to-equal offenders)))
  (it "shows C0 and C1 codes, newlines included, and keeps directional controls"
    (expect (map 'string #'code-char '(#x61 #x240a #x241b #x2421 #xfffd #x202e)) :to-equal
            (nshell.infrastructure.terminal:terminal-c0-c1-visible-text
             (map 'string #'code-char '(#x61 #x0a #x1b #x7f #x9b #x202e))))))
