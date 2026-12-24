(in-package #:nshell.domain.completion)

(defparameter +wildcard-path-limit+ 256
  "The most paths one wildcard may put on the line, as in fish.")

(defparameter +wildcard-visit-limit+ 20000
  "The most directory entries one wildcard may read before it gives up.")

(defun wildcard-pattern (text quoted-positions)
  "TEXT as a pattern whose characters at QUOTED-POSITIONS match only themselves.
Read it with NSHELL.DOMAIN.EXPANSION::*FRAGMENT-ESCAPE-CONTEXT* bound."
  (let ((pattern (copy-seq (nshell.domain.expansion::%encode-fragment-data text))))
    (dolist (position quoted-positions pattern)
      (let ((code (char-code (char text position))))
        (when (and (< code 256) (char/= (char text position) #\/))
          (setf (char pattern position) (code-char (+ #xe100 code))))))))

(defun %digit-run-end (text start)
  (or (position-if-not #'digit-char-p text :start start) (length text)))

(defun %wildcard-path-before-p (left right)
  "True when fish lists LEFT before RIGHT: digits as numbers, letters without case."
  (let ((i 0) (j 0))
    (loop
      (when (or (= i (length left)) (= j (length right)))
        (return (if (and (= i (length left)) (= j (length right)))
                    (and (string< left right) t)
                    (= i (length left)))))
      (let ((a (char left i)) (b (char right j)))
        (if (and (digit-char-p a) (digit-char-p b))
            (let* ((i-end (%digit-run-end left i))
                   (j-end (%digit-run-end right j))
                   (m (parse-integer left :start i :end i-end))
                   (n (parse-integer right :start j :end j-end)))
              (unless (= m n) (return (< m n)))
              (setf i i-end j j-end))
            (let ((a (char-downcase a)) (b (char-downcase b)))
              (unless (char= a b) (return (char< a b)))
              (incf i)
              (incf j)))))))

(defun %wildcard-segments (pattern)
  "PATTERN as a list of (NAME . SLASH), SLASH being \"/\" when another path
component may follow NAME and \"\" otherwise."
  (loop with end = (length pattern)
        with start = 0
        while (< start end)
        collect (let* ((slash (or (position #\/ pattern :start start) end))
                       (next (or (position #\/ pattern :start slash :test #'char/=) end)))
                  (prog1 (cons (subseq pattern start slash) (if (< slash end) "/" ""))
                    (setf start next)))))

(defun %wildcard-hidden-name-p (name)
  (and (plusp (length name)) (char= (char name 0) #\.)))

(defun %wildcard-name-match-p (pattern name)
  (and (or (not (%wildcard-hidden-name-p name))
           (%wildcard-hidden-name-p
            (nshell.domain.expansion::%decode-fragment-data pattern)))
       (nshell.domain.expansion:glob-match-p
        pattern (nshell.domain.expansion::%encode-fragment-data name))))

(defun %wildcard-directory-entry-p (entry)
  (eq :directory (%file-completion-entry-candidate-kind entry)))

(defun wildcard-paths (pattern filesystem
                       &key home-directory (visit-limit +wildcard-visit-limit+))
  "The paths that exist and match PATTERN, made by WILDCARD-PATTERN, each once.
The second value is true when there are too many to list, the third is how many
directory entries were read. HOME-DIRECTORY is what a leading ~/ stands for; NIL
makes ~ a name like any other."
  (let ((list-entries (nshell.domain.filesystem:filesystem-completion-entries filesystem))
        (visited 0)
        (paths nil))
    (labels
        ((entries (directory)
           (let ((found (%safe-file-completion-list
                         list-entries
                         (%file-completion-directory-string
                          (%expand-tilde-directory-prefix directory home-directory)))))
             (when (> (incf visited (length found)) visit-limit)
               (return-from wildcard-paths (values nil t visited)))
             found))
         (entry-name (entry)
           (nshell.domain.filesystem:filesystem-completion-entry-name entry))
         (arrive (path segments)
           (if segments (walk path segments) (push path paths)))
         (walk-tree (directory visit)
           "Follow at most one link on the way down, so that a cycle of links ends."
           (labels ((descend (relative linked-p)
                      (dolist (entry (entries (concatenate 'string directory relative)))
                        (let ((path (concatenate 'string relative (entry-name entry))))
                          (unless (%wildcard-hidden-name-p (entry-name entry))
                            (funcall visit path entry)
                            (let ((link-p (eq :symbolic-link
                                              (nshell.domain.filesystem:filesystem-completion-entry-kind
                                               entry))))
                              (when (and (%wildcard-directory-entry-p entry)
                                         (not (and linked-p link-p)))
                                (descend (concatenate 'string path "/")
                                         (or linked-p link-p)))))))))
             (descend "" nil)))
         (literal-exists-p (directory name directory-p)
           (or (member name '("" "." "..") :test #'string=)
               (let ((entry (find name (entries directory)
                                  :key #'entry-name :test #'string=)))
                 (and entry (or (not directory-p) (%wildcard-directory-entry-p entry))))))
         (walk (directory segments)
           (destructuring-bind ((name . slash) &rest more) segments
             (let ((directory-p (plusp (length slash))))
               (flet ((visit (matched entry)
                        (when (or (not directory-p) (%wildcard-directory-entry-p entry))
                          (arrive (concatenate 'string directory matched slash) more))))
                 (cond
                   ((search "**" name)
                    (when (and more (string= name "**"))
                      (walk directory more))
                    (walk-tree directory
                               (lambda (path entry)
                                 (when (nshell.domain.expansion:glob-match-p
                                        name
                                        (nshell.domain.expansion::%encode-fragment-data path))
                                   (visit path entry)))))
                   ((nshell.domain.expansion:glob-pattern-p name)
                    (dolist (entry (entries directory))
                      (when (%wildcard-name-match-p name (entry-name entry))
                        (visit (entry-name entry) entry))))
                   (t
                    (let ((literal (nshell.domain.expansion::%decode-fragment-data name)))
                      (when (or more (literal-exists-p directory literal directory-p))
                        (arrive (concatenate 'string directory literal slash) more))))))))))
      (when (and list-entries (nshell.domain.expansion:glob-pattern-p pattern))
        (walk "" (%wildcard-segments pattern))
        (setf paths (loop for (path next) on (sort paths #'%wildcard-path-before-p)
                          unless (equal path next) collect path)))
      (if (> (length paths) +wildcard-path-limit+)
          (values nil t visited)
          (values paths nil visited)))))
