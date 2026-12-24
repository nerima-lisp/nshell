(in-package #:nshell/test)

(defparameter *equivalence-listings*
  '(nil
    (("a" :directory) ("a-b" :directory) ("a" :regular-file) ("A" :regular-file))
    (("b" :regular-file) ("a b" :regular-file) ("a" :regular-file))
    (("src" :directory) ("src-old" :directory) (".hidden" :regular-file)
     ("Src" :regular-file) ("s" :unknown))
    (("x" :regular-file) ("x" :regular-file))))

(defun equivalence-filesystem (listing)
  (nshell.domain.filesystem:make-filesystem
   :completion-entries
   (lambda (directory)
     (declare (ignore directory))
     (loop for (name kind) in listing
           collect (nshell.domain.filesystem:make-filesystem-completion-entry
                    :name name :kind kind)))))

(defun equivalence-completion (line listing variable-names)
  (mapcar (lambda (candidate)
            (list (nshell.domain.completion:candidate-text candidate)
                  (nshell.domain.completion:candidate-kind candidate)
                  (nshell.domain.completion:candidate-description candidate)
                  (nshell.domain.completion:candidate-score candidate)))
          (nshell.domain.completion:complete-in-context
           (nshell.domain.completion:make-empty-knowledge-base)
           line
           (nshell.domain.completion:completion-context-for line)
           :filesystem (equivalence-filesystem listing)
           :variable-names variable-names)))

(describe "completion-merge-equivalence"
  (it "gives the same candidates as merging through the text table"
    (dolist (listing *equivalence-listings*)
      (dolist (line '("cat " "cat a" "cat S" "cat $D/" "cd " "cd s" "ls ./a" "echo > "))
        (dolist (variable-names '(nil (("D" . "/tmp/d") ("CDPATH" . "/c1:/c2"))))
          (let ((fast (equivalence-completion line listing variable-names))
                (reference
                  (with-rebound-function
                      (nshell.domain.completion::%merge-distinct-candidates
                       #'nshell.domain.completion::%merge-candidates)
                    (equivalence-completion line listing variable-names))))
            (expect fast :to-equal reference)))))))
