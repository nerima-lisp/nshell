(in-package #:nshell/test)

(describe "Quoted S-expression highlighting"
  (it "does not resolve literal list elements as shell commands"
    (let ((nshell.presentation::*highlight-command-resolver*
            (lambda (name) (when (string= name "echo") :builtin))))
      (dolist (prefix '("'" "'  " "(quote " "'(outer " "'(outer (nested " "#("))
        (dolist (head '("1" "10" "-3" "echo" "bogus" "日本語" "foo/bar"))
          (let* ((source (format nil "(list ~a(~a 2)~a)" prefix head
                                 (make-string (count #\( prefix) :initial-element #\))))
                 (scan (nshell.domain.parsing:scan-input
                        source :reader-context :sexp
                        :head-classifier (lambda (word)
                                           (if (member word '("list" "quote") :test #'string=)
                                               :host-form :command-island))))
                 (roles (nshell.presentation:highlight-line source :scan-result scan))
                 (index (+ 7 (length prefix))))
            (expect :argument :to-be
                    (nshell.presentation:highlight-span-role
                     (find index roles :key #'nshell.presentation:highlight-span-start)))))))))
(describe "Boundaries of quoted highlighting"
  (it "keeps command resolution outside the quoted form"
    (let ((nshell.presentation::*highlight-command-resolver*
            (lambda (name) (when (string= name "echo") :builtin))))
      (dolist (source '("(list '(echo) (echo ok))"
                        "(list (quote (echo)) (echo ok))"
                        "(list '(echo (echo)) (echo ok))"
                        "(list '(echo \"quoted\") (echo ok))"
                        "(list '(echo) (echo ok"))
        (let* ((scan (nshell.domain.parsing:scan-input
                      source :reader-context :sexp
                      :head-classifier (lambda (word)
                                         (if (string= word "echo") :command-island :host-form))))
               (roles (nshell.presentation:highlight-line source :scan-result scan)))
          (flet ((role (start)
                   (nshell.presentation:highlight-span-role
                    (find start roles :key #'nshell.presentation:highlight-span-start))))
            (expect :argument :to-be (role (search "echo" source)))
            (expect :builtin :to-be (role (search "echo" source :from-end t)))))))))

(defun call-with-color-test-environment (term colorterm no-color function)
  (let* ((names '("TERM" "COLORTERM" "NO_COLOR"))
         (values (list term colorterm no-color))
         (old-values (mapcar #'host-kit:getenv names)))
    (unwind-protect
         (progn
           (loop for name in names for value in values do
             (if value (sb-posix:setenv name value 1) (sb-posix:unsetenv name)))
           (funcall function))
      (loop for name in names for old in old-values do
        (if old (sb-posix:setenv name old 1) (sb-posix:unsetenv name))))))
(defun assert-f11-color-and-execution (term colorterm no-color depth prefix)
  (call-with-color-test-environment
   term colorterm no-color
   (lambda ()
     (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil)
           (nshell.presentation::*highlight-command-resolver* nil)
           (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
       (expect depth :to-be (nshell.infrastructure.terminal::%detect-terminal-color-depth))
       (expect depth :to-be (nshell.infrastructure.terminal:terminal-color-depth))
       (let* ((input "echo \"$F11_MARKER\"")
              (rendered (nshell.presentation:highlight->ansi
                         (nshell.presentation:highlight-line input) input
                         (nshell.domain.configuration:default-theme))))
         (expect 0 :to-equal (search (concatenate 'string (esc-sequence prefix) "echo" (esc-sequence "[0m")) rendered))
         (expect input :to-equal (%strip-sgr-sequences rendered))
         (when (eq depth :none)
           (dolist (sgr '("[1;96m" "[1;38;5;117m" "[1;38;2;139;233;253m"))
             (expect (search (esc-sequence sgr) rendered) :to-be-null)))
         (with-repl-test-state
           (repl-test-set-env "F11_MARKER" "F11_COMMAND_OK")
           (with-stable-repl-prompt ()
             (with-fixed-terminal-size (24 80)
               (with-repl-input-state (:buffer input :cursor-pos (length input))
                 (expect (search "F11_COMMAND_OK" (capture-process-output-event :execute)) :to-be-truthy))))))))))
(describe "scenario-color-render-tests"
  (it "renders a command option in Dracula orange"
    (:tags '(:fish-ab-option))
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
           (nshell.presentation::*highlight-command-resolver* nil)
           (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
           (input "echo --option")
           (rendered (nshell.presentation:highlight->ansi
                      (nshell.presentation:highlight-line input) input
                      (nshell.domain.configuration:default-theme))))
      (expect (search (concatenate 'string (esc-sequence "[38;2;255;184;108m") "--option")
                      rendered)
              :to-be-truthy)))
  (it "F11 detects and renders 16 color"
    (assert-f11-color-and-execution "xterm" "" nil :16 "[1;96m"))
  (it "F11 detects and renders 256 color"
    (assert-f11-color-and-execution "xterm-256color" "" nil :256 "[1;38;5;117m"))
  (it "F11 detects and renders no color"
    (assert-f11-color-and-execution "xterm-256color" "truecolor" "1" :none "[1m"))
  (it "K05 renders quoted text in 256 color"
    (call-with-color-test-environment
     "xterm-256color" nil nil
     (lambda ()
       (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil)
             (nshell.presentation::*highlight-command-resolver* nil)
             (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
         (expect :256 :to-be (nshell.infrastructure.terminal:terminal-color-depth))
         (expect (search (esc-sequence "[38;5;") (nshell.presentation:theme-color->ansi (nshell.domain.configuration:default-theme) :quote)) :to-be-truthy)
         (let* ((input "echo \"K05_STRING_VALUE\"")
                (theme (nshell.domain.configuration:default-theme))
                (rendered (nshell.presentation:highlight->ansi
                           (nshell.presentation:highlight-line input) input theme)))
           (expect (search (concatenate 'string (nshell.presentation:theme-color->ansi theme :quote)
                                        "\"K05_STRING_VALUE\"" (esc-sequence "[0m")) rendered)
                   :to-be-truthy)
           (expect input :to-equal (%strip-sgr-sequences rendered))))))))
(describe "scenario-prompt-highlight-tests"
  (it "K01 renders an unknown command in error color"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :256)
          (input "nshell-command-that-does-not-exist"))
      (expect (esc-sequence "[1;38;5;203m") :to-equal
              (nshell.presentation:theme-color->ansi (nshell.domain.configuration:default-theme) :error))
      (with-repl-test-state
        (repl-test-set-env "PATH" "/usr/bin:/bin")
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-input-state (:buffer input :cursor-pos (length input))
              (let ((output (capture-standard-output (nshell.presentation::render-prompt-cont))))
                (expect (search (concatenate 'string (esc-sequence "[1;38;5;203m") input) output)
                        :to-be-truthy)))))))))
(describe "scenario-path-highlight-tests"
  (it "K02 underlines only the existing relative path"
    (host-kit:with-temporary-directory (dir)
      (let ((saved (nshell.infrastructure.acl:current-working-directory))
            (*default-pathname-defaults* dir))
        (unwind-protect
             (progn
               (with-open-file (stream (merge-pathnames "known-path.txt" dir) :direction :output :if-exists :supersede)
                 (write-string "known" stream))
               (uiop:chdir dir)
               (with-repl-test-state
                 (with-stable-repl-prompt ()
                   (with-fixed-terminal-size (24 80)
                     (dolist (case '(("echo ./known-path.txt" "./known-path.txt" t)
                                     ("echo ./missing-path.txt" "./missing-path.txt" nil)))
                       (with-repl-input-state (:buffer (first case) :cursor-pos (length (first case)))
                         (let ((output (capture-standard-output (nshell.presentation::render-prompt-cont))))
                           (expect (search (concatenate 'string (nshell.presentation:theme-color->ansi (nshell.domain.configuration:default-theme) :path) (second case) (esc-sequence "[0m")) output)
                                   (if (third case) :to-be-truthy :to-be-falsy)))))))))
          (uiop:chdir saved))))))
(defun %highlight-span-role-at (spans position)
  (nshell.presentation:highlight-span-role
   (find-if (lambda (span)
              (and (<= (nshell.presentation:highlight-span-start span) position)
                   (< position (nshell.presentation:highlight-span-end span))))
            spans)))

(defun %highlight-first-role (input)
  (nshell.presentation:highlight-span-role
   (first (nshell.presentation:highlight-line input))))

(defun %constant-resolver (kind)
  (lambda (name) (declare (ignore name)) kind))

(defun %constant-path-exists-p (result)
  (lambda (path) (declare (ignore path)) result))

(describe "highlight-role-tests"
  (it "highlight-unknown-command-is-error"
    "A first word the resolver cannot place is highlighted as an error."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil)))
      (expect :error :to-be (%highlight-first-role "nosuchcmd arg"))))

  (it "highlight-known-builtin-is-builtin"
    "A first word the resolver reports as :builtin gets the :builtin role."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver :builtin)))
      (expect :builtin :to-be (%highlight-first-role "echo hi"))))

  (it "highlight-known-function-is-function-role"
    "Resolver kinds :function, :alias, and :abbreviation all map to :function."
    (dolist (kind '(:function :alias :abbreviation))
      (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver kind)))
        (expect :function :to-be (%highlight-first-role "mytool")))))

  (it "highlight-external-command-is-command"
    "A first word the resolver reports as :external is highlighted as :command."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver :external)))
      (expect :command :to-be (%highlight-first-role "ls -la"))))

  (it "highlight-keyword-resolver-result-is-keyword"
    "A first word the resolver reports as :keyword gets the :keyword role."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver :keyword)))
      (expect :keyword :to-be (%highlight-first-role "if true"))))

  (it "highlight-quoted-word-is-quote"
    "A quoted argument is highlighted as :quote when it is not an existing path."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (let ((spans (nshell.presentation:highlight-line "echo \"quoted\"")))
        (expect :quote :to-be (nshell.presentation:highlight-span-role (second spans))))))

  (it "highlight-dollar-word-is-variable"
    "An unquoted argument starting with $ is highlighted as :variable."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (let ((spans (nshell.presentation:highlight-line "echo $HOME")))
        (expect :variable :to-be (nshell.presentation:highlight-span-role (second spans))))))

  (it "highlight-mid-word-dollar-stays-argument"
    "$ appearing mid-word does not trigger :variable."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (let ((spans (nshell.presentation:highlight-line "echo foo$bar")))
        (expect :argument :to-be (nshell.presentation:highlight-span-role (second spans))))))

  (it "highlight-comment-span-covers-hash-to-end-of-input"
    "A # starting a fresh token position opens a comment span to end of input."
    (let* ((input "echo hi # note")
           (spans (nshell.presentation:highlight-line input))
           (comment-span (find :comment spans :key #'nshell.presentation:highlight-span-role)))
      (expect (null comment-span) :to-be-falsy)
      (expect (search "#" input) :to-equal (nshell.presentation:highlight-span-start comment-span))
      (expect (length input) :to-equal (nshell.presentation:highlight-span-end comment-span))))

  (it "highlight-hash-mid-word-is-not-a-comment"
    "A # embedded inside a word does not open a comment span."
    (let* ((input "echo foo#bar")
           (spans (nshell.presentation:highlight-line input)))
      (expect (find :comment spans :key #'nshell.presentation:highlight-span-role) :to-be-null)))

  (it "highlight-existing-path-argument-is-path"
    "A non-first word resolving to an existing path is highlighted as :path."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p t)))
      (let ((spans (nshell.presentation:highlight-line "ls /tmp")))
        (expect :path :to-be (nshell.presentation:highlight-span-role (second spans))))))

  (it "highlight-glob-argument-is-not-checked-for-a-path"
    "A word containing a glob character is no :path even when paths resolve."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p t)))
      (let ((spans (nshell.presentation:highlight-line "ls *.txt")))
        (expect :expansion :to-be (nshell.presentation:highlight-span-role (second spans)))
        (expect :argument :to-be (nshell.presentation:highlight-span-role (third spans))))))

  (it "highlight-assignment-word-is-not-an-error"
    "A leading FOO=bar assignment word is a variable assignment, never an error."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil)))
      (expect :variable :to-be (%highlight-first-role "FOO=bar"))))

  (it "highlight-path-like-first-word-checks-probe-file"
    "An unresolved first word starting with ./ falls back to a path check."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p*
            (%constant-path-exists-p t)))
      (expect :command :to-be (%highlight-first-role "./run.sh"))))

  (it "highlight-path-like-first-word-errors-when-unresolvable"
    "An unresolved first word starting with ./ that does not exist is :error."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p*
            (%constant-path-exists-p nil)))
      (expect :error :to-be (%highlight-first-role "./run.sh"))))

  (it "highlight-nil-resolver-keeps-every-first-word-as-command"
    "With no resolver installed, every first word stays :command."
    (let ((nshell.presentation::*highlight-command-resolver* nil))
      (dolist (input (quote ("ls" "if" "./run.sh" "/bin/sh" "nosuchcmd" "$EDITOR")))
        (expect :command :to-be (%highlight-first-role input)))
      (expect :variable :to-be (%highlight-first-role "FOO=bar"))))

  (it "highlight-line-classifies-a-mixed-command-line"
    "A representative line mixes error, quote, variable, path, and comment roles."
    (let ((nshell.presentation::*highlight-command-resolver* (%constant-resolver nil))
          (nshell.presentation::*highlight-path-exists-p*
            (lambda (path) (string= path "/tmp"))))
      (let* ((input "nosuchcmd \"quoted\" $HOME /tmp # note")
             (spans (nshell.presentation:highlight-line input)))
        (expect :error :to-be (%highlight-span-role-at spans 0))
        (expect :quote :to-be (%highlight-span-role-at spans (search "quoted" input)))
        (expect :variable :to-be (%highlight-span-role-at spans (search "$HOME" input)))
        (expect :path :to-be (%highlight-span-role-at spans (search "/tmp" input)))
        (expect :comment :to-be (%highlight-span-role-at spans (search "# note" input))))))
  (it "e05-highlight-sexpression-uses-scanner-context-and-spans"
    "Scanner offsets map to line-relative spans, with distinct form roles and matching delimiters."
    (let* ((nshell.presentation::*highlight-command-resolver* nil)
           (buffer (format nil "~%(echo (list ~S))" "x"))
           (absolute-start 1)
           (line (subseq buffer absolute-start))
           (head-classifier (lambda (head)
                              (if (string= head "echo") :command-island :host-form)))
           (scan-result
             (nshell.domain.parsing:scan-input
              buffer :reader-context :sexp :head-classifier head-classifier))
           (cursor-scan-result
             (nshell.domain.parsing:scan-input
              buffer :cursor absolute-start :reader-context :sexp
              :head-classifier head-classifier))
           (spans
             (nshell.presentation:highlight-line
              line :scan-result scan-result :absolute-start absolute-start))
           (cursor-spans
             (nshell.presentation:highlight-line
              line :scan-result cursor-scan-result :cursor-position absolute-start
              :absolute-start absolute-start))
           (unmatched-input "(echo")
           (unmatched-scan-result
             (nshell.domain.parsing:scan-input
              unmatched-input :reader-context :sexp :head-classifier head-classifier))
           (unmatched-spans
             (nshell.presentation:highlight-line
              unmatched-input :scan-result unmatched-scan-result))
           (unmatched-open-span
             (find 0 unmatched-spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (command-span
             (find (search "echo" line) spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (host-span
             (find (search "list" line) spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (string-start (position #\" line))
           (string-span
             (find string-start spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (open-span
             (find 0 spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (close-span
             (find (1- (length line)) spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (cursor-open-span
             (find 0 cursor-spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (cursor-close-span
             (find (1- (length line)) cursor-spans
                   :key (lambda (span) (nshell.presentation:highlight-span-start span))))
           (command-role (nshell.presentation:highlight-span-role command-span))
           (host-role (nshell.presentation:highlight-span-role host-span))
           (string-role (nshell.presentation:highlight-span-role string-span))
           (cursor-open-role (nshell.presentation:highlight-span-role cursor-open-span))
           (cursor-close-role (nshell.presentation:highlight-span-role cursor-close-span)))
      (expect (search "echo" line) :to-equal (nshell.presentation:highlight-span-start command-span))
      (expect (+ (search "echo" line) (length "echo")) :to-equal (nshell.presentation:highlight-span-end command-span))
      (expect (search "list" line) :to-equal (nshell.presentation:highlight-span-start host-span))
      (expect (+ (search "list" line) (length "list")) :to-equal (nshell.presentation:highlight-span-end host-span))
      (expect string-start :to-equal (nshell.presentation:highlight-span-start string-span))
      (expect (+ string-start 3) :to-equal (nshell.presentation:highlight-span-end string-span))
      (expect :command :to-be command-role)
      (expect :host-form :to-be host-role)
      (expect :quote :to-be string-role)
      (expect :matching-delimiter :to-be cursor-open-role)
      (expect :matching-delimiter :to-be cursor-close-role)
      (expect :bracket-1 :to-be (nshell.presentation:highlight-span-role open-span))
      (expect :bracket-1 :to-be (nshell.presentation:highlight-span-role close-span))
      (expect :error :to-be (nshell.presentation:highlight-span-role unmatched-open-span)))))

(describe "highlight-ansi-render-tests"
  (it "highlight-ansi-emits-one-reset-per-colored-span-and-none-for-empty"
    "Command and argument spans use their configured colors and reset independently."
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (let* ((input "echo hi")
             (theme (nshell.domain.configuration:default-theme))
             (rendered (nshell.presentation:highlight->ansi
                        (nshell.presentation:highlight-line input) input theme)))
        (expect (concatenate (quote string) (esc-sequence "[1;38;2;139;233;253m") "echo"
                             (esc-sequence "[0m") " " (esc-sequence "[38;2;189;147;249m") "hi" (esc-sequence "[0m"))
                :to-equal rendered)))))

(describe "repl-command-kind-tests"
  (it "repl-command-kind-recognizes-shell-keywords"
    "Control-flow words classify as :keyword before any table lookup."
    (with-repl-test-state
      (expect :keyword :to-be (nshell.presentation::%repl-command-kind "if"))
      (expect :keyword :to-be (nshell.presentation::%repl-command-kind "function"))))

  (it "repl-command-kind-recognizes-registered-builtins"
    "A name in the builtin registry classifies as :builtin."
    (with-repl-test-state
      (expect :builtin :to-be (nshell.presentation::%repl-command-kind "echo"))))

  (it "repl-command-kind-recognizes-session-tables"
    "Function, alias, and abbreviation session tables classify their entries."
    (with-repl-test-state
      (repl-test-define-function "myfun" '("echo hi"))
      (repl-test-define-alias "myalias" "echo hi")
      (setf (gethash "myabbr" nshell.presentation::*abbreviations*) "echo hi")
      (expect :function :to-be (nshell.presentation::%repl-command-kind "myfun"))
      (expect :alias :to-be (nshell.presentation::%repl-command-kind "myalias"))
      (expect :abbreviation :to-be (nshell.presentation::%repl-command-kind "myabbr"))))

  (it "repl-command-kind-tolerates-nil-tables"
    "A NIL session table is treated as empty rather than signalling."
    (let ((nshell.presentation::*aliases* nil)
          (nshell.presentation::*abbreviations* nil)
          (nshell.presentation::*environment* nil))
      (expect nil :to-be (nshell.presentation::%repl-command-kind "nosuchcmd"))))

  (it "repl-command-kind-finds-an-executable-on-path"
    "A name resolvable through the session's PATH classifies as :external."
    (let ((directory (%highlight-temp-directory "path")))
      (unwind-protect
           (progn
             (let ((program-path (concatenate 'string directory "mytool")))
               (with-open-file (stream program-path :direction :output
                                       :if-exists :supersede :if-does-not-exist :create)
                 (write-line "#!/bin/sh" stream))
               (sb-posix:chmod program-path #o700)
               (with-repl-test-state
                 (repl-test-set-env "PATH" directory)
                 (expect :external :to-be (nshell.presentation::%repl-command-kind "mytool"))
                 (expect nil :to-be (nshell.presentation::%repl-command-kind "nosuchtool")))))
        (when (probe-file directory)
          (host-kit:delete-directory-tree directory :if-does-not-exist :ignore))))))

;;; PATH lookups for highlighting are memoized per name and validated against
;;; PATH directory stamps taken once per prompt. These tests count per-directory
;;; searches and stamp calls through injected hooks, not through the classifier.

(defun %highlight-temp-directory (label)
  (let ((directory (format nil "~anshell-highlight-~a-~36r/"
                           (namestring (uiop:temporary-directory))
                           label
                           (random most-positive-fixnum (make-random-state t)))))
    (ensure-directories-exist directory)
    directory))

(defun %highlight-write-file (directory name mode)
  (let ((path (concatenate 'string directory name)))
    (with-open-file (stream path :direction :output
                                 :if-exists :supersede :if-does-not-exist :create)
      (write-line "#!/bin/sh" stream))
    (sb-posix:chmod path mode)
    path))

(defun %highlight-age-directory (directory)
  ;; An hour-old mtime is settled, and any later change gets a newer mtime.
  (let ((past (- (sb-posix:time) 3600)))
    (sb-posix:utimes (string-right-trim "/" directory) past past)))

(defun %highlight-kind (name)
  (nshell.presentation::%repl-command-kind name))

(defun %highlight-new-prompt ()
  (nshell.presentation::refresh-repl-command-path-stamps))

(defmacro with-counting-path-lookups ((searches stamps now) &body body)
  "Run BODY in a REPL test state whose PATH searches (one per directory) are
counted in SEARCHES, stamp calls in STAMPS, and whose memo clock reads NOW."
  `(let* ((,searches 0)
          (,stamps 0)
          (,now (get-universal-time)))
     (let ((nshell.presentation::*repl-command-path-memo* (make-hash-table :test #'equal))
           (nshell.presentation::*repl-command-path-stamps* nil)
           (nshell.presentation::*repl-command-path-search-fn*
             (lambda (name directory)
               (incf ,searches)
               (host-kit:find-program name :path directory)))
           (nshell.presentation::*repl-command-path-stamp-fn*
             (lambda (directory)
               (incf ,stamps)
               (file-write-date directory)))
           (nshell.presentation::*repl-command-path-clock-fn*
             (lambda () ,now)))
       (with-repl-test-state
         ,@body))))

(describe "repl-command-kind-path-memo-tests"
  (it "repl-command-kind-does-not-search-again-for-a-repeated-name"
    "Each name is searched once; repeating it costs no search and no stat, and
a longer name typed after it is searched once like any new name."
    (let ((directory (%highlight-temp-directory "repeat")))
      (unwind-protect
           (progn
             (%highlight-write-file directory "mytool" #o700)
             (%highlight-age-directory directory)
             (with-counting-path-lookups (searches stamps now)
               (repl-test-set-env "PATH" (string-right-trim "/" directory))
               (%highlight-new-prompt)
               (expect 1 :to-equal stamps)
               (expect :external :to-be (%highlight-kind "mytool"))
               (expect :external :to-be (%highlight-kind "mytool"))
               (expect 1 :to-equal searches)
               (dolist (name '("m" "my" "myt" "m" "my" "myt"))
                 (expect nil :to-be (%highlight-kind name)))
               ;; Three new names on a one-directory PATH: three searches.
               (expect 4 :to-equal searches)
               (expect 1 :to-equal stamps)))
        (host-kit:delete-directory-tree directory :if-does-not-exist :ignore))))

  (it "repl-command-kind-finds-an-executable-added-to-a-path-directory"
    "A file added to a PATH directory changes its mtime, so after the next
prompt's stamp snapshot the memoized NIL is discarded and the name is found."
    (let ((directory (%highlight-temp-directory "added")))
      (unwind-protect
           (progn
             (%highlight-age-directory directory)
             (with-counting-path-lookups (searches stamps now)
               (repl-test-set-env "PATH" (string-right-trim "/" directory))
               (%highlight-new-prompt)
               (expect nil :to-be (%highlight-kind "newtool"))
               (%highlight-write-file directory "newtool" #o700)
               ;; Same prompt: the memo still answers.
               (expect nil :to-be (%highlight-kind "newtool"))
               (expect 1 :to-equal searches)
               (%highlight-new-prompt)
               (expect :external :to-be (%highlight-kind "newtool"))
               (expect 2 :to-equal searches)))
        (host-kit:delete-directory-tree directory :if-does-not-exist :ignore))))

  (it "repl-command-kind-sees-a-missing-path-directory-appear"
    "A missing PATH directory is memoized as missing; once it exists the next
prompt's stamp differs and the name is searched again."
    (let* ((parent (%highlight-temp-directory "appear"))
           (later (concatenate 'string parent "later/")))
      (unwind-protect
           (with-counting-path-lookups (searches stamps now)
             (repl-test-set-env "PATH" (string-right-trim "/" later))
             (%highlight-new-prompt)
             (expect nil :to-be (%highlight-kind "latetool"))
             (ensure-directories-exist later)
             (%highlight-write-file later "latetool" #o700)
             (%highlight-age-directory later)
             (%highlight-new-prompt)
             (expect :external :to-be (%highlight-kind "latetool"))
             (expect 2 :to-equal searches))
        (host-kit:delete-directory-tree parent :if-does-not-exist :ignore))))

  (it "repl-command-kind-searches-again-when-path-changes"
    "A different PATH value misses the memo, so the new directory is searched
at once; dropping it from PATH drops the name."
    (let ((first (%highlight-temp-directory "first"))
          (second (%highlight-temp-directory "second")))
      (unwind-protect
           (progn
             (%highlight-write-file second "othertool" #o700)
             (%highlight-age-directory first)
             (%highlight-age-directory second)
             (with-counting-path-lookups (searches stamps now)
               (let ((first-path (string-right-trim "/" first))
                     (second-path (string-right-trim "/" second)))
                 (repl-test-set-env "PATH" first-path)
                 (%highlight-new-prompt)
                 (expect nil :to-be (%highlight-kind "othertool"))
                 (expect 1 :to-equal searches)
                 (repl-test-set-env "PATH" (format nil "~a:~a" first-path second-path))
                 (expect :external :to-be (%highlight-kind "othertool"))
                 (expect 3 :to-equal searches)
                 (repl-test-set-env "PATH" first-path)
                 (expect nil :to-be (%highlight-kind "othertool")))))
        (host-kit:delete-directory-tree first :if-does-not-exist :ignore)
        (host-kit:delete-directory-tree second :if-does-not-exist :ignore))))

  (it "repl-command-kind-drops-aged-entries-for-permission-changes"
    "chmod does not change the directory mtime; the memo entry is dropped at the
first prompt after the maximum age, and the name is searched again."
    (let ((directory (%highlight-temp-directory "chmod")))
      (unwind-protect
           (let ((path (%highlight-write-file directory "plain" #o600)))
             (%highlight-age-directory directory)
             (with-counting-path-lookups (searches stamps now)
               (repl-test-set-env "PATH" (string-right-trim "/" directory))
               (%highlight-new-prompt)
               (expect nil :to-be (%highlight-kind "plain"))
               (sb-posix:chmod path #o700)
               (%highlight-new-prompt)
               (expect nil :to-be (%highlight-kind "plain"))
               (expect 1 :to-equal searches)
               (incf now (1+ nshell.presentation::*repl-command-path-memo-max-age-seconds*))
               (%highlight-new-prompt)
               (expect :external :to-be (%highlight-kind "plain"))
               (expect 2 :to-equal searches)))
        (host-kit:delete-directory-tree directory :if-does-not-exist :ignore))))

  (it "repl-command-kind-does-not-memoize-a-relative-path-element"
    "An empty PATH element means the working directory, so lookups through it
are searched every time and follow a cd."
    (let ((with-tool (%highlight-temp-directory "cwd-tool"))
          (without-tool (%highlight-temp-directory "cwd-empty")))
      (unwind-protect
           (progn
             (%highlight-write-file with-tool "cwdtool" #o700)
             (with-counting-path-lookups (searches stamps now)
               (repl-test-set-env "PATH" "/nonexistent-nshell-path:")
               (%highlight-new-prompt)
               (host-kit:call-with-working-directory
                (lambda ()
                  (expect :external :to-be (%highlight-kind "cwdtool"))
                  (expect :external :to-be (%highlight-kind "cwdtool")))
                with-tool)
               (host-kit:call-with-working-directory
                (lambda ()
                  (expect nil :to-be (%highlight-kind "cwdtool")))
                without-tool)
               (expect 6 :to-equal searches)))
        (host-kit:delete-directory-tree with-tool :if-does-not-exist :ignore)
        (host-kit:delete-directory-tree without-tool :if-does-not-exist :ignore))))

  (it "a-new-prompt-takes-path-stamps-without-a-key"
    "The stamp snapshot is taken by the prompt render that follows a command,
not by key handling."
    (with-counting-path-lookups (searches stamps now)
      (repl-test-set-env "PATH" "/nonexistent-nshell-a:/nonexistent-nshell-b")
      (let ((nshell.presentation::*prompt-hook-pending-p* t)
            (nshell.presentation::*input-state*
              (nshell.presentation::make-repl-input-state))
            (*standard-output* (make-broadcast-stream)))
        (nshell.presentation::render-prompt-cont))
      (expect 2 :to-equal stamps)
      (expect '("/nonexistent-nshell-a:/nonexistent-nshell-b" . #(:missing :missing))
              :to-equalp nshell.presentation::*repl-command-path-stamps*))))

(describe "repl-command-correction-tests"
  (it "edit-distance-within-one-covers-every-single-edit"
    (flet ((near (a b) (nshell.presentation::%edit-distance-within-one-p a b)))
      (expect (near "git" "gti") :to-be-truthy)
      (expect (near "git" "gi") :to-be-truthy)
      (expect (near "git" "gitt") :to-be-truthy)
      (expect (near "git" "got") :to-be-truthy)
      (expect (near "git" "git") :to-be-truthy)
      (expect (near "git" "grep") :to-be-falsy)
      (expect (near "echo" "ecoh") :to-be-truthy)
      (expect (near "echo" "eco") :to-be-truthy)
      (expect (near "echo" "chose") :to-be-falsy)
      (expect (near "" "a") :to-be-truthy)))

  (it "command-corrections-propose-builtins-one-edit-away"
    (with-repl-test-state
      (expect (member "echo" (nshell.presentation::%repl-command-corrections "ehco")
                      :test #'string=)
              :to-be-truthy)
      (expect (member "pwd" (nshell.presentation::%repl-command-corrections "pdw")
                      :test #'string=)
              :to-be-truthy)
      (expect (member "echo" (nshell.presentation::%repl-command-corrections "ECHO")
                      :test #'string=)
              :to-be-truthy)))

  (it "command-corrections-cover-keywords-and-session-tables"
    (with-repl-test-state
      (repl-test-define-alias "deploy" "echo deploying")
      (expect (member "deploy" (nshell.presentation::%repl-command-corrections "deploz")
                      :test #'string=)
              :to-be-truthy)
      (expect (member "while" (nshell.presentation::%repl-command-corrections "whle")
                      :test #'string=)
              :to-be-truthy)))

  (it "command-corrections-stay-empty-far-from-any-command"
    (let ((nshell.presentation::*aliases* nil)
          (nshell.presentation::*abbreviations* nil)
          (nshell.presentation::*environment* nil))
      (expect (nshell.presentation::%repl-command-corrections "zzqqxxjj") :to-be-null)
      (expect (nshell.presentation::%repl-command-corrections "") :to-be-null)))

  (it "command-corrections-return-at-most-three-names"
    (with-repl-test-state
      (expect (>= 3 (length (nshell.presentation::%repl-command-corrections "sit")))
              :to-be-truthy))))

(describe "highlight-path-probe-cache-tests"
  (it "repeated-probes-of-the-same-word-hit-the-cache"
    "Highlighting reclassifies the whole line per keystroke, so the same word
must not be stat-ed twice in a row."
    (let ((probes 0))
      (setf nshell.presentation::*highlight-path-probe-cache-stamp* nil)
      (with-rebound-function (nshell.presentation::%path-exists-on-disk-p
                              (lambda (path) (declare (ignore path)) (incf probes) nil))
        (nshell.presentation::%highlight-probe-path "/tmp/whatever")
        (nshell.presentation::%highlight-probe-path "/tmp/whatever")
        (expect 1 :to-equal probes))))

  (it "an-expired-cache-probes-again"
    (let ((probes 0))
      (setf nshell.presentation::*highlight-path-probe-cache-stamp* nil)
      (with-rebound-function (nshell.presentation::%path-exists-on-disk-p
                              (lambda (path) (declare (ignore path)) (incf probes) nil))
        (nshell.presentation::%highlight-probe-path "/tmp/whatever")
        (setf nshell.presentation::*highlight-path-probe-cache-stamp*
              (cons (car nshell.presentation::*highlight-path-probe-cache-stamp*) 0))
        (nshell.presentation::%highlight-probe-path "/tmp/whatever")
        (expect 2 :to-equal probes)))))

(describe "highlight-redirect-target-tests"
  (it "never colors a redirection target as a command"
    (let ((nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p*
            (lambda (path) (string= path "/dev/null"))))
      (flet ((role-of (input word)
               (let ((start (search word input :from-end t)))
                 (nshell.presentation:highlight-span-role
                  (find start (nshell.presentation:highlight-line input)
                        :key (function nshell.presentation:highlight-span-start))))))
        (dolist (row (quote (("echo a > /dev/null" "/dev/null" :path)
                             ("echo a >> out" "out" :argument)
                             ("cat < /dev/null" "/dev/null" :path)
                             ("echo a 2> /dev/null" "/dev/null" :path)
                             ("echo a &> out" "out" :argument)
                             ("> out echo" "echo" :command)
                             ("> out echo" "out" :argument)
                             ("echo a > out | wc" "wc" :command)
                             ("echo a 2>&1 | wc" "wc" :command)
                             ("echo a 2>&1 tail" "tail" :argument))))
          (destructuring-bind (input word role) row
            (expect (list input word (role-of input word))
                    :to-equal (list input word role))))))))

(defun %highlight-parts (input)
  "(TEXT ROLE BASE) of every highlight span of INPUT."
  (mapcar (lambda (span)
            (list (subseq input
                          (nshell.presentation:highlight-span-start span)
                          (nshell.presentation:highlight-span-end span))
                  (nshell.presentation:highlight-span-role span)
                  (nshell.presentation::highlight-span-base span)))
          (nshell.presentation:highlight-line input)))

(describe "highlight-refined-role-tests"
  (it "splits escapes, wildcards, a leading tilde and quoted variables"
    (let ((nshell.presentation::*highlight-command-resolver* #'nshell.presentation::%repl-command-kind)
          (nshell.presentation::*highlight-path-exists-p*
            (lambda (path) (not (null (search "/demo" path))))))
      (with-repl-test-state
        (dolist (row '(("echo \"hi $HOME!\"" ("\"hi " :quote nil) ("$HOME" :variable nil)
                        ("!\"" :quote nil))
                       ("echo \"a\\$b ${X}\"" ("\"a" :quote nil) ("\\$" :escape :quote)
                        ("b " :quote nil) ("${X}" :variable nil) ("\"" :quote nil))
                       ("echo '$HOME \\n'" ("'$HOME \\n'" :quote nil))
                       ("echo a*.txt" ("a" :argument nil) ("*" :expansion :argument)
                        (".txt" :argument nil))
                       ("echo ~/demo" ("~" :expansion :path) ("/demo" :path nil))
                       ("echo a~b" ("a~b" :argument nil))
                       ("echo a\\ b" ("a" :argument nil) ("\\ " :escape :argument)
                        ("b" :argument nil))
                       ("echo \\*" ("\\*" :escape :argument))
                       ("echo --x=*" ("--x=" :option nil) ("*" :expansion :option))
                       ("echo a*(pwd *)" ("a" :argument nil) ("*" :expansion :argument)
                        ("(pwd *)" :argument nil))))
          (expect (rest row) :to-equal (rest (%highlight-parts (first row))))))))

  (it "keeps spans ordered, adjacent within words, and lossless"
    (let ((nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (dolist (input '("echo \"$" "echo \"$\"" "echo \"${x\"" "echo a\\"
                       "echo ~ * ? \\\\"
                       "echo \"\\\\\" '' \"\"" "a && b || c | d; e & # *"))
        (let ((spans (nshell.presentation:highlight-line input)))
          (loop for (left right) on spans
                while right
                do (expect (<= (nshell.presentation:highlight-span-end left)
                               (nshell.presentation:highlight-span-start right))
                           :to-be-truthy))
          (expect input :to-equal
                  (%strip-sgr-sequences
                   (nshell.presentation:highlight->ansi
                    spans input (nshell.domain.configuration:default-theme))))))))

  (it "separates logical operators from the other operators"
    (let ((nshell.presentation::*highlight-command-resolver* nil))
      (let ((parts (%highlight-parts "a && b || c | d; e &")))
        (dolist (text '("&&" "||"))
          (expect (list text :logical-operator :operator) :to-equal
                  (find text parts :key #'first :test #'string=)))
        (dolist (text '("|" ";" "&"))
          (expect (list text :operator nil) :to-equal
                  (find text parts :key #'first :test #'string=))))))

  (it "colors only the in of a for header as a keyword"
    (with-repl-test-state
      (let ((nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
        (flet ((in-roles (input)
                 (mapcar #'second (remove "in" (%highlight-parts input)
                                          :key #'first :test-not #'string=))))
          (expect '(:keyword) :to-equal (in-roles "for x in a b; echo $x; end"))
          (expect '(:keyword :argument) :to-equal (in-roles "for x in in"))
          (expect '(:argument) :to-equal (in-roles "echo x in a"))
          (expect '(:argument) :to-equal (in-roles "for in x"))))))

  (it "renders the refined roles in the Dracula colors"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p*
            (lambda (path) (not (null (search "/demo" path))))))
      (flet ((render (input)
               (nshell.presentation:highlight->ansi
                (nshell.presentation:highlight-line input) input
                (nshell.domain.configuration:default-theme))))
        (dolist (row '(("echo \"$HOME\"" "[38;2;80;250;123m" "$HOME")
                       ("echo *" "[38;2;80;250;123m" "*")
                       ("echo ~/demo" "[4;38;2;80;250;123m" "~")
                       ("echo a\\ b" "[38;2;255;121;198m" "\\ ")
                       ("a && b" "[38;2;80;250;123m" "&&")
                       ("a | b" "[38;2;255;184;108m" "|")))
          (destructuring-bind (input sgr text) row
            (expect (search (concatenate 'string (esc-sequence sgr) text (esc-sequence "[0m"))
                            (render input))
                    :to-be-truthy)))
        (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none))
          (expect "echo * a\\ b" :to-equal
                  (subseq (%strip-sgr-sequences (render "echo * a\\ b")) 0))
          (expect (search (esc-sequence "[3") (render "echo * a\\ b && c")) :to-be-null)))))

  (it "follows an individually set broader role and other presets"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (dracula (nshell.domain.configuration:default-theme)))
      (flet ((ansi (theme role base)
               (nshell.presentation::refined-theme-color->ansi theme role base))
             (set-role (theme role spec)
               (nshell.domain.configuration:theme-set-color theme role spec)))
        (let ((operator-red (set-role dracula :operator "ff0000")))
          (expect (esc-sequence "[38;2;255;0;0m") :to-equal
                  (ansi operator-red :logical-operator :operator))
          (expect (esc-sequence "[38;2;0;0;255m") :to-equal
                  (ansi (set-role operator-red :logical-operator "0000ff")
                        :logical-operator :operator))
          (expect (esc-sequence "[38;2;255;0;0m") :to-equal
                  (ansi (nshell.domain.configuration:theme-rename operator-red "mine")
                        :logical-operator :operator)))
        (let ((nord (nshell.domain.configuration:find-theme-preset "nord")))
          (expect (nshell.presentation:theme-color->ansi nord :operator) :to-equal
                  (ansi nord :logical-operator :operator)))))))

(describe "highlight changed input"
  (it "updates colors when the same input string changes"
    (:tags (quote (:p9-highlight)))
    (let ((nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
          (input (copy-seq "echo apple")))
      (expect :argument :to-be
              (%highlight-span-role-at (nshell.presentation:highlight-line input) 5))
      (replace input "echo -flag")
      (expect :option :to-be
              (%highlight-span-role-at (nshell.presentation:highlight-line input) 5))
      (replace input "echo $USER")
      (expect :variable :to-be
              (%highlight-span-role-at (nshell.presentation:highlight-line input) 5)))))

(describe "highlight token reuse"
  (it "preserves legacy spans and diagnostics for ordinary and here-document input"
    (:tags (quote (:p9-highlight)))
    (let ((nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (dolist (input (list "" "echo apple" "echo |" "echo 'unterminated"
                           "echo $USER --flag" "echo '<<'"
                           (format nil "echo one~%echo two")
                           (format nil "cat <<EOF~%body~%EOF")
                           (format nil "cat <<EOF~%end~%EOF")
                           (format nil "cat <<EOF~%unfinished")
                           (format nil "cat <<A <<B~%one~%A~%two~%B~%echo done")))
        (let* ((tokens (nshell.domain.parsing:tokenization-result-tokens
                        (nshell.domain.parsing:tokenize input)))
               (diagnostics (nshell.domain.parsing:parse-errors
                             (nshell.domain.parsing:parse-command-line input)))
               (expected (nshell.presentation::%highlight-tokens input tokens diagnostics))
               (actual (nshell.presentation:highlight-line input)))
          (expect (equalp expected actual) :to-be-truthy))))))
