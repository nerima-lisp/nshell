;;; REPL completion seed data
(in-package #:nshell.presentation)

;;; Keep process I/O outside the domain by supplying Git-backed hooks
;;; for completion requests that carry the current directory.
;;; These listers run synchronously on Tab, so they use a one-second bound.

(defun %seed-git-branch-lister (directory)
  (multiple-value-bind (output exit-code)
      (nshell.infrastructure.acl:%run-git
       directory '("for-each-ref" "--format=%(refname:short)" "refs/heads/")
       :timeout-seconds 1)
    (when (zerop exit-code)
      (nshell.domain.completion:%git-output-lines output))))

(defun %seed-git-modified-path-lister (directory)
  (multiple-value-bind (output exit-code)
      (nshell.infrastructure.acl:%run-git
       directory '("status" "--porcelain" "--untracked-files=no")
       :timeout-seconds 1)
    (when (zerop exit-code)
      (nshell.domain.completion:%git-porcelain-status-paths output))))

(defun %seed-git-revision-lister (directory)
  (multiple-value-bind (output exit-code)
      (nshell.infrastructure.acl:%run-git
       directory '("log" "--no-show-signature" "--all" "--max-count=50"
                   "--pretty=tformat:%h%x09%<(64,trunc)%s")
       :timeout-seconds 1)
    (when (zerop exit-code)
      ;; A commit subject is repository data and goes to the terminal as written.
      (loop for (hash . subject) in (nshell.domain.completion::%git-revision-lines output)
            collect (cons hash (nshell.infrastructure.terminal:terminal-visible-text
                                subject))))))

(defun seed-repl-completion-knowledge-base (knowledge-base)
  (setf nshell.domain.completion::*git-revision-lister* (function %seed-git-revision-lister)
        nshell.domain.completion:*git-branch-lister* (function %seed-git-branch-lister)
        nshell.domain.completion:*git-modified-path-lister* (function %seed-git-modified-path-lister))
  (dolist (spec (append (nshell.domain.completion:builtin-completion-command-specs)
                        (nshell.domain.completion:external-completion-command-specs)
                        (nshell.domain.completion:external-subcommand-completion-command-specs))
                knowledge-base)
    (destructuring-bind (command &key subcommands flags option-values option-value-kinds
                         exclusive-options description &allow-other-keys)
        spec
      (nshell.domain.completion:kb-add-command knowledge-base command
                                               :subcommands subcommands
                                               :flags flags
                                               :option-values option-values
                                               :option-value-kinds option-value-kinds
                                               :exclusive-options exclusive-options
                                               :description description))))
(progn
  (defun %seed-bounded-lines (path byte-limit line-limit)
    (handler-case
        (with-open-file (stream path :direction :input
                                :if-does-not-exist nil
                                :element-type '(unsigned-byte 8))
          (when stream
            (let* ((octets (make-array (1+ byte-limit)
                                       :element-type '(unsigned-byte 8)))
                   (count (read-sequence octets stream :end (1+ byte-limit)))
                   (limit (min count byte-limit))
                   (end (if (> count byte-limit)
                            (let ((newline (position 10 (the (vector (unsigned-byte 8)) octets)
                                                     :end limit :from-end t)))
                              (if newline (1+ newline) 0))
                            count))
                   (text (make-string end)))
              (dotimes (index end)
                (setf (char text index)
                      (if (< (aref octets index) 128)
                          (code-char (aref octets index))
                          #\?)))
              (with-input-from-string (input text)
                (loop repeat line-limit
                      for line = (read-line input nil nil)
                      while line
                      collect (string-right-trim '(#\Return) line))))))
      (file-error () nil)))

  (defun %seed-home-file (home-directory relative-path)
    (when (and (stringp home-directory) (plusp (length home-directory)))
      (merge-pathnames relative-path
                       (uiop:ensure-directory-pathname home-directory))))

  (defun %seed-ssh-hosts (home-directory)
    (nshell.domain.completion::%ssh-host-names-from-text
     (%seed-bounded-lines (%seed-home-file home-directory ".ssh/config") 32768 512)
     (%seed-bounded-lines (%seed-home-file home-directory ".ssh/known_hosts") 1048576 4096)))

  (defun %seed-make-targets (directory)
    (when (or (stringp directory) (pathnamep directory))
      (let ((base (uiop:ensure-directory-pathname directory)))
        (nshell.domain.completion::%makefile-target-names
         (loop for name in '("GNUmakefile" "Makefile" "makefile")
               append (%seed-bounded-lines (merge-pathnames name base) 262144 8192))))))

  (defun %seed-project-targets (directory source)
    (let ((base (uiop:ensure-directory-pathname directory)))
      (flet ((read-text (name)
               (let ((bytes (nshell.infrastructure.acl:read-regular-file-bytes
                             (merge-pathnames name base) 262145 :purpose :project)))
                 (when (and bytes (<= (length bytes) 262144))
                   (sb-ext:octets-to-string bytes :external-format :utf-8)))))
        (ecase source
          (:script
           (let* ((text (read-text "package.json"))
                  (object (and text (json-kit:parse text :object-type :hash-table
                                                         :array-type :vector)))
                  (scripts (and (hash-table-p object) (gethash "scripts" object))))
             (when (hash-table-p scripts)
               (loop for name being the hash-keys of scripts using (hash-value value)
                     when (and (stringp value) (every #'graphic-char-p name))
                       collect name))))
          (:recipe
           (let ((text (or (read-text "justfile") (read-text "Justfile")
                           (read-text ".justfile"))))
             (when text
               (with-input-from-string (stream text)
                 (loop for line = (read-line stream nil)
                       while line
                       for colon = (position #\: line)
                       for name = (first (nshell.domain.completion::%completion-text-words
                                           (subseq line 0 colon)))
                       when (and name colon (alpha-char-p (char line 0))
                                 (not (eql (position #\= line) (1+ colon)))
                                 (every (lambda (ch) (or (alphanumericp ch) (find ch "-_"))) name))
                         collect name)))))))))

  (defun %seed-usernames ()
    (loop for line in (%seed-bounded-lines #P"/etc/passwd" 1048576 8192)
          for separator = (position #\: line)
          when (and separator (plusp separator))
            collect (subseq line 0 separator)))

  (setf nshell.domain.completion::*ssh-host-lister* (function %seed-ssh-hosts)
        nshell.domain.completion::*make-target-lister* (function %seed-make-targets)
        nshell.domain.completion::*project-target-lister* (function %seed-project-targets)
        nshell.domain.completion::*username-lister* (function %seed-usernames)))

