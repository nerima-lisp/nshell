(in-package #:nshell/test)

;;; Examples kept: the "theme" builtin exercises the application-layer *THEME-APPLY-HANDLER* hook and the literal error wording ("unknown theme", "unknown role", "unknown token"), which T0 keeps as examples.  The pure functions behind it are covered in test-theme-style.lisp: find-theme-preset by the fixed example presets-resolve-by-name-and-share-the-role-set, and theme-set-color by the property pbt-theme-set-color-round-trips.

(describe "builtin-theme-tests"
  (it "theme-list-shows-every-preset-and-marks-the-current-one"
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (call-builtin context "theme" '("list"))
        (expect 0 :to-equal code)
        (dolist (name (nshell.domain.configuration:theme-preset-names))
          (expect (search name output) :to-be-truthy))
        (expect (search "* dracula" output) :to-be-truthy))))

  (it "theme-use-applies-the-named-preset-through-the-handler"
    (let ((applied nil))
      (let ((nshell.application:*theme-apply-handler*
              (lambda (theme) (setf applied theme))))
        (with-builtins-context (context)
          (multiple-value-bind (output code)
              (call-builtin context "theme" '("use" "dracula"))
            (declare (ignore output))
            (expect 0 :to-equal code)
            (expect "dracula" :to-equal
                    (nshell.domain.configuration:theme-name applied)))))))

  (it "theme-use-rejects-an-unknown-theme-name"
    (with-builtins-context (context)
      (assert-builtin-call (context "theme" '("use" "nosuchtheme"))
        :code 2
        :contains '("unknown theme" "theme list"))))

  (it "theme-set-updates-the-role-spec-through-the-handler"
    (let ((applied nil))
      (let ((nshell.application:*theme-apply-handler*
              (lambda (theme) (setf applied theme))))
        (with-builtins-context (context)
          (multiple-value-bind (output code)
              (call-builtin context "theme" '("set" "command" "red" "--bold"))
            (declare (ignore output))
            (expect 0 :to-equal code)
            (expect "red --bold" :to-equal
                    (nshell.domain.configuration:theme-color applied :command)))))))

  (it "theme-set-rejects-an-invalid-spec-with-the-parser-reason"
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (call-builtin context "theme" '("set" "command" "not-a-color"))
        (expect 2 :to-equal code)
        (expect (search "unknown token" output) :to-be-truthy))))

  (it "theme-set-rejects-an-unknown-role"
    (with-builtins-context (context)
      (assert-builtin-call (context "theme" '("set" "nosuchrole" "red"))
        :code 2
        :contains '("unknown role" "nosuchrole"))))

  (it "theme-show-lists-the-command-role-and-its-spec"
    (with-builtins-context (context)
      (multiple-value-bind (output code)
          (call-builtin context "theme" '("show"))
        (expect 0 :to-equal code)
        (expect (search "command" output) :to-be-truthy)
        (expect (search "8be9fd --bold" output) :to-be-truthy))))

  (it "theme-rejects-an-unrecognized-subcommand"
    (with-builtins-context (context)
      (assert-builtin-call (context "theme" '("frobnicate"))
        :code 1
        :contains '("usage")))))

(describe "default theme (ux/U1)"
  (it "starts with the dracula preset"
    (expect "dracula" :to-equal
            (nshell.domain.configuration:theme-name
             (nshell.domain.configuration:default-theme))))
  (it "colors the U1 roles with the U1 palette"
    (let ((theme (nshell.domain.configuration:default-theme)))
      (flet ((spec (role) (nshell.domain.configuration:theme-color theme role)))
        (expect "8be9fd --bold" :to-equal (spec :command))
        (expect "bd93f9 --underline" :to-equal (spec :path))
        (expect "ff79c6" :to-equal (spec :prompt-git))
        (expect "50fa7b --bold" :to-equal (spec :prompt-ok))
        (expect "ff5555 --bold" :to-equal (spec :prompt-error))
        (expect "f1fa8c" :to-equal (spec :quote))))))
