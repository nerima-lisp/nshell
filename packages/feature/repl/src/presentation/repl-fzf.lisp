(in-package #:nshell.presentation)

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
