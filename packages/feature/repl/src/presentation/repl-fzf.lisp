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
                 (%file-picker-pager-p (input-state-completion-pager *input-state*)))
      (%cancel-file-picker-worker))
    (let ((done (sb-thread:with-mutex ((%file-picker-worker-mutex *file-picker-worker*))
                  (%file-picker-worker-done *file-picker-worker*))))
      (when done
        (let ((worker *file-picker-worker*))
          (setf *file-picker-worker* nil)
          (sb-thread:join-thread (%file-picker-worker-thread worker))
          (when (and (not (%file-picker-worker-cancelled worker)) *input-state*
                     (%file-picker-pager-p (input-state-completion-pager *input-state*)))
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

(defun %restore-screen-after-selector ()
  "Show the cursor and leave the alternate screen. Entering it first makes the
leave harmless when the selector did not stay there: a bare ?1049l would move
the cursor to a previously saved position on the normal screen."
  (format t "~C[?1049h~C[?1049l~C[?25h" #\Esc #\Esc #\Esc)
  (finish-output))

(defun %fzf-selections (directory-p)
  (let ((program (%repl-external-command-available-p "fzf")))
    (unless program (return-from %fzf-selections nil))
    (host-kit:with-temporary-file (stream path :suffix ".fzf")
      (close stream)
      (%commit-rendered-input)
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
                (%restore-screen-after-selector)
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

(defun %worktree-path-syntax-p (path)
  (and (stringp path) (plusp (length path)) (char= (char path 0) #\/)
       (every (lambda (char) (let ((code (char-code char)))
                               (and (>= code 32) (not (<= 127 code 159)))))
              path)))

(defun %worktree-parse-porcelain (text)
  (let ((start 0) (path nil) (excluded nil) (paths nil))
    (loop for end = (position (code-char 0) text :start start)
          while end
          do (let ((field (subseq text start end)))
               (cond ((zerop (length field))
                      (when (and path (not excluded) (%worktree-path-syntax-p path))
                        (push path paths))
                      (setf path nil excluded nil))
                     ((uiop:string-prefix-p "worktree " field)
                      (setf path (subseq field 9)))
                     ((or (string= field "bare") (uiop:string-prefix-p "prunable" field))
                      (setf excluded t))))
             (setf start (1+ end)))
    (nreverse paths)))

(defun %worktree-checked-selection (output candidates)
  (let ((end (position (code-char 0) output)))
    (when (and end (= end (1- (length output))))
      (let ((selection (subseq output 0 end)))
        (and (%worktree-path-syntax-p selection)
             (member selection candidates :test #'string=)
             selection)))))

(defun %worktree-capture (program arguments)
  (multiple-value-bind (output status truncated-p)
      (nshell.infrastructure.acl:run-external-capture program arguments :max-output-chars 1048576)
    (if (and (eql status 0) (not truncated-p)) output
        (error "repository listing failed"))))

(defun %worktree-unambiguous-p (ghq path) (when (%worktree-path-syntax-p path) (let* ((roots (uiop:split-string (%worktree-capture ghq (list "root" "--all")) :separator (string #\Newline))) (prefixes (sort (loop for root in roots when (%worktree-path-syntax-p root) collect (if (string= root "/") "/" (concatenate (quote string) (string-right-trim "/" root) "/"))) (function >) :key (function length))) (prefix (find-if (lambda (root) (and (< (length root) (length path)) (uiop:string-prefix-p root path))) prefixes))) (when prefix (let* ((query (subseq path (length prefix))) (parts (uiop:split-string query :separator "/"))) (when (and (>= (length parts) 2) (every (lambda (part) (and (plusp (length part)) (not (member part (list "." "..") :test (function string=))))) parts)) (string= (%worktree-capture ghq (list "list" "--full-path" "--exact" query)) (format nil "~a~%" path))))))))

(defun %worktree-existing-directory-p (path) (and (%worktree-path-syntax-p path) (handler-case (sb-posix:s-isdir (sb-posix:stat-mode (sb-posix:stat path))) (sb-posix:syscall-error () nil))))

(defun %worktree-repository-kind (git path)
  (let ((output (string-trim '(#\Newline #\Return) (%worktree-capture git (list "-C" path "rev-parse" "--is-bare-repository")))))
    (cond ((string= output "true") :bare)
          ((string= output "false") :normal)
          (t (error "invalid repository status")))))

(defun %worktree-pick (fzf candidates)
  (host-kit:with-temporary-file (candidate-stream candidate-file :suffix ".candidates")
    (dolist (candidate candidates)
      (write-string candidate candidate-stream)
      (write-char (code-char 0) candidate-stream))
    (close candidate-stream)
    (host-kit:with-temporary-file (result-stream result-file :suffix ".selection")
      (close result-stream)
      (format t "~%")
      (finish-output)
      (sync-exported-environment)
      (let ((status
              (unwind-protect
                   (progn
                     (nshell.infrastructure.terminal:ansi-disable-sgr-mouse)
                     (nshell.infrastructure.terminal:ansi-disable-bracketed-paste)
                     (nshell.infrastructure.terminal:ansi-disable-focus-reporting)
                     (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t)
                     (with-open-file (*standard-input* candidate-file :direction :input)
                       (with-open-file (*standard-output* result-file :direction :output :if-exists :supersede)
                         (let ((nshell.infrastructure.acl:*external-command-timeout* nil))
                           (nshell.infrastructure.acl:run-external-exec fzf (quote ("--read0" "--print0")))))))
                (unwind-protect
                     (progn
                       (%restore-screen-after-selector)
                       (nshell.infrastructure.terminal:restore-terminal-mode 0 :preserve-snapshot-p t))
                  (unwind-protect
                       (nshell.infrastructure.terminal:enable-raw-mode)
                    (unwind-protect
                         (nshell.infrastructure.terminal:ansi-enable-bracketed-paste)
                      (nshell.infrastructure.terminal:ansi-enable-focus-reporting)))))))
        (cond ((member status (quote (1 130))) (values nil :cancel))
              ((not (eql status 0)) (values nil :error))
              (t (with-open-file (input result-file :direction :input)
                   (if (> (file-length input) +max-input-buffer-size+)
                       (values nil :error)
                       (let ((selection (%worktree-checked-selection (uiop:read-file-string result-file) candidates)))
                         (if selection (values selection :ok) (values nil :error)))))))))))

(defun %choose-existing-worktree ()
  (handler-case
      (let ((ghq (%repl-external-command-available-p "ghq"))
            (fzf (%repl-external-command-available-p "fzf"))
            (git (%repl-external-command-available-p "git")))
        (unless (and ghq fzf git) (return-from %choose-existing-worktree (values nil :error)))
        (let* ((lines (uiop:split-string (%worktree-capture (namestring ghq) '("list" "--full-path"))
                                         :separator (string #\Newline)))
               (repositories (remove-duplicates
                              (remove-if-not #'%worktree-existing-directory-p lines)
                              :test (function string=))))
          (unless repositories (return-from %choose-existing-worktree (values nil :error)))
          (multiple-value-bind (repository status) (%worktree-pick (namestring fzf) repositories)
            (unless (eq status :ok) (return-from %choose-existing-worktree (values nil status)))
            (unless (%worktree-existing-directory-p repository) (return-from %choose-existing-worktree (values nil :error)))
            (let ((destination repository))
              (when (eq (%worktree-repository-kind (namestring git) repository) :bare)
                (let ((worktrees (remove-if-not #'%worktree-existing-directory-p
                                               (%worktree-parse-porcelain
                                                (%worktree-capture (namestring git)
                                                                   (list "-C" repository "worktree" "list" "--porcelain" "-z"))))))
                  (unless worktrees (return-from %choose-existing-worktree (values nil :error)))
                  (multiple-value-bind (selected worktree-status) (%worktree-pick (namestring fzf) worktrees)
                    (unless (eq worktree-status :ok) (return-from %choose-existing-worktree (values nil worktree-status)))
                    (unless (member selected (%worktree-parse-porcelain
                                             (%worktree-capture (namestring git)
                                                                (list "-C" repository "worktree" "list" "--porcelain" "-z")))
                                    :test #'string=)
                      (return-from %choose-existing-worktree (values nil :error)))
                    (setf destination selected))))
              (if (and (%worktree-existing-directory-p destination)
                       (%worktree-unambiguous-p (namestring ghq) repository))
                  (values destination :ok)
                  (values nil :error))))))
    (error () (values nil :error))))

(defun %existing-worktree-selection-output-event ()
  (with-cleared-rendered-completions-and-reset-prompt-cont
    (unless nshell.application:*safe-mode-p*
      (clear-rendered-prompt)
      (finish-output)
      (multiple-value-bind (destination status) (%choose-existing-worktree)
        (case status
          (:ok (let ((context (%make-repl-shell-context)))
                 (multiple-value-bind (output code) (nshell.application::%builtin-cd context (list destination))
                   (when (and (eql code 0) output) (write-string output))
                   (%sync-repl-shell-context context code)
                   (unless (eql code 0) (format *error-output* "~&nshell: could not change directory~%")))))
          (:error (format *error-output* "~&nshell: repository selection failed~%")))))))
