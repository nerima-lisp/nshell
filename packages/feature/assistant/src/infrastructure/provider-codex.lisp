(in-package #:nshell.feature.assistant)

;;; codex adapter: `codex exec --json` in an empty temporary directory, one
;;; process per turn.  A turn that reports anything but agent_message or
;;; reasoning items is killed and reported as a failure.

(defun %assistant-make-temporary-root ()
  (let* ((base (uiop:temporary-directory))
         (root (merge-pathnames
                (format nil "nshell-codex-~36r/" (random (expt 36 10)
                                                         (make-random-state t)))
                base)))
    (ensure-directories-exist root)
    (sb-posix:chmod (string-right-trim "/" (namestring root)) #o700)
    root))

(defun %assistant-delete-temporary-root (root)
  (ignore-errors (uiop:delete-directory-tree root :validate t)))

(defun %assistant-codex-check (command model)
  "Return (values OK-P VERSION CHECKS) for the codex provider."
  (let* ((checks nil)
         (version nil))
    (flet ((note (label ok-p detail) (push (list label ok-p detail) checks)))
      (multiple-value-bind (output status)
          (nshell.infrastructure.acl:run-sidecar-version-cancellable
           command (lambda () nil))
        (cond
          ((eq status :ok)
           (setf version output)
           (note "executable" t (or output command)))
          ((eq status :command-not-found)
           (note "executable" nil (format nil "~a was not found on PATH" command)))
          (t (note "executable" nil (format nil "~a --version failed: ~a"
                                            command status)))))
      (let* ((directory "/nshell-codex-check/")
             (arguments (assistant-codex-arguments
                         :schema-path "/nshell-codex-check.json"
                         :directory directory :model model)))
        (note "arguments"
              (assistant-codex-arguments-safe-p arguments directory)
              (if (assistant-codex-arguments-safe-p arguments directory)
                  "read-only sandbox, no user config, ephemeral"
                  "the codex argument list is not read-only")))
      (note "login" t "checked by codex when a turn runs"))
    (setf checks (nreverse checks))
    (values (every #'second checks) version checks)))

(defun %assistant-codex-read-line (stream turn)
  "The next line of STREAM, or NIL at its end or once TURN is cancelled. A
descendant that left the process group keeps the pipe open after the turn's
process is killed, so a cancelled turn must not wait in a blocking read."
  (let ((line (make-string-output-stream))
        (partial-p nil))
    (loop until (assistant-turn-cancelled-p turn)
          do (let ((character (read-char-no-hang stream nil :eof)))
               (case character
                 ((nil) (sleep 0.01))
                 (:eof (return (and partial-p (get-output-stream-string line))))
                 (#\Newline (return (get-output-stream-string line)))
                 (t (setf partial-p t)
                    (write-char character line)))))))

(defun %assistant-codex-read-events (handle turn)
  "Read JSONL from HANDLE.  Return (values MESSAGE USAGE FAILURE)."
  (let ((message nil) (usage nil) (failure nil) (done-p nil) (noise nil))
    (loop for line = (handler-case
                         (%assistant-codex-read-line
                          (nshell.infrastructure.acl:sidecar-handle-output handle)
                          turn)
                       (error () nil))
          while line
          do (let ((object (and (plusp (length line))
                                (char= #\{ (char line 0))
                                (ignore-errors
                                 (json-kit:parse line :object-type :alist
                                                      :array-type :list)))))
               (if (not (consp object))
                   (when (plusp (length (string-trim " " line)))
                     (setf noise line))
                   (destructuring-bind (kind &optional datum)
                       (assistant-codex-event-classify object)
                     (ecase kind
                       (:ignore nil)
                       (:message (setf message datum))
                       (:done (setf usage datum done-p t))
                       (:failed (setf failure datum))
                       (:forbidden
                        (setf failure
                              (format nil "codex tried to use ~a; the turn was stopped"
                                      datum)))))))
             (when (or failure done-p)
               (return)))
    (values message usage
            (or failure
                (and (not done-p)
                     (not (assistant-turn-cancelled-p turn))
                     (format nil "codex ended without finishing the turn~@[: ~a~]"
                             noise))))))

(defun %assistant-codex-turn (command model payload turn)
  (let* ((root (%assistant-make-temporary-root))
         (directory (merge-pathnames "cwd/" root))
         (schema (merge-pathnames "schema.json" root))
         (handle nil))
    (unwind-protect
         (progn
           (ensure-directories-exist directory)
           (with-open-file (stream schema :direction :output
                                          :if-exists :supersede)
             (write-string (assistant-sidecar-json-schema) stream))
           (let* ((directory-name (string-right-trim "/" (namestring directory)))
                  (arguments (assistant-codex-arguments
                              :schema-path (namestring schema)
                              :directory directory-name
                              :model model)))
             (unless (assistant-codex-arguments-safe-p arguments directory-name)
               (return-from %assistant-codex-turn
                 (values nil nil "codex arguments are not read-only" nil)))
             (when (directory (merge-pathnames "*.*" directory))
               (return-from %assistant-codex-turn
                 (values nil nil "the codex working directory is not empty" nil)))
             (multiple-value-bind (spawned status)
                 (nshell.infrastructure.acl:spawn-sidecar
                  command arguments :input :stream :output :stream :error :output)
               (unless spawned
                 (return-from %assistant-codex-turn
                   (values nil nil (format nil "cannot start ~a: ~a" command status)
                           nil)))
               (setf handle spawned))
             (setf (assistant-turn-killer turn)
                   (lambda () (nshell.infrastructure.acl:terminate-sidecar handle)))
             (let ((watchdog
                     (sb-thread:make-thread
                      (lambda ()
                        (sleep +assistant-oneshot-turn-timeout-seconds+)
                        (%assistant-turn-cancel turn))
                      :name "nshell codex watchdog")))
               (unwind-protect
                    (progn
                      (let ((input (nshell.infrastructure.acl:sidecar-handle-input
                                    handle)))
                        (write-string (assistant-provider-prompt payload) input)
                        (finish-output input)
                        (close input))
                      (multiple-value-bind (message usage failure)
                          (%assistant-codex-read-events handle turn)
                        (cond
                          (failure (values nil nil failure nil))
                          ((assistant-turn-cancelled-p turn)
                           (values nil nil "turn canceled or timed out" nil))
                          (t
                           (multiple-value-bind (proposal reason)
                               (assistant-proposal-from-text message)
                             (if proposal
                                 (values proposal (assistant-codex-usage usage) nil nil)
                                 (values nil nil reason t)))))))
                 (ignore-errors (sb-thread:terminate-thread watchdog))))))
      (when handle
        (ignore-errors (nshell.infrastructure.acl:stop-sidecar handle)))
      (%assistant-delete-temporary-root root))))

(defun make-assistant-codex-boundary (&key (command "codex") model model-fn)
  "MODEL is a fixed value; MODEL-FN, when given, is read at each turn."
  (flet ((current-model () (if model-fn (funcall model-fn) model)))
    (make-assistant-oneshot-boundary
     :codex
     (lambda () (%assistant-codex-check command (current-model)))
     (lambda (payload turn)
       (%assistant-codex-turn command (current-model) payload turn)))))
