(in-package #:nshell/test)

(defun %make-shell-function-registry-test-binding (value)
  (nshell.application:make-shell-function-binding
   (lambda (context evaluated-command-args call-position)
     (declare (ignore context evaluated-command-args call-position))
     value)
   nil (princ-to-string value) nil nil))

(describe "shell-function-registry"
  (it "canonicalizes unescaped names and isolates escaped names"
    (let* ((registry (nshell.application:make-shell-function-registry))
           (plain-binding (%make-shell-function-registry-test-binding :plain))
           (escaped-binding (%make-shell-function-registry-test-binding :escaped)))
      (nshell.application:register-shell-function registry "MyFn" plain-binding)
      (nshell.application:register-shell-function registry "MyFn" escaped-binding
                                                  :escaped-p t)
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "myfn")
        (expect plain-binding :to-be binding)
        (expect t :to-be found-p))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "MyFn" :escaped-p t)
        (expect escaped-binding :to-be binding)
        (expect t :to-be found-p))))

  (it "searches lexical scopes from inner to outer and then global"
    (let* ((registry (nshell.application:make-shell-function-registry))
           (global-binding (%make-shell-function-registry-test-binding :global))
           (outer-binding (%make-shell-function-registry-test-binding :outer))
           (inner-binding (%make-shell-function-registry-test-binding :inner))
           (other-binding (%make-shell-function-registry-test-binding :other)))
      (nshell.application:register-shell-function registry "shared" global-binding)
      (nshell.application:register-shell-function registry "global-only" global-binding)
      (nshell.application:with-shell-functions ((shared outer-binding))
        (let ((outer-scope (nshell.application:active-shell-function-scope)))
          (multiple-value-bind (binding found-p)
              (nshell.application:peek-shell-function registry "shared"
                                                      :scope outer-scope)
            (expect outer-binding :to-be binding)
            (expect t :to-be found-p))
          (nshell.application:with-shell-functions
              ((shared inner-binding) (inner-only other-binding))
            (let ((scope (nshell.application:active-shell-function-scope)))
              (expect outer-scope :to-be
                      (nshell.application:shell-function-scope-parent scope))
              (multiple-value-bind (binding found-p)
                  (nshell.application:peek-shell-function registry "shared"
                                                          :scope scope)
                (expect inner-binding :to-be binding)
                (expect t :to-be found-p))
              (multiple-value-bind (binding found-p)
                  (nshell.application:peek-shell-function registry "inner-only"
                                                          :scope scope)
                (expect other-binding :to-be binding)
                (expect t :to-be found-p))
              (multiple-value-bind (binding found-p)
                  (nshell.application:peek-shell-function registry "global-only"
                                                          :scope scope)
                (expect global-binding :to-be binding)
                (expect t :to-be found-p))))
          (expect outer-scope :to-be
                  (nshell.application:active-shell-function-scope))))
      (expect nil :to-be (nshell.application:active-shell-function-scope))))

  (it "does not autoload on peek and retries lookup once after the hook"
    (let* ((hook-calls 0)
           (binding (%make-shell-function-registry-test-binding :autoloaded))
           (registry
             (nshell.application:make-shell-function-registry
              (make-hash-table :test #'equal)
              (lambda (hook-registry canonical-key)
                (incf hook-calls)
                (setf (gethash canonical-key
                               (nshell.application:shell-function-registry-global-table
                                hook-registry))
                      binding)))))
      (multiple-value-bind (found-binding found-p)
          (nshell.application:peek-shell-function registry "autoloaded")
        (expect nil :to-be found-binding)
        (expect nil :to-be found-p))
      (expect 0 :to-equal hook-calls)
      (multiple-value-bind (found-binding found-p)
          (nshell.application:lookup-shell-function registry "autoloaded")
        (expect binding :to-be found-binding)
        (expect t :to-be found-p))
      (expect 1 :to-equal hook-calls)
      (multiple-value-bind (found-binding found-p)
          (nshell.application:lookup-shell-function registry "AUTOLOADED")
        (expect binding :to-be found-binding)
        (expect t :to-be found-p))
      (expect 1 :to-equal hook-calls)))

  (it "calls a miss hook once and propagates its errors"
    (let* ((hook-calls 0)
           (hook-error (make-condition 'simple-error
                                       :format-control "autoload failed"
                                       :format-arguments nil))
           (registry
             (nshell.application:make-shell-function-registry
              (make-hash-table :test #'equal)
              (lambda (hook-registry canonical-key)
                (declare (ignore hook-registry))
                (incf hook-calls)
                (when (equal canonical-key "BROKEN")
                  (error hook-error))))))
      (multiple-value-bind (binding found-p)
          (nshell.application:lookup-shell-function registry "missing")
        (expect nil :to-be binding)
        (expect nil :to-be found-p))
      (expect 1 :to-equal hook-calls)
      (expect hook-error :to-be
              (handler-case
                  (nshell.application:lookup-shell-function registry "broken")
                (simple-error (condition) condition)))
      (expect 2 :to-equal hook-calls)))

  (it "registers a callable definition in the active shell context"
    (let* ((context (nshell.application:make-shell-context))
           (arguments
             (list (nshell.domain.parsing:make-evaluated-command-arg "first")
                   (nshell.domain.parsing:make-evaluated-command-arg "second"))))
      (let ((nshell.application::*current-user-evaluator-context* context))
        (nshell.application:define-shell-function registry-defined (left right)
          (list left right nshell.application::*current-user-evaluator-position*)))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function
           (nshell.application:context-shell-function-registry context)
           "registry-defined")
        (expect t :to-be found-p)
        (expect '(left right) :to-equal
                (nshell.application:shell-function-binding-lambda-list binding))
        (expect "REGISTRY-DEFINED" :to-equal
                (nshell.application:shell-function-binding-display-name binding))
        (expect (list "first" "second" :stream) :to-equal
                (funcall (nshell.application:shell-function-binding-callable binding)
                         context arguments :stream)))))
  (it "preserves escaped string names in lexical bindings"
  (let* ((registry (nshell.application:make-shell-function-registry))
         (plain-global (%make-shell-function-registry-test-binding :plain))
         (escaped-global (%make-shell-function-registry-test-binding :escaped))
         (local-binding (%make-shell-function-registry-test-binding :local)))
    (nshell.application:register-shell-function registry "MixedCase" plain-global)
    (nshell.application:register-shell-function registry "MixedCase" escaped-global
                                                :escaped-p t)
    (nshell.application:with-shell-functions (("MixedCase" local-binding))
      (let ((scope (nshell.application:active-shell-function-scope)))
        (multiple-value-bind (binding found-p)
            (nshell.application:peek-shell-function registry "MixedCase"
                                                    :scope scope :escaped-p t)
          (expect local-binding :to-be binding)
          (expect t :to-be found-p))
        (multiple-value-bind (binding found-p)
            (nshell.application:peek-shell-function registry "mixedcase" :scope scope)
          (expect plain-global :to-be binding)
          (expect t :to-be found-p))))
    (multiple-value-bind (binding found-p)
        (nshell.application:peek-shell-function registry "MixedCase" :escaped-p t)
      (expect escaped-global :to-be binding)
      (expect t :to-be found-p))))
  (it "uses string and escaped symbol names as exact names"
    (let* ((context (nshell.application:make-shell-context))
           (registry
             (nshell.application:context-shell-function-registry context)))
      (let ((nshell.application::*current-user-evaluator-context* context))
        (nshell.application:define-shell-function "FOO" () :string-escaped)
        (nshell.application:define-shell-function |MixedCase| () :symbol-escaped))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "FOO" :escaped-p t)
        (expect t :to-be found-p)
        (expect "FOO" :to-equal
                (nshell.application:shell-function-binding-display-name binding))
        (expect :string-escaped :to-equal
                (funcall (nshell.application:shell-function-binding-callable binding)
                         context nil :value)))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "FOO")
        (expect nil :to-be binding)
        (expect nil :to-be found-p))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "MixedCase" :escaped-p t)
        (expect t :to-be found-p)
        (expect "MixedCase" :to-equal
                (nshell.application:shell-function-binding-display-name binding))
        (expect :symbol-escaped :to-equal
                (funcall (nshell.application:shell-function-binding-callable binding)
                         context nil :value)))
      (multiple-value-bind (binding found-p)
          (nshell.application:peek-shell-function registry "mixedcase")
        (expect nil :to-be binding)
        (expect nil :to-be found-p)))))
