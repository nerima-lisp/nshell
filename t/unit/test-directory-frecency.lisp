(in-package #:nshell/test)

(defun frecency-scores-alist (history now)
  (nshell.application:history-directory-scores history now))

(defun frecency-texts (candidates)
  (mapcar #'nshell.domain.completion:candidate-text candidates))

(defun directory-candidates (&rest texts)
  (mapcar (lambda (text)
            (nshell.domain.completion:make-candidate
             text :kind :directory :description "directory"))
          texts))

(defun gen-frecency-candidate-spec ()
  (make-pbt-generator
   (lambda (rng)
     (list (%pbt-choose rng '("" "a/" "A/" "b/" "a" "./a/" "../" "~/a/" "~" "/w/a/" "/w/b"))
           (%pbt-choose rng '(:directory :directory :directory :file))))
   :name :frecency-candidate-spec))

(defun gen-frecency-score ()
  (make-pbt-generator
   (lambda (rng)
     (cons (%pbt-choose rng '("/w/a" "/w/a/" "/w/A" "/w/b" "/w" "/" "/home/u" "/home/u/a"))
           (1+ (pbt-random-below rng 3))))
   :name :frecency-score))

(defun reference-frecency-order (candidates scores directory home)
  (let* ((table (make-hash-table :test #'equal))
         (directories
           (remove-if-not (lambda (candidate)
                            (eq :directory
                                (nshell.domain.completion:candidate-kind candidate)))
                          candidates)))
    (loop for (path . score) in scores
          do (setf (gethash (nshell.presentation::%frecency-normalize-path path) table)
                   score))
    (flet ((score-of (candidate)
             (gethash (nshell.presentation::%frecency-candidate-path
                       (nshell.domain.completion:candidate-text candidate)
                       directory home)
                      table)))
      (let* ((scored (stable-sort (copy-list (remove-if-not #'score-of directories))
                                  #'> :key #'score-of))
             (ranked (append scored (remove-if #'score-of directories))))
        (mapcar (lambda (candidate)
                  (if (member candidate directories :test #'eq)
                      (pop ranked)
                      candidate))
                candidates)))))

(describe "directory-frecency"
  (it "ranks directories by visit count and recency"
    (let ((history (history-kit:make-history)) (now 1000000))
      (add-history-record history "a" :cwd "/old" :timestamp (- now 900000))
      (add-history-record history "b" :cwd "/old" :timestamp (- now 900000))
      (add-history-record history "c" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "d" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "e" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "f" :cwd "/recent" :timestamp (- now 60))
      (expect (mapcar #'car (frecency-scores-alist history now))
              :to-equal '("/recent" "/often" "/old"))))

  (it "ignores records without a directory"
    (let ((history (history-kit:make-history)))
      (add-history-record history "a")
      (expect (frecency-scores-alist history 10) :to-equal nil)))

  (it "moves visited directories first and keeps the rest in order"
    (let ((scores '(("/w/beta" . 9) ("/w/gamma" . 3))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                (directory-candidates "alpha/" "beta/" "gamma/" "delta/")
                scores "/w" "/home/u"))
              :to-equal '("beta/" "gamma/" "alpha/" "delta/"))))

  (it "resolves absolute, home and parent-relative candidate paths"
    (let ((scores '(("/home/u/src" . 5) ("/w" . 4) ("/abs/dir" . 2))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                (directory-candidates "/abs/dir/" "../" "~/src/" "x/")
                scores "/w/sub" "/home/u"))
              :to-equal '("~/src/" "../" "/abs/dir/" "x/"))))

  (it "leaves non-directory candidates in place"
    (let ((scores '(("/w/b" . 9)))
          (candidates (list (nshell.domain.completion:make-candidate
                             "a.txt" :kind :file)
                            (nshell.domain.completion:make-candidate
                             "b/" :kind :directory))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                candidates scores "/w" "/home/u"))
              :to-equal '("a.txt" "b/"))))

  (it "keeps every directory when the last one is scored"
    (let ((scores '(("/w/a" . 1) ("/w/c" . 2))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                (directory-candidates "a/" "b/" "c/") scores "/w" "/home/u"))
              :to-equal '("c/" "a/" "b/"))))

  (it "pbt-orders-like-the-list-membership-reference"
    (check-property (:trials 200)
        ((specs (%pbt-list-of (pbt-weave-generator (gen-frecency-candidate-spec))
                              :max-length 24))
         (scores (%pbt-list-of (pbt-weave-generator (gen-frecency-score))
                               :max-length 6)))
      (let ((candidates
              (loop for (text kind) in specs
                    collect (nshell.domain.completion:make-candidate
                             text :kind kind))))
        (equal (nshell.presentation::rank-directory-candidates-by-frecency
                candidates scores "/w" "/home/u")
               (reference-frecency-order candidates scores "/w" "/home/u")))))

  (it "takes time close to linear in the number of directories"
    (let ((scores (loop for index below 50
                        collect (cons (format nil "/w/dir~6,'0d" (* index 7))
                                      (1+ index)))))
      (flet ((candidates (count)
               (apply #'directory-candidates
                      (loop for index below count
                            collect (format nil "dir~6,'0d/" index))))
             (elapsed (candidates rankings)
               (let ((start (get-internal-run-time)))
                 (loop repeat rankings
                       do (nshell.presentation::rank-directory-candidates-by-frecency
                           candidates scores "/w" "/home/u"))
                 (- (get-internal-run-time) start))))
        (let ((small (candidates 2000))
              (large (candidates 20000))
              (small-times '())
              (large-times '()))
          (loop repeat 9
                do (push (elapsed small 10) small-times)
                   (push (elapsed large 1) large-times))
          ;; Both samples rank 20,000 entries, on CPU time: linear work stays
          ;; near 1, quadratic near 10.
          (expect (/ (reduce #'min large-times)
                     (max 1 (reduce #'min small-times)))
                  :to-be-less-than 3/2))))))

(describe "directory-frecency-permutation"
  (it "keeps every candidate once whichever of up to five have a score"
    (let ((broken '()))
      (loop for size from 0 to 5
            do (dotimes (mask (expt 2 size))
                 (let* ((names (subseq '("a/" "b/" "c/" "d/" "e/") 0 size))
                        (candidates (apply #'directory-candidates names))
                        (scores (loop for name in names
                                      for index from 0
                                      when (logbitp index mask)
                                        collect (cons (format nil "/w/~a" name)
                                                      (1+ index))))
                        (ranked (nshell.presentation::rank-directory-candidates-by-frecency
                                 (copy-list candidates) scores "/w" "/home/u")))
                   (unless (and (= (length ranked) size)
                                (every (lambda (candidate)
                                         (= 1 (count candidate ranked :test #'eq)))
                                       candidates))
                     (push (list size mask) broken)))))
      (expect (reverse broken) :to-equal '()))))
