(in-package #:nshell.feature.machine)

;;; The sh language of a machine run (lang "sh"): the input is a script for
;;; bash, or /bin/sh where PATH has no bash.  It runs as the one external
;;; command of an ordinary run, so the deadline, the terminal-input and
;;; full-screen detection and the output economy are those of any other run.
;;; When the script exits, its working directory and exported variables become
;;; the session's, so sh and nshell runs share one session.

(defparameter +sh-session-variables+ '("_" "SHLVL" "PWD" "OLDPWD")
  "Exported names the script's shell maintains itself.")

(defstruct (sh-script (:constructor %make-sh-script (directory interpreter env-program)))
  directory
  interpreter
  env-program)

(defun sh-interpreter ()
  "Return the path of the shell sh runs use."
  (multiple-value-bind (kind path)
      (ignore-errors
       (nshell.application:resolve-command-path
        (nshell.presentation::%make-repl-shell-context) "bash"))
    (if (and (eq kind :path) path) (namestring path) "/bin/sh")))

(defun sh-env-program ()
  (multiple-value-bind (kind path)
      (ignore-errors
       (nshell.application:resolve-command-path
        (nshell.presentation::%make-repl-shell-context) "env"))
    (if (and (eq kind :path) path) (namestring path) "/usr/bin/env")))

(defun %sh-script-file (script name)
  (format nil "~A/~A" (sh-script-directory script) name))

(defun %nshell-string (text)
  "Return TEXT as a string literal of an S-expression command form, where only
the backslash and the quote are special."
  (with-output-to-string (out)
    (write-char #\" out)
    (loop for character across text
          do (when (find character "\\\"") (write-char #\\ out))
             (write-char character out))
    (write-char #\" out)))

(defun %sh-single-quoted (text)
  (with-output-to-string (out)
    (write-char #\' out)
    (loop for character across text
          do (if (char= character #\')
                 (write-string "'\\''" out)
                 (write-char character out)))
    (write-char #\' out)))

(defun %sh-trap-line (state-file env-program)
  "Return the text before the script: at exit, write the working directory and
the exported variables to STATE-FILE, NUL-separated and ended by END.  A script
that sets its own EXIT trap or ends in exec leaves no state."
  (format nil "trap ~A EXIT; "
          (%sh-single-quoted
           (format nil "{ set +x; } 2>/dev/null; { command printf '%s\\0' \"$(command pwd)\" && ~A -0 && command printf 'END\\0'; } >~A 2>/dev/null || :"
                   (%sh-single-quoted env-program) (%sh-single-quoted state-file)))))

(defun open-sh-script (input)
  "Write INPUT as a script in a new directory only the user can read."
  (let* ((base (string-right-trim "/" (or (host-kit:getenv "TMPDIR") "")))
         (script (flet ((make (base)
                          (sb-posix:mkdtemp (format nil "~A/nshell-sh-XXXXXX" base))))
                   (%make-sh-script (or (and (string/= base "") (ignore-errors (make base)))
                                        (make "/tmp"))
                                    (sh-interpreter) (sh-env-program)))))
    (with-open-file (out (sb-ext:parse-native-namestring (%sh-script-file script "script"))
                         :direction :output :if-exists :error :external-format :utf-8)
      (write-string (%sh-trap-line (%sh-script-file script "state") (sh-script-env-program script)) out)
      (write-string input out)
      (terpri out))
    ;; Made here, so a umask the script sets cannot keep the state unreadable.
    (close (open (sb-ext:parse-native-namestring (%sh-script-file script "state"))
                 :direction :output :if-exists :error))
    script))

(defun close-sh-script (script)
  (dolist (name '("script" "state"))
    (ignore-errors (sb-posix:unlink (%sh-script-file script name))))
  (ignore-errors (sb-posix:rmdir (sh-script-directory script))))

(defun sh-script-command (script arguments)
  "Return the nshell input that runs SCRIPT with ARGUMENTS as $1 and up."
  (format nil "(^~A ~A~{ ~A~})"
          (if (string= "/bin/sh" (sh-script-interpreter script)) "/bin/sh" "bash")
          (%nshell-string (%sh-script-file script "script"))
          (mapcar #'%nshell-string arguments)))

(defun sh-background-p (input)
  "True when INPUT seems to start a background process: it has an & that is
not part of &&, >& or &>.  Used only to word a timeout."
  (loop for position = (position #\& input) then (position #\& input :start (1+ position))
        while position
          thereis (flet ((beside (index)
                           (and (< -1 index (length input))
                                (find (char input index) "&<>"))))
                    (not (or (beside (1- position)) (beside (1+ position)))))))

(defun %replace-all (text old new)
  (with-output-to-string (out)
    (loop with start = 0
          for found = (search old text :start2 start)
          do (write-string text out :start start :end (or found (length text)))
          while found
          do (write-string new out)
             (setf start (+ found (length old))))))

(defun sh-script-clean-text (script text)
  "TEXT without what nshell added to the script, which bash quotes in its
messages: its temporary path is written as sh, and the text before the script
is left out."
  (%replace-all (%replace-all text (%sh-trap-line (%sh-script-file script "state") (sh-script-env-program script)) "")
                (%sh-script-file script "script") "sh"))

;;; Classification

(defparameter +sh-command-keywords+
  '("do" "then" "else" "elif" "if" "while" "until" "{" "(" "!" "time")
  "Words sh allows in front of a command.")

(defun %sh-command-lines (input)
  "Return the pieces of INPUT between command separators, without leading
keywords: a text approximation used only to look for blocked commands."
  (loop with start = 0
        for end = (position-if (lambda (c) (find c '(#\Newline #\; #\| #\& #\( #\) #\` #\{ #\})))
                               input :start start)
        for piece = (string-trim '(#\Space #\Tab #\Return) (subseq input start end))
        for words = (loop with rest = piece
                          for space = (position #\Space rest)
                          while (and space (member (subseq rest 0 space)
                                                   +sh-command-keywords+ :test #'string=))
                          do (setf rest (string-left-trim " " (subseq rest space)))
                          finally (return rest))
        when (plusp (length words)) collect words
        while end
        do (setf start (1+ end))))

(defun %sh-lines-to-classify (input)
  "Return the distinct command lines of INPUT a rule could block.  Without user
rules only rm has a block rule, so a long script costs few classifications."
  (let ((lines (remove-duplicates (%sh-command-lines input) :test #'string=)))
    (if (plusp (%user-rule-count))
        lines
        (remove-if-not (lambda (line) (search "rm" line)) lines))))

(defun %sh-blocked-reason (verdict)
  "Return the block reason of VERDICT that is about what the command does."
  (and (eq :block (first verdict))
       (find "classify/unparsable" (rest verdict) :key #'car :test-not #'string=)))

(defun classify-sh-input (input)
  "Return the verdict of the sh script INPUT as (LEVEL . REASONS).  A script is
never :SAFE: it is :BLOCK when a command of it is, read alone or through
bash -c, and :CONFIRM otherwise."
  (let* ((lines (%sh-lines-to-classify input))
         (blocked (and lines
                       (some (lambda (text) (%sh-blocked-reason (%classify-input text)))
                             (cons (format nil "(^bash \"-c\" ~A)" (%nshell-string input))
                                   lines)))))
    (if blocked
        (list :block blocked)
        (list :confirm (cons "classify/sh-script" "runs as a bash or sh script")))))

;;; Session state

(defun %split-nul (text)
  (loop with start = 0
        for end = (position (code-char 0) text :start start)
        while end
        collect (subseq text start end)
        do (setf start (1+ end))))

(defun %sh-variable-name-p (name)
  (and (plusp (length name))
       (not (digit-char-p (char name 0)))
       (every (lambda (c) (or (char= c #\_) (and (< (char-code c) 128) (alphanumericp c))))
              name)
       (not (member name +sh-session-variables+ :test #'string=))))

(defun %environment-alist (entries)
  (loop for entry in entries
        for equals = (position #\= entry)
        when (and equals (%sh-variable-name-p (subseq entry 0 equals)))
          collect (cons (subseq entry 0 equals) (subseq entry (1+ equals)))))

(defun %sh-state-fields (script)
  "Return the fields of a completely written state file, or NIL."
  (let ((fields (ignore-errors
                 (with-open-file (in (sb-ext:parse-native-namestring
                                      (%sh-script-file script "state"))
                                     :element-type '(unsigned-byte 8))
                   (let ((octets (make-array (file-length in)
                                             :element-type '(unsigned-byte 8))))
                     (read-sequence octets in)
                     ;; Bytes that are not UTF-8 stay the bytes they were.
                     (%split-nul (nshell.util:octets-to-string octets)))))))
    (and (rest fields)
         (string= "END" (first (last fields)))
         (butlast fields))))

(defun %inside-sh-script-p (script directory)
  "True when DIRECTORY is in SCRIPT's own directory, which is about to go."
  (flet ((real (path)
           (ignore-errors
            (string-right-trim
             "/" (sb-ext:native-namestring
                  (truename (sb-ext:parse-native-namestring
                             path nil *default-pathname-defaults* :as-directory t)))))))
    (let ((inside (real directory))
          (root (real (sh-script-directory script))))
      (and inside root (eql 0 (search root inside))))))

(defun %sh-state-warning (text)
  (make-envelope-warning :code "W_SESSION_STATE" :message text))

(defun import-sh-state (script)
  "Make the state SCRIPT left the session's.  Return a warning when some of it
could not be kept, or NIL."
  (let ((fields (%sh-state-fields script)))
    (if (null fields)
        (%sh-state-warning
         "the directory and exports of this script were not kept, because it replaced the EXIT trap, ended in exec or was killed")
      (let* ((before (%environment-alist
                      (nshell.presentation::exported-environment-strings)))
             (after (%environment-alist (rest fields)))
             (old-directory (or (ignore-errors (%current-directory)) (%session-directory)))
             (new-directory (first fields))
             (inside-p (%inside-sh-script-p script new-directory))
             (lost-p nil)
             (environment (nshell.presentation::ensure-environment)))
        (loop for (name) in before
              unless (assoc name after :test #'string=)
                do (setf environment
                         (nshell.domain.environment:env-unset environment name)))
        (loop for (name . value) in after
              for old = (assoc name before :test #'string=)
              unless (and old (string= value (cdr old)))
                do (setf environment
                         (nshell.domain.environment:env-set environment name value t)))
        (when (and (string/= new-directory old-directory)
                   (not inside-p)
                   (or (ignore-errors
                        (nshell.infrastructure.acl:change-working-directory new-directory)
                        t)
                       (progn (setf lost-p t) nil)))
          (setf environment (nshell.domain.environment:env-set
                             environment "OLDPWD" old-directory t)
                environment (nshell.domain.environment:env-set
                             environment "PWD" new-directory t)))
        (setf nshell.presentation::*environment* environment)
        (nshell.presentation::sync-exported-environment)
        (cond
          (inside-p
           (%sh-state-warning
            "the directory was not kept: $0 is a temporary copy of the script, so do not cd to its directory"))
          (lost-p
           (%sh-state-warning
            (format nil "the directory was not kept: ~A cannot be entered" new-directory))))))))
