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
   :directory-files (constantly nil)
   :subdirectories (constantly nil)
   :executable-p (constantly nil)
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
  (it "pbt-merges-one-distinct-list-into-the-same-order"
    (check-property (:trials 200)
        ((specs (%pbt-list-of (pbt-weave-generator (gen-ranking-candidate-spec))
                              :max-length 24)))
      (let ((candidates
              (loop for (text) in (remove-duplicates specs :key #'first :test #'equal)
                    collect (nshell.domain.completion:make-candidate text))))
        (equal (nshell.domain.completion::%merge-distinct-candidates candidates)
               (nshell.domain.completion::%merge-candidates candidates)))))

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

(defun reference-terminal-safe-text-p (text)
  (every (lambda (char)
           (let ((code (char-code char)))
             (and (>= code 32)
                  (not (<= 127 code 159))
                  (not (member code '(#x061c #x200e #x200f #x2028 #x2029)))
                  (not (<= #x202a code #x202e))
                  (not (<= #x2066 code #x2069)))))
         text))

(defun terminal-safe-text-p (text)
  (nshell.presentation::%terminal-safe-candidate-p
   (nshell.domain.completion:make-candidate text)))

(describe "completion-terminal-safety-equivalence"
  (it "rejects the same code points as the list-based check"
    (expect (loop for code below #x2100
                  for text = (string (code-char code))
                  unless (eq (not (terminal-safe-text-p text))
                             (not (reference-terminal-safe-text-p text)))
                    collect code)
            :to-equal nil))

  (it "checks every character of each string representation"
    (dolist (tail (list #\a (code-char 10) (code-char #x202e) (code-char #x1f600)))
      (let ((wide (coerce (list #\o #\k tail) '(simple-array character (*)))))
        (dolist (text (list wide
                            (make-array 3 :element-type 'character :fill-pointer 3
                                          :initial-contents wide)))
          (expect (not (terminal-safe-text-p text))
                  :to-equal (not (reference-terminal-safe-text-p text))))))
    (expect (terminal-safe-text-p (coerce "ok" 'simple-base-string)) :to-be-truthy)
    (expect (terminal-safe-text-p (coerce (list #\a (code-char 9)) 'simple-base-string))
            :to-be-falsy)
    (expect (terminal-safe-text-p "") :to-be-truthy)))
