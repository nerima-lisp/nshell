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

(defun %wildcard-segments (pattern)
  "PATTERN as a list of (NAME . SLASHES), SLASHES being what separates NAME from
the next segment."
  (loop with end = (length pattern)
        with start = 0
        while (< start end)
        collect (let* ((slash (or (position #\/ pattern :start start) end))
                       (next (or (position #\/ pattern :start slash :test #'char/=) end)))
                  (prog1 (cons (subseq pattern start slash) (subseq pattern slash next))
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

(defun wildcard-paths (pattern filesystem &key home-directory)
  "The paths that exist and match PATTERN, made by WILDCARD-PATTERN, each once.
The second value is true when there are too many to list."
  (let ((list-entries (nshell.domain.filesystem:filesystem-completion-entries filesystem))
        (visited 0)
        (paths nil))
    (labels
        ((entries (directory)
           (let ((found (%safe-file-completion-list
                         list-entries
                         (%file-completion-directory-string
                          (%expand-tilde-directory-prefix directory home-directory)))))
             (when (> (incf visited (length found)) +wildcard-visit-limit+)
               (return-from wildcard-paths (values nil t)))
             found))
         (entry-name (entry)
           (nshell.domain.filesystem:filesystem-completion-entry-name entry))
         (arrive (path segments)
           (if segments (walk path segments) (push path paths)))
         (walk-tree (directory visit)
           (labels ((descend (relative)
                      (dolist (entry (entries (concatenate 'string directory relative)))
                        (let ((path (concatenate 'string relative (entry-name entry))))
                          (unless (%wildcard-hidden-name-p (entry-name entry))
                            (funcall visit path entry)
                            (when (eq :directory
                                      (nshell.domain.filesystem:filesystem-completion-entry-kind
                                       entry))
                              (descend (concatenate 'string path "/"))))))))
             (descend "")))
         (literal-exists-p (directory name directory-p)
           (or (member name '("" "." "..") :test #'string=)
               (let ((entry (find name (entries directory)
                                  :key #'entry-name :test #'string=)))
                 (and entry (or (not directory-p) (%wildcard-directory-entry-p entry))))))
         (walk (directory segments)
           (destructuring-bind ((name . slashes) &rest more) segments
             (let ((directory-p (plusp (length slashes))))
               (flet ((visit (matched entry)
                        (when (or (not directory-p) (%wildcard-directory-entry-p entry))
                          (arrive (concatenate 'string directory matched slashes) more))))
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
                        (arrive (concatenate 'string directory literal slashes) more))))))))))
      (when (and list-entries (nshell.domain.expansion:glob-pattern-p pattern))
        (walk "" (%wildcard-segments pattern))
        (setf paths (sort (remove-duplicates paths :test #'string=) #'string<)))
      (if (> (length paths) +wildcard-path-limit+)
          (values nil t)
          (values paths nil)))))
