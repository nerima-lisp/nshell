;;; Order directory completions for cd by how often and how recently the
;;; history ran commands there. Ordering only: nothing jumps without a Tab.

(in-package #:nshell.presentation)

(defun %frecency-path-segments (path)
  (loop for start = 0 then (1+ end)
        for end = (position #\/ path :start start)
        collect (subseq path start end)
        while end))

(defun %frecency-normalize-path (path)
  "Collapse . and .. segments and a trailing slash in the absolute PATH."
  (let ((segments nil))
    (dolist (segment (%frecency-path-segments path))
      (cond ((or (string= segment "") (string= segment ".")))
            ((string= segment "..") (pop segments))
            (t (push segment segments))))
    (format nil "/~{~a~^/~}" (reverse segments))))

(defun %frecency-candidate-path (text directory home)
  (cond ((and (>= (length text) 2) (string= "~/" text :end2 2))
         (%frecency-normalize-path
          (concatenate 'string home "/" (subseq text 2))))
        ((string= text "~") (%frecency-normalize-path home))
        ((and (plusp (length text)) (char= (char text 0) #\/))
         (%frecency-normalize-path text))
        (t (%frecency-normalize-path
            (concatenate 'string directory "/" text)))))

(defun rank-directory-candidates-by-frecency (candidates scores directory home)
  "Reorder the :directory candidates among their own positions so that those
named in SCORES (an alist of absolute directory and score) come first, highest
score first. Other candidates and unscored directories keep their order."
  (let ((table (make-hash-table :test #'equal))
        (scored nil)
        (unscored nil))
    (loop for (path . score) in scores
          do (setf (gethash (%frecency-normalize-path path) table) score))
    (flet ((directory-p (candidate)
             (eq :directory
                 (nshell.domain.completion:candidate-kind candidate))))
      (dolist (candidate candidates)
        (when (directory-p candidate)
          (let ((score (gethash (%frecency-candidate-path
                                 (nshell.domain.completion:candidate-text candidate)
                                 directory home)
                                table)))
            (if score
                (push (cons score candidate) scored)
                (push candidate unscored)))))
      (let ((ranked (nconc (mapcar #'cdr (stable-sort (nreverse scored)
                                                      #'> :key #'car))
                           (nreverse unscored))))
        (mapcar (lambda (candidate)
                  (if (directory-p candidate)
                      (pop ranked)
                      candidate))
                candidates)))))

(defun frecency-ranked-completion-candidates (command candidates)
  "Apply the directory frecency order to CANDIDATES when COMMAND is cd or
pushd and the session has a history."
  (if (and *history*
           (member command '("cd" "pushd") :test #'string=))
      (rank-directory-candidates-by-frecency
       candidates
       (nshell.application:history-directory-scores
        *history* (get-universal-time))
       (boundary-current-directory)
       (or (nshell.domain.environment:env-get (ensure-environment) "HOME")
           ""))
      candidates))
