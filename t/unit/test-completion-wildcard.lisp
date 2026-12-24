(in-package #:nshell/test)

(defun %wildcard-test-filesystem (tree)
  "A filesystem of TREE, a list of (DIRECTORY NAME...); a NAME ending in / is a directory."
  (nshell.domain.filesystem:make-filesystem
   :directory-files (constantly nil)
   :subdirectories (constantly nil)
   :executable-p (constantly nil)
   :completion-entries
   (lambda (directory)
     (loop for name in (rest (assoc directory tree :test #'string=))
           for slash = (position #\/ name)
           collect (nshell.domain.filesystem:make-filesystem-completion-entry
                    :name (subseq name 0 slash)
                    :kind (if slash :directory :regular-file))))))

(defparameter *wildcard-test-tree*
  '(("./" "alpha.txt" "alpine.txt" "beta.md" "my file.txt" ".hidden" "docs/" "docs2/")
    ("docs/" "a.md" "read me.md")
    ("docs2/" "a.md")
    ("/home/t/" "work/")))

(defun %line-after-tab (line &key (cursor (length line)) (mode :insert)
                               (tree *wildcard-test-tree*))
  "The line, its cursor and whether a list is open after Tab on LINE."
  (with-repl-test-state
    (let ((nshell.presentation::*repl-filesystem* (%wildcard-test-filesystem tree))
          (nshell.presentation::*input-state*
            (input-state :buffer line :cursor-pos cursor :mode mode)))
      (capture-standard-output
        (nshell.presentation::%process-complete-output-event))
      (let ((state nshell.presentation::*input-state*))
        (list (nshell.presentation:input-state-buffer state)
              (nshell.presentation:input-state-cursor-pos state)
              (not (null (nshell.presentation::input-state-completion-pager state))))))))

(defun %expanded (line)
  (list line (length line) nil))

(describe "completion-wildcard"
  (it "replaces a wildcard with every path it matches"
    (loop for (line expected)
            in '(("zz *.txt" "zz alpha.txt alpine.txt my\\ file.txt ")
                 ("zz be*" "zz beta.md ")
                 ("zz doc*" "zz docs docs2 ")
                 ("zz doc*/a*" "zz docs/a.md docs2/a.md ")
                 ("zz docs/*" "zz docs/a.md docs/read\\ me.md ")
                 ("zz .h*" "zz .hidden ")
                 ("zz **.md" "zz beta.md docs/a.md docs/read\\ me.md docs2/a.md ")
                 ("zz \"my \"*" "zz my\\ file.txt "))
          do (expect (%expanded expected) :to-equal (%line-after-tab line))))
  (it "leaves a word alone when nothing matches or the wildcard is quoted"
    (dolist (line '("zz nothing*" "zz \"*.txt\"" "zz '*.txt'" "zz \\*.txt" "zz $x*"))
      (expect (%expanded line) :to-equal (%line-after-tab line)))))
