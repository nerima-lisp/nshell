;;; Shell glob matching and filesystem candidates
(in-package #:nshell.domain.expansion)

(defun pathname-directory-string (path)
  (let ((dir (pathname-directory (pathname path))))
    (cond
      ((and dir (member :absolute dir))
       (format nil "/~{~a/~}" (remove :absolute dir)))
      ((and dir (member :relative dir))
       (format nil "~{~a/~}" (remove :relative dir)))
      (t ""))))

(defun glob-char-p (ch)
  "True when CH is a shell glob metacharacter (*, ?, or [)."
  (member ch '(#\* #\? #\[) :test #'char=))

(defun glob-root (pattern)
  (let ((wild (position-if #'glob-char-p pattern)))
    (if wild
        (let* ((prefix (subseq pattern 0 wild))
               (slash (position-if
                       (lambda (character)
                         (char= (%decode-fragment-character character) #\/))
                       prefix :from-end t)))
          (if slash (subseq prefix 0 (1+ slash)) "./"))
        (pathname-directory-string pattern))))

(defun %walk-directory-files (filesystem dir continuation)
  (let ((directory-files (and filesystem
                              (nshell.domain.filesystem:filesystem-directory-files filesystem)))
        (subdirectories (and filesystem
                             (nshell.domain.filesystem:filesystem-subdirectories filesystem))))
    (when (functionp directory-files)
      (dolist (file (funcall directory-files dir)) (funcall continuation file)))
    (when (functionp subdirectories)
      (dolist (subdir (funcall subdirectories dir))
        (%walk-directory-files filesystem subdir continuation)))))

(defun recursive-directory-files (root &optional filesystem)
  (unless filesystem (return-from recursive-directory-files))
  (ignore-errors
    (let ((files '()))
      (%walk-directory-files filesystem (pathname root) (lambda (file) (push file files)))
      files)))

(defun immediate-directory-files (root &optional filesystem)
  (let ((directory-files (and filesystem
                              (nshell.domain.filesystem:filesystem-directory-files filesystem))))
    (when (functionp directory-files)
      (ignore-errors (funcall directory-files (pathname root))))))

(define-value-struct %glob-match-subject
    ((pattern "" :type string) (root "./")
     (file #p"" :type (or pathname string))))

(defun %glob-file-match-subject (pattern root file)
  (%make-glob-match-subject pattern root file))

(defun %glob-match-subject-candidate (subject)
  (let* ((root (glob-match-subject-root subject))
         (file (glob-match-subject-file subject))
         (candidate (if (pathnamep file) (namestring file) file)))
    (cond
      ((string= root "./")
       (let ((name (if (string-prefix-p "./" candidate) (subseq candidate 2) candidate))
             (pattern (glob-match-subject-pattern subject)))
         (if (and (< 1 (length pattern))
                  (char= #\. (%decode-fragment-character (char pattern 0)))
                  (char= #\/ (%decode-fragment-character (char pattern 1))))
             (concatenate 'string "./" name)
             name)))
      ((string-prefix-p root candidate) candidate)
      (t (concatenate 'string root candidate)))))

(defun glob-pattern-p (pattern) (some #'glob-char-p pattern))

(defun bracket-negation-p (pattern start end)
  (and (< start end) (member (char pattern start) '(#\! #\^) :test #'char=)))

(defun bracket-range-member-p (pattern start end ch)
  (loop with index = start while (< index end)
        thereis (let ((left (%decode-fragment-character (char pattern index)))
                      (ch (%decode-fragment-character ch)))
                  (cond
                    ((and (< (+ index 2) end) (char= (char pattern (1+ index)) #\-))
                     (let ((right (%decode-fragment-character (char pattern (+ index 2)))))
                       (incf index 3) (char<= left ch right)))
                    (t (incf index) (char= left ch))))))

(defun bracket-match-p (pattern start end ch)
  "True when CH belongs to the bracket set PATTERN holds between START and END."
  (let* ((negated-p (bracket-negation-p pattern start end))
         (matched-p (bracket-range-member-p
                     pattern (if negated-p (1+ start) start) end ch)))
    (if negated-p (not matched-p) matched-p)))

(defun %glob-double-star-p (pattern index)
  (and (< (1+ index) (length pattern))
       (char= (char pattern index) #\*)
       (char= (char pattern (1+ index)) #\*)))

(defun %enter-glob-position (pattern positions index)
  "Mark INDEX in POSITIONS, plus every index reached when stars match nothing."
  (declare (type simple-bit-vector positions))
  (loop while (zerop (sbit positions index))
        do (setf (sbit positions index) 1)
           (cond
             ((or (= index (length pattern)) (char/= (char pattern index) #\*))
              (return))
             ((%glob-double-star-p pattern index) (incf index 2))
             (t (incf index)))))

(defun %advance-glob-position (pattern last-close index ch positions)
  "Mark in POSITIONS every index PATTERN reaches from INDEX by consuming CH.
LAST-CLOSE is the index of the last ] in PATTERN, or 0 without one; a [ at or
after it is a literal character."
  (let ((pattern-char (char pattern index)))
    (cond
      ((char= pattern-char #\*)
       (when (or (char/= ch #\/) (%glob-double-star-p pattern index))
         (%enter-glob-position pattern positions index)))
      ((char= pattern-char #\?)
       (when (char/= ch #\/)
         (%enter-glob-position pattern positions (1+ index))))
      ((char= pattern-char #\[)
       (if (< index last-close)
           (let ((end (position #\] pattern :start (1+ index))))
             (when (bracket-match-p pattern (1+ index) end ch)
               (%enter-glob-position pattern positions (1+ end))))
           (when (char= ch #\[)
             (%enter-glob-position pattern positions (1+ index)))))
      ((char= (%decode-fragment-character pattern-char)
              (%decode-fragment-character ch))
       (%enter-glob-position pattern positions (1+ index))))))

(defun glob-match-p (pattern text)
  "True when PATTERN matches all of TEXT.
Each pair of a PATTERN index and a TEXT index is examined at most once."
  (let* ((pattern-length (length pattern))
         ;; SBCL up to 2.6.9 on x86-64 compares only the low byte of each
         ;; character in (POSITION item string :FROM-END T).
         (last-close (or (position-if (lambda (character) (char= character #\]))
                                      pattern :from-end t)
                         0))
         (current (make-array (1+ pattern-length)
                              :element-type 'bit :initial-element 0))
         (next (make-array (1+ pattern-length)
                           :element-type 'bit :initial-element 0)))
    (declare (type simple-bit-vector current next))
    (%enter-glob-position pattern current 0)
    (loop for ch across text
          do (fill next 0)
             (loop for index = (position 1 current)
                     then (position 1 current :start (1+ index))
                   while (and index (< index pattern-length))
                   do (%advance-glob-position pattern last-close index ch next))
             (rotatef current next)
          while (find 1 current))
    (= 1 (sbit current pattern-length))))