(describe "shell-function-directory-autoload"
  (it "loads a real XDG function file into the shell-function registry"
    (host-kit:with-temporary-directory (config-home)
      (let* ((functions-directory
               (merge-pathnames
                #P"nshell/functions/"
                (uiop:ensure-directory-pathname config-home)))
             (function-file
               (merge-pathnames "autoloaded-from-directory.nsh"
                                functions-directory)))
        (ensure-directories-exist function-file)
        (with-open-file (stream function-file
                                :direction :output
                                :if-exists :supersede
                                :if-does-not-exist :create)
          (write-line "(defun autoloaded-from-directory (value) (values value 42))" stream))
        (let* ((environment
                 (nshell.domain.environment:env-set
                  (nshell.domain.environment:make-default-environment)
                  "XDG_CONFIG_HOME"
                  (namestring config-home)
                  t))
               (context
                 (nshell.application:make-shell-context
                  :environment environment))
               (registry
                 (nshell.application:context-shell-function-registry context)))
          (multiple-value-bind (binding found-p)
              (nshell.application:lookup-shell-function
               registry "autoloaded-from-directory")
            (expect t :to-be found-p)
            (expect (namestring function-file)
                    :to-equal
                    (namestring
                     (nshell.application:shell-function-binding-source-path
                      binding)))
            (progn
              (expect (quote ("VALUE"))
              :to-equal
              (mapcar (function symbol-name)
                      (nshell.application:shell-function-binding-lambda-list binding)))
              (expect (list "loaded") :to-equal
                      (multiple-value-list
                       (funcall
                        (nshell.application:shell-function-binding-callable binding)
                        context
                        (list
                         (nshell.domain.parsing:make-evaluated-command-arg "loaded"))
                        :value))))))))
    (host-kit:with-temporary-directory (config-home)
      (let* ((file (merge-pathnames #P"nshell/functions/p2-autoload-cmd.nsh"
                                    (uiop:ensure-directory-pathname config-home)))
             (environment (nshell.domain.environment:env-set
                           (nshell.domain.environment:make-default-environment)
                           "XDG_CONFIG_HOME" (namestring config-home) t))
             (context (nshell.application:make-shell-context :environment environment)))
        (ensure-directories-exist file)
        (with-open-file (stream file :direction :output :if-exists :supersede)
          (write-line "(defcmd p2-autoload-cmd () (status (false)))" stream))
        (multiple-value-bind (binding found-p)
            (nshell.application:lookup-shell-function
             (nshell.application:context-shell-function-registry context) "p2-autoload-cmd")
          (expect t :to-be found-p)
          (expect 1 :to-equal
                  (nshell.application::call-shell-function-status binding context nil :stream))))))
  (it "rejects unsupported substitution in an autoloaded function file"
    (host-kit:with-temporary-directory (config-home)
      (let* ((file (merge-pathnames #P"nshell/functions/p2-reject.nsh" (uiop:ensure-directory-pathname config-home)))
             (environment (nshell.domain.environment:env-set (nshell.domain.environment:make-default-environment)
                                                              "XDG_CONFIG_HOME" (namestring config-home) t))
             (context (nshell.application:make-shell-context :environment environment)))
        (ensure-directories-exist file)
        (with-open-file (stream file :direction :output :if-exists :supersede)
          (write-line "(defcmd p2-reject () (echo $(if true; echo y; end)))" stream))
        (let ((condition (handler-case
                             (progn (nshell.application:lookup-shell-function
                                     (nshell.application:context-shell-function-registry context) "p2-reject") nil)
                           (nshell.domain.parsing:unsupported-syntax-error (error) error))))
          (expect condition :to-be-truthy)
          (when condition
            (expect "E_UNSUPPORTED_SYNTAX" :to-equal (nshell.domain.error-codes:condition-error-code condition))))))))

(defun %evaluate-function-registry-repl-source (source)
  (let ((code nil))
    (values (capture-standard-output
              (setf code
                    (nshell.presentation::%evaluate-repl-reader-submission
                     source
                     (nshell.presentation::%repl-reader-context-for-source source))))
            code)))

(defmacro %with-defined-greet-function (&body body)
  `(with-repl-test-state
     (repl-test-set-env "PATH" "")
     (nshell.presentation::seed-repl-completion-knowledge-base
      nshell.presentation::*kb*)
     (%evaluate-function-registry-repl-source "(defun greet () (format t \"hi~%\"))")
     ,@body))

(defun %function-registry-completion-texts (buffer)
  (multiple-value-bind (state candidates)
      (nshell.presentation::%refresh-completion-session-state
       (nshell.presentation::make-input-state :buffer buffer
                                              :cursor-pos (length buffer)))
    (values (mapcar #'nshell.domain.completion:candidate-text candidates)
            (nshell.presentation::input-state-buffer state))))

(describe "defun-function-visibility"
  (it "highlights a defun function as a function"
    (%with-defined-greet-function
      (expect :function :to-be (nshell.presentation::%repl-command-kind "greet"))))

  (it "completes a defun function name"
    (%with-defined-greet-function
      (multiple-value-bind (texts buffer)
          (%function-registry-completion-texts "gree")
        (expect (or (and (member "greet" texts :test #'string=) t)
                    (eql 0 (search "greet" buffer)))
                :to-be-truthy))))

  (it "lists and shows a defun function with functions"
    (%with-defined-greet-function
      (expect (format nil "greet~%")
              :to-equal (%evaluate-function-registry-repl-source "functions"))
      (expect (search "(defun greet ()"
                      (%evaluate-function-registry-repl-source "functions greet"))
              :to-be-truthy)))

  (it "forgets a defun function erased with functions -e"
    (%with-defined-greet-function
      (expect :function :to-be (nshell.presentation::%repl-command-kind "greet"))
      (%evaluate-function-registry-repl-source "functions -e greet")
      (expect nil :to-be (nshell.presentation::%repl-command-kind "greet")))))

(defmacro %with-evaluated-repl-lines (lines &body body)
  `(with-repl-test-state
     (dolist (line ,lines)
       (%evaluate-function-registry-repl-source line))
     ,@body))

(describe "defun-function-scope"
  (it "keeps set -l and a new variable inside the function"
    (%with-evaluated-repl-lines
        '("(defun scope-new () (set -l P2_LOCAL 1) (set P2_NEW 2))" "(scope-new)")
      (expect nil :to-equal (repl-test-env "P2_LOCAL"))
      (expect nil :to-equal (repl-test-env "P2_NEW"))))

  (it "scopes a function called as a command line"
    (%with-evaluated-repl-lines
        '("(defun scope-line () (set -l P2_LOCAL 1) (set P2_NEW 2))" "scope-line")
      (expect nil :to-equal (repl-test-env "P2_LOCAL"))
      (expect nil :to-equal (repl-test-env "P2_NEW"))))

  (it "keeps set -g and updates a variable the caller already has"
    (%with-evaluated-repl-lines
        '("set P2_SEEN before"
          "(defun scope-reach () (set -g P2_GLOBAL g) (set P2_SEEN after))"
          "scope-reach")
      (expect "g" :to-equal (repl-test-env "P2_GLOBAL"))
      (expect "after" :to-equal (repl-test-env "P2_SEEN"))))

  (it "keeps a new export and the directory change after the call"
    ;; cd moves the test process too, so put it back for the tests after this.
    (let ((start (host-kit:getcwd)))
      (unwind-protect
           (%with-evaluated-repl-lines
               '("(defun scope-keep () (export P2_EXPORT=e) (export P2_EMPTY) (cd \"/\"))"
                 "scope-keep")
             (expect "e" :to-equal (repl-test-env "P2_EXPORT"))
             (expect "" :to-equal (repl-test-env "P2_EMPTY"))
             (expect "/" :to-equal (repl-test-env "PWD"))
             (expect (repl-test-env "OLDPWD") :to-be-truthy))
        (host-kit:chdir start))))

  (it "passes a prefix assignment to a function called from a function"
    (with-builtins-context (context)
      (%define-scope-test-functions
       context
       "(defun scope-read () (echo $P2_PREFIX))")
      (nshell.application:register-shell-function
       (nshell.application:context-shell-function-registry context)
       "scope-pass"
       (nshell.application:make-shell-function-binding
        (lambda (call-context arguments position)
          (declare (ignore arguments position))
          (nshell.application::%call-with-function-scope
           call-context
           (lambda ()
             (let ((output (nshell.application:source-lines-to-stream
                            call-context '("P2_PREFIX=seen scope-read"))))
               (when output
                 (write-string output)))))
          (values nil 0))
        nil "scope-pass" nil nil))
      (expect (format nil "seen~%") :to-equal
              (%call-scope-test-function context "scope-pass")))))
