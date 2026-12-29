(in-package #:nshell.feature.machine)

;;; `nshell --json --command INPUT` (proposal/02, ux/U6): run INPUT once
;;; through the batch path and describe the run as one envelope.
;;;
;;; The run happens in a worker thread so the calling thread can enforce the
;;; whole-run deadline (D-72), and stop the run early when a program switches
;;; to the alternate screen (ux/U6). At either the caller parks the worker
;;; inside an interrupt, stops every process the run spawned as whole process
;;; groups while nothing can start a new one, lets the output copiers drain,
;;; and then releases the worker, which unwinds out of the batch run instead of
;;; going on to the next command.

(defparameter *json-park-wait-seconds* 0.5
  "How long the deadline waits for the worker to acknowledge being parked.")

(defparameter *json-drain-seconds* 0.1
  "How long killed processes' output copiers get before the worker unwinds.")

(defparameter *json-unwind-seconds* 2
  "How long the worker gets to unwind and flush before it is terminated.")

;;; Safety

(defun %classify-input (input)
  "Return the verdict Enter gives INPUT as an AI proposal (D-P1-5 3.1), as
(LEVEL . REASONS) with REASONS a list of (RULE . TEXT), and as a second value
whether INPUT could be read. Unreadable input is :BLOCK, as at Enter; blank
input runs nothing and is :SAFE."
  (if (nshell.presentation::%blank-command-text-p input)
      (values (list :safe) t)
      (multiple-value-bind (status result)
          (nshell.presentation::%assistant-proposal-assessment input)
        (if (eq status :classified)
            (values (cons (nshell.feature.assistant:assistant-safety-result-classification
                           result)
                          (nshell.feature.assistant:assistant-safety-result-reasons
                           result))
                    t)
            (values (list :block (cons "classify/unparsable"
                                       "the input could not be read"))
                    nil)))))

(defun %envelope-safety-of (verdict)
  (destructuring-bind (level . reasons) verdict
    (make-envelope-safety
     :level level
     :reasons (unless (eq level :safe)
                (loop for (rule . text) in reasons
                      collect (make-envelope-reason :rule rule :text text))))))

(defun %input-effects (input)
  "Return the envelope effects of the commands INPUT runs, as explain reports
them, in the context the run starts in.  INPUT is input %CLASSIFY-INPUT could
read; the Enter assessment it uses returns only its verdict, so INPUT is read
again here, with the same reader context."
  (reader-results-effects
   (nshell.presentation::%make-repl-shell-context)
   (nshell.domain.parsing:read-submission
    input
    :reader-context (nshell.domain.parsing:submission-reader-context input))))

(defun %sh-word-defined-p ()
  (session-word-predicate (nshell.presentation::%make-repl-shell-context)))

(defun sh-construct-envelope (input duration-ms &key session seq)
  "Return the envelope that refuses the bare line INPUT for the first construct
that sh and nshell read differently, or NIL when it holds none."
  (multiple-value-bind (name start end) (sh-only-construct input (%sh-word-defined-p))
    (when name
      (error-envelope "E_UNSUPPORTED_SYNTAX"
                      :message (sh-construct-message name)
                      :span (source-span input start end)
                      :fixes (list (sh-language-fix input))
                      :duration-ms duration-ms
                      :stdout (output-from-text "")
                      :stderr (output-from-text "")
                      :safety (make-envelope-safety
                               :level :block
                               :reasons (list (make-envelope-reason
                                               :rule "classify/unparsable"
                                               :text "the input could not be read")))
                      :state (%state)
                      :session session :seq seq))))

;;; Running

(defparameter +json-conveyed-specials+
  '(*standard-input*
    ;; *query-io* and *debug-io* are synonyms of it.
    *terminal-io*
    nshell.infrastructure.acl:*exported-environment*
    nshell.presentation:*noninteractive-batch-p*
    nshell.infrastructure.acl:*detach-child-standard-input*
    nshell.infrastructure.terminal:*terminal-color-depth*
    nshell.application::*background-job-output-stream*
    nshell.application::*background-job-error-output-stream*)
  "Dynamic bindings of the calling thread that the worker thread keeps; a new
SBCL thread otherwise sees only global values.")

(defstruct (json-run (:constructor %make-json-run))
  (warnings (list nil))
  (status nil)
  (condition nil)
  ;; Signalled when the worker ends and when a program switches to the
  ;; alternate screen.
  (wake (sb-thread:make-semaphore))
  (alternate-screen-p nil)
  (input-wait-p nil)
  (input-observers (list nil))
  (user-code-p nil)
  ;; (COMMAND NAME-SPAN) of the last command that was not found, NAME-SPAN
  ;; the TEXT-SPAN of its name or NIL.
  (missing-command nil)
  (timed-out-p nil)
  ;; The car is the error code of the AI gate's last refusal, if any.
  (gate-refusal (list nil))
  ;; The car is (COMMAND ARGUMENTS NAME-SPAN) of the first full-screen program
  ;; the gate refused, NAME-SPAN the TEXT-SPAN of its name or NIL, if any.
  (full-screen-program (list nil))
  ;; The worker outlived the deadline's terminate-thread: its output streams
  ;; may still be written and its locks still held.
  (worker-alive-p nil)
  ;; The car lists every process group the run created (*PROCESS-GROUP-LOG*).
  (group-log (list nil)))

(defun %exec-exit-function (run tag)
  "Return the *EXEC-EXIT-FUNCTION* of RUN, which gives exec under --json the
meaning it has in a POSIX shell.

exec inside a subshell-like context (a pipeline stage, a process
substitution, or a command substitution) ends only that context, with the
exec'd program's status as the context's status, and the run goes on: a
pipeline still joins and closes all its stages and has its normal status (the
last stage's, or under pipefail the first nonzero one), and a command
substitution yields what its commands wrote before exec followed by the
exec'd program's output.

exec anywhere else (at top level, in a function called there, or in a file
sourced from there) ends the run with the program's status: no later command
runs. It records the status and throws to TAG; the unwinding runs every
cleanup of the commands it leaves, so their process substitutions are still
waited for and closed before the envelope is made.

Either way the output that commands before exec produced and that is still
held in the process reaches its destination before the program's output (see
RUN-DELIVERING-CAPTURED-OUTPUT)."
  (lambda (program)
    (if nshell.application::*subshell-exit-function*
        (funcall nshell.application::*subshell-exit-function* program)
        (progn
          (setf (json-run-status run)
                (nshell.application::run-delivering-captured-output program))
          (throw tag :exec)))))

(defun %worker-bindings (run tag out err timeout approval)
  (let ((symbols (copy-list +json-conveyed-specials+))
        (values (mapcar #'symbol-value +json-conveyed-specials+)))
    (flet ((bind (symbol value)
             (push symbol symbols)
             (push value values)))
      (bind 'nshell.application:*migration-warning-handler*
            (lambda (code source span rewrite path)
              (declare (ignore path))
              (push (migration-envelope-warning code source span rewrite)
                    (car (json-run-warnings run)))))
      (bind '*standard-output* out)
      (bind '*error-output* err)
      (bind 'nshell.application::*exec-exit-function* (%exec-exit-function run tag))
      ;; Every process group the run creates, so the deadline can stop a
      ;; group whose leader was already reaped.
      (bind 'nshell.infrastructure.acl:*process-group-log* (json-run-group-log run))
      ;; No single external command wait may outlast the whole-run deadline.
      (bind 'nshell.infrastructure.acl:*external-command-timeout* timeout)
      ;; Every gate refusal of the run, nested ones and pipeline stages too.
      (bind 'nshell.application::*execution-gate-refusal* (json-run-gate-refusal run))
      (bind 'nshell.application::*full-screen-program-guard* (%full-screen-program-guard run))
      (bind 'nshell.infrastructure.acl:*process-output-watch* (%alternate-screen-watch run))
      (bind 'nshell.infrastructure.acl::*machine-input-observers* (json-run-input-observers run))
      (bind 'nshell.infrastructure.acl::*machine-input-wait-hook*
            (lambda ()
              (setf (json-run-input-wait-p run) t)
              (sb-thread:signal-semaphore (json-run-wake run))))
      (when approval
        ;; As after Enter on an AI proposal: with :SAFE the gate runs what
        ;; classifies :safe where it runs and refuses the rest, since no one
        ;; can approve; with :CONFIRM-NESTED a person approved the input.
        (bind 'nshell.application:*execution-origin* :proposal)
        (bind 'nshell.application:*execution-approval* approval)))
    (values symbols values)))

(defun %full-screen-program-guard (run)
  (let ((refused (json-run-full-screen-program run)))
    (lambda (command arguments name-span)
      (when (full-screen-program-kind command arguments)
        (unless (car refused)
          (setf (car refused) (list command arguments name-span)))
        t))))

(defun %alternate-screen-watch (run)
  (lambda ()
    (let ((scan (make-alternate-screen-scanner)))
      (lambda (buffer end)
        (when (and (not (json-run-alternate-screen-p run)) (funcall scan buffer end))
          (setf (json-run-alternate-screen-p run) t)
          (sb-thread:signal-semaphore (json-run-wake run)))))))

(defun %observe (run)
  (lambda (kind value &rest details)
    (ecase kind
      (:missing-command (setf (json-run-missing-command run)
                              (list value (first details))))
      ((:command-failed :reader-error :source-error) (setf (json-run-condition run) value))
      (:crash (setf (json-run-condition run) value
                    (json-run-user-code-p run) (first details))))))

(defun %finish-worker (worker)
  "Join WORKER, terminating it when it does not finish in time, and return
true when it has exited."
  (sb-thread:join-thread worker :default nil :timeout *json-unwind-seconds*)
  (when (sb-thread:thread-alive-p worker)
    (ignore-errors (sb-thread:terminate-thread worker))
    (sb-thread:join-thread worker :default nil :timeout *json-unwind-seconds*))
  (not (sb-thread:thread-alive-p worker)))

(defun %park-and-stop (worker tag before log)
  "Stop the run in WORKER after its deadline; see the comment at the top.
Return true when the worker has exited."
  (let ((parked (sb-thread:make-semaphore))
        (release (sb-thread:make-semaphore)))
    (handler-case
        (sb-thread:interrupt-thread
         worker
         (lambda ()
           (sb-thread:signal-semaphore parked)
           (sb-thread:wait-on-semaphore release :timeout 10)
           ;; Output the stopped command had captured but not yet passed on.
           (nshell.application::flush-pending-captured-output)
           ;; The worker may already have left the CATCH for TAG.
           (ignore-errors (throw tag :deadline))))
      (error () nil))
    (sb-thread:wait-on-semaphore parked :timeout *json-park-wait-seconds*)
    (nshell.infrastructure.acl:stop-process-groups
     (set-difference (nshell.infrastructure.acl:registered-processes) before
                     :test #'eq)
     :groups (car log))
    (sleep *json-drain-seconds*)
    (sb-thread:signal-semaphore release)
    (let ((exited-p (%finish-worker worker)))
      (flet ((run-processes ()
               (set-difference (nshell.infrastructure.acl:registered-processes)
                               before :test #'eq))
             (reap (processes)
               ;; Not while a live worker may hold the waitpid lock.
               (when exited-p
                 (dolist (process processes)
                   (ignore-errors
                     (nshell.infrastructure.acl:process-alive-p process))))))
        ;; Reap the killed processes first: a group left with only zombies
        ;; still answers kill 0 and would cost another grace period.
        (reap (run-processes))
        ;; What is left: a process spawned before the interrupt took effect.
        (let ((late (run-processes)))
          (nshell.infrastructure.acl:stop-process-groups late :groups (car log))
          (reap late))
        exited-p))))

(defun %run-batch-with-deadline (input timeout approval errexit-p script-args out err
                                 reset-state-p)
  (let* ((run (%make-json-run))
         (tag (list :json-run))
         (before (nshell.infrastructure.acl:registered-processes)))
    (multiple-value-bind (symbols values)
        (%worker-bindings run tag out err timeout approval)
      (let ((worker
              (sb-thread:make-thread
               (lambda ()
                 (unwind-protect
                      (progv symbols values
                        (catch tag
                          (setf (json-run-status run)
                                (nshell.presentation:run-repl-batch-observed
                                 input (%observe run)
                                 :script-args script-args :errexit-p errexit-p
                                 :reset-state-p reset-state-p))))
                   (dolist (observer (car (json-run-input-observers run)))
                     (let* ((timeout-marker (list nil))
                            (result (sb-thread:join-thread observer :default timeout-marker :timeout 0.2)))
                       (cond ((eq result timeout-marker)
                              (when (sb-thread:thread-alive-p observer)
                                (handler-case (sb-thread:terminate-thread observer)
                                  (sb-thread:interrupt-thread-error () nil)))
                              (sb-thread:join-thread observer :default nil :timeout 0.1))
                             ((stringp result)
                              (write-string result out)))))
                   (sb-thread:signal-semaphore (json-run-wake run))))
               :name "nshell json command")))
        (let ((ended-p nil))
          (unwind-protect
               (let ((woken-p (sb-thread:wait-on-semaphore (json-run-wake run)
                                                           :timeout timeout)))
                 (if (or (not woken-p) (json-run-alternate-screen-p run)
                         (json-run-input-wait-p run))
                     (setf (json-run-timed-out-p run) (not woken-p)
                           (json-run-worker-alive-p run)
                           (not (%park-and-stop worker tag before (json-run-group-log run))))
                     (sb-thread:join-thread worker :default nil))
                 (setf ended-p t))
            ;; A signal ends nshell: its commands end with it.
            (unless ended-p
              (nshell.infrastructure.acl:stop-process-groups
               (set-difference (nshell.infrastructure.acl:registered-processes) before
                               :test #'eq)
               :groups (car (json-run-group-log run))
               :grace-seconds 0.2))))))
    run))

;;; Envelope

(defun ensure-working-directory ()
  "Leave a working directory that was deleted for its nearest existing parent,
so the session stays usable, and return true when it had to."
  (unless (ignore-errors (sb-posix:getcwd))
    (loop for path = (or (nshell.domain.environment:env-get
                          (nshell.presentation::ensure-environment) "PWD")
                         "/")
            then (subseq path 0 (or (position-if (lambda (character) (char= character #\/))
                                                         path :from-end t) 0))
          for target = (if (string= path "") "/" path)
          until (ignore-errors
                 (nshell.infrastructure.acl:change-working-directory target)
                 (sb-posix:getcwd))
          while (string/= target "/"))
    (setf nshell.presentation::*environment*
          (nshell.domain.environment:env-set
           (nshell.presentation::ensure-environment) "PWD" (sb-posix:getcwd) t))
    (nshell.presentation::sync-exported-environment)
    t))

(defun %session-directory ()
  "The working directory PWD names, which may be gone."
  (or (ignore-errors
       (string-right-trim "/" (nshell.domain.environment:env-get
                               nshell.presentation::*environment* "PWD")))
      ""))

(defun %current-directory ()
  "The working directory as the shell reports it: PWD when it names the
process's directory, the physical directory otherwise."
  (string-right-trim
   "/"
   (or (ignore-errors
        (nshell.application::%logical-current-directory
         nshell.presentation::*environment*
         (nshell.infrastructure.acl:current-working-directory)))
       (sb-ext:native-namestring (nshell.infrastructure.acl:current-working-directory)))))

(defun %state ()
  (ensure-working-directory)
  (let ((directory (%current-directory)))
    (make-envelope-state :cwd (if (zerop (length directory)) "/" directory))))

(defun %input-span (input start length)
  "Return the span of the LENGTH characters at START in INPUT: 1-based line and
column, END one past its last column."
  (let* ((line-start (let ((newline (position-if (lambda (character) (char= character #\Newline))
                                                 input :end start :from-end t)))
                       (if newline (1+ newline) 0)))
         (column (1+ (- start line-start))))
    (make-envelope-span
     :line (1+ (count #\Newline input :end start))
     :column column
     :end (+ column length))))

(defun %input-name-span (input name-span)
  "Return the start and end in INPUT of NAME-SPAN, the TEXT-SPAN of a command
name, or NIL when NAME-SPAN is a position in another text: a sourced file, a
command substitution or a function body is read from a string of its own, so
only a span into INPUT itself, the string the batch run reads, is one."
  (when (and name-span
             (eq (nshell.domain.parsing:text-span-text name-span) input))
    (values (nshell.domain.parsing:text-span-start name-span)
            (nshell.domain.parsing:text-span-end name-span))))

(defun %input-fix-range (input name-span) (nshell.presentation::diagnostic-input-fix-range input name-span))

(defun %full-screen-program-fixes (input program start end)
  "The fixes for the full-screen PROGRAM, (COMMAND ARGUMENTS NAME-SPAN), refused
in INPUT with its name written between START and END: INPUT with the name
replaced by the noninteractive form."
  (destructuring-bind (command arguments name-span) program
    (declare (ignore name-span))
    (multiple-value-bind (replacement why)
        (full-screen-program-replacement command arguments)
      (when replacement
        (list (make-envelope-fix
               :input (concatenate 'string (subseq input 0 start) replacement
                                   (subseq input end))
               :why why))))))

(defun %missing-command-fixes (input status start end)
  "Return the fixes diagnose/typo gives for the command name written between
START and END in INPUT that could not be found: INPUT with the name replaced
by a name the shell can run now, builtins, functions, aliases and PATH
included."
  (knowledge-base-fixes
   (nshell.feature.kb:diagnose-typo
    :input input :status status :command-start start :command-end end
    :known-commands (nshell.presentation::%repl-known-command-names))))

(defun %first-line (text)
  (let ((line (string-trim '(#\Space #\Tab #\Return)
                           (subseq text 0 (or (position #\Newline text)
                                              (length text))))))
    (and (plusp (length line)) line)))

(defun %condition-line (condition)
  "Return CONDITION's report on one line, or NIL when it is empty."
  (let* ((report (handler-case (princ-to-string condition)
                   (error () "")))
         (words (loop with start = 0
                      for space = (position-if #'%blank-p report :start start)
                      for word = (subseq report start space)
                      when (plusp (length word)) collect word
                      while space
                      do (setf start (1+ space)))))
    (and words (format nil "~{~A~^ ~}" words))))

(defun %blank-p (char)
  (member char '(#\Space #\Tab #\Newline #\Return)))

(defun %error-code-of (condition)
  "Return CONDITION's E_ code, E_INTERNAL when it carries a code the table
does not list as an error, or NIL when it carries none."
  (when (typep condition 'nshell.domain.error-codes:nshell-error-code-mixin)
    (let ((code (nshell.domain.error-codes:condition-error-code condition)))
      (if (member code (envelope-error-codes) :test #'equal)
          code
          "E_INTERNAL"))))

(defun %seconds-text (seconds)
  "SECONDS as a decimal: 120, 1.5."
  (if (integerp seconds)
      (format nil "~D" seconds)
      (string-right-trim "." (string-right-trim "0" (format nil "~,6F" seconds)))))

(defun %reader-message (condition code)
  "Return CONDITION's report without the place and the CODE a reader puts in
front of its reason; the envelope carries both on their own."
  (let ((line (and condition (%condition-line condition))))
    (dolist (prefix (list "): " (format nil "~A: " code)) line)
      (let ((found (and line
                        (or (string/= prefix "): ")
                            (search "syntax error [" line))
                        (search prefix line))))
        (when found
          (setf line (subseq line (+ found (length prefix)))))))))

(defun %reader-span (condition input)
  "Return the span of INPUT the reader error CONDITION is about, or NIL."
  (when (and (typep condition 'nshell.domain.parsing:sexp-reader-error)
             (null (nshell.domain.parsing:sexp-reader-error-source-path condition)))
    (destructuring-bind (&optional start end)
        (nshell.domain.parsing:sexp-reader-error-source-span condition)
      (when (and start end (<= 0 start end (length input)))
        (%input-span input start (- end start))))))

(defun %failure-fields (run input status stderr-text timeout) "Return the error code, the status to give ERROR-ENVELOPE, the message, the
span and the fixes of a run that did not end with status 0, or NIL when it
did."
  (let* ((condition (json-run-condition run))
         (code (%error-code-of condition))
         (missing (json-run-missing-command run))
         (refusal (car (json-run-gate-refusal run)))
         (full-screen (car (json-run-full-screen-program run)))
         (message (%first-line stderr-text)))
    (cond
      ((json-run-timed-out-p run)
       (values "E_TIMEOUT" nil (format nil "the run exceeded its ~A s deadline"
                                       (%seconds-text timeout))))
      ((json-run-input-wait-p run)
       (values "E_WAITING_FOR_INPUT" nil "a child requested terminal input"))
      ((json-run-alternate-screen-p run)
       (values "E_INTERACTIVE_PROGRAM" nil
               "a program switched the terminal to its alternate screen; the run was stopped"))
      (full-screen
       (destructuring-bind (command arguments name-span) full-screen
         (declare (ignore arguments))
         (multiple-value-bind (start end) (%input-name-span input name-span)
           (values "E_INTERACTIVE_PROGRAM" nil
                   (format nil "~A is a full-screen program; it was not started" command)
                   (and start (%input-span input start (- end start)))
                   (multiple-value-bind (start end) (%input-fix-range input name-span)
                     (and start
                          (%full-screen-program-fixes input full-screen start end)))))))
      ;; The input did not run as given once the AI gate refused part of it,
      ;; whatever the status of the commands after that part.
      (refusal (values refusal nil (cdr (json-run-gate-refusal run))))
      ((and (typep condition 'nshell.domain.parsing:mid-word-bar-error)
            (null (nshell.domain.parsing:sexp-reader-error-source-path condition)))
       (let* ((map (nshell.domain.parsing:sexp-reader-error-source-map condition))
              (span (nshell.domain.parsing:source-map-span
                     map (nshell.domain.parsing:sexp-reader-error-source-span condition)))
              (start (first span))
              (end (second span)))
         (values code nil (%condition-line condition)
                 (and start end (%input-span input start (- end start)))
                 (mapcar (lambda (fix) (make-envelope-fix :input (nshell.domain.diagnostics:diagnostic-fix-input fix) :why (nshell.domain.diagnostics:diagnostic-fix-why fix) :rule (nshell.domain.diagnostics:diagnostic-fix-rule fix))) (nshell.presentation::condition-diagnostic-fixes condition input)))))
      ((equal code "E_PARSE")
       (values code nil (or (%reader-message condition code)
                            "the input could not be parsed")
               (%reader-span condition input)))
      ((and code (string/= code "E_COMMAND_FAILED"))
       (let* ((span (cond
                      ((and (member code '("E_REDIRECT_TARGET" "E_VALUE_POSITION" "E_ARG_TYPE") :test #'string=)
                            (typep condition 'nshell.application:sexp-evaluation-syntax-error)
                            (null (nshell.application:sexp-evaluation-syntax-error-source-path condition)))
                       (nshell.application:sexp-evaluation-syntax-error-source-span condition))
                      ((and (typep condition 'nshell.application:lisp-evaluation-error)
                            (null (nshell.application:lisp-evaluation-error-source-path condition)))
                       (nshell.application:lisp-evaluation-error-source-span condition))))
              (start (first span))
              (end (second span)))
         (values code nil (or (%reader-message condition code) message)
                 (if (and start end)
                     (%input-span input start (- end start))
                     (%reader-span condition input))
                 (mapcar (lambda (fix) (make-envelope-fix :input (nshell.domain.diagnostics:diagnostic-fix-input fix) :why (nshell.domain.diagnostics:diagnostic-fix-why fix) :rule (nshell.domain.diagnostics:diagnostic-fix-rule fix))) (nshell.presentation::condition-diagnostic-fixes condition input)))))
      ((and condition (not code))
       (values (if (json-run-user-code-p run) "E_LISP_ERROR" "E_INTERNAL")
               nil
               (or (%condition-line condition) message)))
      ((eql status 0) nil)
      ((and (eql status 127) missing)
       (destructuring-bind (command name-span) missing
         (multiple-value-bind (start end) (%input-name-span input name-span)
           (values "E_COMMAND_NOT_FOUND" nil
                   (format nil "~A: command not found" command)
                   (and start (%input-span input start (- end start)))
                   (multiple-value-bind (start end) (%input-fix-range input name-span)
                     (and start
                          (%missing-command-fixes input status start end)))))))
      ((eql status 126) (values "E_PERMISSION" nil message))
      ((eql status 130) (values "E_INTERRUPTED" nil message))
      (t
       (values "E_COMMAND_FAILED" status
               (or message (format nil "the command exited with status ~D" status)))))))
(defun %failure (run input status stderr-text timeout)
  (multiple-value-bind (code code-status message span fixes)
      (%failure-fields run input status stderr-text timeout)
    (values (when code
              (nshell.domain.diagnostics:make-error-diagnostic
               :code code :message message
               :span (when span
                       (let ((line-start (loop with position = 0
                                               repeat (1- (envelope-span-line span))
                                               do (setf position (1+ (position #\Newline input :start position)))
                                               finally (return position))))
                         (list (+ line-start (1- (envelope-span-column span)))
                               (- (envelope-span-end span) (envelope-span-column span)))))
               :fixes (mapcar (lambda (fix)
                                (nshell.domain.diagnostics:make-diagnostic-fix
                                 :input (envelope-fix-input fix) :why (envelope-fix-why fix)
                                 :rule (envelope-fix-rule fix))) fixes)))
            code-status)))

(defun %store-full-output (stdout stderr out-text err-text &key session (seq 1))
  "Save the cleaned full text of each cut output as the files of run SEQ in
SESSION, a new output session by default, set its PATH, and return the
session, or NIL when nothing could be saved."
  (let* ((new-p (null session))
         ;; A kept session's directory may have been pruned meanwhile.
         (session (if new-p
                      (ignore-errors (open-output-session))
                      (reopen-output-session session)))
         (saved nil))
    (when session
      (flet ((save (output raw name)
               (when (envelope-output-truncated output)
                 (let ((path (output-session-write session name
                                                   (clean-output-text raw))))
                   (when path
                     (setf (envelope-output-path output) path
                           saved t))))))
        (save stdout out-text (format nil "~D.txt" seq))
        (save stderr err-text (format nil "~D.stderr.txt" seq)))
      (cond (saved (ignore-errors (prune-output-sessions :except session)))
            (new-p
             (ignore-errors
              (sb-posix:rmdir (string-right-trim "/" (output-session-directory session)))))))
    (and saved session)))

(defun %refusal-envelope (verdict effects duration-ms &key session seq)
  "The envelope of input refused at the Enter step: :BLOCK is never run, and
:CONFIRM needs an approval no one gave."
  (destructuring-bind (level . reasons) verdict
    (error-envelope (if (eq level :block) "E_BLOCKED_BY_POLICY" "E_NEEDS_APPROVAL")
                    :message (format nil "~A: ~A"
                                     (if (eq level :block)
                                         "blocked by policy"
                                         "approval required")
                                     (if (equal "classify/unknown-command" (car (first reasons)))
                                         "not a command known to be read-only"
                                         (cdr (first reasons))))
                    :duration-ms duration-ms
                    :stdout (output-from-text "")
                    :stderr (output-from-text "")
                    :effects effects
                    :safety (%envelope-safety-of verdict)
                    :state (%state)
                    :session session :seq seq)))

(defun %valid-json-timeout-p (timeout)
  (and (nshell.infrastructure.acl::timeout-seconds-p timeout)
       (plusp timeout)))

(defun run-json-command (input &key (timeout +json-default-timeout-seconds+)
                                    private environment-agent-p errexit-p
                                    script-args approved-verdict preapproved-p (reset-state-p t)
                                    session output-session (seq 1)
                                    (lang :nshell)
                                    (max-output-bytes +default-max-output-bytes+)
                                    tail-lines (check-sh-p t))
  "Run INPUT once as `nshell --command INPUT` does and return the envelope as
one line of JSON, the exit status, the envelope, and whether the run's worker
outlived the deadline and may still be running.

TIMEOUT is the whole-run deadline in seconds. PRIVATE keeps cut output from
being saved. ENVIRONMENT-AGENT-P (NSHELL_AGENT=1) refuses forms that are not
:safe instead of only reporting their safety level; APPROVED-VERDICT is the
verdict a person approved INPUT under, and when INPUT still classifies exactly
so only :block is refused. PREAPPROVED-P extends that approval to the
substitutions and functions INPUT runs, as --approve confirm does; a person who
approved one input approved what it showed. ERREXIT-P stops at the first
failing command, as -e does.

The --mcp server runs every call in one session: RESET-STATE-P false keeps
the shell state of the previous run instead of starting from a fresh batch
state, SESSION is the session id every envelope then carries with SEQ, and
OUTPUT-SESSION, when not NIL, is where cut output is saved as the files of
run SEQ.

CHECK-SH-P refuses nshell input that sh reads differently.
LANG :SH runs INPUT as a bash or sh script (see sh-run.lisp).
MAX-OUTPUT-BYTES and TAIL-LINES bound the text the envelope shows of each
stream."
  (check-type input string)
  (check-type lang (member :nshell :sh))
  (unless (%valid-json-timeout-p timeout)
    (error "The --json timeout must be a positive number of seconds, not ~S."
           timeout))
  (let ((start (get-internal-real-time))
        ;; Bound, not assigned: the batch state below sets the last two for
        ;; this run only, and a caller in the same image keeps its own.
        (nshell.presentation:*noninteractive-batch-p* t)
        (nshell.infrastructure.acl:*detach-child-standard-input* nil)
        (nshell.infrastructure.terminal:*terminal-color-depth* nil)
        ;; A builtin such as read must not wait on the caller's stdin either.
        (*standard-input* (make-string-input-stream "")))
    ;; The classifier resolves names in the batch shell state the run uses.
    (if reset-state-p
        (nshell.presentation::%initialize-batch-state)
        ;; The kept state is a batch state already; only the two settings
        ;; bound above for this run are set as %initialize-batch-state sets them.
        (setf nshell.infrastructure.acl:*detach-child-standard-input* t
              nshell.infrastructure.terminal:*terminal-color-depth* :none))
    (when (and check-sh-p (eq lang :nshell))
      (let ((refusal (sh-construct-envelope input (%elapsed-ms start)
                                            :session session :seq (and session seq))))
        (when refusal
          (return-from run-json-command
            (values (envelope-to-json refusal) (envelope-status refusal) refusal)))))
    (multiple-value-bind (verdict readable-p)
        (if (eq lang :sh)
            (values (classify-sh-input input) t)
            (%classify-input input))
      ;; Judged before the run, as the verdict is: the run may change what
      ;; the names resolve to.
      (let* ((level (first verdict))
            (effects (and (eq lang :nshell) readable-p (%input-effects input)))
            ;; Approval holds only for the verdict the person saw.
            (approved-p (and approved-verdict (equal approved-verdict verdict))))
        (when (and environment-agent-p readable-p
                   (member level (if approved-p '(:block) '(:confirm :block))))
          (let ((envelope (%refusal-envelope verdict effects (%elapsed-ms start)
                                             :session session :seq (and session seq))))
            (when (and check-sh-p (eq lang :nshell)
                       (equal "classify/unparsable" (car (second verdict)))
                       (eq :bare-line
                           (nshell.domain.parsing:submission-reader-context input)))
              (setf (envelope-error-fixes (envelope-error envelope))
                    (list (sh-language-fix input))))
            (return-from run-json-command
              (values (envelope-to-json envelope) (envelope-status envelope)
                      envelope))))
        (let ((script nil))
          ;; Whatever ends this, a signal included, leaves no script behind.
          (unwind-protect
        (let* ((state-warning nil)
               (out (make-string-output-stream))
               (err (make-string-output-stream))
               ;; A server session's background jobs write to this run's seq
               ;; files after the foreground output is saved; --serve and --mcp
               ;; must never inherit the protocol's standard output.
               (background-stdout
                 (and session
                      (make-background-output-sink
                       output-session (format nil "~D.txt" seq))))
               (background-stderr
                 (and session
                      (make-background-output-sink
                       output-session (format nil "~D.stderr.txt" seq))))
               (run (let ((nshell.application::*background-job-output-stream*
                            background-stdout)
                          (nshell.application::*background-job-error-output-stream*
                            background-stderr))
                      (when (eq lang :sh)
                        (sb-sys:without-interrupts
                          (setf script (open-sh-script input))))
                      (%run-batch-with-deadline
                       (if script (sh-script-command script script-args) input)
                       timeout
                       (and environment-agent-p
                            (cond ((not approved-p) :safe)
                                  (preapproved-p :confirm-nested)
                                  (t :confirm)))
                       errexit-p (and (not script) script-args) out err
                       reset-state-p)))
               ;; A worker that survived the deadline may still write them.
               (out-text (if (json-run-worker-alive-p run)
                             ""
                             (get-output-stream-string out)))
               (err-text (cond ((json-run-worker-alive-p run) "")
                               (script (sh-script-clean-text
                                        script (get-output-stream-string err)))
                               (t (get-output-stream-string err))))
               (held-output-p (and script (json-run-timed-out-p run)
                                   (sh-background-p input)))
               (status (or (json-run-status run) 1))
               (stdout (envelope-output-for-text out-text :max-bytes max-output-bytes
                                                          :last-lines tail-lines))
               (stderr (envelope-output-for-text err-text :max-bytes max-output-bytes
                                                          :last-lines tail-lines))
               (saved (and (not private)
                           (or (envelope-output-truncated stdout)
                               (envelope-output-truncated stderr))
                           (or (not session) output-session)
                           (%store-full-output stdout stderr out-text err-text
                                               :session output-session :seq seq))))
          (when script
            ;; A stopped shell's EXIT trap may still write a state the script
            ;; never meant to end in.
            (unless (or (json-run-timed-out-p run) (json-run-input-wait-p run)
                        (json-run-alternate-screen-p run))
              (let ((warning (import-sh-state script)))
                ;; A single run has no next run that would miss the state.
                (unless reset-state-p (setf state-warning warning)))))
          (let ((directory (%session-directory)))
            (when (and (ensure-working-directory) (not reset-state-p))
              (setf state-warning
                    (make-envelope-warning
                     :code "W_SESSION_STATE"
                     :message (format nil "the working directory ~A no longer exists; the session is now in ~A"
                                      directory (%current-directory))))))
          (when background-stdout
            (finalize-background-output-sink background-stdout))
          (when background-stderr
            (finalize-background-output-sink background-stderr))
          (let* ((parts (list :duration-ms (%elapsed-ms start)
                              :stdout stdout
                              :stderr stderr
                              :warnings (append (nreverse (car (json-run-warnings run)))
                                                (and state-warning (list state-warning)))
                              :effects effects
                              :safety (%envelope-safety-of verdict)
                              :state (%state)
                              :session (or session (and saved (output-session-id saved)))
                              :seq (cond (session seq) (saved 1))))
                 (envelope
                   (multiple-value-bind (diagnostic code-status)
    (%failure run input status (clean-output-text err-text) timeout)
  (if diagnostic
      (let ((span (nshell.domain.diagnostics:error-diagnostic-span diagnostic)))
        (apply (function error-envelope)
               (nshell.domain.diagnostics:error-diagnostic-code diagnostic)
               :status code-status
               :message (if held-output-p
                            (format nil "~A; a background process keeps the run waiting while it holds the output, so start it with >FILE 2>&1 &"
                                    (nshell.domain.diagnostics:error-diagnostic-message diagnostic))
                            (nshell.domain.diagnostics:error-diagnostic-message diagnostic))
               :span (when span (%input-span input (first span) (second span)))
               :fixes (append
                       (mapcar (lambda (fix)
                                 (make-envelope-fix
                                  :input (nshell.domain.diagnostics:diagnostic-fix-input fix)
                                  :why (nshell.domain.diagnostics:diagnostic-fix-why fix)
                                  :rule (nshell.domain.diagnostics:diagnostic-fix-rule fix)))
                               (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))
                       (when (and (eq lang :nshell)
                                  (member (nshell.domain.diagnostics:error-diagnostic-code
                                           diagnostic)
                                          '("E_PARSE" "E_UNSUPPORTED_SYNTAX") :test #'string=)
                                  (eq :bare-line
                                      (nshell.domain.parsing:submission-reader-context input)))
                         (list (sh-language-fix input))))
               parts))
      (apply (function result-envelope) :status 0 parts)))))
            (values (envelope-to-json envelope) (envelope-status envelope)
                    envelope (json-run-worker-alive-p run))))
            (when script (close-sh-script script))))))))
