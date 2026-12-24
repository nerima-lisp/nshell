;;; nshell domain package definitions -- see package.lisp for the split's rationale.
;;; DDD architecture: domain/ must not import from application/, infrastructure/, or presentation/

(eval-when (:compile-toplevel :load-toplevel :execute)
(defpackage #:nshell.domain.execution
  (:documentation
   "Domain: commands, pipelines, pipeline plans, and jobs as values, together
with the job state machine that says which transitions between running,
stopped, and completed are legal. Creates no processes -- it describes what is
to be run and what state a run is in, and nshell.application drives it.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct)
  (:export
   ;; A single command
   #:make-command #:command-name #:command-args #:command-to-list
   ;; A pipeline of commands
   #:make-pipeline #:pipeline-p #:pipeline-commands
   #:pipeline-length #:pipeline-empty-p #:pipeline-single-command-p
   ;; The plan derived from a pipeline: which stage reads or writes a pipe
   #:make-pipeline-plan #:pipeline-plan-p #:pipeline-plan-stage-count
   #:pipeline-plan-commands #:pipeline-plan-stage-piped-input-p
   #:pipeline-plan-stage-piped-output-p
   ;; A job and what it is made of
   #:make-job #:job-id #:job-state #:job-pids #:job-known-pids #:job-last-pid
   #:job-pipefail-p
   #:job-pgid #:job-exit-code #:job-command-line #:job-command-display-string
   #:job-background-p
   ;; The job state machine
   #:job-state-valid-p #:job-state-transition
   #:job-running-p #:job-stopped-p #:job-completed-p
   ;; Recording what a run did
   #:job-register-background-processes #:job-record-runtime-metadata
   #:job-set-background-visible #:job-record-terminal-exit-code
   ;; Process groups
   #:valid-process-group-id-p #:job-control-pgid
   ;; Monitor lookup (the monitor itself lives in nshell.domain.job-control)
   #:make-job-monitor #:monitor-find-job))

(defpackage #:nshell.domain.parsing
  (:documentation
   "Domain: the shell grammar. Tokenizes a line, builds the AST, splits
redirections out of commands, and recognises the if/for/while/case/begin
control-flow forms, reporting incomplete input so the reader can ask for a
continuation line. A pure string-to-AST function with no filesystem access.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct)
  (:export #:command-node-assignment-words)
  (:export #:split-command-node-assignments)
  (:export #:text-span-forced-external-p)
  (:export #:tokenize #:shell-assignment-word-p #:parse-command-line
           #:shell-input-blank-p #:parenthesized-substitution-texts
           #:shell-word-separator-p #:shell-operator-separator-p
           #:shell-token-separator-p #:shell-command-separator-token-p
           #:+redirect-specs+ #:+redirect-fd-dup-specs+
           #:make-redirect-fd-dup-target
           #:redirect-fd-dup-target-p #:redirect-fd-dup-target-source
           #:redirect-fd-dup-target-target #:redirect-fd-dup-target-operator
           #:redirect-input-kind-p #:redirect-output-kind-p #:redirect-stderr-kind-p
           #:redirect-append-kind-p #:map-redirect-entries #:redirect-input-spec
           #:redirect-input-file-target #:redirect-output-spec
           #:redirect-stderr-spec #:redirect-output-p
           #:redirect-output-destinations
           #:redirect-output-destinations-p
           #:redirect-output-destinations-stdout-target
           #:redirect-output-destinations-stdout-mode
           #:redirect-output-destinations-stdout-endpoint
           #:redirect-output-destinations-stderr-target
           #:redirect-output-destinations-stderr-mode
           #:redirect-output-destinations-stderr-endpoint
           #:redirects-require-shell-wrapper-p
           #:shell-redirect-script
           #:tokenization-result-p
           #:tokenization-result-tokens
           #:tokenization-result-cursor-token
           #:tokenization-result-incomplete-p
           #:token-type #:token-value #:token-start #:token-end #:token-quote-style
           #:token-fragments #:make-token
           #:ast-node-type #:make-command-node #:make-pipeline-node
           #:command-node-p #:pipeline-node-p #:sequence-node-p
           #:command-node-command #:command-node-command-quote-style
           #:command-node-command-fragments #:command-node-args
           #:command-node-argument-forms
           #:command-node-redirects #:command-node-force-external-p
           #:sequence-node-commands #:pipeline-node-commands #:pipeline-node-edges
           #:pipeline-edge #:pipeline-edge-p #:make-pipeline-edge
           #:pipeline-edge-kind #:pipeline-edge-source-span
           #:sequence-node-separators
           #:command-node-arg-values #:split-command-node-redirects
           #:command-redirect-split-result-p
           #:command-redirect-split-result-clean-command
           #:command-redirect-split-result-redirects
           #:split-command-nodes-redirects
           #:command-list-redirect-split-result-p
           #:command-list-redirect-split-result-clean-commands
           #:command-list-redirect-split-result-redirects
           #:ast-node->command-line #:ast-node-span
           #:%balanced-substitution-end #:+control-flow-keywords+
           #:command-arg #:command-arg-p #:make-command-arg
           #:command-arg-value #:command-arg-quote-style #:command-arg-fragments #:command-arg-keyword-p
           #:command-arg-source-span
           #:command-value-form #:command-value-form-p
           #:make-command-value-form #:command-value-form-kind
           #:command-value-form-form #:command-value-form-source-span
           #:command-value-form-runs-lisp-p #:command-arg-glob-p
           #:command-fragment #:command-fragment-p #:make-command-fragment
           #:command-fragment-value #:command-fragment-quote-style
           #:command-fragment-escaped-positions
           #:evaluated-command-arg #:evaluated-command-arg-p
           #:make-evaluated-command-arg #:evaluated-command-arg-value
           #:evaluated-command-arg-source-span #:evaluated-command-arg-glob-p
           ast-redirect-entry ast-redirect-entry-p make-ast-redirect-entry
           ast-redirect-entry-kind ast-redirect-entry-file-descriptor
           ast-redirect-entry-target ast-redirect-entry-source-span
           ast-redirect-entry-source-order
           #:redirect-fd-target #:redirect-fd-target-p
           #:make-redirect-fd-target #:redirect-fd-target-file-descriptor
           #:redirect-fd-close-target #:redirect-fd-close-target-p
           #:make-redirect-fd-close-target
           #:redirect-heredoc-target #:redirect-heredoc-target-p
           #:make-redirect-heredoc-target #:redirect-heredoc-target-delimiter
           #:redirect-heredoc-target-body #:redirect-heredoc-target-expand-p
           #:redirect-heredoc-target-strip-tabs-p
           #:redirect-heredoc-target-body-span
           #:redirect-procsub-target #:redirect-procsub-target-p
           #:make-redirect-procsub-target #:redirect-procsub-target-direction
           #:redirect-procsub-target-form
           #:arg-value #:arg-quote-style #:arg-here-doc-literal-p
           #:sequence-node-command-separator
           #:sequence-node-command-separator-p
           #:sequence-node-command-separator-command
           #:sequence-node-command-separator-separator
           #:sequence-node-command-separators
           #:if-node-p #:if-node-condition #:if-node-then-branch #:if-node-else-branch
           #:for-node-p #:for-node-var-name #:for-node-in-values #:for-node-body
           #:while-node-p #:while-node-condition #:while-node-body
           #:case-clause #:case-clause-p #:make-case-clause
           #:case-clause-pattern #:case-clause-body
           #:case-node-p #:case-node-value #:case-node-clauses
           #:begin-end-node-p #:begin-end-node-body
           #:with-parsed-command-line #:with-parsed-command-line-case #:with-complete-command-line
           #:parse-complete-p #:parse-result-state #:parse-errors
           #:parse-error-messages #:format-parse-error-messages
           #:parse-result-ast #:parse-result-incomplete
           #:parse-diagnostic-kind #:parse-diagnostic-kind-p #:parse-diagnostic-message
           #:parse-diagnostic-start #:parse-diagnostic-end
           #:parse-diagnostic-token #:make-sequence-node #:command-arg-here-doc-literal-p #:read-submission #:submission-reader-context #:command-form->ast #:command-value-form-operand-span #:reader-result #:reader-result-p #:make-reader-result #:reader-result-form #:reader-result-source #:reader-result-source-span #:reader-result-form-span-map #:reader-result-source-path #:reader-result-source-map #:reader-result-symbol-origins #:reader-result-migration-cache #:sexp-reader-error #:mid-word-bar-error #:mid-word-bar-error-word-span #:mid-word-bar-error-rewrite #:sexp-reader-error-source-span #:sexp-reader-error-source-path #:sexp-reader-error-source-map #:sexp-reader-error-cause #:unsupported-syntax-error #:unsupported-syntax-error-head #:unsupported-syntax-error-rewrite #:signal-unsupported-syntax #:source-map-span #:scan-result-reader-error #:scan-result-mid-word-bar-error #:scan-input #:scan-result #:scan-result-p #:make-scan-result #:scan-result-status #:scan-result-tokens #:scan-result-open-delimiters #:scan-result-delimiter-pairs #:scan-result-invalid-span #:scan-result-incomplete-span #:scan-result-next-indent #:scan-result-cursor-role #:scan-token #:scan-token-p #:make-scan-token #:scan-token-kind #:scan-token-text #:scan-token-span #:scan-token-reader-context #:delimiter-frame #:delimiter-frame-p #:make-delimiter-frame #:delimiter-frame-opener #:delimiter-frame-expected-close #:delimiter-frame-opener-span #:delimiter-pair #:delimiter-pair-p #:make-delimiter-pair #:delimiter-pair-open-span #:delimiter-pair-close-span #:command-arg-expand-p #:evaluated-command-arg-expand-p #:command-node-environment-assignments #:command-node-name-span #:command-node-with-name-span #:text-span #:text-span-p #:make-text-span #:text-span-start #:text-span-end #:text-span-text #:text-span-alias-word-p #:alias-word-text-span))

(defpackage #:nshell.domain.environment
  (:documentation
   "Domain: the shell variable environment as a value -- scalar and list
bindings, their export flags, and the operations that produce a new environment
from an old one. Process values are supplied explicitly by infrastructure.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct)
  (:export #:environment-p #:make-environment
           #:make-default-environment #:inject-os-environment
           #:env-get #:env-get-values #:env-set #:env-set-values
           #:env-defined-p #:env-exported-p #:env-unset #:env-export
           #:env-push-scope #:env-pop-scope
           #:env-push-call-scope #:env-restore-scopes
           #:env-assign-default! #:env-binding-name #:env-binding-value
           #:env-binding-values #:env-binding-exported-p
           #:env-bindings #:env-entry-p
           #:env-entry-name #:env-entry-value #:env-list))

(defpackage #:nshell.domain.filesystem
  (:documentation
   "Domain: filesystem capabilities as explicit values. The domain consumes
directory enumeration, executable checks, and directory mapping through this
data object; infrastructure constructs it from host operations.")
  (:use #:cl)
  (:export #:filesystem #:filesystem-p #:make-filesystem
           #:filesystem-directory-files #:filesystem-subdirectories
           #:filesystem-completion-entries
           #:filesystem-completion-entry #:make-filesystem-completion-entry
           #:filesystem-completion-entry-name
           #:filesystem-completion-entry-kind
           #:filesystem-completion-entry-target-kind
           #:filesystem-executable-p #:filesystem-directory-map
           #:filesystem-directory-p))

(defpackage #:nshell.domain.expansion
  (:documentation
   "Domain: word expansion -- tilde, parameter, arithmetic, brace, and glob --
applied according to each word's quoting style. Globbing consumes an explicit
filesystem capability, so expansion remains testable without a disk.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct #:string-prefix-p)
  (:import-from #:nshell.domain.environment #:env-get)
  ;; cl-parser-kit powers the $((...)) arithmetic tokenizer + Pratt parser.
  (:import-from #:cl-parser-kit
                #:make-tokenizer #:tokenize
                #:make-whitespace-rule #:make-predicate-rule
                #:make-identifier-rule #:make-operator-rule
                #:token-value
                #:make-pratt-table #:register-atom #:register-prefix
                #:register-infix-left #:register-infix-right
                #:register-grouping #:register-ternary
                #:parse-pratt-all #:parse-failure->string)
  (:export #:glob-match-p #:glob-pattern-p #:brace-expansion-p
           #:expand-variables #:*expand-posix-special-variables-p* #:variable-reference-names #:expand-tilde #:expand-glob #:expand-all
           #:expand-by-quote-style
           #:expand-command-name-fields-by-quote-style
           #:expand-command-name-by-quote-style
           #:expand-double-quoted #:expand-arithmetic #:evaluate-arithmetic
           #:expand-braces #:brace-expansion-count #:argv-reference-fields #:*positional-args*
           #:%single-command-name-or-error
           #:parameter-expansion-error #:parameter-expansion-error-name
           #:parameter-expansion-error-message))

(defpackage #:nshell.domain.history
  (:documentation
   "Domain: interactive history expansion and the `!$`/Alt-. last-argument
feature. The shell-specific expansion syntax and tokenizer-coupled argument
extraction live here; generic history storage, search, and recall navigation
are the nerima-lisp `history-kit` library's responsibility, used directly
(qualified as `history-kit:...`) rather than wrapped here.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct)
  (:export #:command-line-last-argument
           #:history-last-argument-at
           #:history-token-search-at
           #:history-expand-line))

(defpackage #:nshell.domain.job-control
  (:documentation
   "Domain: the job monitor -- which jobs exist, what number each was given, and
how suspending, foregrounding, and backgrounding move them between states. The
process-group calls those moves imply are made in infrastructure; here they are
transitions on a value.")
  (:use #:cl)
  (:export #:job-monitor-p #:make-job-monitor
            #:monitor-empty-p #:monitor-next-job-id
            #:monitor-add-job #:monitor-add-background-job
            #:monitor-update
            #:monitor-map-jobs #:monitor-find-job
            #:monitor-current-job-id #:monitor-previous-job-id
            #:monitor-resolve-job-spec
            #:monitor-remove-job
            #:suspend-job #:foreground-job #:background-job
            #:complete-job))

(defpackage #:nshell.domain.error-codes
  (:documentation
   "Domain: the error-code table (E_* errors with their exit status, W_*
warnings), the condition mixin that carries a code, and the renderer for the
generated reference page. Loaded before any condition that mixes it in.")
  (:use #:cl)
  (:export #:+error-codes+
           #:nshell-error-code-mixin #:condition-error-code
           #:find-error-code
           #:error-code-name #:error-code-kind #:error-code-exit-code
           #:read-error-code-table #:render-error-codes-org))

(defpackage #:nshell.domain.crash
  (:documentation
   "Domain: what a crash report says. Where crash logs go, what a log file is
called, how a log is rendered with HOME shortened to ~ and secrets redacted,
which backtrace frame names the place of a crash, and when the same place has
failed often enough to offer a --safe restart. Capturing the backtrace and
writing the file happen in infrastructure.")
  (:use #:cl)
  (:export #:+crash-repeat-threshold+
           #:crash-log-directory #:crash-log-file-name #:crash-time-string
           #:replace-home-directory
           #:nshell-frame-name-p #:innermost-nshell-frame #:crash-place
           #:crash-streak-advance #:crash-streak-count
           #:crash-streak-repeated-p
           #:render-crash-log
           #:safe-reexec-arguments))

(defpackage #:nshell.domain.bug-report
  (:documentation
   "Domain: what `nshell bug-report` may print and how the issue draft reads.
Which environment variables may show their value (an allow-list), where the
configuration and crash log directories are and how they are named without
their real path, SHA-256 digests of configuration files, and the draft text.
Reading the environment and the files happens in infrastructure.")
  (:use #:cl)
  (:export #:sha256-hex
           #:environment-value-printable-p #:nshell-variable-name-p
           #:parse-environment-entries
           #:config-directory #:config-directory-label
           #:crash-log-directory-label #:crash-log-file-name-p
           #:make-config-file-fact
           #:render-bug-report))

)
