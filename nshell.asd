;;; This form comes FIRST, before any defsystem. ASDF binds *package* to
;;; ASDF-USER only for a file it loads itself; read any other way — a REPL
;;; `load`, an editor evaluating the buffer, flake.nix parsing :version — the
;;; file is read in whatever package happens to be current, and an unqualified
;;; `defsystem` then fails to read at all. Saying it makes the file
;;; self-contained. See PACKAGE_STANDARD.md "asd の書き方".
(in-package #:asdf-user)

;;; Metadata keys follow the org's canonical order:
;;;   :description :long-description :author :maintainer :license :version
;;;   :homepage :bug-tracker :source-control :depends-on :pathname :serial
;;;   :components :in-order-to
;;; so a diff between two sibling repositories shows what actually differs and
;;; a missing key is visible by position.
(asdf:defsystem "nshell"
  :description "Modern interactive shell in Common Lisp"
  :author "takeokunn <bararararatty@gmail.com>"
  :maintainer "takeokunn <bararararatty@gmail.com>"
  :license "MIT"
  ;; Single source of truth for the version. flake.nix reads this form
  ;; line-by-line, and release.yml refuses a tag that disagrees with it.
  :version "0.8.0"
  :homepage "https://github.com/nerima-lisp/nshell"
  :bug-tracker "https://github.com/nerima-lisp/nshell/issues"
  :source-control (:git "https://github.com/nerima-lisp/nshell.git")
  :defsystem-depends-on (#+linux "sb-grovel")
  :depends-on ("cl-prolog-kit"
               "cl-parser-kit"
               "cl-host-kit"
               "cl-cli"
               "cl-tty-kit"
               "cl-history-kit"
               "cl-concurrent-kit"
               "cl-json-kit"
               "cl-regex-kit"
               "cl-ollama-kit")
  :pathname "src"
  :serial t
  :components
  ((:file "package")
   (:module "core-kernel"
    :pathname "../packages/core/kernel/src"
    :serial t
    :components ((:file "package")
                 (:file "domain/feature-registry")))
   (:module "package-domain"
    :pathname "."
    :serial t
    :components ((:file "package-domain-signals-input-abbreviation")
                 (:file "package-domain")
                 (:file "package-domain-completion")
                 (:file "package-domain-configuration-prompting")))
   (:module "package-application"
    :pathname "."
    :serial t
    :components ((:file "package-application")))
   (:module "package-infrastructure"
    :pathname "."
    :serial t
    :components ((:file "package-infrastructure")))
   (:module "package-presentation"
    :pathname "."
    :serial t
    :components ((:file "package-presentation")))
   (:module "package-user"
    :pathname "."
    :serial t
    :components ((:file "package-user")))
   (:file "domain/error-codes-data" :pathname "../data/domain/error-codes-data")
   (:file "domain/error-code-table")
   (:file "domain/error-codes")
   (:file "infrastructure/acl/timeout")
   (:file "infrastructure/acl/raw-byte-output")
   (:module "feature-command-line"
    :pathname "../packages/feature/command-line/src"
    :serial t
    :components ((:file "package")
                 (:file "feature")
                 (:file "domain/options")
                 (:file "domain/subcommands")
                 (:file "application/contract")
                 (:file "presentation/help")))
   (:module "feature-kb"
    :pathname "../packages/feature/kb/src"
    :serial t
    :components ((:file "package")
                 (:file "domain/predicates")
                 (:file "domain/classify-rules")
                 (:file "domain/diagnose-rules")
                 (:file "domain/evaluate")))
   (:module "feature-assistant"
    :pathname "../packages/feature/assistant/src"
    :serial t
    :components ((:file "package")
                 (:file "feature")
                 (:file "domain/layer")
                 (:file "domain/safety")
                 (:file "domain/redaction")
                 (:file "domain/context")
                 (:file "domain/export")
                 (:file "domain/mcp")
                 (:file "domain/usage")
                 (:file "application/layer")
                 (:file "application/ask")
                 (:file "application/settings")
                 (:file "infrastructure/layer")
                 (:file "infrastructure/model-boundary")
                 (:file "infrastructure/fixture-boundary")
                 (:file "infrastructure/state-path")
                 (:file "infrastructure/audit-log")
                 (:file "infrastructure/state-export")
                 (:file "infrastructure/mcp-server")
                 (:file "presentation/layer")))
   (:module "feature-machine"
    :pathname "../packages/feature/machine/src"
    :serial t
    :components ((:file "package")
                 (:file "feature")
                 (:file "domain/envelope")
                 (:file "domain/methods")
                 (:file "domain/output-economy")
                 (:file "domain/noninteractive")
                 (:file "domain/mcp")
                 (:file "infrastructure/output-store")
                 (:file "infrastructure/output-reader")))
   (:file "util/struct-macros")
   (:file "util/strings")
   (:file "application/interface-errors")
   (:file "application/evaluator-types")
   (:file "application/builtin-bindings")
   (:file "application/command-failure-policy")
   (:file "application/pipeline-types")
   (:file "application/value-conversion-errors")
   (:file "application/sexp-value-conversion")
   (:file "application/shell-function-types")
   (:file "application/reader-execution")
   (:file "presentation/history-expansion")
   (:file "domain/signals/signal")
   (:file "domain/input/key-event")
   (:file "domain/execution/command")
   (:file "domain/execution/pipeline")
   (:file "domain/execution/job")
     (:file "domain/parsing/ast")
     (:file "domain/parsing/ast-control-flow")
     (:file "domain/parsing/ast-arguments")
     (:file "domain/parsing/ast-redirect-split")
     (:file "domain/parsing/tokenizer-data")
   (:file "domain/parsing/tokenizer-readers")
   (:file "domain/parsing/tokenizer-route-data")
   (:file "domain/parsing/tokenizer-dispatch-routes")
   (:file "domain/parsing/tokenizer-handlers")
   (:file "domain/parsing/parse-result")
   (:file "domain/parsing/control-flow-data")
   (:file "domain/parsing/control-flow")
   (:file "domain/parsing/control-flow-sequence")
   (:file "domain/parsing/parser-data-definitions")
   (:file "domain/parsing/parser-data")
   (:file "domain/parsing/parser-redirect-facts")
   (:file "domain/parsing/parser-shell-redirect")
   (:file "domain/parsing/parser-redirect-data"
          :pathname "../data/domain/parsing/parser-redirect-data")
   (:file "domain/parsing/parser-separator-static-data"
          :pathname "../data/domain/parsing/parser-separator-data")
   (:file "domain/parsing/parser-separator-data")
   (:file "domain/parsing/parser-assembly")
   (:file "domain/parsing/parser-here-doc-data")
   (:file "domain/parsing/parser-here-doc-consumption")
   (:file "domain/parsing/parser-here-doc")
   (:file "domain/parsing/parser-here-doc-targets")
   (:file "domain/parsing/parser-reduction-data")
   (:file "domain/parsing/parser-reduction-diagnostics")
   (:file "domain/parsing/parser-reduction")
   (:file "domain/parsing/parser-structure-data")
   (:file "domain/parsing/parser")
   (:file "domain/parsing/sexp-scanner")
   (:file "domain/parsing/sexp-reader")
   (:file "domain/parsing/unsupported-syntax-data"
          :pathname "../data/domain/parsing/unsupported-syntax-data")
   (:file "domain/parsing/unsupported-syntax")
    (:file "domain/environment/env")
    (:file "domain/filesystem")
     (:file "domain/expansion/glob-matching")
     (:file "domain/expansion/expand")
     (:file "domain/expansion/brace")
     (:file "domain/expansion/parameter-data")
     (:file "domain/expansion/parameter-selection")
     (:file "domain/expansion/parameter-braced")
     (:file "domain/expansion/parameter")
     (:file "domain/expansion/arithmetic-operator-data"
            :pathname "../data/domain/expansion/arithmetic-operator-data")
     (:file "domain/expansion/arithmetic")
     (:file "domain/expansion/fields")
     (:file "domain/abbreviation/expansion")
   (:file "domain/completion/candidate" :pathname "../packages/feature/completion/src/domain/completion/candidate")
   (:file "domain/completion/catalog-build" :pathname "../packages/feature/completion/src/domain/completion/catalog-build")
   (:file "domain/completion/catalog-command-data"
          :pathname "../data/domain/completion/catalog-command-data")
   (:file "domain/completion/catalog-display-data"
          :pathname "../data/domain/completion/catalog-display-data")
   (:file "domain/completion/catalog-data" :pathname "../packages/feature/completion/src/domain/completion/catalog-data")
   (:file "domain/completion/rule-data" :pathname "../packages/feature/completion/src/domain/completion/rule-data")
   (:file "domain/completion/knowledge-base" :pathname "../packages/feature/completion/src/domain/completion/knowledge-base")
   (:file "domain/completion/knowledge-base-help-data" :pathname "../packages/feature/completion/src/domain/completion/knowledge-base-help-data")
   (:file "domain/completion/knowledge-base-help-parse" :pathname "../packages/feature/completion/src/domain/completion/knowledge-base-help-parse")
   (:file "domain/completion/knowledge-base-help" :pathname "../packages/feature/completion/src/domain/completion/knowledge-base-help")
   (:file "domain/completion/context" :pathname "../packages/feature/completion/src/domain/completion/context")
   (:file "domain/completion/filesystem" :pathname "../packages/feature/completion/src/domain/completion/filesystem")
   (:file "domain/completion/filesystem-path-command-data" :pathname "../packages/feature/completion/src/domain/completion/filesystem-path-command-data")
   (:file "domain/completion/filesystem-path-command-cache" :pathname "../packages/feature/completion/src/domain/completion/filesystem-path-command-cache")
   (:file "domain/completion/filesystem-path-command" :pathname "../packages/feature/completion/src/domain/completion/filesystem-path-command")
   (:file "domain/completion/filesystem-file-completion" :pathname "../packages/feature/completion/src/domain/completion/filesystem-file-completion")
   (:file "domain/completion/knowledge-base-candidates" :pathname "../packages/feature/completion/src/domain/completion/knowledge-base-candidates")
   (:file "domain/completion/candidate-ranking" :pathname "../packages/feature/completion/src/domain/completion/candidate-ranking")
   (:file "domain/completion/query-data" :pathname "../packages/feature/completion/src/domain/completion/query-data")
   (:file "domain/completion/rule-completion" :pathname "../packages/feature/completion/src/domain/completion/rule-completion")
   (:file "domain/completion/candidate-routing" :pathname "../packages/feature/completion/src/domain/completion/candidate-routing")
   (:file "domain/completion/engine" :pathname "../packages/feature/completion/src/domain/completion/engine")
    (:file "domain/completion/dynamic-sources" :pathname "../packages/feature/completion/src/domain/completion/dynamic-sources")
   (:file "domain/history/last-argument" :pathname "../packages/feature/history/src/domain/history/last-argument")
   (:file "domain/history/expansion" :pathname "../packages/feature/history/src/domain/history/expansion")
   (:file "domain/job-control/monitor")
   (:file "domain/crash/crash-report")
   (:file "domain/diagnostics/sha256")
   (:file "domain/diagnostics/bug-report")
   (:file "domain/configuration/theme-data"
          :pathname "../data/domain/configuration/theme-data")
   (:file "domain/configuration/theme")
   (:file "domain/configuration/config")
   (:file "domain/prompting/prompt")
   (:file "domain/prompting/prompt-format")
   (:file "application/shell-context")
   (:file "application/shell-function-registry")
   (:file "application/shell-hooks")
	   (:file "application/execute-pipeline-fragment-expansion")
	   (:file "application/execute-pipeline-expansion-data")
               (:file "application/command-substitution")
               (:file "application/execute-pipeline-expansion")
	   (:file "application/execute-pipeline-expansion-here-doc")
	   (:file "application/execute-pipeline-redirect")
	   (:file "application/execute-pipeline-stage-external-data")
	   (:file "application/execute-pipeline-stage-external-output")
	   (:file "application/execute-pipeline-stage-external-wait")
	   (:file "application/execute-pipeline-stage-external")
	   (:file "application/execute-pipeline-stage-background")
	   (:file "application/execute-pipeline-stage")
	   (:file "application/execute-source-pipeline")
	   (:file "application/execute-pipeline")
   (:file "application/execute-command-substitution")
   (:file "application/execute-pipeline-control")
   (:file "application/execute-pipeline-process-substitution")
   (:file "application/agent-mode")
   (:file "application/manage-job-data")
   (:file "application/manage-job-listing")
   (:file "application/export-state")
   (:file "application/manage-job-wait")
   (:file "application/manage-job")
   (:file "application/builtin-spec-data"
          :pathname "../data/application/builtin-spec-data")
   (:file "application/builtin-spec")
   (:file "application/builtin-runtime")
   (:file "application/sexp-evaluator")
   (:file "application/builtin-type-helpers")
   (:file "application/builtin-macros")
   (:file "application/builtin-agent")
   (:file "application/builtin-ai")
   (:file "application/builtin-theme")
   (:file "application/builtin-prompt")
   (:file "application/builtin-bind")
   (:file "application/builtin-directory-stack")
   (:file "application/builtin-functions")
   (:file "application/builtin-string-support")
   (:file "application/builtin-string-text")
   (:file "application/builtin-string-repeat")
   (:file "application/builtin-string")
   (:file "application/builtin-source-reader-function")
   (:file "application/builtin-source-reader")
   (:file "application/builtin-source")
   (:file "application/builtin-printf-format-support")
(:file "application/builtin-printf-escape")
(:file "application/builtin-printf-number")
(:file "application/builtin-printf-data")
(:file "application/builtin-printf")
   (:file "application/builtin-commands")
   (:file "application/builtin-commands-history")
   (:file "application/builtin-job-signal-data"
          :pathname "../data/application/builtin-job-signal-data")
     (:file "application/builtin-kill-arguments")
     (:file "application/builtin-jobs")
   (:file "application/builtin-state-env")
   (:file "application/builtin-state-tables")
   (:file "application/builtin-state-functions")
   (:file "application/builtin-complete-args")
   (:file "application/builtin-complete")
   (:file "application/builtin-test")
   (:file "application/builtins")
   (:file "application/search-history" :pathname "../packages/feature/history/src/application/search-history")
   (:file "infrastructure/acl/syscall")
   (:file "infrastructure/acl/syscall-constants")
   (:file "infrastructure/acl/syscall-foreign")
   (:file "infrastructure/acl/syscall-environment")
   (:file "infrastructure/acl/syscall-redirection")
   (:file "infrastructure/acl/syscall-job-control")
   (:file "infrastructure/acl/syscall-posix-spawn")
   (:file "infrastructure/acl/syscall-process-resolution")
   (:file "infrastructure/acl/syscall-reader-redirect")
   (:file "infrastructure/acl/syscall-process-io")
   (:file "infrastructure/acl/syscall-process")
   (:file "infrastructure/acl/syscall-process-sidecar")
   (:file "infrastructure/assistant-sidecar-prompt")
   (:file "infrastructure/assistant-sidecar")
   (:file "infrastructure/assistant-sidecar-lifecycle")
   (:file "infrastructure/assistant-sidecar-stream")
   (:file "infrastructure/acl/syscall-process-execution")
   (:file "infrastructure/acl/syscall-process-capture")
   (:file "infrastructure/acl/filesystem")
   (:file "infrastructure/acl/syscall-pipeline-streams")
   (:file "infrastructure/acl/syscall-pipeline-wait")
   (:file "infrastructure/acl/syscall-pipeline")
   (:file "infrastructure/acl/syscall-pipeline-spawn-loop")
   (:file "infrastructure/acl/syscall-pipeline-entrypoints")
   (:file "infrastructure/acl/syscall-process-substitution")
   (:file "infrastructure/acl/syscall-terminal")
   (:file "infrastructure/acl/git")
   (:file "infrastructure/acl/pty-data")
   (:file "infrastructure/acl/pty")
   (:file "infrastructure/acl/pty-spawn-child")
   (:file "infrastructure/acl/pty-spawn")
   (:file "infrastructure/acl/process-reexec")
   (:file "infrastructure/acl/signal-acl")
   (:file "infrastructure/persistence/file-history" :pathname "../packages/feature/history/src/infrastructure/persistence/file-history")
   (:file "infrastructure/persistence/file-config")
   (:file "infrastructure/persistence/crash-log")
   (:file "infrastructure/persistence/bug-report")
   (:file "infrastructure/terminal/detection")
   #+linux
   (:module "infrastructure/terminal/linux-abi"
    :components ((:sb-grovel-constants-file "termios2"
                  :package :nshell.infrastructure.terminal)))
   (:file "infrastructure/terminal/raw-mode")
   (:file "infrastructure/terminal/ansi")
   (:file "infrastructure/terminal/input-core")
   (:file "infrastructure/terminal/input-decode")
   (:file "infrastructure/terminal/input-read")
   (:file "infrastructure/terminal/east-asian-width")
   (:file "presentation/input-state-static-data"
          :pathname "../data/presentation/input-state-data")
   (:file "presentation/input-state-core")
   (:file "presentation/input-state-copy-plist")
   (:file "presentation/input-state-copy")
   (:file "presentation/input-state-helpers")
   (:file "presentation/input-state-buffer")
   (:file "presentation/input-state-buffer-ops")
   (:file "presentation/input-state-buffer-transforms")
   (:file "presentation/input-state-words-scan")
   (:file "presentation/input-state-words")
   (:file "presentation/input-state-undo")
   (:file "presentation/input-state-suggestion")
   (:file "presentation/completion-ui-text")
   (:file "presentation/completion-ui-logic")
   (:file "presentation/input-state-completion")
   (:file "presentation/input-state-kill-yank")
   (:file "presentation/input-state-history-search")
   (:file "presentation/input-state-ask")
   (:file "presentation/input-state-dispatch-data")
   (:file "presentation/input-state-dispatch")
	   (:file "presentation/input-state-vi-data")
	   (:file "presentation/input-state-vi")
	   (:file "presentation/input-state-vi-edit")
   (:file "presentation/input-state-session-data")
   (:file "presentation/input-state-session")
   (:file "presentation/repl-boundaries")
   (:file "presentation/terminal-size")
   (:file "presentation/prompt-display")
   (:file "presentation/input-state-vertical-navigation")
   (:file "presentation/completion-ui")
   (:file "presentation/autosuggest")
   (:file "presentation/highlight-data"
          :pathname "../data/presentation/highlight-data")
   (:file "presentation/highlight")
	   (:file "presentation/cps")
	   (:file "presentation/repl-state-primitives")
	   (:file "presentation/repl-state-data")
	   (:file "presentation/repl-state")
   (:file "presentation/repl-theme")
   (:file "presentation/repl-highlight")
   (:file "presentation/repl-search-ui")
		   (:file "presentation/repl-input-state")
		   (:file "presentation/repl-completion-seed")
		   (:file "presentation/repl-environment")
		   (:file "presentation/repl-suggestion-worker")
   (:file "presentation/repl-execution-context")
		   (:file "presentation/repl-session-init")
		   (:file "presentation/repl-process")
   (:file "presentation/repl-execution-command")
	   (:file "presentation/repl-execution")
	   (:file "presentation/repl-rendering-cursor")
	   (:file "presentation/repl-output-transient-panel")
	   (:file "presentation/repl-export")
	   (:file "presentation/repl-rendering")
   (:file "presentation/repl-diagnostics")
   (:file "presentation/repl-output-completion-help")
   (:file "presentation/repl-output-completion")
   (:file "presentation/editor")
   (:file "presentation/repl-history-last-argument")
   (:file "presentation/repl-crash")
   (:file "presentation/repl-output-handlers")
   (:file "presentation/repl-agent")
   (:file "presentation/repl-ai")
   (:file "presentation/repl-output-event-handlers")
   (:file "presentation/repl-output")
	   (:file "presentation/repl-session")
	   (:file "presentation/repl-batch")
	   (:file "presentation/repl-assistant-poll")
	   (:file "presentation/repl-assistant-progress")
	   (:file "presentation/repl")
	   (:module "feature-machine-application"
	    :pathname "../packages/feature/machine/src"
	    :serial t
	    :components ((:file "application/methods")))
   (:module "feature-machine-presentation"
    :pathname "../packages/feature/machine/src"
    :serial t
    :components ((:file "presentation/json-command")
                 (:file "presentation/mcp-server")))
	   (:file "main")
    (:file "presentation/input-state-structural-editing")
    (:file "domain/completion/generated-external-command-kb-data"
       :pathname "../data/domain/completion/generated-external-command-kb-data")
)
  ;; The three build keys and the :perform below are exempt from the metadata
  ;; order above -- PACKAGE_STANDARD.md names cl-weave's identical trio and
  ;; cl-tty-kit's :perform as "はどこに書いても構いません" -- and they sit here,
  ;; together, because they are one statement: how this system becomes a
  ;; binary. They are also the ONLY statement of it, so `nix build` and a plain
  ;; `(asdf:operate 'asdf:program-op "nshell")` in a REPL produce the same
  ;; executable; flake.nix no longer repeats the entry point in a hand-written
  ;; save-lisp-and-die of its own.
  :build-operation "program-op"
  :build-pathname "nshell"
  :entry-point "nshell:main"
  ;; Save the core directly so SBCL retains the runtime-option handling needed
  ;; for nshell's command-line flags. An uncompressed core stays file-backed,
  ;; allowing the OS to page in only the portions used during startup.
  ;;
  ;; ASDF:OUTPUT-FILE rather than a literal "nshell": it resolves
  ;; :build-pathname through whatever output translations are configured, so
  ;; the image lands exactly where the default method would have put it --
  ;; which is the path mkExecutable then goes looking for.
  ;;
  ;; The toplevel function is read back out of :entry-point above instead of
  ;; being named a second time, so the two cannot drift apart; this is the
  ;; same idiom cl-nix-forge's own Darwin delivery path uses. UIOP and
  ;; ASDF/SYSTEM are safe to name at read time for the reason spelled out at
  ;; the nshell/test-unit :perform below: ASDF ships both, so they are in the image
  ;; before this file is read. `#'nshell:main` would NOT be -- it is a
  ;; read-time error, which is why the entry point is a string.
  :perform (asdf:program-op (o c)
             (sb-ext:save-lisp-and-die
              (asdf:output-file o c)
              :executable t
              :compression nil
              ;; Stop the SBCL C runtime from intercepting --version/--help and
              ;; other runtime flags before nshell:main runs.
              :save-runtime-options t
              :toplevel (uiop:ensure-function
                         (asdf/system:component-entry-point c))))
  :in-order-to ((test-op (test-op "nshell/test"))))

(asdf:defsystem "nshell/test-unit"
  :version "0.8.0"
  :author "takeokunn <bararararatty@gmail.com>"
  :maintainer "takeokunn <bararararatty@gmail.com>"
  :license "MIT"
  :homepage "https://github.com/nerima-lisp/nshell"
  :bug-tracker "https://github.com/nerima-lisp/nshell/issues"
  :source-control (:git "https://github.com/nerima-lisp/nshell.git")
  :description "Unit test system for nshell"
  :depends-on ("nshell" "cl-weave")
  :pathname "t"
  :serial t
  :components
  ((:file "package")
   (:file "support/runtime")
   (:file "support/assertions")
   (:file "helpers-runner")
               (:file "support/pbt")
               (:file "support/pbt-shell")
               (:file "support/pbt-generators")
               (:file "support/input-state")
               (:file "support/input-state-assertions")
   (:file "support/repl")
   (:file "support/builtins")
   (:file "support/completion")
               (:file "support/prompt")
               (:file "support/history")
               (:file "support/matchers")
   (:file "unit/test-package-by-feature")
   (:file "unit/test-assistant-safety")
   (:file "unit/test-kb-rules")
   (:file "unit/test-safety-closed-world")
   (:file "unit/legacy-assistant-safety")
   (:file "unit/test-safety-rule-migration")
   (:file "unit/test-safety-ast-view")
   (:file "unit/test-assistant-redaction")
   (:file "unit/test-assistant-context")
   (:file "unit/test-assistant-audit")
   (:file "unit/test-assistant-model-boundary")
   (:file "unit/test-ai-builtin")
   (:file "unit/test-signals")
   (:file "unit/test-execution-domain")
   (:file "unit/test-last-argument")
   (:file "unit/test-history-expansion")
   (:file "unit/test-configuration")
   (:file "unit/test-east-asian-width")
   (:file "unit/test-theme-style")
   (:file "unit/test-builtin-theme")
   (:file "unit/test-prompt-format")
   (:file "unit/test-builtin-bind")
   (:file "unit/test-builtin-shell-extras")
   (:file "unit/test-completion-dynamic")
   (:file "unit/test-repl-search-ui")
   (:file "unit/test-highlight")
   (:file "unit/test-tokenizer")
   (:file "unit/test-environment")
   (:file "unit/test-syscall-environment")
   (:file "unit/test-expansion")
   (:file "unit/test-expansion-parameter")
   (:file "unit/test-expansion-arithmetic-glob")
   (:file "unit/test-mutation")
   (:file "unit/test-expansion-abbreviation")
   (:file "unit/test-completion-rules")
   (:file "unit/test-completion-rule-prover-boundaries")
    (:file "unit/test-completion-rule-prover")
    (:file "unit/test-completion-builtins")
    (:file "unit/test-completion-knowledge-base")
    (:file "unit/test-completion-path-reducer")
    (:file "unit/test-completion-knowledge-base-behavior")
    (:file "unit/test-completion-properties")
    (:file "unit/test-completion-context")
    (:file "unit/test-filesystem-file-completion")
   (:file "unit/test-repl")
   (:file "unit/test-repl-output-transient-panel")
   (:file "unit/test-repl-assistant-poll")
   (:file "unit/test-repl-assistant-progress")
   (:file "unit/test-repl-ask")
   (:file "unit/test-assistant-approval")
   (:file "unit/test-repl-completion-data")
   (:file "unit/test-repl-background")
   (:file "unit/test-repl-state")
   (:file "unit/test-repl-suggestion-worker")
   (:file "unit/test-repl-execution")
   (:file "unit/test-repl-history-refresh")
   (:file "unit/test-repl-submission")
   (:file "unit/test-agent-mode")
   (:file "unit/test-repl-rendering")
   (:file "unit/test-repl-rendering-layout")
   (:file "unit/test-parser")
    (:file "unit/test-parser-basic")
    (:file "unit/test-parser-sequences")
    (:file "unit/test-parser-token-reduction")
    (:file "unit/test-parser-redirect-data")
    (:file "unit/test-parser-basic-redirects")
   (:file "unit/test-parser-basic-here-doc")
   (:file "unit/test-parser-diagnostics")
   (:file "unit/test-parser-control-flow")
   (:file "unit/test-parser-control-flow-sequence")
   (:file "unit/test-parser-properties")
   (:file "unit/test-sexp-reader")
   (:file "unit/test-sexp-scanner")
   (:file "unit/test-sexp-ast-contracts")
   (:file "unit/test-shell-function-registry")
   (:file "unit/test-shell-hooks")
   (:file "unit/test-sexp-value-conversion")
   (:file "unit/test-sexp-evaluator")
   (:file "unit/test-command-failure")
   (:file "unit/test-execute-pipeline-process-substitution")
   (:file "unit/test-execute-reader-redirect")
   (:file "unit/test-cps")
   (:file "unit/test-input-state")
   (:file "unit/test-input-state-session")
   (:file "unit/test-input-state-insertion")
   (:file "unit/test-input-state-navigation")
   (:file "unit/test-input-state-continuation")
   (:file "unit/test-input-state-kill-yank")
   (:file "unit/test-input-state-commands")
   (:file "unit/test-input-state-case-undo")
   (:file "unit/test-input-state-completion")
   (:file "unit/test-input-state-completion-rendering")
   (:file "unit/test-input-state-completion-session")
   (:file "unit/test-input-state-suggestion")
   (:file "unit/test-input-state-vi")
   (:file "unit/test-input-state-search")
   (:file "unit/test-input-state-ask")
   (:file "unit/test-input-state-structural-editing")
   (:file "unit/test-input-state-search-results")
   (:file "unit/test-input-state-core-properties")
   (:file "unit/test-input-state-navigation-properties")
   (:file "unit/test-input-state-kill-yank-properties")
   (:file "unit/test-input-state-completion-properties")
   (:file "unit/test-input-state-completion-cycling")
   (:file "unit/test-input-state-search-properties")
   (:file "unit/test-job-control-domain")
   (:file "unit/test-builtins-job-parsing")
   (:file "unit/test-pipeline-plan")
   (:file "unit/test-shell-context")
   (:file "unit/test-repl-boundaries")
   (:file "unit/test-builtins")
   (:file "unit/test-builtins-test")
   (:file "unit/test-builtins-core")
   (:file "unit/test-builtins-jobs")
   (:file "unit/test-terminal-detection")
   (:file "unit/test-terminal-size")
   (:file "unit/test-builtins-core-io")
   (:file "unit/test-builtins-core-string")
   (:file "unit/test-builtins-string-pbt")
   (:file "unit/test-pbt-foundation")
   (:file "unit/test-pbt-generators")
   (:file "unit/test-builtins-core-shell")
   (:file "unit/test-builtins-core-complete")
   (:file "unit/test-builtins-source")
   (:file "unit/test-builtins-source-control-flow")
   (:file "unit/test-builtins-source-loops")
   (:file "unit/test-builtins-source-pipeline")
   (:file "unit/test-execute-pipeline-support")
   (:file "unit/test-execute-pipeline")
   (:file "unit/test-execute-pipeline-branches")
   (:file "unit/test-execute-pipeline-expansion")
   (:file "unit/test-manage-job")
   (:file "unit/test-search-history")
   (:file "unit/test-autosuggest")
   (:file "unit/test-prompt")
   (:file "unit/test-prompt-domain")
   (:file "unit/test-prompt-truncation")
   (:file "unit/test-prompt-rendering")
   (:file "unit/test-prompt-properties")
   (:file "unit/test-error-codes")
   (:file "unit/test-machine-envelope")
   (:file "unit/test-machine-output-economy")
   (:file "unit/test-machine-output-store")
   (:file "unit/test-machine-json-command")
   (:file "main-test")
   (:file "unit/test-safe-mode")
   (:file "unit/test-crash-recovery")
   (:file "unit/test-crash-cause-regressions")
   (:file "unit/test-script-read-whole")
   (:file "unit/test-unsupported-syntax")
   (:file "unit/test-bug-report")
   (:file "unit/test-machine-methods")
   (:file "unit/test-machine-read-output")
   (:file "unit/test-machine-noninteractive")
   (:file "unit/test-machine-full-screen")
   (:file "unit/test-machine-mcp")
   (:file "unit/test-util-strings")
   (:file "unit/test-raw-byte-output")
   (:file "unit/static-check-allowlist")
   (:file "unit/test-static-checks"))
   ;; Not HOST-KIT:SYMBOL-CALL, and no longer UIOP:SYMBOL-CALL either: a .asd is
   ;; read by the plain CL reader before :depends-on is ever consulted, so any
   ;; PKG:SYMBOL token here must resolve against a package already in the image.
   ;; UIOP happens to be safe because ASDF ships it; CL-HOST-KIT is not loaded
   ;; at read time no matter what this system depends on, so a HOST-KIT: prefix
   ;; would be a read-time PACKAGE-DOES-NOT-EXIST error that takes the whole
   ;; file -- including the "nshell" system above -- down with it.
   ;; FIND-SYMBOL/FIND-PACKAGE/FUNCALL are CL, always present, and are what
   ;; SYMBOL-CALL boils down to anyway.
   :perform (asdf:test-op (o s)
              (declare (ignore o s))
              (unless (funcall (find-symbol "RUN-TESTS" (find-package "NSHELL/TEST")))
                (error "cl-weave tests failed"))))

(asdf:defsystem "nshell/test"
  :version "0.8.0"
  :author "takeokunn <bararararatty@gmail.com>"
  :maintainer "takeokunn <bararararatty@gmail.com>"
  :license "MIT"
  :homepage "https://github.com/nerima-lisp/nshell"
  :bug-tracker "https://github.com/nerima-lisp/nshell/issues"
  :source-control (:git "https://github.com/nerima-lisp/nshell.git")
  :description "Test system for nshell"
  :depends-on ("nshell/test-unit")
  :pathname "t"
  :serial t
  :components
  ((:file "integration/test-pipeline")
   (:file "integration/test-reader-execution")
   (:file "integration/test-process")
   (:file "integration/test-pty")
   (:file "integration/test-pty-integration")
   (:file "integration/test-signal-handling")
   (:file "integration/test-job-control")
   (:file "integration/test-terminal")
   (:file "integration/test-terminal-stream")
   (:file "integration/test-terminal-presentation")
   (:file "integration/test-terminal-ansi")
   (:file "integration/test-file-config")
   (:file "integration/test-file-history")
   (:file "integration/test-assistant-export")
   (:file "integration/test-assistant-mcp")
   (:file "integration/test-package-topology")
   (:file "e2e/test-smoke")
   (:file "e2e/test-smoke-script")
   (:file "e2e/test-smoke-input")
   (:file "e2e/test-smoke-editing")
   (:file "e2e/test-smoke-pipeline")
   (:file "e2e/test-history")
   (:file "e2e/test-signals")
   (:file "e2e/test-job-control")
   (:file "e2e/test-package-route")
   (:file "e2e/test-assistant-mcp")
   (:file "e2e/test-safe-mode")
   (:file "e2e/test-crash-recovery")
   (:file "perf/test-startup")
   (:file "perf/key-cost")
   (:file "perf/test-key-cost")
   (:file "e2e/test-machine-json-golden")
   (:file "e2e/test-machine-mcp"))
   :perform (asdf:test-op (o s)
              (declare (ignore o s))
              (unless (funcall (find-symbol "RUN-TESTS" (find-package "NSHELL/TEST")))
                (error "cl-weave tests failed"))))

(asdf:defsystem "nshell/weave"
  :version "0.8.0"
  :author "takeokunn <bararararatty@gmail.com>"
  :maintainer "takeokunn <bararararatty@gmail.com>"
  :license "MIT"
  :homepage "https://github.com/nerima-lisp/nshell"
  :bug-tracker "https://github.com/nerima-lisp/nshell/issues"
  :source-control (:git "https://github.com/nerima-lisp/nshell.git")
  :description
  "cl-weave regression suite for nshell: property-based, fixture, benchmark,
and cl-prolog-kit-query coverage of the completion engine, complementing the
primary suite in nshell/test."
  :depends-on ("nshell" "cl-weave" "cl-prolog-kit" "cl-prolog-kit/weave")
  :pathname "t"
  :serial t
  :components
  ((:file "weave/package")
   (:file "weave/support")
   (:file "weave/completion-logic")
   (:file "weave/completion-advanced")
   (:file "weave/completion-properties")
   (:file "weave/logic-crosscheck")
   (:file "weave/entry"))
  ;; See the "nshell/test-unit" :perform above for why this is FIND-SYMBOL rather
  ;; than any PKG:SYMBOL-CALL form.
  :perform (asdf:test-op (o s)
             (declare (ignore o s))
             (unless (funcall (find-symbol "RUN" (find-package "NSHELL/WEAVE"))
                              :reporter :spec)
               (error "cl-weave suite failed"))))
(asdf:defsystem "nshell/benchmark"
  :version "0.8.0"
  :author "takeokunn <bararararatty@gmail.com>"
  :maintainer "takeokunn <bararararatty@gmail.com>"
  :license "MIT"
  :description "Reproducible public completion API benchmarks for nshell."
  :depends-on ("nshell" "cl-host-kit")
  :pathname "bench"
  :serial t
  :components ((:file "package")
               (:file "completion")
               (:file "process")))
(asdf:defsystem "nshell/spec"
  :version "0.8.0"
  :description "cl-weave conformance suite for the nshell language."
  :depends-on ("nshell" "cl-weave" "cl-json-kit" "cl-host-kit")
  :pathname "t"
  :serial t
  :components ((:file "spec/package")
               (:file "spec/support")
               (:file "spec/l7-rows")
               (:file "spec/probes")
               (:file "spec/entry"))
  :perform (asdf:test-op (operation system)
             (declare (ignore operation system))
             (unless (funcall (find-symbol "RUN" (find-package "NSHELL/SPEC"))
                              :reporter :spec)
               (error "cl-weave language spec failed"))))
