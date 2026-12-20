(in-package #:nshell.presentation)

(defstruct (%file-picker-worker (:constructor %make-file-picker-worker ()))
  (mutex (sb-thread:make-mutex :name "file picker"))
  thread cancelled done files)

(defvar *file-picker-worker* nil)

(defun %file-picker-files (root cancelled-p)
  (let ((directories (list (cons (uiop:ensure-directory-pathname root) "")))
        (files nil)
        (visited 0))
    (loop while (and directories (< visited 10000) (not (funcall cancelled-p)))
          for (directory . prefix) = (pop directories)
          do (ignore-errors
               (let ((stream (sb-posix:opendir (namestring directory))))
                 (unwind-protect
                      (loop for entry = (sb-posix:readdir stream)
                            while (and entry (not (sb-alien:null-alien entry))
                                       (< visited 10000) (not (funcall cancelled-p)))
                            for name = (nshell.infrastructure.acl::%filesystem-dirent-name entry)
                            unless (member name '("." "..") :test #'string=)
                              do (incf visited)
                                 (let* ((relative (concatenate 'string prefix name))
                                        (path (concatenate 'string (namestring directory) name))
                                        (mode (ignore-errors (sb-posix:stat-mode (sb-posix:lstat path)))))
                                   (when mode
                                     (cond
                                       ((sb-posix:s-isreg mode) (push relative files))
                                       ((and (sb-posix:s-islnk mode)
                                             (ignore-errors
                                               (sb-posix:s-isreg (sb-posix:stat-mode (sb-posix:stat path)))))
                                        (push relative files))
                                       ((sb-posix:s-isdir mode)
                                        (push (cons (uiop:ensure-directory-pathname path)
                                                    (concatenate 'string relative "/"))
                                              directories))))))
                   (sb-posix:closedir stream)))))
    (unless (funcall cancelled-p) (sort files #'string<))))

(defun %cancel-file-picker-worker ()
  (when *file-picker-worker*
    (sb-thread:with-mutex ((%file-picker-worker-mutex *file-picker-worker*))
      (setf (%file-picker-worker-cancelled *file-picker-worker*) t))))

(defun %stop-file-picker-worker ()
  (when *file-picker-worker*
    (%cancel-file-picker-worker)
    (let ((thread (%file-picker-worker-thread *file-picker-worker*)))
      (unless (and thread (sb-thread:thread-alive-p thread))
        (when thread (sb-thread:join-thread thread :default nil))
        (setf *file-picker-worker* nil))))
  :finished)

(defun %start-file-picker-worker ()
  (%stop-file-picker-worker)
  (when *file-picker-worker* (return-from %start-file-picker-worker nil))
  (let* ((worker (%make-file-picker-worker))
         (root (namestring (host-kit:getcwd))))
    (setf *file-picker-worker* worker
          (%file-picker-worker-thread worker)
          (sb-thread:make-thread
           (lambda ()
             (let ((files (%file-picker-files
                           root (lambda ()
                                  (sb-thread:with-mutex ((%file-picker-worker-mutex worker))
                                    (%file-picker-worker-cancelled worker))))))
               (sb-thread:with-mutex ((%file-picker-worker-mutex worker))
                 (setf (%file-picker-worker-files worker) files
                       (%file-picker-worker-done worker) t))))
           :name "nshell file picker"))
    t))

(defun %poll-file-picker-event ()
  (when *file-picker-worker*
    (unless (and *input-state*
                 (getf (input-state-completion-pager *input-state*) :file-picker))
      (%cancel-file-picker-worker))
    (let ((done (sb-thread:with-mutex ((%file-picker-worker-mutex *file-picker-worker*))
                  (%file-picker-worker-done *file-picker-worker*))))
      (when done
        (let ((worker *file-picker-worker*))
          (setf *file-picker-worker* nil)
          (sb-thread:join-thread (%file-picker-worker-thread worker))
          (when (and (not (%file-picker-worker-cancelled worker)) *input-state*
                     (getf (input-state-completion-pager *input-state*) :file-picker))
            (setf *input-state*
                  (copy-input-state-with *input-state* :last-candidates
                                         (%file-picker-worker-files worker)))
            (nshell.domain.input:make-key-event :ignore nil nil
                                                (list :file-picker-result t))))))))

(defun %file-picker-output-event ()
  (setf *input-state* (start-file-picker *input-state* nil))
  (unless (%start-file-picker-worker)
    (setf *input-state* (clear-completion-session-state *input-state*))
    (format *error-output* "~&File search is still stopping; try again later.~%"))
  (lambda () (render-prompt-cont)))

(defun %fzf-prompt-hook (directory status)
  (declare (ignore directory status))
  (setf *fzf-available-p* (not (null (%repl-external-command-available-p "fzf")))))

(defun %fzf-selections (directory-p)
  (let ((program (%repl-external-command-available-p "fzf")))
    (unless program (return-from %fzf-selections nil))
    (host-kit:with-temporary-file (stream path :suffix ".fzf")
      (close stream)
      (format t "~%")
      (finish-output)
      (sync-exported-environment)
      (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
      (nshell.infrastructure.terminal:ansi-disable-bracketed-paste)
      (nshell.infrastructure.terminal:ansi-disable-focus-reporting)
      (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
      (let ((status
              (unwind-protect
                   (with-open-file (*standard-output* path :direction :output
                                                           :if-exists :supersede)
                     (let ((nshell.infrastructure.acl:*external-command-timeout* nil))
                       (nshell.infrastructure.acl:run-external-exec
                        (namestring program)
                        (append '("--print0")
                                (if directory-p
                                    '("--walker=dir,follow,hidden")
                                    '("--walker=file,dir,follow,hidden" "--multi"))))))
                (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
                (nshell.infrastructure.terminal:enable-raw-mode)
                (nshell.infrastructure.terminal:ansi-enable-bracketed-paste)
                (nshell.infrastructure.terminal:ansi-enable-focus-reporting))))
        (when (zerop status)
          (with-open-file (input path :direction :input)
            (when (> (file-length input) +max-input-buffer-size+)
              (error "fzf selection exceeds the input buffer limit")))
          (remove "" (uiop:split-string (uiop:read-file-string path)
                                       :separator (string (code-char 0)))
                  :test #'string=))))))

(defun %fzf-file-output-event ()
  (with-cleared-rendered-completions-and-reset-prompt-cont
    (let ((selections (%fzf-selections nil)))
      (when selections
        (let ((text (format nil "~{~a~^ ~}"
                            (mapcar (if (eq (%repl-reader-context-for-source
                                             (input-state-buffer *input-state*)) :sexp)
                                        #'prin1-to-string
                                        #'nshell.domain.parsing::%shell-quote)
                                    selections))))
          (setf *input-state* (nth-value 0 (insert-string-at-cursor *input-state* text)))
          (%request-current-input-state-suggestion))))))

(defun %fzf-directory-output-event ()
  (with-cleared-rendered-completions-and-reset-prompt-cont
    (let ((selection (first (%fzf-selections t))))
      (when selection
        (let ((context (%make-repl-shell-context)))
          (multiple-value-bind (output status)
              (nshell.application::%builtin-cd context (list selection))
            (when output (write-string output))
            (%sync-repl-shell-context context status)))))))
