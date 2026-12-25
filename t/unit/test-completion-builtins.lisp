(in-package #:nshell/test)

;; Property: the same runtime command in both tables produces one candidate.
(describe "completion-runtime-command-properties"
  (it "generated-alias-and-function-names-are-deduplicated"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((name (concatenate 'string "zz-runtime-" suffix))
             (aliases (make-hash-table :test #'equal))
             (functions (make-hash-table :test #'equal)))
        (setf (gethash name aliases) t
              (gethash name functions) t)
        (let ((candidates
                (nshell.domain.completion:complete
                 (nshell.domain.completion:make-empty-knowledge-base)
                 name :alias-table aliases :function-table functions)))
          (equal (list name) (completion-texts candidates)))))))

;; Property: runtime names are selected by prefix and retain their source.
(describe "completion-runtime-source-properties"
  (it "generated-runtime-names-are-filtered-and-described"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((prefix (concatenate 'string "zz-runtime-" stem))
             (alias (concatenate 'string prefix "-a"))
             (function (concatenate 'string prefix "-b"))
             (aliases (make-hash-table :test #'equal))
             (functions (make-hash-table :test #'equal)))
        (setf (gethash alias aliases) t
              (gethash function functions) t
              (gethash "zz-unrelated" functions) t)
        (let ((candidates
                (nshell.domain.completion:complete
                 (nshell.domain.completion:make-empty-knowledge-base)
                 prefix :alias-table aliases :function-table functions)))
          (and (equal (list alias function) (completion-texts candidates))
               (string= "alias" (nshell.domain.completion:candidate-description
                                 (completion-candidate-by-text alias candidates)))
               (string= "function" (nshell.domain.completion:candidate-description
                                    (completion-candidate-by-text function candidates)))))))))

;; Property: earlier assignments and pipeline segments do not alter rule results.
(describe "completion-rule-context-properties"
  (it "generated-rule-candidates-use-the-final-command"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8))
         (suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((command (concatenate 'string "zz" stem))
             (option (concatenate 'string "opt" suffix))
             (kb (make-empty-rule-kb)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact
             :predicate 'nshell.domain.completion::completes
             :args (list command option)))
        (every (lambda (line)
                 (equal (list option)
                        (completion-texts (nshell.domain.completion:rule-complete kb line))))
               (list (format nil "~a ~a" command option)
                     (format nil "FOO=bar ~a ~a" command option)
                     (format nil "echo ignored | ~a ~a" command option)))))))

;; Property: redirection targets are file candidates, not command options.
(describe "completion-rule-redirection-properties"
  (it "generated-redirection-prefixes-produce-file-candidates"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 0 :max-length 8)))
      (every (lambda (operator)
               (let ((candidates
                       (nshell.domain.completion:rule-complete
                        nshell.domain.completion::*built-in-rule-knowledge-base*
                        (format nil "git ~a ~a" operator prefix))))
                 (and (= 1 (length candidates))
                      (string= prefix (nshell.domain.completion:candidate-text (first candidates)))
                      (eq :file (nshell.domain.completion:candidate-kind (first candidates))))))
             (list ">" ">>" "<")))))

;; Property: multiple proofs of the same generated completion yield one candidate.
(describe "completion-rule-proof-properties"
  (it "generated-duplicate-proofs-produce-one-candidate"
    (check-property (:trials 50)
        ((command (gen-command-prefix :min-length 1 :max-length 8))
         (option (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((kb (make-empty-rule-kb))
             (head (list (quote nshell.domain.completion::completes) command option)))
        (nshell.domain.completion:assert-fact!
         kb (nshell.domain.completion:make-fact
             :predicate (first head) :args (rest head)))
        (nshell.domain.completion:assert-rule!
         kb (nshell.domain.completion:make-rule :head head :body nil))
        (equal (list option)
               (completion-texts (nshell.domain.completion:rule-complete
                                  kb (format nil "~a ~a" command option))))))))

(describe "completion-rules-tests"
  ;; Retained: the built-in cd rule returns a directory placeholder without a filesystem.
  (it "cd-completes-directories-integration"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "cd ")))
      (expect 1 :to-equal (length candidates))
      (expect :directory :to-be (nshell.domain.completion:candidate-kind (first candidates)))))

  ;; Retained: --help is a literal entry in the type command catalog.
  (it "command-flags-are-completed"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "type --")))
      (assert-completion-texts-include candidates "--help")))

  ;; Retained: the exact type flags are part of the builtin catalog.
  (it "type-command-flags-are-completed"
    (with-seeded-completion-knowledge-base (kb)
      (let ((candidates (nshell.domain.completion:complete
                         kb
                         "type --")))
        (assert-completion-texts-include candidates "--query" "--help"))
      (let ((candidates (nshell.domain.completion:complete
                         kb
                         "type -")))
        (assert-completion-texts-include candidates "-q" "-t"))))

  ;; Retained: these literal command names and options are catalog contracts.
  (it "builtin-command-metadata-follows-runtime-specs"
    (with-seeded-completion-knowledge-base (kb)
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "string co")
        "collect")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "string re")
        "replace" "repeat")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "string su")
        "sub")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "string --co")
        "--count")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "string -N")
        "-N")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "alias -")
        "-e" "-q")
      (assert-completion-texts-for
          '("--color=always" "--color=auto")
          kb
          "type --color=a")))

  ;; Retained: the exact complete flags are part of the builtin catalog.
  (it "complete-command-flags-are-completed"
    (with-seeded-completion-knowledge-base (kb)
      (let ((long-options (completion-texts
                           (nshell.domain.completion:complete kb "complete --")))
            (short-options (completion-texts
                            (nshell.domain.completion:complete kb "complete -"))))
        (assert-texts-include long-options
          "--long-option" "--short-option" "--arguments" "--erase")
        (assert-texts-include short-options
          "-l" "-s" "-a" "-e"))))

  ;; Retained: the type command description is literal catalog data.
  (it "command-completion-includes-type"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "ty")))
      (assert-completion-texts-include candidates "type")
      (assert-completion-candidate "type" candidates
                                   :kind :command
                                   :description "show command type")))

  ;; Retained: builtin names and descriptions are fixed catalog data.
  (it "command-completion-includes-common-builtins"
    (dolist (case '(("he" "help" "show help")
                    ("his" "history" "show and manage command history")
                    ("str" "string" "manipulate strings")
                    ("ec" "echo" "print arguments; use $NAME or ,EXPR for S-expression values")
                    ("pw" "pwd" "print working directory")
                    ("ex" "exit" "exit the shell")
                    ("so" "source" "execute commands from file")
                    ("re" "read" "read line of input")
                    ("fu" "functions" "list, show, or erase functions")))
      (destructuring-bind (prefix text description) case
        (let ((candidates (nshell.domain.completion:rule-complete
                           nshell.domain.completion::*built-in-rule-knowledge-base*
                           prefix)))
          (assert-completion-texts-include candidates text)
                        (expect description :to-equal (nshell.domain.completion:candidate-description
                        (completion-candidate-by-text text candidates))))))
    ;; v0.8 removed these builtins (P2-6); their names are no longer offered.
    (dolist (case '(("fu" "function") ("co" "contains") ("co" "count")
                    ("no" "not") ("an" "and") ("se" "seq") ("ma" "math")
                    ("pr" "prevd") ("ne" "nextd") ("pi" "pipeline-graph")))
      (destructuring-bind (prefix text) case
        (expect (completion-candidate-by-text
                 text
                 (nshell.domain.completion:rule-complete
                  nshell.domain.completion::*built-in-rule-knowledge-base*
                  prefix))
                :to-be-null))))

  ;; Retained: sweeps every catalogued command, because a description keyed by name alone leaks to any command or subcommand that shares the name.
  (it "command-position-describes-each-command-with-its-own-description"
    (let ((mismatches nil))
      (dolist (projection (nshell.domain.completion::%catalog-command-projections
                           (append nshell.domain.completion::+builtin-command-catalog+
                                   nshell.domain.completion::+external-command-catalog+)))
        (let* ((command (nshell.domain.completion::%catalog-command-projection-command
                         projection))
               (candidate (completion-candidate-by-text
                           command
                           (nshell.domain.completion:rule-complete
                            nshell.domain.completion::*built-in-rule-knowledge-base*
                            command)))
               (actual (and candidate
                            (nshell.domain.completion:candidate-description candidate))))
          (unless (equal actual
                         (nshell.domain.completion::%catalog-command-projection-description
                          projection))
            (push (list command actual) mismatches))))
      (expect mismatches :to-be-null)))

  ;; Retained: sweeps every catalogued subcommand, including names such as exec and test that several owners or builtins share.
  (it "subcommand-position-describes-each-subcommand-with-its-owners-description"
    (let ((mismatches nil)
          (owners (make-hash-table :test #'equal)))
      (dolist (projection (nshell.domain.completion::%catalog-command-projections
                           nshell.domain.completion::+external-command-catalog+))
        (let* ((command (nshell.domain.completion::%catalog-command-projection-command
                         projection))
               (candidates (nshell.domain.completion:rule-complete
                            nshell.domain.completion::*built-in-rule-knowledge-base*
                            (format nil "~a " command))))
          (dolist (subcommand (nshell.domain.completion::%catalog-command-projection-subcommands
                               projection))
            (let* ((name (nshell.domain.completion::%catalog-subcommand-name subcommand))
                   (candidate (completion-candidate-by-text name candidates))
                   (actual (and candidate
                                (nshell.domain.completion:candidate-description candidate))))
              (push command (gethash name owners))
              (unless (equal actual
                             (or (nshell.domain.completion::%catalog-subcommand-description
                                  subcommand)
                                 ""))
                (push (list command name actual) mismatches))))))
      (expect (loop for commands being the hash-values of owners
                    thereis (rest commands))
              :to-be-truthy)
      (expect mismatches :to-be-null)))

  ;; Retained: pins the one-letter prefix l matching alias ll (defined as "ls -l") and function local-tool (defined as "() { echo ok; }"), with both candidates kind :command and the stored definitions ignored; the generated names share a long zz-runtime- prefix and store T in every table, so neither the one-letter prefix nor non-boolean definition values are exercised.
  (it "command-completion-includes-runtime-aliases-and-functions"
    (let ((aliases (make-hash-table :test #'equal))
          (functions (make-hash-table :test #'equal)))
      (setf (gethash "ll" aliases) "ls -l"
            (gethash "local-tool" functions) "() { echo ok; }")
      (let ((candidates
              (nshell.domain.completion:complete
               (nshell.domain.completion:make-empty-knowledge-base)
               "l"
               :alias-table aliases
               :function-table functions)))
        (assert-completion-candidate "ll" candidates
                                     :kind :command
                                     :description "alias")
        (assert-completion-candidate "local-tool" candidates
                                     :kind :command
                                     :description "function"))))

  ;; Retained: pins cross-table ordering by candidate text: function zz-runtime-alpha must precede alias zz-runtime-zeta although the alias table is merged first; the generated property gives the alias the -a suffix and the function -b, so the alias already sorts first and merge order is indistinguishable from text order.
  (it "complete-includes-runtime-alias-and-function-candidates"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (alias-table (make-hash-table :test #'equal))
          (function-table (make-hash-table :test #'equal)))
      (setf (gethash "zz-runtime-zeta" alias-table) t
            (gethash "zz-runtime-alpha" function-table) t)
      (expect '("zz-runtime-alpha" "zz-runtime-zeta")
              :to-equal
              (completion-texts
               (nshell.domain.completion:complete
                kb
                "zz-runtime-"
                :alias-table alias-table
                :function-table function-table)))))

  ;; Retained: pins the single-candidate result for prefix zz-runtime-a, where alias zz-runtime-alpha matches and function zz-other-function does not; the generated property always matches a name in both tables and expects two candidates, so it never observes an alias-only match.
  (it "complete-filters-runtime-command-candidates-by-prefix"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (alias-table (make-hash-table :test #'equal))
          (function-table (make-hash-table :test #'equal)))
      (setf (gethash "zz-runtime-alpha" alias-table) t
            (gethash "zz-other-function" function-table) t)
      (expect '("zz-runtime-alpha")
              :to-equal
              (completion-texts
               (nshell.domain.completion:complete
                kb
                "zz-runtime-a"
                :alias-table alias-table
                :function-table function-table)))))

  ;; Retained: a NIL alias table beside an empty function table must return NIL with no candidates, exercising the hash-table-p guard in %runtime-name-candidates that generated tables with entries never hit.
  (it "complete-ignores-empty-runtime-command-tables"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (empty-table (make-hash-table :test #'equal)))
      (expect (nshell.domain.completion:complete
               kb
               "zz-runtime-"
               :alias-table nil
               :function-table empty-table)
              :to-be-null)))

  ;; Retained: the fixed case also checks deduplication against catalog commands.
  (it "complete-deduplicates-runtime-command-candidates"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base))
          (alias-table (make-hash-table :test #'equal))
          (function-table (make-hash-table :test #'equal)))
      (setf (gethash "zz-runtime-shared" alias-table) t
            (gethash "zz-runtime-shared" function-table) t
            (gethash "echo" alias-table) t
            (gethash "echo" function-table) t)
      (let ((runtime-candidates
              (nshell.domain.completion:complete
               kb
               "zz-runtime-s"
               :alias-table alias-table
               :function-table function-table))
            (catalog-candidates
              (nshell.domain.completion:complete
               kb
               "echo"
               :alias-table alias-table
               :function-table function-table)))
        (expect '("zz-runtime-shared")
                :to-equal
                (completion-texts runtime-candidates))
        (expect '("echo")
                :to-equal
                (completion-texts catalog-candidates))
        (expect "print arguments; use $NAME or ,EXPR for S-expression values"
                :to-equal
                (nshell.domain.completion:candidate-description
                 (first catalog-candidates))))))

  ;; Retained: the git status description is literal catalog data.
  (it "rule-completion-candidates-carry-descriptions"
    (let* ((candidates (nshell.domain.completion:rule-complete
                        nshell.domain.completion::*built-in-rule-knowledge-base*
                        "git st")))
      (assert-completion-candidate "status" candidates
                                   :kind :option
                                   :description "show working tree status")))

  ;; Retained: these external command names, flags, and descriptions are catalog data.
  (it "rule-completion-includes-common-external-command-metadata"
    (let* ((commands (nshell.domain.completion:rule-complete
                      nshell.domain.completion::*built-in-rule-knowledge-base*
                      "ku"))
           (kubectl (completion-candidate-by-text "kubectl" commands))
           (subcommands (completion-texts
                         (nshell.domain.completion:rule-complete
                          nshell.domain.completion::*built-in-rule-knowledge-base*
                          "git sw")))
           (gh-subcommands (completion-texts
                            (nshell.domain.completion:rule-complete
                             nshell.domain.completion::*built-in-rule-knowledge-base*
                             "gh pr")))
           (flags (completion-texts
                   (nshell.domain.completion:rule-complete
                    nshell.domain.completion::*built-in-rule-knowledge-base*
                    "docker --t")))
           (curl-flags (completion-texts
                        (nshell.domain.completion:rule-complete
                         nshell.domain.completion::*built-in-rule-knowledge-base*
                         "curl --req")))
           (rg-flags (completion-texts
                      (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "rg --colo"))))
      (expect (null kubectl) :to-be-falsy)
      (expect "control Kubernetes clusters" :to-equal (nshell.domain.completion:candidate-description kubectl))
      (assert-texts-include subcommands "switch")
      (assert-texts-include gh-subcommands "pr")
      (assert-texts-include flags "--tls" "--tlscert")
      (assert-texts-include curl-flags "--request")
      (assert-texts-include rg-flags "--color")))

  ;; Retained: these joined option values are fixed external catalog entries.
  (it "repl-completion-includes-common-external-option-values"
    (with-seeded-completion-knowledge-base (kb)
      (assert-completion-texts-cases kb
        (:input "cargo --color=a" :expected ("--color=always" "--color=auto"))
        (:input "kubectl -o=y" :expected ("-o=yaml"))
        (:input "curl --request=D" :expected ("--request=DELETE"))
        (:input "rg --color=a" :expected ("--color=always" "--color=ansi" "--color=auto")))))

  ;; Retained: these separate option values are fixed external catalog entries.
  (it "repl-completion-includes-common-external-separate-option-values"
    (with-seeded-completion-knowledge-base (kb)
      (assert-completion-texts-cases kb
        (:input "cargo --color a" :expected ("always" "auto"))
        (:input "kubectl -o y" :expected ("yaml"))
        (:input "curl -X D" :expected ("DELETE"))
        (:input "rg --color a" :expected ("always" "ansi" "auto")))))

  ;; Retained: the literal help output exercises specific option syntax forms.
  (it "help-derived-command-metadata-feeds-knowledge-base-completion"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command-from-help
       kb
       "zz-helped"
       (format nil "Usage: zz-helped [OPTIONS] <COMMAND>~%~
                  Commands:~%~
                    run                   execute the task~%~
                    test                  verify the task~%~
                  Options:~%~
                    -h, --help            Show help~%~
                    -o, --output FILE     Write output~%~
                        --color=WHEN      Color mode (always|auto|never)~%")
       :description "help-derived test command")
      (expect (member "zz-helped"
                  (completion-texts-for kb "zz-h")
                  :test #'string=) :to-be-truthy)
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "zz-helped r")
        "run")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "zz-helped t")
        "test")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "zz-helped --h")
        "--help")
      (assert-completion-texts-include
          (nshell.domain.completion:complete kb "zz-helped -")
        "-o")
      (assert-completion-texts-cases kb
        (:input "zz-helped --color=a" :expected ("--color=always" "--color=auto"))
        (:input "zz-helped --color n" :expected ("never")))))

  ;; Retained: fixed help syntax and fetch counts cover cache reuse across refreshes.
  (it "repl-completion-warms-catalogued-command-help-and-reuses-the-cache"
    (let ((help-text (format nil "Usage: cargo [OPTIONS]~%~
                                 Options:~%~
                                 -h, --help            Show help~%~
                                 -o, --output FILE     Write output~%~
                                 --color=WHEN      Color mode (always|auto|never)~%")))
      (with-repl-completion-help-fetcher (fetch-count help-text)
        (with-repl-completion-refresh (state candidates "cargo -")
          (declare (ignore state))
          (expect 1 :to-equal fetch-count)
          (assert-completion-candidate "--help" candidates :kind :option)
          (assert-completion-candidate "-o" candidates :kind :option))
        (with-repl-completion-refresh (state candidates "cargo --color a")
          (declare (ignore state))
          (expect 1 :to-equal fetch-count)
          (assert-completion-texts-include candidates "always" "auto")))))

  ;; Retained: the literal help line is a fixed external syntax example.
  (it "repl-completion-enriches-catalogued-external-command-help"
    (let ((help-text (format nil "Usage: git [OPTIONS] [COMMAND]~%~
                                 Options:~%~
                                 -h, --help            Show help~%~
                                 --dry-run        Preview changes without applying them~%")))
      (with-repl-completion-help-fetcher (fetch-count help-text)
        (with-repl-completion-refresh (state candidates "git --d")
          (declare (ignore state))
          (expect 1 :to-equal fetch-count)
          (assert-completion-candidate "--dry-run" candidates :kind :option)))))

  ;; Retained: both refreshes of zz-missing must leave the fetch count at 1, because the nonzero exit stores a missing help result that the second refresh reuses without starting another worker; the file's generated properties never drive the help cache.
  (it "repl-completion-caches-missing-command-help-lookups"
    (let ((catalog (make-hash-table :test #'equal)))
      (setf (gethash "zz-missing" catalog) t)
      (let ((nshell.presentation::*completion-help-catalog-command-cache* catalog))
        (with-repl-completion-help-fetcher
            (fetch-count "zz-missing: command completed without help metadata" :exit-code 1)
          (with-repl-completion-refresh (state candidates "zz-missing --")
            (declare (ignore state candidates))
            (expect 1 :to-equal fetch-count))
          (with-repl-completion-refresh (state candidates "zz-missing --")
            (declare (ignore state candidates))
            (expect 1 :to-equal fetch-count))))))

  ;; Retained: zz-uncatalogued is absent from *completion-help-catalog-command-cache* and admitted only by NSHELL_COMPLETION_HELP_ALLOWLIST, so the fetch count of 1 pins the allowlist branch of %completion-help-allowed-command-p; no generated property injects a fetcher or counts calls.
  (it "repl-completion-fetches-help-for-available-uncatalogued-commands"
    (with-repl-completion-help-fetcher
        (fetch-count
         (format nil "Usage: zz-uncatalogued~%Options:~%  --from-help"))
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-uncatalogued")
      (with-repl-completion-refresh (state candidates "zz-uncatalogued --")
        (declare (ignore state))
        (expect 1 :to-equal fetch-count)
        (assert-completion-candidate "--from-help" candidates :kind :option))))

  ;; Retained: with *completion-help-max-output-chars* bound to 16, the 48-character help string must be rejected before kb-add-command-from-help adds any fact; no generated input in this file reaches the help-output validator.
  (it "repl-completion-rejects-oversized-help-output-before-parsing"
    (with-repl-test-state
      (let ((nshell.presentation::*completion-help-max-output-chars* 16)
            (help-text (format nil "Usage: zz-large~%~a"
                               (make-string 32 :initial-element #\x))))
        (expect :missing :to-equal
          (nshell.presentation::%completion-help-cache-help-text
           "zz-large" help-text 0))
        (expect nil :to-be
          (nshell.domain.completion:kb-command-present-p
           nshell.presentation::*kb* "zz-large")))))

  ;; Retained: default allowlist entries and accepted help shapes are fixed inputs.
  (it "completion-help-validates-command-help-shapes-and-allowlist"
    (with-repl-test-state
      (expect '("cargo" "curl" "docker" "find" "gh" "git" "go" "grep" "jq"
                "kubectl" "make" "nix" "npm" "pip" "python" "rg" "ssh" "tar")
              :to-equal
              (nshell.presentation::%completion-help-default-command-names))
      (expect t :to-be
        (nshell.presentation::%completion-help-allowed-command-p "git"))
      (expect nil :to-be
        (nshell.presentation::%completion-help-allowed-command-p "zz-unlisted"))
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "")
      (expect nil :to-be
        (nshell.presentation::%completion-help-allowed-command-p "git"))
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-custom")
      (expect t :to-be
        (nshell.presentation::%completion-help-allowed-command-p "zz-custom"))
      (expect nil :to-be (nshell.presentation::%completion-help-allowed-command-p "git"))
      (let ((xdg-home "/absolute/cache"))
        (with-temporary-function
            ('nshell.infrastructure.acl:current-environment-value
             (lambda (name)
               (when (string= name "XDG_CACHE_HOME")
                 xdg-home)))
          (expect (merge-pathnames #P"nshell/completion-help/"
                                   #P"/absolute/cache/")
                  :to-equal
                  (nshell.presentation::%completion-help-cache-directory))
          (setf xdg-home "relative/cache")
          (expect (merge-pathnames #P".cache/nshell/completion-help/"
                                   (user-homedir-pathname))
                  :to-equal
                  (nshell.presentation::%completion-help-cache-directory))))
      (expect nil :to-be
        (nshell.presentation::%completion-help-command-parts ""))
      (expect nil :to-be
        (nshell.presentation::%completion-help-command-parts "echo; rm"))
      (expect '("echo" "hello") :to-equal
        (nshell.presentation::%completion-help-command-parts "echo  hello"))
      (expect nil :to-be
        (nshell.presentation::%completion-help-text-p nil))
      (expect nil :to-be
        (nshell.presentation::%completion-help-text-p "plain output"))
      (expect (nshell.presentation::%completion-help-text-p "Options: --verbose")
              :to-be-truthy)))

  ;; Retained: exit code 1 and the integer output 42 are not cached, while a version-1 cache file with an unparsable encoded command field refetches, so the fetch count moves from 1 to 2; the file's generated properties never write or read a cache file.
  (it "completion-help-caches-only-successful-text"
    (with-repl-test-state
      (let ((command "zz-cache-policy")
            (help-text "Options: --help"))
        (expect :missing :to-equal
          (nshell.presentation::%completion-help-cache-help-text
           command "Options: --help" 1))
        (expect nil :to-be
          (nshell.domain.completion:kb-command-present-p
           nshell.presentation::*kb* command))
        (expect :missing :to-equal
          (nshell.presentation::%completion-help-cache-help-text
           command 42 0))
        (expect :loaded :to-equal
          (nshell.presentation::%completion-help-cache-help-text
           command help-text 0))
        (expect (nshell.domain.completion:kb-command-present-p
                 nshell.presentation::*kb* command)
                :to-be-truthy)
        (host-kit:with-temporary-directory (directory)
          (let ((fetch-count 0)
                (cache-file
                  (nshell.presentation::%completion-help-cache-file
                   command directory)))
            (multiple-value-bind (status output)
                (nshell.presentation::%completion-help-fetch-cache-result
                 command "/test/bin/zz-cache-policy" 1 directory
                 (lambda (name path)
                   (declare (ignore name path))
                   (incf fetch-count)
                   (values help-text 0)))
              (expect :loaded :to-equal status)
              (expect help-text :to-equal output))
            (expect 1 :to-equal fetch-count)
            (multiple-value-bind (status output)
                (nshell.presentation::%completion-help-fetch-cache-result
                 command "/test/bin/zz-cache-policy" 1 directory
                 (lambda (name path)
                   (declare (ignore name path))
                   (incf fetch-count)
                   (values help-text 0)))
              (expect :loaded :to-equal status)
              (expect help-text :to-equal output))
            (expect 1 :to-equal fetch-count)
            (with-open-file (stream cache-file :direction :output
                                    :if-exists :supersede
                                    :if-does-not-exist :create)
              (write-line "NSHELL-COMPLETION-HELP-1" stream)
              (write-line "ZZZZZZ" stream))
            (multiple-value-bind (status output)
                (nshell.presentation::%completion-help-fetch-cache-result
                 command "/test/bin/zz-cache-policy" 1 directory
                 (lambda (name path)
                   (declare (ignore name path))
                   (incf fetch-count)
                   (values help-text 0)))
              (expect :loaded :to-equal status)
              (expect help-text :to-equal output))
            (expect 2 :to-equal fetch-count))))))

  ;; Retained: this checks actual filesystem symlink replacement and target contents.
  (it "completion-help-cache-writer-replaces-symlinks-without-changing-target"
    (with-repl-test-state
      (host-kit:with-temporary-directory (directory)
        (let* ((command "zz-cache-symlink")
               (resolved-path "/test/bin/zz-cache-symlink")
               (mtime 123)
               (help-text "Options: --learned")
               (cache-file
                 (nshell.presentation::%completion-help-cache-file
                  command directory))
               (target-file (merge-pathnames "symlink-target.txt" directory)))
          (host-kit:write-file-string "target unchanged" target-file)
          (ensure-directories-exist cache-file)
          (sb-posix:symlink (namestring target-file) (namestring cache-file))
          (nshell.presentation::%completion-help-write-cache
           command resolved-path mtime help-text directory)
          (expect "target unchanged"
                  :to-equal (uiop:read-file-string target-file))
          (expect help-text
                  :to-equal
                  (nshell.presentation::%completion-help-read-cache
                   command resolved-path mtime directory))))))
  ;; Retained: this exercises cache reads through an actual filesystem symlink.
  (it "completion-help-cache-reader-fetches-on-symlink"
    (with-repl-test-state
      (host-kit:with-temporary-directory (directory)
        (let* ((command "zz-cache-symlink-read")
               (resolved-path "/test/bin/zz-cache-symlink-read")
               (mtime 123)
               (help-text "Options: --from-fetch")
               (cache-file
                 (nshell.presentation::%completion-help-cache-file
                  command directory))
               (target-file (merge-pathnames "cache-target.txt" directory))
               (fetch-count 0))
          (host-kit:write-file-string "target remains unchanged" target-file)
          (ensure-directories-exist cache-file)
          (sb-posix:symlink (namestring target-file) (namestring cache-file))
          (multiple-value-bind (status output)
              (nshell.presentation::%completion-help-fetch-cache-result
               command resolved-path mtime directory
               (lambda (name path)
                 (declare (ignore name path))
                 (incf fetch-count)
                 (values help-text 0)))
            (expect :loaded :to-equal status)
            (expect help-text :to-equal output))
          (expect 1 :to-equal fetch-count)
          (expect "target remains unchanged"
                  :to-equal (uiop:read-file-string target-file))
          (expect help-text
                  :to-equal
                  (nshell.presentation::%completion-help-read-cache
                   command resolved-path mtime directory))))))

  ;; Retained: the fetcher's third value truncated-p must leave the status :missing with no cache file written and no KB fact added; no generator in t/support produces a truncated external-output tuple.
  (it "completion-help-rejects-truncated-output"
    (with-repl-test-state
      (let ((command "zz-truncated-help")
            (help-text "Usage: zz-truncated-help"))
        (host-kit:with-temporary-directory (directory)
          (let ((cache-file
                  (nshell.presentation::%completion-help-cache-file
                   command directory))
                (fetch-count 0))
            (multiple-value-bind (status output)
                (nshell.presentation::%completion-help-fetch-cache-result
                 command "/test/bin/zz-truncated-help" 1 directory
                 (lambda (name path)
                   (declare (ignore name path))
                   (incf fetch-count)
                   (values help-text 0 t)))
              (expect :missing :to-equal status)
              (expect nil :to-be output))
            (expect 1 :to-equal fetch-count)
            (expect nil :to-be (probe-file cache-file))))
        (expect :missing :to-equal
          (nshell.presentation::%completion-help-cache-help-text
           command help-text 0 t))
        (expect nil :to-be
          (nshell.domain.completion:kb-command-present-p
           nshell.presentation::*kb* command)))))

  ;; Retained: this exercises worker timing and invalidation across refreshes.
  (it "repl-completion-returns-before-delayed-help-and-invalidates-stale-facts"
    (with-repl-test-state
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-delayed")
      (host-kit:with-temporary-directory (cache-directory)
        (let* ((resolved-path "/test/bin/zz-delayed")
               (mtime 1)
               (help-text
                 (format nil "Usage: zz-delayed~%Options:~%  --old Old option~%"))
               (fetch-count 0)
               (fetch-started (sb-thread:make-semaphore :count 0))
               (release-fetch (sb-thread:make-semaphore :count 0))
               (release-signaled-p nil)
               (nshell.presentation::*completion-help-command-info-function*
                 (lambda (command)
                   (declare (ignore command))
                   (list resolved-path mtime)))
               (nshell.presentation::*completion-help-cache-directory-override*
                 cache-directory)
               (nshell.presentation::*completion-help-fetcher*
                 (lambda (command path)
                   (declare (ignore command path))
                   (incf fetch-count)
                   (when (= fetch-count 1)
                     (sb-thread:signal-semaphore fetch-started)
                     (unless (sb-thread:wait-on-semaphore
                              release-fetch :timeout 3)
                       (error "Timed out waiting to release delayed help fetch")))
                   (when (= fetch-count 4)
                     (error "synthetic help failure"))
                   (values help-text 0))))
          (nshell.domain.completion:kb-add-command-from-help
           nshell.presentation::*kb*
           "zz-delayed"
           (format nil "Usage: zz-delayed~%Options:~%  --static Static option~%"))
          (with-repl-input-state
              (:buffer "zz-delayed --"
               :cursor-pos (length "zz-delayed --"))
            (labels ((flag-texts ()
                       (completion-texts
                        (nshell.domain.completion:complete
                         nshell.presentation::*kb* "zz-delayed --")))
                     (await-result ()
                       (loop repeat 300
                             do (nshell.presentation::%apply-completion-help-results)
                             unless (eq :loading
                                        (getf
                                         (gethash "zz-delayed"
                                                  nshell.presentation::*completion-help-cache*)
                                         :status))
                               return t
                             do (sleep 0.01)
                             finally (return nil)))
                     (release-worker ()
                       (unless release-signaled-p
                         (setf release-signaled-p t)
                         (sb-thread:signal-semaphore release-fetch))))
              (unwind-protect
                   (progn
                     (let ((started-at (get-internal-real-time)))
                       (nshell.presentation::%refresh-completion-session-state
                        nshell.presentation::*input-state*)
                       (expect
                        (< (/ (- (get-internal-real-time) started-at)
                              internal-time-units-per-second)
                           1)
                        :to-be-truthy))
                     (let* ((fetch-started-p
                              (sb-thread:wait-on-semaphore
                               fetch-started :timeout 1))
                            (cache-state
                              (gethash
                               "zz-delayed"
                               nshell.presentation::*completion-help-cache*))
                            (channel
                              nshell.presentation::*completion-help-result-channel*)
                            (queued-results
                              (sb-thread:with-mutex
                                  ((nshell.presentation::completion-help-result-channel-mutex
                                    channel))
                                (mapcar
                                 (lambda (result)
                                   (list :status (getf result :status)
                                         :condition (getf result :condition)))
                                 (copy-list
                                  (nshell.presentation::completion-help-result-channel-results
                                   channel))))))
                       (unless fetch-started-p
                         (format *error-output*
                                 "completion help diagnostic: state=~s results=~s~%"
                                 (list :status (getf cache-state :status)
                                       :path (getf cache-state :path)
                                       :mtime (getf cache-state :mtime))
                                 queued-results))
                       (unless fetch-started-p (error "completion help fetch did not start: state=~s results=~s" (list :status (getf cache-state :status) :path (getf cache-state :path) :mtime (getf cache-state :mtime)) queued-results)))
                     (expect :loading :to-be
                       (getf
                        (gethash "zz-delayed"
                                 nshell.presentation::*completion-help-cache*)
                        :status))
                     (assert-texts-include (flag-texts) "--static")
                     (assert-texts-exclude (flag-texts) "--old")
                     (release-worker)
                     (expect t :to-be (await-result))
                     (expect 1 :to-equal fetch-count)
                     (assert-texts-include (flag-texts) "--static" "--old")
                     (setf mtime 2
                           help-text
                           (format nil "Usage: zz-delayed~%Options:~%  --new New option~%"))
                     (nshell.presentation::%refresh-completion-session-state
                      nshell.presentation::*input-state*)
                     (expect t :to-be (await-result))
                     (expect 2 :to-equal fetch-count)
                     (assert-texts-include (flag-texts) "--static" "--new")
                     (assert-texts-exclude (flag-texts) "--old")
                     (setf resolved-path "/test/bin/zz-delayed-v2"
                           help-text
                           (format nil "Usage: zz-delayed~%Options:~%  --third Third option~%"))
                     (nshell.presentation::%refresh-completion-session-state
                      nshell.presentation::*input-state*)
                     (expect t :to-be (await-result))
                     (expect 3 :to-equal fetch-count)
                     (assert-texts-include (flag-texts) "--static" "--third")
                     (assert-texts-exclude (flag-texts) "--new")
                     (setf mtime 3)
                     (nshell.presentation::%refresh-completion-session-state
                      nshell.presentation::*input-state*)
                     (expect t :to-be (await-result))
                     (expect 4 :to-equal fetch-count)
                     (expect :missing :to-be
                       (getf
                        (gethash "zz-delayed"
                                 nshell.presentation::*completion-help-cache*)
                        :status))
                     (assert-texts-include (flag-texts) "--static")
                     (assert-texts-exclude (flag-texts) "--third"))
                (release-worker))))))))

  ;; Retained: a NIL command-info result takes the no-worker branch of %warm-command-completion-help, so the fetch count is exactly 0; generated completion properties never drive the async help cache.
  (it "repl-completion-does-not-fetch-help-for-unavailable-commands"
    (with-repl-completion-help-fetcher
        (fetch-count "Usage: should-not-run"
         :command-available-p
         (function
           (lambda (command)
             (declare (ignore command))
             nil)))
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-unavailable")
      (with-repl-completion-refresh (state candidates "zz-unavailable --")
        (declare (ignore state candidates))
        (expect 0 :to-equal fetch-count))))

  ;; Retained: the escaped command word becomes "git -c alias.foo=!touch foo marker", keeping command-info and fetch at 0, and the argument-word carry stops at "origin status" for a resolver call count of 2; generated tokens have no backslashes or spaces.
  (it "repl-completion-ignores-escaped-command-and-subcommand-tokens"
    (with-repl-completion-help-fetcher
        (fetch-count "Usage: should-not-run")
      (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "git")
      (let* ((command-info-count 0)
            (nshell.presentation::*completion-help-command-info-function*
              (lambda (name)
                (declare (ignore name))
                (incf command-info-count)
                nil))
            (input
              "git\\ -c\\ alias.foo=!touch\\ foo\\ marker --"))
        (expect "git -c alias.foo=!touch foo marker"
                :to-equal
                (nshell.domain.completion:completion-context-command
                 (nshell.domain.completion:completion-context-for input)))
        (with-repl-completion-refresh (state candidates input)
          (declare (ignore state candidates))
          (expect 0 :to-equal command-info-count)
          (expect 0 :to-equal fetch-count))
        (let ((observed-argument-words nil)
              (resolver-call-count 0)
              (nshell.presentation::*completion-help-command-info-function*
                (lambda (name)
                  (declare (ignore name))
                  nil)))
          (with-temporary-function
              ('nshell.domain.completion:kb-resolve-command-path
               (lambda (knowledge-base command argument-words prefix)
                 (declare (ignore knowledge-base prefix))
                 (setf observed-argument-words argument-words)
                 (incf resolver-call-count)
                 (format nil "~a status" command)))
            (nshell.presentation::%warm-command-completion-help-path
             nshell.presentation::*kb* "git"
             '("status" "origin status") "")
            (expect '("status") :to-equal observed-argument-words)
            (expect 2 :to-equal resolver-call-count)
            (expect 0 :to-equal fetch-count))))))

  ;; Retained: these mutually exclusive option pairs are literal catalog data.
  (it "repl-completion-hides-common-external-mutually-exclusive-options"
    (with-seeded-completion-knowledge-base (kb)
      (let ((after-quiet (completion-texts
                          (nshell.domain.completion:complete kb "cargo --quiet -"))))
        (assert-texts-exclude after-quiet "--verbose" "-v")
        (assert-texts-include after-quiet "--help"))
      (let ((after-all-namespaces
              (completion-texts
               (nshell.domain.completion:complete kb "kubectl --all-namespaces --"))))
        (assert-texts-exclude after-all-namespaces "--namespace")
        (assert-texts-include after-all-namespaces "--output"))))

  ;; Retained: this checks the installed catalog facts and literal entries.
  (it "builtin-rule-facts-are-single-sourced-from-catalogs"
    (let ((seen (make-hash-table :test #'equal))
          (duplicates '()))
      (dolist (fact (nshell.domain.completion::builtin-rule-facts))
        (let ((key (prin1-to-string fact)))
          (if (gethash key seen)
              (pushnew key duplicates :test #'string=)
              (setf (gethash key seen) t))))
      (expect duplicates :to-be-null))
    (let ((git-status (completion-texts
                       (nshell.domain.completion:rule-complete
                        nshell.domain.completion::*built-in-rule-knowledge-base*
                        "git st")))
          (type-help (completion-texts
                      (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "type --"))))
      (assert-texts-include git-status "status")
      (assert-texts-include type-help "--help")))

  ;; Retained: pins that a completes fact and an identical empty-body rule for git/status produce the full solution text status for prefix st, not the typed prefix; the generated proof property types the whole option, so a candidate built from the typed prefix would coincide with it.
  (it "rule-completion-dedupes-multiple-proof-paths"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'nshell.domain.completion::completes
                                           :args '("git" "status")))
      (nshell.domain.completion:assert-rule!
       kb
       (nshell.domain.completion:make-rule :head '(nshell.domain.completion::completes
                                                   "git"
                                                   "status")
                                           :body '()))
      (let ((candidates (nshell.domain.completion:rule-complete kb "git st")))
        (expect '("status") :to-equal (completion-texts candidates)))))

  ;; Retained: a rule KB passed to complete is the only fact source, so the empty KB answers "zz-o" but returns NIL for "git st" even though the built-in KB knows it; a generated lookup in one KB cannot distinguish this from a merged fact source.
  (it "complete-uses-provided-rule-knowledge-base"
    (let ((kb (make-empty-rule-kb)))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'nshell.domain.completion::completes
                                           :args '("zz-only" "--custom")))
      (nshell.domain.completion:assert-fact!
       kb
       (nshell.domain.completion:make-fact :predicate 'nshell.domain.completion::describes
                                           :args '("zz-only" "custom command")))
      (expect '("zz-only") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "zz-o")))
      (expect '("--custom") :to-equal (completion-texts
                  (nshell.domain.completion:complete kb "zz-only --")))
      (expect (nshell.domain.completion:complete kb "git st") :to-be-null)))

  ;; Retained: pins the built-in catalog entry that completes git/status expanding the partial prefix st to status after the leading assignment word FOO=bar; the generated property asserts its own one-fact KB and types the full option, so a missing catalog entry or a candidate built from the prefix would not fail it.
  (it "rule-completion-skips-leading-assignment-words"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "FOO=bar git st")))
      (assert-completion-texts-include candidates "status")))

  ;; Retained: a leading assignment word leaves the command position, so prefix gi completes the command git; the generated rule-context property types the whole command word.
  (it "rule-completion-completes-command-after-leading-assignment-words"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "FOO=bar gi")))
      (assert-completion-texts-include candidates "git")
      (assert-completion-texts-exclude candidates "status")))

  ;; Retained: pins the pipeline split with echo ready before the | and the built-in catalog expanding git st to status after it; the generated property checks its own one-fact KB with the full option as the query, so neither a missing catalog entry nor a candidate that copies the typed prefix would fail it.
  (it "rule-completion-uses-current-pipeline-command"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "echo ready | git st")))
      (assert-completion-texts-include candidates "status")))

  ;; Retained: pins the > operator turning the redirection target st into one :file placeholder while the catalog option status, which st also prefixes, is suppressed; gen-command-prefix draws lowercase letters of length 0-8 here, so the generated property can draw the empty prefix (which matches every option) but does not guarantee a non-empty target like st that matches a catalog option.
  (it "rule-completion-treats-redirection-targets-as-files"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "git > st")))
      (expect 1 :to-equal (length candidates))
      (expect "st" :to-equal (nshell.domain.completion:candidate-text (first candidates)))
      (expect :file :to-be (nshell.domain.completion:candidate-kind (first candidates)))
      (assert-completion-texts-exclude candidates "status")))

  ;; Retained: an operator without trailing whitespace is outside the generator.
  (it "rule-completion-treats-empty-redirection-targets-as-files"
    (dolist (line '("git >" "git > " "git >> " "git < "))
      (let ((candidates (nshell.domain.completion:rule-complete
                         nshell.domain.completion::*built-in-rule-knowledge-base*
                         line)))
        (expect 1 :to-equal (length candidates))
        (expect :file :to-be (nshell.domain.completion:candidate-kind (first candidates))))))

  ;; Retained: injected filesystem callbacks make prefix "st" yield exactly ("staging/" "stderr.log" "stdout.txt") with kinds (:directory :file :file), pinning directory-first scoring and the trailing slash that the rule-KB redirection property never exercises.
  (it "complete-redirection-targets-from-filesystem"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p"stderr.log" #p"stdout.txt" #p"notes.txt"))
         (lambda (dir)
           (declare (ignore dir))
           (list #p"staging/")))
      (let* ((candidates (nshell.domain.completion:complete
                          nshell.domain.completion::*built-in-rule-knowledge-base*
                          "echo > st"
                          :filesystem *completion-test-filesystem*))
             (texts (completion-texts candidates))
             (kinds (mapcar #'nshell.domain.completion:candidate-kind candidates)))
        (expect '("staging/" "stderr.log" "stdout.txt") :to-equal texts)
        (expect '(:directory :file :file) :to-equal kinds))))

  ;; Retained: cd with prefix "s" must return both directories and no regular file, and every candidate kind must be :directory; the generated directory-only property supplies one directory and one matching file and asserts the full text list equals that directory, but it never supplies two directories and checks only the first candidate's kind.
  (it "complete-cd-targets-from-filesystem-directories-only"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p"src.log"))
         (lambda (dir)
           (declare (ignore dir))
           (list #p"src/" #p"sandbox/")))
      (let* ((candidates (nshell.domain.completion:complete
                          nshell.domain.completion::*built-in-rule-knowledge-base*
                          "cd s"
                          :filesystem *completion-test-filesystem*))
             (texts (completion-texts candidates))
             (kinds (mapcar #'nshell.domain.completion:candidate-kind candidates)))
        (expect '("sandbox/" "src/") :to-equal texts)
        (expect (every (lambda (kind) (eq kind :directory)) kinds) :to-be-truthy))))

  ;; Retained: one example pins three prefix classes the generated properties never build: "src/m" with a path separator, ".e" matching only dotfiles, and "~c" keeping the literal tilde instead of expanding it.
  (it "complete-path-like-command-arguments-from-filesystem"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p".env" #p"~config" #p"main.lisp"))
         (lambda (dir)
           (declare (ignore dir))
           (list #p"module/")))
      (let ((slash-texts
              (completion-texts
               (nshell.domain.completion:complete
                nshell.domain.completion::*built-in-rule-knowledge-base*
                "echo src/m"
                :filesystem *completion-test-filesystem*)))
            (dot-texts
              (completion-texts
               (nshell.domain.completion:complete
                nshell.domain.completion::*built-in-rule-knowledge-base*
                "echo .e"
                :filesystem *completion-test-filesystem*)))
            (tilde-texts
              (completion-texts
               (nshell.domain.completion:complete
                nshell.domain.completion::*built-in-rule-knowledge-base*
                "echo ~c"
                :filesystem *completion-test-filesystem*))))
        (expect '("src/module/" "src/main.lisp") :to-equal slash-texts)
        (expect '(".env") :to-equal dot-texts)
        (expect '("~config") :to-equal tilde-texts))))

  ;; Retained: both source and the "." alias select files-and-directories mode, and prefix "in" must drop readme.md while listing included/ ahead of init.lisp and install.sh; generated command prefixes never use the "." command or the source mode.
  (it "complete-source-targets-from-filesystem"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p"init.lisp" #p"install.sh" #p"readme.md"))
         (lambda (dir)
           (declare (ignore dir))
           (list #p"included/")))
      (dolist (line '("source in" ". in"))
        (let ((texts (completion-texts
                      (nshell.domain.completion:complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       line
                       :filesystem *completion-test-filesystem*))))
          (expect '("included/" "init.lisp" "install.sh") :to-equal texts)))))

  ;; Retained: a trailing space makes the argument prefix empty, so source and "." must list all four entries including readme.md; the generated property that can generate an empty prefix (redirection) never injects a filesystem or asserts a full listing.
  (it "complete-source-targets-from-filesystem-after-trailing-space"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p"init.lisp" #p"install.sh" #p"readme.md"))
         (lambda (dir)
           (declare (ignore dir))
           (list #p"included/")))
      (dolist (line '("source " ". "))
        (let ((texts (completion-texts
                      (nshell.domain.completion:complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       line
                       :filesystem *completion-test-filesystem*))))
          (expect '("included/" "init.lisp" "install.sh" "readme.md") :to-equal texts)))))

  ;; Retained: --help is offered after a quoted argument; the file's generated properties use gen-command-prefix, which emits no quotes or spaces.
  (it "rule-completion-keeps-quoted-arguments-out-of-prefix"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "git commit -m \"hello world\" --")))
      (assert-completion-texts-include candidates "--help")))

  ;; Retained: status is offered after an argument with an escaped space; the file's generated properties use gen-command-prefix, which emits no backslash-escaped spaces.
  (it "rule-completion-keeps-escaped-arguments-out-of-prefix"
    (let ((candidates (nshell.domain.completion:rule-complete
                       nshell.domain.completion::*built-in-rule-knowledge-base*
                       "git add my\\ file st")))
      (assert-completion-texts-include candidates "status")))

  ;; Retained: two candidates from the same (completes ?command "") facts must each keep their own describes entry ("version control", "graphical history browser"); the generated proof property supplies one option and asserts texts only.
  (it "rule-completion-preserves-descriptions-for-multiple-candidates"
    (let ((kb (make-empty-rule-kb)))
      (dolist (command (quote ("git" "gitk")))
        (nshell.domain.completion:assert-fact!
          kb
          (nshell.domain.completion:make-fact
            :predicate (quote nshell.domain.completion:completes)
            :args (list command ""))))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate (quote nshell.domain.completion:describes)
          :args (quote ("git" "version control"))))
      (nshell.domain.completion:assert-fact!
        kb
        (nshell.domain.completion:make-fact
          :predicate (quote nshell.domain.completion:describes)
          :args (quote ("gitk" "graphical history browser"))))
      (let ((candidates (nshell.domain.completion:rule-complete kb "git")))
        (expect (quote ("git" "gitk")) :to-equal (completion-texts candidates))
        (expect "version control" :to-equal
          (nshell.domain.completion:candidate-description (first candidates)))
        (expect "graphical history browser" :to-equal
          (nshell.domain.completion:candidate-description (second candidates))))))
  ;; Retained: thread synchronization and worker overlap require a lifecycle example.
  (it "completion-help-worker-lifecycle-prevents-overlapping-learning"
  (with-repl-test-state
    (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-worker-overlap")
    (host-kit:with-temporary-directory (cache-directory)
      (let* ((resolved-path "/test/bin/zz-worker-overlap")
             (mtime 1)
             (fetch-count 0)
             (fetch-count-lock (sb-thread:make-mutex :name "completion help fetch count"))
             (fetch-started (sb-thread:make-semaphore :count 0))
             (release-fetch (sb-thread:make-semaphore :count 0))
             (nshell.presentation::*completion-help-command-info-function*
               (lambda (command)
                 (declare (ignore command))
                 (list resolved-path mtime)))
             (nshell.presentation::*completion-help-cache-directory-override*
               cache-directory)
             (nshell.presentation::*completion-help-fetcher*
               (lambda (command path)
                 (declare (ignore command path))
                 (sb-thread:with-mutex (fetch-count-lock)
                   (incf fetch-count))
                 (sb-thread:signal-semaphore fetch-started)
                 (unless (sb-thread:wait-on-semaphore release-fetch :timeout 3)
                   (error "Timed out waiting to release completion help worker"))
                 (values (format nil "Usage: zz-worker-overlap~%Options:~%  --sample Sample option~%") 0))))
        (labels ((worker-threads ()
                   (remove-if-not
                    (lambda (thread)
                      (string= "nshell completion help zz-worker-overlap"
                               (sb-thread:thread-name thread)))
                    (sb-thread:list-all-threads)))
                 (fetch-count-value ()
                   (sb-thread:with-mutex (fetch-count-lock)
                     fetch-count)))
          (unwind-protect
               (progn
                 (nshell.presentation::%warm-command-completion-help
                  "zz-worker-overlap")
                 (expect (sb-thread:wait-on-semaphore fetch-started :timeout 1) :to-be-truthy)
                 (expect 1 :to-equal (fetch-count-value))
                 (let ((state
                         (gethash "zz-worker-overlap"
                                  nshell.presentation::*completion-help-cache*)))
                   (expect :loading :to-be (getf state :status))
                   (expect 1 :to-equal (getf state :mtime)))
                 (setf mtime 2)
                 (nshell.presentation::%warm-command-completion-help
                  "zz-worker-overlap")
                 (expect nil :to-be
                   (sb-thread:wait-on-semaphore fetch-started :timeout 0.1))
                 (expect 1 :to-equal (fetch-count-value))
                 (let ((state
                         (gethash "zz-worker-overlap"
                                  nshell.presentation::*completion-help-cache*)))
                   (expect :loading :to-be (getf state :status))
                   (expect 1 :to-equal (getf state :mtime))))
            (sb-thread:signal-semaphore release-fetch)
            (sb-thread:signal-semaphore release-fetch)
            (dolist (thread (worker-threads))
              (sb-thread:join-thread thread))
            (nshell.presentation::%completion-help-drain-results)))))))
  ;; Retained: REPL exit must wait for a live worker thread.
  (it "completion-help-worker-lifecycle-waits-for-worker-on-repl-exit"
  (with-repl-test-state
    (repl-test-set-env "NSHELL_COMPLETION_HELP_ALLOWLIST" "zz-worker-exit")
    (host-kit:with-temporary-directory (cache-directory)
      (let* ((fetch-count 0)
             (fetch-count-lock (sb-thread:make-mutex :name "completion help exit fetch count"))
             (worker-started (sb-thread:make-semaphore :count 0))
             (release-fetch (sb-thread:make-semaphore :count 0))
             (exit-finished (sb-thread:make-semaphore :count 0))
             (nshell.presentation::*completion-help-command-info-function*
               (lambda (name)
                 (declare (ignore name))
                 (list "/test/bin/zz-worker-exit" 1)))
             (nshell.presentation::*completion-help-cache-directory-override*
               cache-directory)
             (nshell.presentation::*completion-help-fetcher*
               (lambda (name path)
                 (declare (ignore name path))
                 (sb-thread:with-mutex (fetch-count-lock)
                   (incf fetch-count))
                 (sb-thread:signal-semaphore worker-started)
                 (unless (sb-thread:wait-on-semaphore release-fetch :timeout 3)
                   (error "Timed out waiting to release completion help worker"))
                 (values (format nil "Usage: zz-worker-exit~%Options:~%  --sample Sample option~%") 0))))
        (let ((worker nil)
              (exit-thread nil)
              (exit-result :not-returned))
          (unwind-protect
               (progn
                 (nshell.presentation::%warm-command-completion-help
                  "zz-worker-exit")
                 (expect (sb-thread:wait-on-semaphore worker-started :timeout 1) :to-be-truthy)
                 (expect 1 :to-equal
                   (sb-thread:with-mutex (fetch-count-lock)
                     fetch-count))
                 (let ((state
                         (gethash "zz-worker-exit"
                                  nshell.presentation::*completion-help-cache*)))
                   (expect :loading :to-be (getf state :status))
                   (expect 1 :to-equal (getf state :mtime)))
                 (setf worker
                       (find-if
                        (lambda (thread)
                          (string= "nshell completion help zz-worker-exit"
                                   (sb-thread:thread-name thread)))
                        (sb-thread:list-all-threads)))
                 (expect t :to-be (and worker (sb-thread:thread-alive-p worker)))
                 (setf exit-thread
                       (sb-thread:make-thread
                        (lambda ()
                          (setf exit-result
                                (handler-case
                                    (nshell.presentation::run-repl
                                     :load-config-p nil :history-p nil)
                                  (error (condition) condition)))
                          (sb-thread:signal-semaphore exit-finished))
                        :name "nshell test completion help exit"))
                 (let ((exit-finished-before-release
                         (sb-thread:wait-on-semaphore exit-finished :timeout 0.1)))
                   (expect nil :to-be exit-finished-before-release)
                   (expect t :to-be (sb-thread:thread-alive-p worker))
                   (sb-thread:signal-semaphore release-fetch)
                   (unless exit-finished-before-release
                     (expect (sb-thread:wait-on-semaphore exit-finished :timeout 2) :to-be-truthy)))
                 (sb-thread:join-thread exit-thread)
                 (expect 1 :to-equal exit-result)
                 (expect nil :to-be (sb-thread:thread-alive-p worker)))
            (sb-thread:signal-semaphore release-fetch)
            (when exit-thread
              (sb-thread:join-thread exit-thread))
            (when worker
              (sb-thread:join-thread worker))
            (nshell.presentation::%completion-help-drain-results)))))))
)


(describe "fish-cwd-completion"
  (it "offers visible cwd entries for empty arguments and directories for cd"
    (:tags (quote (:fish-cwd-completion)))
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (host-kit:write-file-string "file" (merge-pathnames "one file" root))
        (host-kit:write-file-string "hidden" (merge-pathnames ".secret" root))
        (ensure-directories-exist (merge-pathnames "folder/placeholder" root))
        (unwind-protect
             (progn
               (host-kit:chdir root)
               (dolist (line (quote ("cat " "echo ")))
                 (let ((texts (completion-texts
                               (nshell.domain.completion:complete
                                nshell.domain.completion::*built-in-rule-knowledge-base*
                                line :filesystem filesystem :path ""))))
                   (expect (member "one file" texts :test (function string=)) :to-be-truthy)
                   (expect (member "folder/" texts :test (function string=)) :to-be-truthy)
                   (expect (member ".secret" texts :test (function string=)) :to-be-falsy)))
               (let* ((candidates (nshell.domain.completion:complete
                                   nshell.domain.completion::*built-in-rule-knowledge-base*
                                   "cd " :filesystem filesystem :path ""))
                      (texts (completion-texts candidates)))
                 (expect (member "folder/" texts :test (function string=)) :to-be-truthy)
                 (expect (member "one file" texts :test (function string=)) :to-be-falsy)))
          (host-kit:chdir before))))))
(describe "fish-completion-search filesystem descriptions"
  (it "does not synthesize type descriptions for filesystem entries"
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (host-kit:write-file-string "x" (merge-pathnames "alpha" root))
        (ensure-directories-exist (merge-pathnames "folder/item" root))
        (unwind-protect
             (progn
               (host-kit:chdir root)
               (let ((candidates (nshell.domain.completion:complete
                                  nshell.domain.completion::*built-in-rule-knowledge-base*
                                  "cat " :filesystem filesystem :path "")))
                 (dolist (name (list "alpha" "folder/"))
                   (let ((candidate (find name candidates :key (function nshell.domain.completion:candidate-text) :test (function string=))))
                     (expect candidate :to-be-truthy)
                     (expect (or (null (nshell.domain.completion:candidate-description candidate))
                                 (string= "" (nshell.domain.completion:candidate-description candidate))) :to-be-truthy)))))
          (host-kit:chdir before))))))

(describe "fish-cwd-completion positions"
  (it "filters names and does not offer cwd executables as commands"
    (:tags (quote (:fish-cwd-completion)))
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (host-kit:write-file-string "file" (merge-pathnames "one file" root))
        (host-kit:write-file-string "hidden" (merge-pathnames ".secret" root))
        (host-kit:write-file-string "executable" (merge-pathnames "localexe" root))
        (sb-posix:chmod (namestring (merge-pathnames "localexe" root)) #o700)
        (ensure-directories-exist (merge-pathnames "folder/placeholder" root))
        (unwind-protect
             (progn
               (host-kit:chdir root)
               (flet ((texts (line)
                        (completion-texts
                         (nshell.domain.completion:complete
                          nshell.domain.completion::*built-in-rule-knowledge-base*
                          line :filesystem filesystem :path ""))))
                 (expect (member "one file" (texts "cat o") :test (function string=)) :to-be-truthy)
                 (expect (member ".secret" (texts "cat .s") :test (function string=)) :to-be-truthy)
                 (expect (member "folder/" (texts "fol") :test (function string=)) :to-be-truthy)
                 (expect (member "localexe" (texts "local") :test (function string=)) :to-be-falsy)))
          (host-kit:chdir before))))))

(describe "fish-cwd-completion insertion"
  (it "quotes a filename as one argument and appends only one separator"
    (:tags (quote (:fish-cwd-completion)))
    (let ((file (nshell.domain.completion:make-candidate "one file" :kind :file)))
      (expect "cat one\\ file " :to-equal (nshell.presentation:apply-completion "cat " file))
      (expect "cat one\\ file next" :to-equal (nshell.presentation:apply-completion "cat o next" file :cursor 5))))
  (it "quotes a leading comma or caret, which nshell reads as a mark"
    (:tags (quote (:fish-cwd-completion)))
    (loop for (name line expected)
            in '((",c" "cat " "cat \\,c ") (",c" "cat \\," "cat \\,c ")
                 ("^echo" "" "\\^echo ") ("x,y^z" "cat x" "cat x,y^z ")
                 (",c" "cat \"," "cat \",c\" "))
          do (expect expected :to-equal
                     (nshell.presentation:apply-completion
                      line (nshell.domain.completion:make-candidate name :kind :file))))))

(defun %unprintable-names ()
  (mapcar (lambda (code) (format nil "bad~cname" (code-char code)))
          '(10 27 127 155 #x202e)))

(describe "fish-cwd-completion safety"

  (it "keeps unprintable filesystem names out of the Tab completion UI"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory))
           (cons "bad-good" (%unprintable-names)))
         (lambda (directory) (declare (ignore directory))
           (list (format nil "bad~cdir/" #\Newline))))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-repl-input-state (:buffer "cat bad" :cursor-pos 7)
          (multiple-value-bind (state candidates)
              (nshell.presentation::%refresh-completion-session-state
               nshell.presentation::*input-state*)
            (expect '("bad-good") :to-equal (completion-texts candidates))
            (expect '("bad-good") :to-equal
                    (completion-texts
                     (nshell.presentation::input-state-last-candidates state)))
            (expect "cat bad-good" :to-equal
                    (string-right-trim " " (nshell.presentation:input-state-buffer state))))))))

  (it "never suggests an unprintable filesystem name"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (%unprintable-names))
         (lambda (directory) (declare (ignore directory)) nil))
      (dolist (name (%unprintable-names))
        (expect (nshell.presentation::completion-suggestion
                 (nshell.domain.completion:make-empty-knowledge-base)
                 "cat bad"
                 (nshell.domain.parsing:scan-input "cat bad" :cursor 7)
                 :filesystem *completion-test-filesystem*)
                :to-be-null)
        (expect (member name (completion-texts
                              (nshell.domain.completion:complete
                               nshell.domain.completion::*built-in-rule-knowledge-base*
                               "cat bad" :filesystem *completion-test-filesystem*))
                        :test (function string=))
                :to-be-truthy)))))

(describe "fish-cwd-completion bidi names"
  (it "keeps every bidirectional control name out of the Tab completion UI"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory))
           (cons "bad-good"
                 (mapcar (lambda (code) (format nil "bad~cname" (code-char code)))
                         '(#x061c #x200e #x200f #x2028 #x2029
                           #x202a #x202b #x202c #x202d #x202e
                           #x2066 #x2067 #x2068 #x2069))))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-repl-input-state (:buffer "cat bad" :cursor-pos 7)
          (multiple-value-bind (state candidates)
              (nshell.presentation::%refresh-completion-session-state
               nshell.presentation::*input-state*)
            (expect '("bad-good") :to-equal (completion-texts candidates))
            (expect "cat bad-good" :to-equal
                    (string-right-trim " " (nshell.presentation:input-state-buffer state)))))))))

(describe "fish-cwd-completion unreadable places"
  (it "adds no candidate and keeps the input for an unreadable directory"
    (:tags (quote (:fish-cwd-completion)))
    (when (zerop (sb-posix:getuid))
      (skip "root can read a mode 000 directory"))
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (locked (merge-pathnames "locked/" root))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (ensure-directories-exist locked)
        (host-kit:write-file-string "x" (merge-pathnames "inside" locked))
        (unwind-protect
             (progn
               (host-kit:chdir root)
               (sb-posix:chmod (namestring locked) 0)
               (with-repl-test-state
                 (setf nshell.presentation::*repl-filesystem* filesystem)
                 (with-repl-input-state (:buffer "cat locked/" :cursor-pos 11)
                   (multiple-value-bind (state candidates)
                       (nshell.presentation::%refresh-completion-session-state
                        nshell.presentation::*input-state*)
                     (expect (completion-texts candidates) :to-be-null)
                     (expect "cat locked/" :to-equal
                             (nshell.presentation:input-state-buffer state))))))
          (sb-posix:chmod (namestring locked) #o700)
          (host-kit:chdir before))))))

(describe "fish-cwd-completion option value types"
  (it "honors directory, file and enumerated option values"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "shared-file" "json-local"))
         (lambda (directory) (declare (ignore directory)) (list "shared-dir/" "json-dir/")))
      (with-empty-completion-knowledge-base (kb)
        (nshell.domain.completion:kb-add-command-from-help
         kb "tool" (format nil "  --input <file>~%  --output <directory>~%  --format=(json|yaml)~%"))
        (flet ((texts (line)
                 (completion-texts (nshell.domain.completion:complete
                                    kb line :filesystem *completion-test-filesystem* :path ""))))
          (let ((directories (texts "tool --output s"))
                (files (texts "tool --input s"))
                (formats (texts "tool --format j")))
            (expect (member "shared-dir/" directories :test (function string=)) :to-be-truthy)
            (expect (member "shared-file" directories :test (function string=)) :to-be-falsy)
            (expect (member "shared-file" files :test (function string=)) :to-be-truthy)
            (expect (member "shared-dir/" files :test (function string=)) :to-be-falsy)
            (expect (member "json" formats :test (function string=)) :to-be-truthy)
            (expect (member "json-local" formats :test (function string=)) :to-be-falsy)
            (expect (member "json-dir/" formats :test (function string=)) :to-be-falsy)))))))

(describe "fish-cwd-completion quoted insertion"
  (it "closes existing quotes before the separator and keeps later words"
    (:tags (quote (:fish-cwd-completion)))
    (let ((file (nshell.domain.completion:make-candidate "one file" :kind :file))
          (directory (nshell.domain.completion:make-candidate "one dir/" :kind :directory)))
      (expect "cat \"one file\" " :to-equal (nshell.presentation:apply-completion "cat \"one" file))
      (expect "cat \"one file\" next" :to-equal (nshell.presentation:apply-completion "cat \"one\" next" file :cursor 8))
      (expect "cd one\\ dir/" :to-equal (nshell.presentation:apply-completion "cd one" directory)))))

(describe "fish-cwd-completion single candidate"
  (it "adds a separator when the normal completion path selects one file"
    (:tags (quote (:fish-cwd-completion)))
    (let ((state (input-state :buffer "cat \"on" :cursor-pos 7))
          (file (nshell.domain.completion:make-candidate "one file" :kind :file)))
      (multiple-value-bind (completed changed)
          (nshell.presentation::maybe-extend-completion-common-prefix state (list file))
        (expect changed :to-be-truthy)
        (expect "cat \"one file\" " :to-equal (nshell.presentation:input-state-buffer completed))
        (expect 15 :to-equal (nshell.presentation:input-state-cursor-pos completed))))))

(describe "fish-cwd-completion explicit command paths"
  (it "offers an executable under an explicit path but not as a bare command"
    (:tags (quote (:fish-cwd-completion)))
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem)))
        (host-kit:write-file-string "program" (merge-pathnames "localexe" root))
        (sb-posix:chmod (namestring (merge-pathnames "localexe" root)) #o700)
        (unwind-protect
             (progn
               (host-kit:chdir root)
               (flet ((texts (line)
                        (completion-texts
                         (nshell.domain.completion:complete
                          nshell.domain.completion::*built-in-rule-knowledge-base*
                          line :filesystem filesystem :path ""))))
                 (expect (member "./localexe" (texts "./loc") :test (function string=)) :to-be-truthy)
                 (expect (member "localexe" (texts "loc") :test (function string=)) :to-be-falsy)))
          (host-kit:chdir before))))))

(describe "fish-cwd-completion rule option values"
  (it "keeps filesystem names out of a catalog option with enumerated values"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "always-local"))
         (lambda (directory) (declare (ignore directory)) (list "auto-dir/")))
      (let ((texts (completion-texts
                    (nshell.domain.completion:complete
                     nshell.domain.completion::*built-in-rule-knowledge-base*
                     "grep --color a" :filesystem *completion-test-filesystem* :path ""))))
        (expect (member "auto" texts :test (function string=)) :to-be-truthy)
        (expect (member "always-local" texts :test (function string=)) :to-be-falsy)
        (expect (member "auto-dir/" texts :test (function string=)) :to-be-falsy)))))

(describe "fish-cwd-completion attached option values"
  (it "preserves the option and restricts attached directory and file values"
    (:tags (quote (:fish-cwd-completion)))
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "shared-file"))
         (lambda (directory) (declare (ignore directory)) (list "shared-dir/")))
      (with-empty-completion-knowledge-base (kb)
        (nshell.domain.completion:kb-add-command-from-help
         kb "tool" (format nil "  --input <file>~%  --output <directory>~%"))
        (flet ((texts (line)
                 (completion-texts (nshell.domain.completion:complete
                                    kb line :filesystem *completion-test-filesystem* :path ""))))
          (let ((directories (texts "tool --output=sh"))
                (files (texts "tool --input=sh")))
            (expect (member "--output=shared-dir/" directories :test (function string=)) :to-be-truthy)
            (expect (member "--output=shared-file" directories :test (function string=)) :to-be-falsy)
            (expect (member "--input=shared-file" files :test (function string=)) :to-be-truthy)
            (expect (member "--input=shared-dir/" files :test (function string=)) :to-be-falsy)))))))

(describe "fish-cwd-completion nested rule options"
  (it "uses the resolved subcommand when completing enumerated values"
    (:tags (quote (:fish-cwd-completion)))
    (let ((kb (nshell.domain.completion::%make-rule-knowledge-base)))
      (nshell.domain.completion:assert-fact!
       kb (nshell.domain.completion:make-fact :predicate (quote nshell.domain.completion::subcommand-of)
                                              :args (list "tool" "sub")))
      (nshell.domain.completion:assert-fact!
       kb (nshell.domain.completion:make-fact :predicate (quote nshell.domain.completion::option-value)
                                              :args (list "tool sub" "--format" "json")))
      (let ((texts (completion-texts (nshell.domain.completion:complete kb "tool sub --format j"))))
        (expect (member "json" texts :test (function string=)) :to-be-truthy)))))

(describe "fish-parity-dedicated-argument-positions"
  (it "mixes filesystem candidates only into positions that take files"
    (:tags (quote (:fish-cwd-completion)))
    (host-kit:with-temporary-directory (root)
      (let ((before (host-kit:getcwd))
            (filesystem (nshell.infrastructure.acl:make-host-filesystem))
            (nshell.domain.completion:*git-branch-lister* nil)
            (nshell.domain.completion:*git-modified-path-lister* nil)
            (nshell.domain.completion::*make-target-lister* nil)
            (nshell.domain.completion::*ssh-host-lister* nil)
            (nshell.domain.completion::*username-lister* nil))
        (host-kit:write-file-string "file" (merge-pathnames "alpha.txt" root))
        (ensure-directories-exist (merge-pathnames "folder/placeholder" root))
        (unwind-protect
             (with-seeded-completion-knowledge-base (kb)
               (setf nshell.domain.completion:*git-branch-lister* (constantly (list "main"))
                     nshell.domain.completion:*git-modified-path-lister* nil
                     nshell.domain.completion::*make-target-lister* (constantly (list "all"))
                     nshell.domain.completion::*ssh-host-lister* (constantly (list "build-host")))
               (clear-git-dynamic-cache)
               (host-kit:chdir root)
               (flet ((texts (line &optional (process-ids (list "4242")))
                        (completion-texts
                         (nshell.domain.completion:complete
                          kb line :filesystem filesystem :path "" :directory root
                                  :home-directory (namestring root)
                                  :process-ids process-ids)))
                      (has (name texts)
                        (and (member name texts :test (function string=)) t)))
                 (dolist (row (quote (("git " "checkout") ("git ch" "checkout")
                                      ("sudo git " "checkout") ("git -C folder " "checkout")
                                      ("git checkout " "main") ("git switch " "main")
                                      ("git merge main " "main") ("git branch -d " "main")
                                      ("git checkout -b topic " "main")
                                      ("nix " "build") ("nix flake " "check")
                                      ("make " "all") ("make -j4 al" "all")
                                      ("cargo " "build") ("jj git " "push")
                                      ("npm " "install") ("pip " "install")
                                      ("kill " "4242") ("kill -9 " "4242") ("ssh " "build-host"))))
                   (destructuring-bind (line expected) row
                     (let ((texts (texts line)))
                       (expect (list line (has expected texts) (has "alpha.txt" texts) (has "folder/" texts))
                               :to-equal (list line t nil nil)))))
                 (dolist (line (quote ("git add " "git restore " "git diff " "git checkout -- "
                                       "git checkout main " "git log " "git --no-pager log "
                                       "nix build " "cat " "ssh build-host "
                                       "make -f " "ssh -i " "git -C "
                                       "ssh -vi " "make -kf ")))
                   (let ((texts (texts line)))
                     (expect (list line (or (has "alpha.txt" texts) (has "folder/" texts)))
                             :to-equal (list line t))))
                 (dolist (line (quote ("export " "unalias " "unset " "set -o " "theme "
                                       "prompt " "fg " "echo hi > zz")))
                   (let ((texts (texts line)))
                     (expect (list line (has "alpha.txt" texts) (has "folder/" texts))
                             :to-equal (list line nil nil))))
                 (expect (texts "echo hi > zz") :to-be-null)
                 (expect (has "main" (texts "git checkout -- ")) :to-be-falsy)
                 (expect (has "alpha.txt" (texts "git checkout alp")) :to-be-truthy)
                 (expect (has "./alpha.txt" (texts "git ./al")) :to-be-truthy)
                 (setf nshell.domain.completion:*git-branch-lister* (constantly (list "feature/al")))
                 (clear-git-dynamic-cache)
                 (expect (has "alpha.txt" (texts "git checkout al")) :to-be-truthy)
                 (setf nshell.domain.completion:*git-modified-path-lister* (constantly (list "changed.txt")))
                 (clear-git-dynamic-cache)
                 (expect (has "changed.txt" (texts "git checkout ")) :to-be-truthy)
                 (expect (has "alpha.txt" (texts "git checkout ")) :to-be-falsy)
                 (expect (texts "kill " nil) :to-be-null)
                 (setf nshell.domain.completion::*make-target-lister* nil)
                 (expect (texts "make ") :to-be-null)))
          (host-kit:chdir before)
          (clear-git-dynamic-cache))))))

(describe "fish-empty-line-completion"
  (it "lists commands and directories on an empty line and keeps the line empty"
    (with-test-file-filesystem
        ((constantly (list "local-file"))
         (constantly (list "adir/")))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-seeded-completion-knowledge-base (kb)
          (let ((nshell.presentation::*kb* kb))
            (with-repl-input-state (:buffer "" :cursor-pos 0)
              (multiple-value-bind (state candidates)
                  (nshell.presentation::%refresh-completion-session-state
                   nshell.presentation::*input-state*)
                (assert-completion-texts-include candidates "adir/" "cd")
                (expect "" :to-equal (nshell.presentation:input-state-buffer state))
                (expect 0 :to-equal
                        (nshell.presentation:input-state-cursor-pos state)))))))))

  (it "opens the list with nothing selected and closes it on Escape and Ctrl-R"
    (with-test-file-filesystem
        ((constantly nil)
         (constantly (list "adir/" "bdir/")))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-fixed-terminal-size (24 80)
          (dolist (key '(:escape :ctrl-r))
            (with-repl-input-state (:buffer "" :cursor-pos 0)
              (capture-process-output-event :complete)
              (let ((listed nshell.presentation::*input-state*))
                (expect "" :to-equal (nshell.presentation:input-state-buffer listed))
                (expect -1 :to-equal
                        (nshell.presentation::completion-pager-index (nshell.presentation::input-state-completion-pager listed)))
                (assert-completion-texts-include
                    (nshell.presentation:input-state-last-candidates listed)
                  "adir/" "bdir/")
                (is-input-state (reduce-once-state listed key)
                                :buffer ""
                                :cursor-pos 0
                                :last-candidates nil)))))))))

(describe "fish-name-argument-completion"
  (it "offers the names each command takes and leaves plain files out"
    (with-test-filesystem
        (:directory-files (lambda (directory)
                            (if (search "zz-bin" (namestring directory))
                                (list "zz-tool")
                                (list "local-file")))
         :subdirectories (constantly (list "local-dir/"))
         :executable-p (lambda (entry) (search "zz-tool" (namestring entry))))
      (let ((aliases (make-hash-table :test #'equal))
            (functions (make-hash-table :test #'equal)))
        (setf (gethash "zz-alias" aliases) "echo"
              (gethash "zz-function" functions) t)
        (flet ((texts (line)
                 (completion-texts
                  (nshell.domain.completion:complete
                   nshell.domain.completion::*built-in-rule-knowledge-base*
                   line :path "/zz-bin" :filesystem *completion-test-filesystem*
                   :alias-table aliases :function-table functions)))
               (present (names texts)
                 (remove-if-not (lambda (name) (member name texts :test #'string=))
                                names)))
          (dolist (row '(("type " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("type cd " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("type -a " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("which " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("command " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("command -v " "cd" "zz-tool" "zz-alias" "zz-function" "local-dir/")
                         ("builtin " "cd")
                         ("functions " "zz-function")
                         ("functions -e " "zz-function")
                         ("function " "zz-function")
                         ("help ")
                         ("wait ")
                         ("exit ")
                         ("command ls " "local-dir/" "local-file")
                         ("builtin echo " "local-dir/" "local-file")
                         ("jobs " "local-dir/" "local-file")))
            (destructuring-bind (line &rest expected) row
              (expect (list line
                            (present '("cd" "zz-tool" "zz-alias" "zz-function"
                                       "local-dir/" "local-file")
                                     (texts line)))
                      :to-equal (list line expected))))
          (dolist (command '("type" "which" "command" "builtin" "functions" "function"
                             "help" "wait" "exit"))
            (dolist (word '("local-f" "-"))
              (let ((line (format nil "~a ~a" command word)))
                (expect (list line (present '("local-file") (texts line)))
                        :to-equal (list line nil)))))))))

  (it "keeps paths for a word with a slash and options for a word with a dash"
    (with-test-file-filesystem
        ((constantly (list "local-file"))
         (constantly (list "local-dir/")))
      (flet ((candidates (line)
               (nshell.domain.completion:complete
                nshell.domain.completion::*built-in-rule-knowledge-base*
                line :path "" :filesystem *completion-test-filesystem*)))
        (assert-completion-texts-include (candidates "type ./") "./local-file" "./local-dir/")
        (let ((options (candidates "type --")))
          (assert-completion-texts-include options "--query" "--help")
          (assert-completion-texts-exclude options "local-file" "local-dir/" "cd"))))))

(describe "completion-of-a-dash-word"
  (it "does not replace a typed option with a file that only contains its characters"
    (with-test-file-filesystem
        ((constantly (list "long-name-alpha.txt" "long-name-beta.txt"))
         (constantly nil))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-seeded-completion-knowledge-base (kb)
          (let ((nshell.presentation::*kb* kb))
            (dolist (line '("ls --al" "ls --a" "ls -na"))
              (with-repl-input-state (:buffer line :cursor-pos (length line))
                (expect (list line
                              (nshell.presentation::input-state-buffer
                               (nshell.presentation::%refresh-completion-session-state
                                nshell.presentation::*input-state*)))
                        :to-equal (list line line))))
            (expect (completion-texts
                     (nshell.domain.completion:complete
                      kb "cargo --manifest-path=alpha"
                      :path "" :filesystem *completion-test-filesystem*))
                    :to-equal (list "--manifest-path=long-name-alpha.txt"))))))))
