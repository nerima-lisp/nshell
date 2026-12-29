(in-package #:nshell.feature.machine)

;;; Session state and method dispatch shared by the machine servers (--mcp and
;;; --serve).  Both speak different wire protocols over the same methods and
;;; keep the same shell state, history, output store and seq numbering.

(defstruct (machine-session
             (:constructor %make-machine-session
                 (&key session-id output-session (server-name "machine")
                       approval-function
                       (approval-ledger (make-approval-ledger))
                       human-attached-p preapproved-p)))
  session-id
  ;; The output store session cut output is saved in, or NIL when the store
  ;; could not be created safely.
  output-session
  server-name
  ;; Called with INPUT and its VERDICT when INPUT classifies :confirm; returns
  ;; :approved or NIL.  NIL means no one can approve here.
  approval-function
  ;; The ids issued to the person attached to this session (ux/U7).
  approval-ledger
  ;; A function of no arguments, true while a person is attached to the shared
  ;; session and sees its approval requests; NIL when none can be.  The
  ;; attached person comes before APPROVAL-FUNCTION.
  human-attached-p
  ;; True when the person who started the server approved every :confirm run
  ;; with --approve confirm.  No request can set it.
  (preapproved-p nil)
  ;; True once a run's worker outlived its deadline.
  (poisoned-p nil)
  ;; The working directory that was deleted, until a run has been told.
  (lost-directory nil)
  (seq 0)
  ;; (SEQ INPUT STATUS) of every run call, newest first.
  (history '())
  (last-status nil))

(define-condition %machine-invalid-arguments (error)
  ((message :initarg :message :reader %machine-invalid-arguments-message))
  (:report (lambda (condition stream)
             (write-string (%machine-invalid-arguments-message condition) stream))))

(defun %machine-argument (arguments name type &optional required-p)
  "Return argument NAME of ARGUMENTS, checked to be of TYPE (:string,
:integer or :number), or NIL when it is absent and not REQUIRED-P."
  (let ((entry (mcp-field-entry arguments name)))
    (cond ((null entry)
           (when required-p
             (error '%machine-invalid-arguments
                    :message (format nil "~A is required" name)))
           nil)
          ((ecase type
             (:string (stringp (cdr entry)))
             (:integer (integerp (cdr entry)))
             (:number (realp (cdr entry))))
           (cdr entry))
          (t (error '%machine-invalid-arguments
                    :message (format nil "~A must be ~A" name
                                     (ecase type
                                       (:string "a string")
                                       (:integer "an integer")
                                       (:number "a number"))))))))

(defun %machine-fallback-session-id ()
  "A session id for a server whose output store could not be created: cut
output is then not saved, and read_output finds nothing under it."
  (let ((state (make-random-state t))
        (alphabet "abcdefghijklmnopqrstuvwxyz0123456789"))
    (format nil "s_~{~C~}"
            (loop repeat 6 collect (char alphabet (random (length alphabet) state))))))

(defun %machine-report-unsaved-output (session seq envelope)
  "Say on stderr when run SEQ cut an output the session could not save, which
the envelope shows only by the missing path."
  (dolist (output (list (envelope-stdout envelope) (envelope-stderr envelope)))
    (when (and (envelope-output-truncated output) (null (envelope-output-path output)))
      (format *error-output* "nshell --~A: the full output of run ~D could not be saved~%"
              (machine-session-server-name session) seq)
      (finish-output *error-output*)
      (return))))

(defun %machine-approval-outcome (session input verdict cwd id)
  "Decide how the :confirm INPUT is approved.  Return :APPROVED, or
(:ISSUED id expires-in) for a new id the attached person will answer,
(:PENDING id expires-in) when ID is still waiting for that person, (:DENIED)
when they declined ID, :DECLINED when the client's user was asked and did not
approve, or NIL when no one can approve.  ID is the id the
caller repeated the run with, or NIL."
  (let ((ledger (machine-session-approval-ledger session))
        (session-id (machine-session-session-id session))
        (attached (machine-session-human-attached-p session))
        (function (machine-session-approval-function session)))
    (multiple-value-bind (redeemed remaining)
        (if id
            (approval-redeem ledger id :session session-id :input input :cwd cwd)
            :none)
      (case redeemed
        (:ok :approved)
        (:pending (list :pending id remaining))
        (:denied (list :denied))
        (t
         (cond
           ((machine-session-preapproved-p session) :approved)
           ((and attached (funcall attached))
            (multiple-value-bind (new expires-in)
                (approval-issue ledger :session session-id :input input :cwd cwd)
              (list :issued new expires-in)))
           (function (funcall function input verdict))
           (t nil)))))))

(defun %machine-annotate-refusal (envelope outcome)
  "Say in the E_NEEDS_APPROVAL ENVELOPE what OUTCOME of the approval decided."
  (let ((error (envelope-error envelope)))
    (when (and error (string= "E_NEEDS_APPROVAL" (envelope-error-code error)))
      (ecase (first outcome)
        ((:issued :pending)
         (setf (envelope-approval envelope)
               (make-envelope-approval :id (second outcome)
                                       :expires-in-s (third outcome))))
        (:denied
         (setf (envelope-error-message error)
               "approval declined by the person at the session"))))))

(defun %machine-lang-argument (arguments)
  (let ((lang (or (%machine-argument arguments "lang" :string) "nshell")))
    (cond ((string= lang "nshell") :nshell)
          ((string= lang "sh") :sh)
          (t (error '%machine-invalid-arguments
                    :message "lang must be \"nshell\" or \"sh\"")))))

(defun %machine-bounded-argument (arguments name minimum maximum)
  (let ((value (%machine-argument arguments name :integer)))
    (when (and value (not (<= minimum value maximum)))
      (error '%machine-invalid-arguments
             :message (format nil "~A must be from ~D to ~D" name minimum maximum)))
    value))

(defun %machine-explain-refusal (session envelope asked-p)
  "Say in a refusal who can allow such input, and how.  ASKED-P is true when a
person was asked and did not approve."
  (let ((failure (envelope-error envelope)))
    (when (and failure
               (string= "E_NEEDS_APPROVAL" (envelope-error-code failure))
               (null (envelope-approval envelope))
               (not (machine-session-human-attached-p session)))
      (setf (envelope-error-message failure)
            (format nil "~A; ~:[no one approved it. Only the person who starts this server can allow such input, with --approve confirm~;the person asked did not approve it~]"
                    (envelope-error-message failure) asked-p)))))

(defun explain-sh-input (input cwd)
  "Return the explain envelope of the sh script INPUT, which is not run."
  (result-envelope :duration-ms 0
                   :stdout (output-from-text "")
                   :stderr (output-from-text "")
                   :safety (%envelope-safety-of (classify-sh-input input))
                   :state (make-envelope-state :cwd cwd)))

(defun %machine-run (session arguments)
  (let ((lang (%machine-lang-argument arguments))
        (max-output-bytes (or (%machine-bounded-argument
                               arguments "max_output_bytes" 1 +maximum-max-output-bytes+)
                              +default-max-output-bytes+))
        (tail-lines (%machine-bounded-argument
                     arguments "tail_lines" 1 +maximum-tail-lines+))
        (input (%machine-argument arguments "input" :string t))
        (timeout (or (%machine-argument arguments "timeout" :number)
                     +json-default-timeout-seconds+))
        (approval-id (%machine-argument arguments "approval" :string)))
    (unless (%valid-json-timeout-p timeout)
      (error '%machine-invalid-arguments
             :message "timeout must be a positive number of seconds"))
    (when (and (eq lang :sh) (machine-session-human-attached-p session))
      (return-from %machine-run
        (method-error-envelope "E_NOT_IMPLEMENTED"
                               "lang \"sh\" is not available in a person's attached session"
                               (%current-directory))))
    ;; exit in an earlier run ends that run only.
    (setf nshell.presentation::*running* t)
    (multiple-value-bind (verdict readable-p)
        (if (eq lang :sh)
            (values (classify-sh-input input) t)
            (%classify-input input))
      (let* ((outcome (and readable-p
                           (or (eq lang :sh)
                               (machine-session-human-attached-p session)
                               (not (sh-only-construct input (%sh-word-defined-p))))
                           (eq (first verdict) :confirm)
                           (%machine-approval-outcome
                            session input verdict (%current-directory) approval-id)))
             (answer (and (eq outcome :approved) :approved)))
        (let ((seq (incf (machine-session-seq session))))
          (multiple-value-bind (json status envelope worker-alive-p)
              (run-json-command input :timeout timeout
                                      :lang lang
                                      ;; An attached session has no sh to offer.
                                      :check-sh-p (not (machine-session-human-attached-p session))
                                      :max-output-bytes max-output-bytes
                                      :tail-lines tail-lines
                                      :environment-agent-p t
                                      ;; run-json-command classifies again and
                                      ;; refuses a verdict other than this one.
                                      :approved-verdict (and (eq answer :approved) verdict)
                                      :preapproved-p (machine-session-preapproved-p session)
                                      :reset-state-p nil
                                      :session (machine-session-session-id session)
                                      :output-session (machine-session-output-session session)
                                      :seq seq)
            (declare (ignore json))
            (when (consp outcome)
              (%machine-annotate-refusal envelope outcome))
            (%machine-explain-refusal session envelope (eq outcome :declined))
            (when worker-alive-p
              (setf (machine-session-poisoned-p session) t))
            (when (machine-session-output-session session)
              (%machine-report-unsaved-output session seq envelope))
            (push (list seq input status) (machine-session-history session))
            (setf (machine-session-last-status session) status)
            envelope))))))

(defun %machine-method-envelope (session name arguments)
  "Return the envelope method NAME answers with for ARGUMENTS, a parsed object."
  (let* ((directory (%session-directory))
         (cwd (progn (when (ensure-working-directory)
                       (setf (machine-session-lost-directory session) directory))
                     (%current-directory))))
    (handler-case
        (progn
          (unless (mcp-object-p arguments)
            (error '%machine-invalid-arguments :message "arguments must be an object"))
          (when (and (machine-session-poisoned-p session)
                     (member name '("run" "explain" "complete" "state") :test #'string=))
            (return-from %machine-method-envelope
              (method-error-envelope
               "E_INTERNAL"
               "a previous run could not be stopped at its deadline and may still change the shell state; start a new server"
               cwd)))
          ;; A relative name in the input was meant for the lost directory.
          (when (and (machine-session-lost-directory session) (string= name "run"))
            (return-from %machine-method-envelope
              (method-error-envelope
               "E_PROTOCOL"
               (format nil "the working directory ~A no longer exists; nothing was run, and the session is now in ~A"
                       (shiftf (machine-session-lost-directory session) nil) cwd)
               cwd)))
          (cond
            ((string= name "initialize")
             (initialize-envelope :cwd cwd
                                  :session-id (machine-session-session-id session)
                                  :preapproved-p (machine-session-preapproved-p session)
                                  :sh-path (unless (machine-session-human-attached-p session)
                                             (sh-interpreter))))
            ((string= name "run") (%machine-run session arguments))
            ((string= name "explain")
             (let ((input (%machine-argument arguments "input" :string t)))
               (if (eq :sh (%machine-lang-argument arguments))
                   (explain-sh-input input cwd)
                   (explain-input (nshell.presentation::%make-repl-shell-context)
                                  input :cwd cwd))))
            ((string= name "complete")
             (complete-envelope (nshell.presentation::%make-repl-shell-context)
                                (%machine-argument arguments "input" :string t)
                                :cursor (%machine-argument arguments "cursor" :integer)
                                :cwd cwd))
            ((string= name "state")
             (state-envelope :cwd cwd
                             :session-id (machine-session-session-id session)
                             :seq (machine-session-seq session)
                             :last-status (machine-session-last-status session)))
            ((string= name "history")
             (history-envelope (machine-session-history session)
                               :query (%machine-argument arguments "query" :string)
                               :limit (%machine-argument arguments "limit" :integer)
                               :cwd cwd))
            ((string= name "help")
             (help-envelope :topic (%machine-argument arguments "topic" :string) :cwd cwd))
            ((string= name "query")
             (query-envelope (nshell.presentation::%make-repl-shell-context)
                             (%machine-argument arguments "query" :string t)
                             :limit (%machine-argument arguments "limit" :integer)
                             :cwd cwd))
            ((string= name "read_output")
             (read-output-envelope
              :id (%machine-argument arguments "id" :string t)
              :seq (or (%machine-argument arguments "seq" :integer) 1)
              :stream (or (%machine-argument arguments "stream" :string) "stdout")
              :offset (or (%machine-argument arguments "offset" :integer) 0)
              :limit (or (%machine-argument arguments "limit" :integer)
                         +default-max-output-bytes+)
              :cwd cwd))
            ((string= name "policy") (policy-envelope :cwd cwd))
            (t (method-error-envelope
                "E_PROTOCOL" (format nil "unknown method ~A" name) cwd))))
      (%machine-invalid-arguments (condition)
        (method-error-envelope "E_PROTOCOL" (%machine-invalid-arguments-message condition)
                               cwd)))))
