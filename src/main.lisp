(in-package #:nshell)

(defun tty-p ()
  "Return T if standard input is a terminal (interactive mode)."
  (nshell.infrastructure.terminal:interactive-terminal-p))

(defun %flag-argument-p (argument)
  "Return T when ARGUMENT looks like an option flag (starts with a dash)."
  (nshell.feature.command-line:flag-argument-p argument))

(defun %build-cli-app ()
  "Build the cl-cli specification at the executable composition root.

The command-line feature owns shell policy and presentation.  The executable
owns the concrete parser because this is the only caller that needs cl-cli's
result representation."
  (cl-cli:make-app
   :name "nshell"
   :summary "fish-inspired shell in Common Lisp"
   :auto-help nil
   :global-options
   (list
    (cl-cli:make-option :key :show-help :name "help" :short #\h :kind :flag
                        :description "Show usage and exit.")
    (cl-cli:make-option :key :show-version :name "version" :short #\V :kind :flag
                        :description "Show version and exit.")
    (cl-cli:make-option :key :mcp :name "mcp" :kind :flag
                        :description "Run the stdio MCP server.")
    (cl-cli:make-option :key :serve :name "serve" :kind :flag
                        :description "Run the JSON Lines machine server.")
    (cl-cli:make-option :key :attach :name "attach" :kind :optional-value
                        :description
                        "With --serve or --mcp, join the interactive session at PATH or ID.")
    (cl-cli:make-option :key :approve :name "approve" :kind :value
                        :description
                        "With --serve or --mcp, run input of LEVEL confirm without asking.")
    (cl-cli:make-option :key :interactive :name "interactive" :short #\i :kind :flag
                        :description "Force the interactive line editor.")
    (cl-cli:make-option :key :errexit :name "errexit" :short #\e :kind :flag
                        :description "Exit after a command failure.")
    (cl-cli:make-option :key :login :name "login" :short #\l :kind :flag
                        :description "Load the login environment.")
    (cl-cli:make-option :key :safe :name "safe" :kind :flag
                        :description
                        "Start without user configuration, AI, or function autoloading.")
    (cl-cli:make-option :key :no-config :name "no-config" :kind :flag
                        :description "Do not load the interactive startup file.")
    (cl-cli:make-option :key :config :name "config" :kind :value
                        :description "Load PATH instead of the XDG nshell/init.lisp default.")
    (cl-cli:make-option :key :no-history :name "no-history" :kind :flag
                        :description "Disable history reads and writes; private mode still suppresses assistant state.")
    (cl-cli:make-option :key :private :name "private" :kind :flag
                        :description
                        "Read history without saving this session's commands.")
    (cl-cli:make-option :key :text :name "text" :kind :flag
                        :description
                        "With --command or -c, print the result as short text for an AI reader.")
    (cl-cli:make-option :key :json :name "json" :kind :flag
                        :description
                        "With --command, print one JSON response envelope.")
    (cl-cli:make-option :key :timeout :name "timeout" :kind :value
                        :description
                        "With --json, the whole run's deadline in seconds.")
    (cl-cli:make-option :key :tail-lines :name "tail-lines" :kind :value
                        :description
                        "With --json or --text, show the last N lines of each stream.")
    (cl-cli:make-option :key :max-output-bytes :name "max-output-bytes" :kind :value
                        :description
                        "With --json or --text, show at most N bytes of each stream.")
    (cl-cli:make-option :key :shell-command :name "shell-command" :short #\c
                        :kind :value :stop-parsing-p t
                        :description "Run COMMAND with /bin/sh; with --text or --json, with bash.")
    (cl-cli:make-option :key :command :name "command" :kind :value
                        :stop-parsing-p t
                        :description
                        "Execute COMMAND once in nshell; ARGS become $argv."))
   :positionals
   ;; The same rest positional carries command arguments or a script path and
   ;; its arguments. A leading non-flag script is handled before parsing so
   ;; script arguments that look like options remain literal.
   (list (cl-cli:make-positional :key :command-args :rest-p t))))

(defun %current-process-arguments ()
  "Return the command-line arguments of the current process."
  (rest (cl-cli:current-process-argv)))

(defun %parse-cli-arguments (arguments)
  "Parse ARGUMENTS and return the invocation plus a usage-error flag.

The combined login command spelling expands only its flag token; COMMAND and
the remaining argv elements pass unchanged to the parser. The second value is
true when cl-cli rejected the arguments as a usage error; the third is then the
reason."
  (let ((normalized-arguments
          (if (and (stringp (first arguments))
                   (string= (first arguments) "-ilc"))
              (append '("-i" "-l" "-c") (rest arguments))
              arguments)))
    (handler-case
        (values (cl-cli:parse-argv
                 (%build-cli-app)
                 (cons "nshell" normalized-arguments))
                nil)
      (cl-cli:cli-usage-error (condition)
        (values nil t (princ-to-string condition))))))

(defun %nearest-name (name candidates)
  "Return the one of CANDIDATES a typing slip or two away from NAME, or NIL."
  (loop with best = nil
        with best-distance = (min 3 (max 1 (floor (length name) 2)))
        for candidate in candidates
        for distance = (nshell.feature.kb::edit-distance name candidate)
        when (< distance best-distance)
          do (setf best candidate best-distance distance)
        finally (return best)))

(defun %option-name-p (name)
  "True when --NAME is an option."
  (loop for option in (cl-cli:app-global-options (%build-cli-app))
          thereis (member name (cl-cli:option-names option)
                          :key (lambda (spelling) (string-left-trim "-" spelling))
                          :test #'string=)))

(defun %exit-on-signal (signal info context)
  "End nshell with the status sh gives a signal, running the pending cleanups,
which a second signal does not cut short."
  (declare (ignore info context))
  (dolist (other (list sb-unix:sighup sb-unix:sigint sb-unix:sigterm))
    (sb-sys:enable-interrupt other :ignore))
  (sb-ext:exit :code (+ 128 signal) :timeout 2))

(defun %signal-ignored-p (signal)
  "True when SIGNAL is ignored, as nohup has SIGHUP ignored."
  (sb-alien:with-alien ((action (array sb-alien:unsigned-long 32)))
    (and (zerop (sb-alien:alien-funcall
                 (sb-alien:extern-alien "sigaction"
                                        (function sb-alien:int sb-alien:int
                                                  sb-sys:system-area-pointer
                                                  sb-sys:system-area-pointer))
                 signal (sb-sys:int-sap 0) (sb-alien:alien-sap action)))
         ;; The handler is the first field; SIG_IGN is 1.
         (= 1 (sb-alien:deref action 0)))))

(defun %exit-on-signals ()
  "Make a signal that ends a machine run or server remove what the run made and
report failure, as SBCL ends with status 0 on SIGTERM."
  (dolist (signal (list sb-unix:sighup sb-unix:sigint sb-unix:sigterm))
    (unless (and (= signal sb-unix:sighup) (%signal-ignored-p signal))
      (sb-sys:enable-interrupt signal #'%exit-on-signal))))

(defun %print-usage (&optional (stream *standard-output*))
  (nshell.feature.command-line:print-usage stream))

(defun %print-version (&optional (stream *standard-output*))
  (nshell.feature.command-line:print-version stream))

(defun %fatal-error (error)
  (format *error-output* "Fatal error: ~a~%" error)
  1)

(defun %safe-mode-requested-p (safe-flag-p)
  "Return true when --safe was given or NSHELL_SAFE enables safe mode.

NSHELL_SAFE follows the boolean convention of NSHELL_HISTORY_PRIVATE: unset,
empty, 0, false, and no (case-insensitive) leave safe mode off. The flag has
no negative form, so --safe wins over any NSHELL_SAFE value."
  (or safe-flag-p
      (let ((value (host-kit:getenv "NSHELL_SAFE")))
        (and value
             (not (member value
                          (list "" "0" "false" "no")
                          :test (function string-equal)))))))

(defun %establish-safe-mode (safe-flag-p)
  "Set the process-wide NSHELL.APPLICATION:*SAFE-MODE-P* from SAFE-FLAG-P and
NSHELL_SAFE, and return it.

MAIN's dispatch calls this once, before any entry point builds a session or
starts a thread. The value is assigned, never bound, so pipeline worker threads
read the same value as the thread that started them."
  (setf nshell.application:*safe-mode-p*
        (not (null (%safe-mode-requested-p safe-flag-p)))))

;;; The shared session (ux/U7): an AI attaches to this interactive shell over a
;;; user-only socket.  Its requests run from the REPL's key wait, and the
;;; session's approval panel takes Enter, Tab and Esc while the input is empty.

(defun %write-terminal-text (text)
  "Write TEXT below the prompt with CRLF line ends, as the raw terminal needs."
  (let ((out *standard-output*))
    (write-char #\Return out)
    (write-char #\Newline out)
    (loop for character across text
          do (when (char= character #\Newline) (write-char #\Return out))
             (write-char character out))
    (finish-output out)))

(defun %shared-session-output (action)
  "Call ACTION with a string stream; print what it wrote and return true then."
  (let ((text (with-output-to-string (display) (funcall action display))))
    (when (plusp (length text))
      (%write-terminal-text text)
      t)))

(defun %start-shared-session ()
  "Start the shared session and export its socket path to child processes;
return NIL when the socket cannot be created safely."
  (handler-case
      (let ((session (nshell.feature.machine:shared-session-start
                      :session-id (nshell.feature.machine::%machine-fallback-session-id)
                      :path #'nshell.feature.machine:session-socket-path)))
        (sb-posix:setenv "NSHELL_SESSION_SOCKET"
                         (nshell.feature.machine:shared-session-path session) 1)
        session)
    (error () nil)))

(defun %call-with-shared-session (thunk)
  (let ((session (%start-shared-session)))
    (if (null session)
        (funcall thunk)
        (unwind-protect
             (let ((nshell.presentation::*shared-session-hook*
                     (lambda ()
                       ;; An open AI panel keeps the screen; requests wait for it.
                       (unless (and nshell.presentation::*input-state*
                                    (member (nshell.presentation:input-state-mode
                                             nshell.presentation::*input-state*)
                                            '(:ai-panel :ai-panel-details)))
                         (%shared-session-output
                          (lambda (display)
                            (nshell.feature.machine:shared-session-poll
                             session :display display))))))
                   (nshell.presentation::*shared-session-key-handler*
                     (lambda (event)
                       (let ((key (nshell.domain.input:key-event-type event)))
                         (and (member key '(:enter :escape :tab))
                              nshell.presentation::*input-state*
                              (zerop (length (nshell.presentation:input-state-buffer
                                              nshell.presentation::*input-state*)))
                              (%shared-session-output
                               (lambda (display)
                                 (nshell.feature.machine:shared-session-handle-key
                                  session key :display display))))))))
               (funcall thunk))
          (sb-posix:unsetenv "NSHELL_SESSION_SOCKET")
          (nshell.feature.machine:shared-session-stop session)))))

(defun %run-interactive (&rest arguments &key config-path load-config-p history-p private-p
                                              greeting-p)
  "Run the interactive entry point inside a shared session."
  (declare (ignore arguments))
  (%call-with-shared-session
   (lambda ()
     (%run-interactive-repl :config-path config-path :load-config-p load-config-p
                            :history-p history-p :private-p private-p
                            :greeting-p greeting-p))))

(defun %run-interactive-repl (&key config-path load-config-p history-p private-p greeting-p)
  "Run the interactive entry point while preserving the no-option call path."
  (if (and load-config-p
           (null config-path)
           history-p
           (not private-p)
           (not greeting-p))
      (nshell.presentation:run-repl)
      (if private-p
          (nshell.presentation:run-repl
           :load-config-p load-config-p
           :config-path config-path
           :history-p history-p
           :private-p t
           :greeting-p greeting-p)
          (nshell.presentation:run-repl
           :load-config-p load-config-p
           :config-path config-path
           :history-p history-p
           :greeting-p greeting-p))))

(defun %run-default-invocation (&key (interactive-p nil)
                                     (load-config-p t)
                                     config-path
                                     (history-p t)
                                     (private-p nil)
                                     (errexit-p nil))
  "Use interactive mode when requested or when input is a terminal."
  (let* ((private-p
          (or private-p
              (let ((value (host-kit:getenv "NSHELL_HISTORY_PRIVATE")))
                (and value
                     (not (member value
                                  (list "" "0" "false" "no")
                                  :test (function string-equal))))))))
    (if (or interactive-p (tty-p))
        (let ((nshell.application:*errexit-p* errexit-p))
          (%run-interactive
           :config-path config-path
           :load-config-p load-config-p
           :history-p history-p
           :private-p private-p
           ;; Show the greeting only for the default interactive invocation.
           :greeting-p (and (tty-p)
                            (not interactive-p)
                            load-config-p
                            (null config-path)
                            history-p
                            (not private-p))))
        (nshell.presentation:run-repl-batch
         :errexit-p errexit-p))))

(defun %parsed-startup-options (invocation)
  (values (not (null (cl-cli:option-value invocation :interactive)))
          (not (null (cl-cli:option-value invocation :no-config)))
          (cl-cli:option-value invocation :config)
          (not (null (cl-cli:option-value invocation :no-history)))
          (not (null (cl-cli:option-value invocation :private)))
          (not (null (cl-cli:option-value invocation :errexit)))
          (not (null (cl-cli:option-value invocation :safe)))))

(defun %short-line (text)
  "Return TEXT as one line of visible characters, cut when an argument in it is
too long to help the reader."
  (let ((line (nshell.feature.machine::%one-line text)))
    (if (> (length line) 160)
        (concatenate 'string (subseq line 0 160) "…")
        line)))

(defun %print-startup-option-error (message)
  (format *error-output* "nshell: ~a~%~a~%See nshell --help.~%"
          (%short-line message) (nshell.feature.command-line:usage-synopsis))
  1)

(defun %run-script (path arguments)
  "Run the script at PATH; when it does not exist, also say what PATH may mean."
  (let ((status (nshell.presentation:run-repl-script path arguments)))
    (when (and (eql status 127) (null (ignore-errors (sb-posix:stat path))))
      (let* ((names (mapcar #'first (nshell.feature.command-line:subcommand-summaries)))
             (meant (%nearest-name path names)))
        (format *error-output* "~a~%"
                (cond ((member path names :test #'string=)
                       (format nil "~a is a subcommand; write it first: nshell ~:*~a" path))
                      ((%option-name-p path) (format nil "Did you mean nshell --~a?" path))
                      (meant (format nil "Did you mean nshell ~a?" meant))
                      ((or (find #\Space path) (not (or (find #\/ path) (find #\. path))))
                       "To run a command, write nshell -c 'COMMAND'.")
                      (t "See nshell --help.")))))
    status))

(defun %print-subcommand-help (name)
  (format t "nshell ~a: ~a~%" name
          (second (assoc name (nshell.feature.command-line:subcommand-summaries)
                         :test #'string=)))
  0)

(defun %env-boolean-p (name)
  "Return true when environment variable NAME is set to a value other than
empty, 0, false or no (case-insensitive)."
  (let ((value (host-kit:getenv name)))
    (and value
         (not (member value
                      (list "" "0" "false" "no")
                      :test (function string-equal))))))

(defun %parse-timeout-seconds (text)
  "Return the positive number of seconds TEXT spells as digits with an
optional decimal fraction, or NIL."
  (let* ((dot (position #\. text))
         (whole (subseq text 0 (or dot (length text))))
         (fraction (if dot (subseq text (1+ dot)) "")))
    (when (and (plusp (length whole))
               (every #'digit-char-p whole)
               (or (null dot)
                   (and (plusp (length fraction))
                        (every #'digit-char-p fraction))))
      (let ((seconds (+ (parse-integer whole)
                        (if dot
                            (/ (parse-integer fraction)
                               (expt 10 (length fraction)))
                            0))))
        (and (plusp seconds)
             (nshell.infrastructure.acl::ensure-timeout-seconds
              seconds "--timeout"))))))

(defun %machine-output-p (invocation)
  (or (cl-cli:option-value invocation :json) (cl-cli:option-value invocation :text)))

(defun %machine-output-flag (invocation)
  (if (cl-cli:option-value invocation :text) "--text" "--json"))

(defun %parse-bounded-integer (text maximum)
  "Return the integer from 1 to MAXIMUM that TEXT spells in digits, or NIL."
  (when (and (<= 1 (length text) 10) (every #'digit-char-p text))
    (let ((value (parse-integer text)))
      (and (<= 1 value maximum) value))))

(defun %machine-limit-error (invocation machine-p)
  "Return the error message for a misused output limit, or NIL."
  (loop for (key flag maximum)
          in `((:tail-lines "--tail-lines" ,nshell.feature.machine::+maximum-tail-lines+)
               (:max-output-bytes "--max-output-bytes"
                                  ,nshell.feature.machine::+maximum-max-output-bytes+))
        for text = (cl-cli:option-value invocation key)
        when (and text (not machine-p))
          return (format nil "~a requires --json or --text" flag)
        when (and text (null (%parse-bounded-integer text maximum)))
          return (format nil "~a must be a whole number from 1 to ~d, got ~s"
                         flag maximum text)))

(defun %standard-input-text ()
  "Return all of standard input, or NIL when it is not UTF-8."
  (let ((stream (sb-sys:make-fd-stream 0 :element-type '(unsigned-byte 8) :buffering :full))
        (buffer (make-array 65536 :element-type '(unsigned-byte 8))))
    (handler-case
        (sb-ext:octets-to-string
         (apply #'concatenate '(vector (unsigned-byte 8))
                (loop for end = (read-sequence buffer stream)
                      while (plusp end) collect (subseq buffer 0 end)))
         :external-format :utf-8)
      (sb-int:character-decoding-error () nil))))

(defun %standard-input-script (seconds)
  "Return the script on standard input, or NIL and the reason there is none.
The wait for its end is bounded by SECONDS."
  (if (tty-p)
      (values nil "standard input is a terminal")
      (handler-case
          (let ((text (sb-sys:with-deadline (:seconds seconds)
                        (%standard-input-text))))
            (cond ((null text)
                   (values nil "standard input is not UTF-8 text"))
                  ((not (find-if-not (lambda (c) (find c '(#\Space #\Tab #\Newline #\Return)))
                                     text))
                   (values nil "standard input is empty"))
                  (t text)))
        (sb-sys:deadline-timeout ()
          (values nil (format nil "standard input did not end within ~a s" seconds))))))

(defun %unused-arguments-error (invocation)
  "Return the error message when arguments follow a command that cannot refer
to them, as in --command echo hello, which would run echo alone; or NIL."
  (let ((command (or (cl-cli:option-value invocation :command)
                     (cl-cli:option-value invocation :shell-command)))
        (arguments (cl-cli:positional-value invocation :command-args)))
    (when (and command arguments (not (find #\$ command)) (not (search "argv" command)))
      (format nil "~a takes the whole command as one argument, in quotes; ~s was given apart from it"
              (if (cl-cli:option-value invocation :command) "--command" "-c")
              (first arguments)))))

(defun %json-option-error (invocation)
  "Return the startup error message for a misused --json or --timeout, or NIL."
  (let ((json-p (%machine-output-p invocation))
        (flag (%machine-output-flag invocation))
        (timeout (cl-cli:option-value invocation :timeout))
        (approve (cl-cli:option-value invocation :approve)))
    (cond
      ((and (cl-cli:option-value invocation :json) (cl-cli:option-value invocation :text))
       "--json cannot be combined with --text")
      ((and approve (string/= approve "confirm"))
       (format nil "--approve takes confirm, got ~s" approve))
      ((and approve
            (not (cl-cli:option-value invocation :serve))
            (not (cl-cli:option-value invocation :mcp)))
       "--approve requires --serve or --mcp")
      ((and approve (cl-cli:option-value invocation :attach))
       "--approve cannot be combined with --attach; the attached person approves")
      ((and timeout (not json-p))
       "--timeout requires --json or --text")
      ((%machine-limit-error invocation json-p))
      ((and (cl-cli:option-value invocation :attach)
            (not (cl-cli:option-value invocation :serve))
            (not (cl-cli:option-value invocation :mcp)))
       "--attach requires --serve or --mcp")
      ((and (cl-cli:option-value invocation :serve)
            (cl-cli:option-value invocation :mcp))
       "--serve cannot be combined with --mcp")
      ((and (cl-cli:option-value invocation :serve) json-p)
       (format nil "--serve cannot be combined with ~a" flag))
      ((and (cl-cli:option-value invocation :serve)
            (cl-cli:option-value invocation :shell-command))
       "--serve cannot be combined with -c/--shell-command")
      ((and (cl-cli:option-value invocation :serve)
            (cl-cli:option-value invocation :interactive))
       "--serve cannot be combined with --interactive")
      ((and (cl-cli:option-value invocation :serve)
            (cl-cli:option-value invocation :command))
       "--serve cannot be combined with --command")
      ((not json-p) nil)
      ((and (cl-cli:option-value invocation :mcp)
            (cl-cli:option-value invocation :text))
       "--mcp already answers in text")
      ((cl-cli:option-value invocation :mcp)
       (when (or (cl-cli:option-value invocation :command)
                 (cl-cli:option-value invocation :shell-command))
         "--mcp cannot be combined with --command or -c"))
      ((and (cl-cli:option-value invocation :shell-command)
            (cl-cli:option-value invocation :command))
       "--command cannot be combined with -c/--shell-command")
      ((%unused-arguments-error invocation))
      ((and (cl-cli:option-value invocation :errexit)
            (null (cl-cli:option-value invocation :command)))
       "--errexit applies to --command; in a sh script write set -e")
      ((cl-cli:option-value invocation :interactive)
       (format nil "~a cannot be combined with --interactive" flag))
      ((and (null (or (cl-cli:option-value invocation :command)
                      (cl-cli:option-value invocation :shell-command)))
            (cl-cli:positional-value invocation :command-args))
       (format nil "~a takes a sh script after -c or on standard input: nshell ~:*~a < ~a"
               flag (first (cl-cli:positional-value invocation :command-args))))
      ((and timeout (null (%parse-timeout-seconds timeout)))
       (format nil "--timeout must be a positive number of seconds, got ~s"
               timeout)))))

(defun %starting-directory ()
  "Return the working directory without a slash at its end, or NIL when it was
deleted."
  (let ((directory (ignore-errors (sb-posix:getcwd))))
    (and directory (string-right-trim "/" directory))))

(defun %run-json-invocation (invocation errexit-p)
  "Print the result of the --command, -c or standard-input run and return its status."
  (let* ((timeout (cl-cli:option-value invocation :timeout))
         (seconds (if timeout
                      (%parse-timeout-seconds timeout)
                      nshell.feature.machine:+json-default-timeout-seconds+))
         (command (cl-cli:option-value invocation :command))
         (script (cl-cli:option-value invocation :shell-command))
         (arguments (cl-cli:positional-value invocation :command-args))
         (directory (%starting-directory)))
    (unless directory
      (return-from %run-json-invocation
        (%print-startup-option-error
         "the working directory no longer exists; start nshell in another one")))
    (unless (or command script)
      (multiple-value-bind (text reason) (%standard-input-script seconds)
        (unless text
          (return-from %run-json-invocation
            (%print-startup-option-error
             (format nil "~a requires --command, -c SCRIPT or a script on standard input; ~a"
                     (%machine-output-flag invocation) reason))))
        (setf script text)))
    (flet ((limit (key default maximum)
             (let ((text (cl-cli:option-value invocation key)))
               (if text (%parse-bounded-integer text maximum) default))))
      (multiple-value-bind (json status)
          (nshell.feature.machine:run-json-command
           (or script command)
           :lang (if script :sh :nshell)
           :timeout seconds
           :private (not (null (cl-cli:option-value invocation :private)))
           :environment-agent-p (%env-boolean-p "NSHELL_AGENT")
           :errexit-p errexit-p
           :tail-lines (limit :tail-lines nil nshell.feature.machine::+maximum-tail-lines+)
           :max-output-bytes (limit :max-output-bytes
                                    nshell.feature.machine::+default-max-output-bytes+
                                    nshell.feature.machine::+maximum-max-output-bytes+)
           ;; As for sh -c, the first argument after the script is $0.
           :script-args (if script (rest arguments) arguments))
        (write-line (if (cl-cli:option-value invocation :text)
                        (nshell.feature.machine:envelope-text-result
                         (nshell.feature.machine:parse-envelope json)
                         :method "run" :input (or script command) :last-cwd directory
                         :sh-hint "use -c instead of --command")
                        json)
                    *standard-output*)
        (finish-output *standard-output*)
        status))))

(defun %run-parsed-invocation (invocation)
  "Dispatch a parsed CLI INVOCATION to the matching entry point."
  (cond
    ((cl-cli:option-value invocation :show-help)
     (%print-usage) 0)
    ((cl-cli:option-value invocation :show-version)
     (%print-version) 0)
    ((%json-option-error invocation)
     (%print-startup-option-error (%json-option-error invocation)))
    ((or (cl-cli:option-value invocation :mcp)
         (cl-cli:option-value invocation :serve))
     (let* ((flag (cl-cli:option-value invocation :safe))
            (safe-p (%establish-safe-mode flag))
            (attach (cl-cli:option-value invocation :attach))
            (config (cl-cli:option-value invocation :config)))
       (cond
         ((and safe-p (or attach config))
          (%print-startup-option-error
           (format nil "~a and ~a cannot be used together"
                   (if flag "--safe" "NSHELL_SAFE")
                   (if config "--config" "--attach"))))
         ((cl-cli:option-value invocation :mcp)
          (if attach
              (nshell.feature.machine:run-mcp-server
               :attach attach :json-p (cl-cli:option-value invocation :json))
              (nshell.feature.machine:run-mcp-server
               :json-p (cl-cli:option-value invocation :json)
               :preapproved-p (not (null (cl-cli:option-value invocation :approve))))))
         (attach (nshell.feature.machine:run-attach-proxy attach))
         (t (nshell.feature.machine:run-serve-server
             :preapproved-p (not (null (cl-cli:option-value invocation :approve))))))))
    (t
     (multiple-value-bind (interactive-p no-config-p config-path no-history-p
                           private-p errexit-p safe-flag-p)
         (%parsed-startup-options invocation)
       (let ((shell-command
               (cl-cli:option-value invocation :shell-command))
             (command-args
               (cl-cli:positional-value invocation :command-args))
             (safe-p (%establish-safe-mode safe-flag-p)))
         (cond
           ((and no-config-p config-path)
            (%print-startup-option-error
             "--config and --no-config cannot be used together"))
           ;; NSHELL_SAFE=1 is the same request as --safe, so it conflicts
           ;; with --config too instead of silently dropping either one.
           ((and safe-p config-path)
            (%print-startup-option-error
             (if safe-flag-p
                 "--safe and --config cannot be used together"
                 "NSHELL_SAFE and --config cannot be used together")))
           ((and (cl-cli:option-value invocation :command)
                 interactive-p)
            (%print-startup-option-error
             "--interactive cannot be combined with --command"))
           ((and shell-command (not (%machine-output-p invocation)))
            (if interactive-p
                (nshell.presentation:run-repl-shell-command
                 shell-command command-args
                 :load-config-p (not no-config-p)
                 :config-path config-path)
                (nshell.infrastructure.acl:run-shell-command
                 shell-command command-args
                 (nshell.infrastructure.acl:current-environment-entries))))
           ((%machine-output-p invocation)
            (%run-json-invocation invocation errexit-p))
           ((cl-cli:option-value invocation :command)
            ;; --command executes nshell syntax; -c is reserved for /bin/sh.
            (nshell.presentation:run-repl-batch
             :line (cl-cli:option-value invocation :command)
             :script-args command-args
             :errexit-p errexit-p))
           ((and command-args (first command-args))
            (let ((nshell.application:*errexit-p* errexit-p))
              (%run-script (first command-args) (rest command-args))))
           (t
            (%run-default-invocation
             :interactive-p interactive-p
             :load-config-p (not no-config-p)
             :config-path config-path
             :history-p (not no-history-p)
             :private-p private-p
             :errexit-p errexit-p))))))))

(defun %run-bug-report (arguments)
  "Run `nshell bug-report`: print the issue draft to stdout and send nothing."
  (if arguments
      (%print-startup-option-error "bug-report takes no arguments")
      (progn
        (write-string (nshell.infrastructure.persistence:bug-report-text))
        (finish-output)
        0)))

(nshell.feature.command-line:register-subcommand
 "bug-report"
 "Print an issue draft with version, OS, and terminal details; send nothing."
 '%run-bug-report)

(defun %run-doctor (arguments)
  (%establish-safe-mode nil)
  (cond ((null arguments) (nshell.presentation:run-doctor))
        ((equal arguments '("--json")) (nshell.presentation:run-doctor :json-p t))
        (t (%print-startup-option-error "doctor accepts only --json"))))

(nshell.feature.command-line:register-subcommand
 "doctor" "Check configuration, terminal keys, and AI providers." '%run-doctor)

(defun %run-explain (arguments &key text-p)
  "Run `nshell [--json|--text] explain [-c] INPUT`: print INPUT's explain result
and run nothing.  With -c INPUT is a sh script.  The exit status is the
envelope's status."
  (let* ((sh-p (equal "-c" (first arguments)))
         (operands (if sh-p (rest arguments) arguments)))
    (when (equal arguments '("--help"))
      (return-from %run-explain (%print-subcommand-help "explain")))
    (if (/= 1 (length operands))
        (%print-startup-option-error "explain takes exactly one INPUT argument")
        (let* ((context (nshell.feature.machine:make-machine-context))
               (input (first operands))
               (envelope (if sh-p
                             (nshell.feature.machine::explain-sh-input
                              input (nshell.application:context-current-directory context))
                             (nshell.feature.machine:explain-input context input)))
               (json (nshell.feature.machine:envelope-to-json envelope)))
          (write-line (if text-p
                          (nshell.feature.machine:envelope-text-result
                           (nshell.feature.machine:parse-envelope json)
                           :method "explain" :input input
                           :sh-hint "put -c before the input"
                           :last-cwd (%starting-directory))
                          json))
          (finish-output)
          (nshell.feature.machine:envelope-status envelope)))))

(nshell.feature.command-line:register-subcommand
 "explain"
 "Classify INPUT, or the sh script after -c, and print the result as JSON; run nothing."
 '%run-explain)

(defvar *fish-import-history-limit* 100000)

(defun %select-fish-history (records existing limit)
  (let ((seen (make-hash-table :test #'equal))
        (remaining (max 0 (- limit (length existing))))
        (selected nil)
        (overflow 0))
    (dolist (record existing)
      (setf (gethash (nshell.infrastructure.persistence:history-record-text record) seen) t))
    (dolist (record (reverse records))
      (unless (gethash (car record) seen)
        (setf (gethash (car record) seen) t)
        (if (plusp remaining)
            (progn (push record selected) (decf remaining))
            (incf overflow))))
    (values selected overflow)))

(defun %run-import (arguments)
  (%establish-safe-mode nil)
  (when arguments
    (format *error-output* "import: no arguments are accepted.~%")
    (return-from %run-import 1))
  (handler-case
      (multiple-value-bind (records rejected)
          (with-open-file (stream (nshell.infrastructure.persistence::%fish-history-path)
                                  :direction :input
                                  :external-format (list :utf-8 :replacement
                                                         nshell.infrastructure.persistence::+invalid-history-character+))
            (nshell.infrastructure.persistence::read-fish-history stream))
        (multiple-value-bind (existing loaded-p)
            (nshell.infrastructure.persistence:load-history-file)
          (unless loaded-p
            (format *error-output* "import: failed to load existing history.~%")
            (return-from %run-import 1))
        (when (and (null nshell.infrastructure.persistence:*history-file-path-override*)
                   (nshell.infrastructure.persistence::%history-file-present-p
                    (nshell.infrastructure.persistence::%legacy-history-file-path))
                   (not (nshell.infrastructure.persistence::%history-file-present-p
                         (nshell.infrastructure.persistence:history-file-path))))
          (format *error-output* "import: failed to migrate existing history.~%")
          (return-from %run-import 1))
          (multiple-value-bind (selected overflow)
              (%select-fish-history records existing *fish-import-history-limit*)
            (let ((processed 0))
              (dolist (record selected)
                (let ((result (nshell.infrastructure.persistence:append-history-entry
                               (car record) :timestamp (cdr record)
                               :max-entries *fish-import-history-limit*)))
                  (cond ((eq result :full) (incf overflow))
                        ((null result)
                         (format *error-output* "import: failed to append history.~%")
                         (return-from %run-import 1))
                        (t (incf processed)))))
              (format t "Processed ~d fish history entries; skipped ~d entries (~d invalid, ~d over limit).~%"
                      processed (+ rejected overflow) rejected overflow))
            0)))
    (error (condition)
      (format *error-output* "import: ~a~%" condition)
      1)))

(nshell.feature.command-line:register-subcommand
 "import" "Import fish command history." '%run-import)
  (defun %run-migrate (arguments)
  (if (/= (length arguments) 1)
      (%print-startup-option-error "migrate takes exactly one FILE argument")
      (let* ((path (first arguments))
             (source (handler-case (uiop:read-file-string path)
                       (error (condition)
                         (format *error-output* "migrate: ~a~%" condition)
                         (return-from %run-migrate 1))))
             (context (nshell.feature.machine:make-machine-context))
             (definitions (make-hash-table :test #'equal)))
        (handler-case
            (progn
              (with-input-from-string (stream source)
                (nshell.application::%source-lines-with-reader
                 context (nshell.application:collect-source-lines stream) path
                 (lambda (text source-map results)
                   (let ((findings nil))
                     (dolist (warning (nshell.feature.machine::%explain-warnings
                                       context results text definitions t))
                       (let* ((span (nshell.feature.machine:envelope-warning-span warning))
                              (line (nshell.feature.machine:envelope-span-line span))
                              (column (nshell.feature.machine:envelope-span-column span))
                              (local (loop with offset = 0 repeat (1- line)
                                           do (setf offset (1+ (position #\Newline text :start offset)))
                                           finally (return (+ offset (1- column)))))
                              (position (first (nshell.domain.parsing:source-map-span
                                                source-map (list local (min (length text) (1+ local)))))))
                         (push (cons position warning) findings)))
                     (dolist (finding (stable-sort findings #'< :key #'car))
                       (let* ((position (car finding))
                              (warning (cdr finding))
                              (line (1+ (count #\Newline source :end position)))
                              (previous (position-if (lambda (character) (char= character #\Newline))
                                                     source :end position :from-end t))
                              (column (- position (if previous previous -1))))
                         (format t "~a:~d:~d: [~a] ~a: ~a~%" path line column
                                 (if (member (nshell.feature.machine:envelope-warning-code warning)
                                             '("W_LIST_SPLICE" "W_NO_MATCH" "W_RESOLUTION_ORDER") :test #'string=)
                                     "candidate" "warning")
                                 (nshell.feature.machine:envelope-warning-code warning)
                                 (nshell.feature.machine:envelope-warning-message warning))))
                     (finish-output)))))
              0)
          (nshell.domain.parsing:sexp-reader-error (condition)
            (format *error-output* "migrate: ~a~%" condition)
            2)))))

  (nshell.feature.command-line:register-subcommand
   "migrate" "List migration warnings in FILE without running it." (quote %run-migrate))

(defparameter *main-exit-function*
  (lambda (&key unix-status)
    (let ((status (nshell.infrastructure.acl:termination-exit-status)))
      (if status
          (progn
            (when (nshell.infrastructure.acl:hangup-recorded-p)
              (nshell.infrastructure.acl:send-hangup-to-children))
            ;; The watchdog's deadline includes this wait for other threads.
            (sb-ext:exit :code status :timeout 0.5))
          (sb-ext:quit :unix-status unix-status))))
  "Process termination function used by MAIN.")

(defun main ()
  "Entry point for the nshell binary."
  (setf nshell.infrastructure.acl:*lisp-files-follow-working-directory-p* t)
  (let* ((arguments (%current-process-arguments))
         (exit-code
           (let ((nshell.presentation:*noninteractive-batch-p*
                  (%env-boolean-p "NSHELL_AGENT")))
             ;; First, so that no signal of the start-up ends in status 0.
             (when (intersection arguments '("--text" "--json" "--mcp" "--serve")
                                 :test #'equal)
               (%exit-on-signals))
             (handler-case
                 ;; A leading non-flag token names a SCRIPT to run; the remaining
                 ;; arguments become $argv verbatim (including flag-like ones), so
                 ;; short-circuit before the feature parser, which would parse them
                 ;; as options.
                 (cond
                   ((null arguments)
                    ;; The common stdin batch path does not need a CLI specification.
                    (%establish-safe-mode nil)
                    (%run-default-invocation))
                   ;; language/L2 2.5: `nshell --json explain INPUT'.  explain
                   ;; answers in JSON without --text.
                   ((and (member (first arguments) '("--json" "--text") :test #'equal)
                         (equal "explain" (second arguments)))
                    (%run-explain (rest (rest arguments))
                                  :text-p (equal "--text" (first arguments))))
                   ((not (%flag-argument-p (first arguments)))
                    ;; A registered subcommand name wins over a script of the
                    ;; same name (D-53); ./NAME and -- NAME reach the script.
                    (let ((subcommand (nshell.feature.command-line:find-subcommand
                                       (first arguments))))
                      (if subcommand
                          (if (member (rest arguments) '(("--help") ("-h")) :test #'equal)
                              (%print-subcommand-help (first arguments))
                              (funcall subcommand (rest arguments)))
                          (progn
                            (%establish-safe-mode nil)
                            (%run-script (first arguments) (rest arguments))))))
                   (t
                    (multiple-value-bind
                          (invocation usage-error-p reason)
                        (%parse-cli-arguments arguments)
                      (if usage-error-p
                          ;; Unknown flag / missing -c value / unexpected argument.
                          (%print-startup-option-error reason)
                          (%run-parsed-invocation invocation)))))
               (error (error)
                 (%fatal-error error))))))
    (funcall *main-exit-function* :unix-status (or exit-code 0))))
