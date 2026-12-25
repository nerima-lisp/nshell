(in-package #:nshell.domain.completion)

(defconstant +%exact-match-rank-bonus+ 100000)
(defconstant +%case-sensitive-prefix-rank-bonus+ 10000)
(defconstant +%case-insensitive-prefix-rank-bonus+ 5000)
(defconstant +%described-candidate-rank-bonus+ 1000)

(defun %case-insensitive-prefix-match-p (prefix text)
  (%starts-with-p prefix text))

(defun %case-insensitive-substring-match-p (prefix text)
  (and (plusp (length prefix)) (search prefix text :test #'char-equal) t))

(defun %case-insensitive-subsequence-match-p (prefix text)
  (let ((text-position 0))
    (loop for character across prefix
          for match-position = (position character text
                                          :start text-position
                                          :test #'char-equal)
          do (unless match-position
               (return-from %case-insensitive-subsequence-match-p nil))
             (setf text-position (1+ match-position)))
    t))

(defun %candidate-match-stage (prefix text)
  (cond
    ((> (length prefix) (length text)) nil)
    ((string-prefix-p prefix text) 0)
    ((%case-insensitive-prefix-match-p prefix text) 1)
    ((%case-insensitive-substring-match-p prefix text) 2)
    ((%case-insensitive-subsequence-match-p prefix text) 3)))

(defun candidate-prefix-match-p (prefix candidate)
  "Return true for case-sensitive or case-insensitive prefix matches.
Autosuggestions use prefixes only because they insert text the user did not type."
  (let ((stage (%candidate-match-stage prefix (candidate-text candidate))))
    (and stage (< stage 2))))

(defun %candidate-description-present-p (candidate)
  (plusp (length (candidate-description candidate))))

(defun %exact-match-rank-bonus (prefix text)
  (if (string-equal prefix text) +%exact-match-rank-bonus+ 0))

(defun %case-sensitive-prefix-rank-bonus (prefix text)
  (if (string-prefix-p prefix text)
      +%case-sensitive-prefix-rank-bonus+
      0))

(defun %case-insensitive-prefix-rank-bonus (prefix text)
  (if (and (not (string-prefix-p prefix text))
           (%case-insensitive-prefix-match-p prefix text))
      +%case-insensitive-prefix-rank-bonus+
      0))

(defun %described-candidate-rank-bonus (candidate)
  (if (%candidate-description-present-p candidate)
      +%described-candidate-rank-bonus+
      0))

(defun %candidate-rank-bonus (prefix candidate)
  (let ((text (candidate-text candidate)))
    (+ (%exact-match-rank-bonus prefix text)
       (%case-sensitive-prefix-rank-bonus prefix text)
       (%case-insensitive-prefix-rank-bonus prefix text)
       (%described-candidate-rank-bonus candidate))))

(defun %completion-rank-score (prefix candidate)
  (+ (candidate-score candidate)
     (%candidate-rank-bonus prefix candidate)))

(defun %scored-candidate< (left right)
  "Order two (SCORE . CANDIDATE) pairs: higher score first, then by text."
  (let ((left-score (car left))
        (right-score (car right)))
    (cond
      ((/= left-score right-score)
       (> left-score right-score))
      (t
       (string< (candidate-text (cdr left))
                (candidate-text (cdr right)))))))

(defun %better-duplicate-candidate-p (candidate current)
  (let ((candidate-score (candidate-score candidate))
        (current-score (candidate-score current)))
    (cond
      ((> candidate-score current-score)
       t)
      ((< candidate-score current-score)
       nil)
      (t
       (and (%candidate-description-present-p candidate)
            (not (%candidate-description-present-p current)))))))

(defun %merge-candidates (&rest candidate-lists)
  (let ((cells-by-text (make-hash-table :test #'equal
                                        :size (loop for candidates in candidate-lists
                                                    sum (length candidates))))
        (results nil))
    (labels ((merge-candidate (candidate)
               (let* ((text (candidate-text candidate))
                      (results-cell (gethash text cells-by-text)))
                 (cond
                   ((null results-cell)
                    (let ((new-results-cell (cons candidate results)))
                      (setf (gethash text cells-by-text) new-results-cell
                            results new-results-cell)))
                   ((%better-duplicate-candidate-p candidate
                                                    (car results-cell))
                    (setf (car results-cell) candidate))))))
      (dolist (candidates candidate-lists)
        (dolist (candidate candidates)
          (merge-candidate candidate)))
      results)))

(defun %merge-distinct-candidates (candidates)
  "Return what %MERGE-CANDIDATES returns for the single list CANDIDATES when no
two of them share a text, which the caller guarantees."
  (reverse candidates))

(defun %dash-word-file-mismatch-p (prefix candidate stage)
  "True when PREFIX is a typed option and CANDIDATE a file name that only holds
its characters somewhere inside. An attached value, as in --file=NAME, is a path."
  (and (>= stage 2)
       (plusp (length prefix))
       (char= (char prefix 0) #\-)
       (not (position #\= prefix))
       (member (candidate-kind candidate) '(:file :directory))))

(defun %rank-candidates (prefix candidates)
  (let ((best-stage nil)
        (best-candidates nil))
    (dolist (candidate candidates)
      (let ((stage (%candidate-match-stage prefix (candidate-text candidate))))
        (when (and stage (not (%dash-word-file-mismatch-p prefix candidate stage)))
          (cond
            ((or (null best-stage)
                 (< stage best-stage))
             (setf best-stage stage
                   best-candidates (list candidate)))
            ((= stage best-stage)
             (push candidate best-candidates))))))
    (let ((scored (stable-sort
                   (mapcar (lambda (candidate)
                             (cons (%completion-rank-score prefix candidate)
                                   candidate))
                           (nreverse best-candidates))
                   #'%scored-candidate<)))
      (map-into scored #'cdr scored))))
