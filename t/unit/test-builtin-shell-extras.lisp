(in-package #:nshell/test)

(describe "builtin-directory-stack-tests"
  (it "pushd-and-popd-round-trip-the-directory-stack"
    "pushd DIR changes directory and remembers the old one; popd reverses it."
    (let ((nshell.application::*directory-stack* nil)
          (current-cwd "/start"))
      (with-temporary-functions
          (('host-kit:getcwd (lambda () (pathname current-cwd)))
           ('host-kit:chdir (lambda (path) (setf current-cwd (namestring (pathname path))))))
        (with-builtins-context (context)
          (assert-builtin-call (context "pushd" '("/a"))
            :code 0 :output-null t)
          (expect "/a" :to-equal current-cwd)
          (assert-builtin-call (context "dirs" nil)
            :code 0 :output (format nil "/a /start~%"))
          (assert-builtin-call (context "popd" nil)
            :code 0 :output-null t)
          (expect "/start" :to-equal current-cwd)
          (assert-builtin-call (context "popd" nil)
            :code 1 :contains '("popd: directory stack empty"))))))

  (it "pushd-with-no-argument-swaps-current-directory-with-stack-top"
    "A bare pushd swaps the current directory with the top of the stack."
    (let ((nshell.application::*directory-stack* nil)
          (current-cwd "/start"))
      (with-temporary-functions
          (('host-kit:getcwd (lambda () (pathname current-cwd)))
           ('host-kit:chdir (lambda (path) (setf current-cwd (namestring (pathname path))))))
        (with-builtins-context (context)
          (assert-builtin-call (context "pushd" '("/a"))
            :code 0 :output-null t)
          (assert-builtin-call (context "pushd" nil)
            :code 0 :output-null t)
          (expect "/start" :to-equal current-cwd)
          (assert-builtin-call (context "dirs" nil)
            :code 0 :output (format nil "/start /a~%"))))))

  (it "pushd-with-no-argument-and-an-empty-stack-fails"
    "pushd with no argument and nothing on the stack has nowhere to swap to."
    (let ((nshell.application::*directory-stack* nil))
      (with-builtins-context (context)
        (assert-builtin-call (context "pushd" nil)
          :code 1 :contains '("pushd: no other directory")))))

  (it "pushd-popd-and-dirs-reject-extra-arguments"
    "Each builtin's own usage form is reported before any directory is touched."
    (with-builtins-context (context)
      (assert-builtin-call (context "pushd" '("/a" "/b"))
        :code 2 :contains '("usage: pushd"))
      (assert-builtin-call (context "popd" '("extra"))
        :code 2 :contains '("usage: popd"))
      (assert-builtin-call (context "dirs" '("extra"))
        :code 2 :contains '("usage: dirs"))))

  (it "dirs-collapses-the-home-prefix-to-a-tilde"
    "dirs shortens any stack entry under $HOME the way the prompt does."
    (let ((nshell.application::*directory-stack* nil)
          (current-cwd "/home/test/project"))
      (with-temporary-function
          ('host-kit:getcwd (lambda () (pathname current-cwd)))
        (with-builtins-context-environment
            (context (make-test-builtins-context) ("HOME" "/home/test"))
          (assert-builtin-call (context "dirs" nil)
            :code 0 :output (format nil "~~/project~%")))))))

(describe "builtin-functions-tests"
  (it "functions-with-no-arguments-lists-names-only-sorted"
    "Bare `functions` lists just the names, one per line."
    (with-builtins-context (context)
      (define-test-shell-function context "greet" "echo hi")
      (define-test-shell-function context "bye" "echo bye")
      (assert-builtin-call (context "functions" nil)
        :code 0
        :output (format nil "bye~%greet~%"))))

  (it "functions-with-a-name-prints-its-reconstructed-source"
    "functions NAME shows the source file (when known) and the function body."
    (with-builtins-context (context)
      (nshell.application:register-shell-function
       (nshell.application:context-shell-function-registry context)
       "greet"
       (nshell.application:make-shell-function-binding
        (lambda (context arguments position)
          (declare (ignore context arguments position)))
        nil "greet" "/tmp/greet.nsh" nil "(defun greet () (echo hi))"))
      (multiple-value-bind (output code) (call-builtin context "functions" '("greet"))
        (expect 0 :to-equal code)
        (expect (search "# Defined in /tmp/greet.nsh" output) :to-be-truthy)
        (expect (search "(defun greet () (echo hi))" output) :to-be-truthy))
      (assert-builtin-call (context "functions" '("missing"))
        :code 1
        :contains '("functions: missing: not a function"))))

  (it "functions-erase-removes-a-defined-function"
    "functions -e NAME erases the function; without a name it reports usage."
    (with-builtins-context (context)
      (define-test-shell-function context "greet" "echo hi")
      (assert-builtin-call (context "functions" '("-e" "greet"))
        :code 0 :output-null t)
      (expect (nth-value 1 (find-test-shell-function context "greet"))
              :to-be-falsy)
      (assert-builtin-call (context "functions" '("-e"))
        :code 2
        :contains '("functions: -e requires a name"))))

  (it "builtin-bypasses-functions-and-aliases"
    "builtin NAME dispatches straight to the registered handler, ignoring any
function of the same name."
    (with-builtins-context (context)
      (define-test-shell-function context "echo" "echo shadowed")
      (assert-builtin-call (context "builtin" '("echo" "real"))
        :code 0 :output (format nil "real~%"))
      (assert-builtin-call (context "builtin" '("not-a-builtin"))
        :code 1 :contains '("builtin: not-a-builtin: not a builtin"))
      (assert-builtin-call (context "builtin" nil)
        :code 2 :contains '("usage: builtin")))))

(describe "builtin-history-nil-tests"
  (it "history-subcommands-treat-a-nil-history-as-empty-rather-than-crashing"
    "Batch mode (`nshell --command ...`) builds a context with no history object;
every subcommand must degrade to empty results instead of signalling."
    (let ((context (make-test-shell-context :history nil)))
      (assert-builtin-call (context "history" nil)
        :code 0 :output-null t)
      (assert-builtin-call (context "history" '("search" "git"))
        :code 0 :output-null t)
      (assert-builtin-call (context "history" '("delete" "git" "status"))
        :code 0 :output (format nil "0~%"))
      (assert-builtin-call (context "history" '("clear"))
        :code 0 :output-null t)
      (assert-builtin-call (context "history" '("size"))
        :code 0 :output (format nil "0~%"))
      (assert-builtin-call (context "history" '("search"))
        :code 1 :contains '("history: usage:")))))

(describe "builtin-complete-line-tests"
  (it "complete-C-lists-completions-for-the-given-line-one-per-line"
    "complete -C LINE is the scriptable completion entry point: it prints
candidates, one per line, and exits 0."
    (with-builtins-context (context)
      (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "ech"))
        (expect 0 :to-equal code)
        (expect (search "echo" output) :to-be-truthy))))

  (it "complete-C-falls-back-instead-of-crashing-on-a-nil-knowledge-base"
    "Batch mode never seeds a knowledge base; -C must still exit 0 -- falling
back to PATH/filesystem candidates -- rather than signalling on a NIL kb."
    (let ((context (make-test-shell-context :knowledge-base nil)))
      (assert-builtin-call (context "complete" '("-C" "ech"))
        :code 0)))

  (it "complete-C-requires-a-line-argument"
    "complete -C with no line reports a usage error rather than crashing."
    (with-builtins-context (context)
      (assert-builtin-call (context "complete" '("-C"))
        :code 2
        :contains '("complete: -C requires a line"))))

  (it "complete-C-ssh-reads-hosts-from-the-ssh-files-under-home"
    "complete -C \"ssh \" passes $HOME to the SSH host lister, which reads
.ssh/config and .ssh/known_hosts; patterns, negations and hashed entries are
skipped."
    (host-kit:with-temporary-directory (home)
      (let ((ssh-directory (merge-pathnames ".ssh/" (uiop:ensure-directory-pathname home))))
        (ensure-directories-exist ssh-directory)
        (with-open-file (stream (merge-pathnames "config" ssh-directory)
                                :direction :output :if-exists :supersede)
          (format stream "Host scenario-build-host *.example !private~%  HostName build.invalid~%"))
        (with-open-file (stream (merge-pathnames "known_hosts" ssh-directory)
                                :direction :output :if-exists :supersede)
          (format stream "scenario-known-host ssh-ed25519 placeholder-key~%")
          (format stream "|1|scenario-hashed|checksum ssh-ed25519 placeholder-key~%")))
      (with-builtins-context-environment
          (context (make-test-builtins-context) ("HOME" (namestring home)))
        (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "ssh "))
          (expect 0 :to-equal code)
          (expect (search "scenario-build-host" output) :to-be-truthy)
          (expect (search "scenario-known-host" output) :to-be-truthy)
          (expect (search "scenario-hashed" output) :to-be-falsy)
          (expect (search "*.example" output) :to-be-falsy)))))

  (it "complete-c-lazily-creates-a-knowledge-base-when-the-session-has-none"
    "complete -c ... (registering a completion) must not crash in batch mode
either, where the session's knowledge base starts out NIL."
    (let ((context (make-test-shell-context :knowledge-base nil)))
      (assert-builtin-call (context "complete" '("-c" "deploy" "-f" "--dry-run"))
        :code 0 :output-null t)
      (expect (nshell.application:shell-context-knowledge-base context) :to-be-truthy)
      (assert-builtin-call (context "complete" '("-c" "deploy" "--erase"))
        :code 0 :output-null t))))

(describe "batch-session-seeding-tests"
  (it "batch-state-seeds-status-and-the-completion-knowledge-base"
    "A batch session starts with $status at 0 and a knowledge base, so scripts can
read $status and call complete -C without an interactive session."
    (with-repl-test-state
      (nshell.presentation::%initialize-batch-state)
      (expect "0" :to-equal
              (nshell.domain.environment:env-get nshell.presentation::*environment* "status"))
      (expect "0" :to-equal
              (nshell.domain.environment:env-get nshell.presentation::*environment* "?"))
      (expect (nshell.domain.completion:kb-command-present-p nshell.presentation::*kb* "echo")
              :to-be-truthy)
      (expect (nshell.domain.configuration:config-p nshell.presentation::*config*)
              :to-be-truthy)
      (expect (functionp nshell.application:*theme-apply-handler*) :to-be-truthy)
      (expect (functionp nshell.application:*bind-table-handler*) :to-be-truthy)
      (expect (functionp nshell.application:*prompt-format-apply-handler*)
              :to-be-truthy))))

(defun list-directory-files-through-cache (directory)
  (nshell.infrastructure.acl::%cached-directory-listing
   :files directory #'host-kit:directory-files))

(defun list-subdirectories-through-cache (directory)
  (nshell.infrastructure.acl::%cached-directory-listing
   :subdirectories directory #'host-kit:subdirectories))

(describe "directory-listing-cache-tests"
  (it "repeated-listings-of-an-unchanged-directory-read-the-directory-once"
    "Completion lists a directory per keystroke, so the second read of an
unchanged directory must come from the cache."
    (let ((reads 0)
          (stamp '(1 2 3 4 5 6)))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (host-kit:directory-files
                              (lambda (directory)
                                (declare (ignore directory))
                                (incf reads)
                                (list "a.txt")))
        (with-rebound-function (nshell.infrastructure.acl::%directory-listing-stamp
                                (lambda (directory)
                                  (declare (ignore directory))
                                  (copy-list stamp)))
          (expect '("a.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (expect '("a.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (expect 1 :to-equal reads)))))

  (it "a-changed-directory-stamp-invalidates-the-entry"
    (let ((reads 0)
          (stamp '(1 2 3 4 5 6)))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (host-kit:directory-files
                              (lambda (directory)
                                (declare (ignore directory))
                                (incf reads)
                                (list "a.txt")))
        (with-rebound-function (nshell.infrastructure.acl::%directory-listing-stamp
                                (lambda (directory)
                                  (declare (ignore directory))
                                  (copy-list stamp)))
          (list-directory-files-through-cache "/tmp/")
          (setf stamp '(1 2 3 4 5 7))
          (list-directory-files-through-cache "/tmp/")
          (expect 2 :to-equal reads)))))
  (it "a-symlink-target-kind-change-invalidates-the-entry"
    "A target changed outside the directory must invalidate its cached completion kind."
    (let ((reads 0)
          (stamp '(1 2 3 4 5 6))
          (target-kind :regular-file))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (nshell.infrastructure.acl::%filesystem-completion-symlink-target-kind
                              (lambda (entry)
                                (declare (ignore entry))
                                target-kind))
        (with-rebound-function (nshell.infrastructure.acl::%filesystem-completion-entry-lists
                                (lambda (directory)
                                  (declare (ignore directory))
                                  (incf reads)
                                  (list :files (if (eq target-kind :regular-file) '("link") nil)
                                        :subdirectories
                                        (if (eq target-kind :directory) '("link/") nil)
                                        :symlink-target-kinds
                                        (list (cons "link" target-kind)))))
          (with-rebound-function (nshell.infrastructure.acl::%directory-listing-stamp
                                  (lambda (directory)
                                    (declare (ignore directory))
                                    (copy-list stamp)))
            (expect nil :to-equal
                    (nshell.infrastructure.acl::cached-completion-subdirectories "/tmp/"))
            (setf target-kind :directory)
            (expect '("link/") :to-equal
                    (nshell.infrastructure.acl::cached-completion-subdirectories "/tmp/"))
            (expect 2 :to-equal reads))))))

  (it "a-symlink-to-an-unsearchable-directory-does-not-hide-its-siblings"
    "A symlink whose target cannot be stat'ed (EACCES, as with
/usr/sbin/weakpass_edit on macOS) is listed like a dangling symlink instead of
failing the listing of every other entry in its directory."
    (host-kit:with-temporary-directory (directory)
     (let* ((root (namestring directory))
            (listed (concatenate 'string root "listed/"))
            (locked (concatenate 'string root "locked/")))
      (ensure-directories-exist listed)
      (ensure-directories-exist locked)
      (unwind-protect
           (progn
             (with-open-file (stream (concatenate 'string listed "tool")
                                     :direction :output :if-does-not-exist :create)
               (write-line "#!/bin/sh" stream))
             (sb-posix:symlink (concatenate 'string locked "target")
                               (concatenate 'string listed "locked-link"))
             (sb-posix:chmod (string-right-trim "/" locked) #o000)
             ;; Root can stat through a mode-000 directory; the test needs EACCES.
             (unless (handler-case
                         (progn (sb-posix:stat (concatenate 'string locked "target")) nil)
                       (sb-posix:syscall-error (condition)
                         (= (sb-posix:syscall-errno condition) sb-posix:eacces)))
               (skip "stat through a mode-000 directory does not fail with EACCES here"))
             (nshell.infrastructure.acl:clear-directory-listing-cache)
             (expect '("locked-link" "tool") :to-equal
                     (sort (mapcar #'file-namestring
                                   (nshell.infrastructure.acl::cached-completion-directory-files
                                    listed))
                           #'string<)))
        (sb-posix:chmod (string-right-trim "/" locked) #o700)
        (nshell.infrastructure.acl:clear-directory-listing-cache)))))

  (it "a-subsecond-ctime-change-invalidates-the-entry"
    "A directory change can keep mtime and ctime seconds fixed while ctime nanoseconds change."
    (let ((reads 0)
          (stamp '(1 2 3 4 5 6)))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (host-kit:directory-files
                              (lambda (directory)
                                (declare (ignore directory))
                                (incf reads)
                                (if (= reads 1)
                                    '("before.txt")
                                    '("after.txt"))))
        (with-rebound-function (nshell.infrastructure.acl::%directory-listing-stamp
                                (lambda (directory)
                                  (declare (ignore directory))
                                  (copy-list stamp)))
          (expect '("before.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (setf stamp '(1 2 3 4 5 7))
          (expect '("after.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (expect 2 :to-equal reads)))))

  (it "a-missing-directory-stamp-bypasses-and-discards-the-cache"
    (let ((reads 0)
          (stamp '(1 2 3 4 5 6)))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (host-kit:directory-files
                              (lambda (directory)
                                (declare (ignore directory))
                                (case (incf reads)
                                  (1 '("first.txt"))
                                  (2 '("uncached.txt"))
                                  (otherwise '("after-recovery.txt")))))
        (with-rebound-function (nshell.infrastructure.acl::%directory-listing-stamp
                                (lambda (directory)
                                  (declare (ignore directory))
                                  (copy-list stamp)))
          (expect '("first.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (setf stamp nil)
          (expect '("uncached.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (setf stamp '(1 2 3 4 5 6))
          (expect '("after-recovery.txt") :to-equal
                  (list-directory-files-through-cache "/tmp/"))
          (expect 3 :to-equal reads)))))

  (it "an-unreadable-directory-name-bypasses-the-cache"
    (let ((reads 0))
      (nshell.infrastructure.acl:clear-directory-listing-cache)
      (with-rebound-function (host-kit:subdirectories
                              (lambda (directory)
                                (declare (ignore directory))
                                (incf reads)
                                nil))
        (with-rebound-function (nshell.infrastructure.acl::%directory-listing-cache-key
                                (lambda (kind directory)
                                  (declare (ignore directory))
                                  (cons kind nil)))
          (list-subdirectories-through-cache "/tmp/")
          (list-subdirectories-through-cache "/tmp/")
          (expect 2 :to-equal reads))))))

(describe "builtin-set-scope-tests"
  (it "set-rejects-universal-variables"
    "set -U/--universal is not supported and must not be silently accepted."
    (with-builtins-context (context)
      (assert-builtin-cases (context "set")
        (("-U" "X" "1")
         :code 2
         :output (format nil "set: universal variables are not supported~%"))
        (("--universal" "X" "1")
         :code 2
         :output (format nil "set: universal variables are not supported~%")))
      (expect (nshell.domain.environment:env-defined-p
               (nshell.application:shell-context-environment context) "X")
              :to-be-falsy)))

  (it "set-l-and-set-g-report-usage-without-a-name"
    "-l, -g, and -lx require a name the same way -x already does."
    (with-builtins-context (context)
      (assert-builtin-cases (context "set")
        (("-l") :code 1 :contains '("set: usage:"))
        (("-g") :code 1 :contains '("set: usage:"))
        (("-lx") :code 1 :contains '("set: usage:"))
        (("-gx") :code 1 :contains '("set: usage:")))))

  (it "a-local-variable-set-inside-a-function-does-not-leak-to-the-caller"
    "set -l inside a function call disappears once the call returns."
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set -l y 1" "echo $y"))))
        (expect (format nil "1~%") :to-equal output)
        (expect 0 :to-equal code))
      (expect (nshell.domain.environment:env-defined-p
               (nshell.application:shell-context-environment context) "y")
              :to-be-falsy)))

  (it "a-plain-set-inside-a-function-updates-the-caller-s-existing-variable"
    "With no scope flag, set finds a name already visible in the caller and
updates it there, so the change is still visible after the call returns."
    (with-builtins-context (context)
      (assert-builtin-call (context "set" '("Y" "1")) :code 0 :output-null t)
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set Y 2"))))
        (expect "" :to-equal output)
        (expect 0 :to-equal code))
      (expect "2" :to-equal
              (nshell.domain.environment:env-get
               (nshell.application:shell-context-environment context) "Y"))))

  (it "set-g-inside-a-function-reaches-the-caller-s-global-scope"
    "set -g always targets the outermost scope, creating a variable that
outlives the call even though it was never visible to the caller before."
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set -g Z 9"))))
        (expect "" :to-equal output)
        (expect 0 :to-equal code))
      (expect "9" :to-equal
              (nshell.domain.environment:env-get
               (nshell.application:shell-context-environment context) "Z"))))

  (it "set-lx-exports-a-local-variable-only-for-the-duration-of-the-call"
    "-lx combines local scope with export; the exported binding shows up in
a bare `set` listing during the call and is gone once it returns."
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set -lx K v" "set"))))
        (expect 0 :to-equal code)
        (expect (search "set -x K v" output) :to-be-truthy))
      (expect (nshell.domain.environment:env-defined-p
               (nshell.application:shell-context-environment context) "K")
              :to-be-falsy)))

  (it "a-local-shadow-wins-for-reads-and-for-set-e-reveals-the-outer-value"
    "A function-local binding shadows a caller variable of the same name;
erasing the local one with set -e reveals the shadowed outer value again."
    (with-builtins-context (context)
      (assert-builtin-call (context "set" '("N" "outer")) :code 0 :output-null t)
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set -l N inner" "echo $N" "set -e N" "echo $N"))))
        (expect (format nil "inner~%outer~%") :to-equal output)
        (expect 0 :to-equal code))
      (expect "outer" :to-equal
              (nshell.domain.environment:env-get
               (nshell.application:shell-context-environment context) "N"))))

  (it "a-nested-function-call-gets-its-own-scope"
    "An inner function's local variable does not shadow the outer function's
variable of the same name, and the inner call's own set -g still reaches all
the way to the top-level environment."
    (with-builtins-context (context)
      (nshell.application:register-shell-function
       (nshell.application:context-shell-function-registry context)
       "inner"
       (nshell.application:make-shell-function-binding
        (lambda (call-context arguments position)
          (declare (ignore arguments position))
          (nshell.application::%call-with-function-scope
           call-context
           (lambda ()
             (nshell.application:source-lines-to-stream
              call-context
              '("set -l a inner-local" "set -g shared g-value"))))
          (values nil 0))
        nil "inner" nil nil))
      (multiple-value-bind (output code)
          (nshell.application::%call-with-function-scope
           context
           (lambda ()
             (nshell.application:source-lines
              context
              '("set -l a outer-local" "inner" "echo $a"))))
        (expect (format nil "outer-local~%") :to-equal output)
        (expect 0 :to-equal code))
      (let ((environment (nshell.application:shell-context-environment context)))
        (expect (nshell.domain.environment:env-defined-p environment "a") :to-be-falsy)
        (expect "g-value" :to-equal (nshell.domain.environment:env-get environment "shared"))))))

(describe "scenario-builtin-completion-tests"
  (it "completes make targets from the current directory"
    (host-kit:with-temporary-directory (dir)
      (with-open-file (out (merge-pathnames "Makefile" dir) :direction :output :if-exists :supersede)
        (format out ".PHONY: scenario-test~%scenario-test: dependency~%~c@echo ignored-target:~%build deploy:~%%.o: %.c~%SOURCE := generated~%" #\Tab))
      (with-rebound-function (nshell.infrastructure.acl:current-working-directory
                              (lambda () (namestring dir)))
        (with-builtins-context (context)
          (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "make scenario"))
            (expect 0 :to-equal code)
            (expect (search "scenario-test" output) :to-be-truthy))
          (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "make i"))
            (expect 0 :to-equal code)
            (expect (search "ignored-target" output) :to-be-falsy))))))
  (it "completes variables and usernames from the shell environment"
    (with-builtins-context (context)
      (dolist (binding '(("USER" "scenario-user") ("LOGNAME" "scenario-user")
                         ("SCENARIO_COMPLETION_VALUE" "marker")))
        (multiple-value-bind (output code) (call-builtin context "set" binding)
          (expect output :to-be-null)
          (expect 0 :to-equal code)))
      (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "echo $SCENARIO_COMPLETION_"))
        (expect 0 :to-equal code)
        (expect (search "$SCENARIO_COMPLETION_VALUE" output) :to-be-truthy))
      (multiple-value-bind (output code) (call-builtin context "complete" '("-C" "cd ~scenario"))
        (expect 0 :to-equal code)
        (expect (search "~scenario-user/" output) :to-be-truthy)))))
