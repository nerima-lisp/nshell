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

(defun gen-ranking-candidate-spec ()
  (make-pbt-generator
   (lambda (rng)
     (list (%pbt-choose rng '("" "a" "A" "ab" "aB" "Ab" "a-b" "a/" "ba" "bab" "xax" "b"))
           (%pbt-choose rng '(nil "" "d"))
           (%pbt-choose rng '(nil 0 60 70 1000 100000))))
   :name :ranking-candidate-spec))

(defun reference-rank-candidates (prefix candidates)
  (let* ((stages (loop for candidate in candidates
                       for stage = (nshell.domain.completion::%candidate-match-stage
                                    prefix
                                    (nshell.domain.completion:candidate-text candidate))
                       when stage collect (cons stage candidate)))
         (best (and stages (reduce #'min stages :key #'car))))
    (flet ((score (candidate)
             (nshell.domain.completion::%completion-rank-score prefix candidate)))
      (stable-sort (loop for (stage . candidate) in stages
                         when (= stage best) collect candidate)
                   (lambda (left right)
                     (if (/= (score left) (score right))
                         (> (score left) (score right))
                         (string< (nshell.domain.completion:candidate-text left)
                                  (nshell.domain.completion:candidate-text right))))))))

(describe "completion-ranking-equivalence"
  (it "pbt-ranks-the-same-objects-in-the-same-order-as-scoring-per-comparison"
    (check-property (:trials 300)
        ((specs (%pbt-list-of (pbt-weave-generator (gen-ranking-candidate-spec))
                              :max-length 24))
         (prefix (make-pbt-generator
                  (lambda (rng) (%pbt-choose rng '("" "a" "A" "ab" "b" "zz")))
                  :name :ranking-prefix)))
      (let* ((candidates
               (loop for (text description score) in specs
                     collect (nshell.domain.completion:make-candidate
                              text :description description :score score)))
             (ranked (nshell.domain.completion::%rank-candidates prefix candidates))
             (reference (reference-rank-candidates prefix candidates)))
        (and (= (length ranked) (length reference))
             (every #'eq ranked reference))))))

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
