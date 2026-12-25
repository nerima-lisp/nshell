;;; Package definitions for configuration and prompt domain values.

(eval-when (:compile-toplevel :load-toplevel :execute)
  (defpackage #:nshell.domain.configuration
    (:documentation
     "Domain: user configuration and colour themes as values, including the
defaults used when the config file is absent. Parsing and writing the file is
nshell.infrastructure.persistence's job.")
    (:use #:cl)
    (:import-from #:nshell.util #:define-value-struct)
    (:export #:make-theme #:theme-color #:theme-name #:theme-set-color
             #:theme-p #:config-p
             #:make-config #:config-theme #:config-east-asian-ambiguous-width
             #:parse-east-asian-ambiguous-width
             #:default-theme #:default-config
             #:make-theme-from-entries #:theme-style #:theme-refined-style
             #:theme-roles
             #:theme-entries #:theme-rename
             #:theme-preset-names #:find-theme-preset
             #:parse-style-spec #:parse-style-color #:valid-style-spec-p
             #:invalid-style-spec #:invalid-style-spec-spec
             #:invalid-style-spec-reason
             #:text-style #:text-style-p #:text-style-foreground
             #:text-style-background #:text-style-bold #:text-style-dim
             #:text-style-italic #:text-style-underline #:text-style-reverse))

  (defpackage #:nshell.domain.prompting
    (:documentation
     "Domain: the prompt as a model -- hostname, directory, last exit code,
duration -- and the rules that turn it into left and right segment lists. Git
status and the clock arrive through the *GIT-STATUS-RESOLVER* and
*PROMPT-TIME-RESOLVER* hooks so that rendering a prompt stays deterministic.")
    (:use #:cl)
    (:import-from #:nshell.util #:define-value-struct)
    (:export #:nix-environment-proposals
             #:make-prompt-model #:prompt-model-hostname #:prompt-model-cwd
             #:prompt-model-directory #:prompt-model-exit-code
             #:prompt-model-remote-session-p #:prompt-model-user #:prompt-model-vi-mode
             #:prompt-model-duration-ms #:prompt-model-segments
             #:prompt-model-right-segments #:prompt-segment
             #:make-prompt-segment #:prompt-segment-text
             #:prompt-segment-kind #:*git-status-resolver*
             #:*prompt-time-resolver*
             #:render-prompt-model #:render-right-prompt-model
             #:parse-prompt-format #:render-prompt-format
             #:invalid-prompt-format #:invalid-prompt-format-segment
             #:+default-left-prompt-format+ #:+default-right-prompt-format+)))
