(in-package #:nshell/test)

;; Property: variable completion preserves generated names and their short values.
;; The fixed examples below retain the brace-form prefix and the injected description values; the 40-column truncation boundary is covered by completion-braced-variable-properties.
(describe "completion-variable-properties"
  (it "generated-variable-prefixes-complete-with-their-values"
    (check-property (:trials 50)
        ((name (gen-shell-variable-name))
         (value (gen-string :max-length 30)))
      (let* ((prefix (subseq name 0 (ceiling (length name) 2)))
             (text (concatenate 'string "$" name))
             (candidates (nshell.domain.completion:complete
                          (nshell.domain.completion:make-empty-knowledge-base)
                          (concatenate 'string "echo $" prefix)
                          :variable-names (list (cons name value))))
             (candidate (completion-candidate-by-text text candidates)))
        (and candidate
             (eq :variable (nshell.domain.completion:candidate-kind candidate))
             (equal value (nshell.domain.completion:candidate-description candidate)))))))

;; Property: generated long values replace the fixed truncation example in both syntaxes.
(describe "completion-braced-variable-properties"
  (it "generated-variable-names-and-long-values"
    (check-property (:trials 50)
        ((name (gen-shell-variable-name))
         (value (gen-string :min-length 41 :max-length 80)))
      (every (lambda (lead-in)
               (let* ((text (concatenate (quote string) lead-in name))
                      (candidates
                        (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         (concatenate (quote string) "echo " text)
                         :variable-names (list (cons name value))))
                      (candidate (completion-candidate-by-text text candidates)))
                 (and candidate
                      (let ((description (nshell.domain.completion:candidate-description candidate)))
                        (and (= 40 (length description))
                             (string= description value :end2 40))))))
             (list "$" "${")))))

;; Property: generated prefixes replace the fixed case and substring examples.
(describe "completion-candidate-prefix-properties"
  (it "generated-prefixes-match-only-at-the-start"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 1 :max-length 8))
         (suffix (gen-command-prefix :min-length 1 :max-length 8)))
      (and (nshell.domain.completion:candidate-prefix-match-p
            prefix
            (nshell.domain.completion:make-candidate (concatenate 'string prefix suffix)))
           (nshell.domain.completion:candidate-prefix-match-p
            (string-upcase prefix)
            (nshell.domain.completion:make-candidate (concatenate 'string prefix suffix)))
           (not (nshell.domain.completion:candidate-prefix-match-p
                 prefix
                 (nshell.domain.completion:make-candidate (concatenate 'string "!" prefix suffix))))))))

;; Property: a word without a dollar sign does not produce variable candidates.
(describe "completion-unmarked-variable-properties"
  (it "generated-unmarked-names-do-not-produce-variable-candidates"
    (check-property (:trials 50)
        ((name (gen-shell-variable-name)))
      (let ((candidates (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         (concatenate 'string "echo " name)
                         :variable-names (list (cons name "value")))))
        (notany (lambda (candidate)
                  (eq :variable (nshell.domain.completion:candidate-kind candidate)))
                candidates)))))

;; Property: git branch completion projects matching lister names.
(describe "completion-git-branch-properties"
  (it "generated-branches-complete-from-the-lister"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8)))
      (clear-git-dynamic-cache)
      (let* ((prefix (concatenate 'string "zz" stem))
             (branch (concatenate 'string prefix "-branch"))
             (nshell.domain.completion::*git-branch-lister*
               (lambda (directory)
                 (declare (ignore directory))
                 (list branch "unrelated"))))
        (every (lambda (command)
                 (let ((candidates
                         (nshell.domain.completion:complete
                          (nshell.domain.completion:make-empty-knowledge-base)
                          (format nil "~a ~a" command prefix) :directory "/repo")))
                   (equal (list branch) (completion-texts candidates))))
               '("git checkout" "git branch -d"))))))

;; Property: generated directory and file names replace the fixed directory-only case.
(describe "completion-directory-only-properties"
  (it "generated-directory-prefixes-exclude-files"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8)))
      (let ((directory (concatenate (quote string) stem "dir/"))
            (file (concatenate (quote string) stem "file.txt")))
        (with-test-file-filesystem
            ((lambda (dir) (declare (ignore dir)) (list (pathname file) #p"!unrelated.txt"))
             (lambda (dir) (declare (ignore dir)) (list (pathname directory))))
          (every (lambda (command)
                   (let ((candidates
                           (nshell.domain.completion:complete
                            (nshell.domain.completion:make-empty-knowledge-base)
                            (format nil "~a ~a" command stem)
                            :filesystem *completion-test-filesystem*)))
                     (and (equal (list directory) (completion-texts candidates))
                          (eq :directory (nshell.domain.completion:candidate-kind
                                          (first candidates))))))
                 (list "cd" "pushd" "popd" "rmdir")))))))

;; Property: the best matching stage suppresses weaker runtime candidates.
(describe "completion-runtime-ranking-properties"
  (it "generated-exact-case-prefix-outranks-other-stages"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((prefix (concatenate (quote string) "zz" stem))
             (best (concatenate (quote string) prefix "a"))
             (case-folded (concatenate (quote string) (string-upcase prefix) "b"))
             (substring (concatenate (quote string) "a" prefix "c"))
             (aliases (make-hash-table :test (function equal))))
        (setf (gethash best aliases) t
              (gethash case-folded aliases) t
              (gethash substring aliases) t)
        (equal (list best)
               (completion-texts
                (nshell.domain.completion:complete
                 (nshell.domain.completion:make-empty-knowledge-base)
                 prefix :alias-table aliases)))))))

;; Property: git add projects modified paths matching the argument prefix.
(progn
(defun %git-add-path-property (prefix file)
  (clear-git-dynamic-cache)
  (let* ((path (concatenate 'string prefix "/" file ".lisp"))
         (nshell.domain.completion::*git-modified-path-lister*
           (lambda (directory)
             (declare (ignore directory))
             (list path "README.md")))
         (candidates
           (nshell.domain.completion:complete
            (nshell.domain.completion:make-empty-knowledge-base)
            (format nil "git add ~a" prefix) :directory "/repo")))
    (equal (list path) (completion-texts candidates))))
(describe "completion-git-path-properties"
  ;; Regression input for the modified-path property.
  (it "git-add-completes-modified-paths-from-the-modified-path-lister-hook"
    (expect (%git-add-path-property "src" "foo") :to-be-truthy))
  (it "generated-modified-paths-complete-from-the-lister"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 1 :max-length 8))
         (file (gen-command-prefix :min-length 1 :max-length 8)))
      (%git-add-path-property prefix file)))))

;; Property: tilde completion lists beneath the injected home and keeps tilde.
(progn
(defun %tilde-display-property (prefix directory)
  (with-test-file-filesystem
      ((lambda (dir) (declare (ignore dir)) nil)
       (lambda (dir)
         (when (search "/home/user" (namestring dir))
           (list (pathname directory)))))
    (let ((candidates
            (nshell.domain.completion:complete
             (nshell.domain.completion:make-empty-knowledge-base)
             (concatenate 'string "ls ~/" prefix)
             :filesystem *completion-test-filesystem*
             :home-directory "/home/user")))
      (equal (list (concatenate 'string "~/" directory))
             (completion-texts candidates)))))
(describe "completion-home-directory-properties"
  ;; Regression input for the tilde display property.
  (it "tilde-prefix-completion-expands-against-the-injected-home-directory"
    "The mock subdirectories function only returns entries when handed a
listing directory under /home/user, so this only passes if ~/ was actually
expanded rather than listed literally."
    (expect (%tilde-display-property "Doc" "Documents/") :to-be-truthy))
  (it "generated-tilde-prefixes-preserve-display-form"
    (check-property (:trials 50)
        ((prefix (gen-shell-variable-name :min-length 1 :max-length 8)))
      (%tilde-display-property prefix (concatenate 'string prefix "uments/"))))
  ;; Replaces the PTY scenario J04 (~/ file completion).
  (it "tilde-prefix-completion-lists-files-beneath-the-injected-home"
    (with-test-file-filesystem
        ((lambda (dir)
           (when (search "/home/user/target" (namestring dir))
             (list #p"home-note.txt")))
         (constantly nil))
      (expect (list "~/target/home-note.txt") :to-equal
              (completion-texts
               (nshell.domain.completion:complete
                (nshell.domain.completion:make-empty-knowledge-base)
                "cat ~/target/home-"
                :filesystem *completion-test-filesystem*
                :home-directory "/home/user")))))))

;; Property: runtime aliases support a subsequence of the generated suffix.
(progn
(defun %alias-subsequence-property (alias)
  (let ((aliases (make-hash-table :test (function equal))))
    (setf (gethash alias aliases) t)
    (member alias
            (completion-texts
             (nshell.domain.completion:complete
              (nshell.domain.completion:make-empty-knowledge-base)
              "dply" :alias-table aliases))
            :test (function string=))))
(describe "completion-alias-subsequence-properties"
  ;; Regression input for the alias subsequence property.
  (it "runtime-alias-completion-falls-back-to-fuzzy-subsequence-match"
    (expect (%alias-subsequence-property "zz-mytool-deploy") :to-be-truthy))
  (it "generated-aliases-complete-by-subsequence"
    (check-property (:trials 50)
        ((stem (gen-string :min-length 1 :max-length 8 :characters "abcxyz")))
      (%alias-subsequence-property (concatenate 'string "zz-" stem "-deploy"))))))

;; Property: runtime completion falls back through case, substring, and subsequence matches.
(describe "completion-runtime-fallback-properties"
  (it "generated-aliases-reach-each-fallback-stage"
    (check-property (:trials 50)
        ((stem (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((prefix (concatenate (quote string) "zz" stem))
             (aliases (list (concatenate (quote string) (string-upcase prefix) "x")
                            (concatenate (quote string) "a" prefix "x")
                            (format nil "~{~a-~}" (coerce prefix (quote list))))))
        (every (lambda (alias)
                 (let ((table (make-hash-table :test (function equal))))
                   (setf (gethash alias table) t)
                   (equal (list alias)
                          (completion-texts
                           (nshell.domain.completion:complete
                            (nshell.domain.completion:make-empty-knowledge-base)
                            prefix :alias-table table)))))
               aliases)))))

(describe "completion-dynamic-tests"
  ;; Retained: two matching names exercise inclusion and descriptions together.
  (it "variable-completion-matches-dollar-prefix-and-shows-value"
    (let ((candidates (nshell.domain.completion:complete
                       (nshell.domain.completion:make-empty-knowledge-base)
                       "echo $HO"
                       :variable-names '(("HOME" . "/home/user") ("HOSTNAME" . "box")))))
      (assert-completion-texts-include candidates "$HOME" "$HOSTNAME")
      (let ((home (completion-candidate-by-text "$HOME" candidates)))
        (expect :variable :to-be (nshell.domain.completion:candidate-kind home))
        (expect "/home/user" :to-equal (nshell.domain.completion:candidate-description home)))))

  ;; Retained: the fixed partial brace prefix preserves the original example.
  (it "variable-completion-handles-the-brace-form"
    (let ((candidates (nshell.domain.completion:complete
                       (nshell.domain.completion:make-empty-knowledge-base)
                       "echo ${HO"
                       :variable-names '(("HOME" . "/home/user")))))
      (assert-completion-texts-include candidates "${HOME")))

  ;; Retained: the partial HO prefix excludes both marked and unmarked HOME.
  (it "variable-completion-does-not-fire-without-a-dollar-prefix"
    (let ((candidates (nshell.domain.completion:complete
                       (nshell.domain.completion:make-empty-knowledge-base)
                       "echo HO"
                       :variable-names '(("HOME" . "/home/user")))))
      (assert-completion-texts-exclude candidates "$HOME" "HOME")))

  ;; Retained: the missing home directory boundary is not generated.
  (it "tilde-prefix-completion-without-a-home-directory-does-not-expand"
    (with-test-file-filesystem
        ((lambda (dir) (declare (ignore dir)) nil)
         (lambda (dir)
           (when (search "/home/user" (namestring dir))
             (list #p"Documents/"))))
      (let ((candidates (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         "ls ~/Doc"
                         :filesystem *completion-test-filesystem*)))
        (expect candidates :to-be-null))))

  ;; Retained: orders its candidate list weakest-to-strongest ("digit" substring, "GitHub" case-insensitive prefix, "gitk" case-sensitive prefix), pinning that a later stage-0 match replaces the accumulated stage-2 set; the generated ranking property feeds candidates from a hash table, so it never fixes a stronger stage after weaker ones.
  (it "ranking-keeps-only-the-best-match-stage"
    (let* ((cs (nshell.domain.completion:make-candidate "gitk"))
           (ci (nshell.domain.completion:make-candidate "GitHub"))
           (substring-only (nshell.domain.completion:make-candidate "digit"))
           (ranked (nshell.domain.completion::%rank-candidates
                    "git" (list substring-only ci cs))))
      (expect (list "gitk") :to-equal (completion-texts ranked))))

  ;; Retained: the mixed-case query "Git" matched against the lowercase "github-cli" pins the case-sensitive prefix stage winning over the case-insensitive one; the generated ranking property starts from a lowercase query and upcases only its case-folded candidate, so it never pairs a mixed-case query with a lowercase case-insensitive match.
  (it "ranking-keeps-case-sensitive-prefix-ahead-of-case-insensitive-prefix"
    (let* ((cs (nshell.domain.completion:make-candidate "GitHub"))
           (ci-only (nshell.domain.completion:make-candidate "github-cli"))
           (ranked (nshell.domain.completion::%rank-candidates
                    "Git" (list ci-only cs))))
      (expect (list "GitHub") :to-equal (completion-texts ranked))))

  ;; Retained: the fixed branch pair also checks the description and directory.
  (it "git-checkout-completes-branch-names-from-the-branch-lister-hook"
    (clear-git-dynamic-cache)
    (let ((nshell.domain.completion::*git-branch-lister*
            (lambda (directory)
              (expect "/repo" :to-equal directory)
              (list "main" "feature-x" "feature-y"))))
      (let ((candidates (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         "git checkout fea"
                         :directory "/repo")))
        (expect '("feature-x" "feature-y") :to-equal (completion-texts candidates))
        (expect "branch" :to-equal
                (nshell.domain.completion:candidate-description (first candidates))))))

  ;; Retained: puts the matching branch-lister row "old-feature" behind the non-matching "main" for the "old" prefix under "git branch -d"; the generated branch property lists its matching zz-stem row first, so it never exercises a match that follows a non-matching row.
  (it "git-branch-completes-for-branch-dash-d"
    (clear-git-dynamic-cache)
    (let ((nshell.domain.completion::*git-branch-lister*
            (lambda (directory) (declare (ignore directory)) (list "main" "old-feature"))))
      (let ((candidates (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         "git branch -d old"
                         :directory "/repo")))
        (expect '("old-feature") :to-equal (completion-texts candidates)))))

  ;; Retained: pins the nil-directory guard of %git-dynamic-candidates: a bound branch lister would supply "main", yet "git checkout m" without :directory must produce no candidates; every generated git property passes :directory "/repo".
  (it "git-dynamic-candidates-do-nothing-without-a-directory"
    (clear-git-dynamic-cache)
    (let ((nshell.domain.completion::*git-branch-lister*
            (lambda (directory) (declare (ignore directory)) (list "main"))))
      (let ((candidates (nshell.domain.completion:complete
                         (nshell.domain.completion:make-empty-knowledge-base)
                         "git checkout m")))
        (expect candidates :to-be-null))))

  ;; Retained: the exact lister calls and cache timing are the observable contract.
  (it "git-branch-lister-is-cached-per-directory-within-the-ttl"
    (clear-git-dynamic-cache)
    (let ((call-count 0)
          (now 0))
      (let ((nshell.domain.completion::*git-branch-lister*
              (lambda (directory) (declare (ignore directory)) (incf call-count) (list "main")))
            (nshell.domain.completion::*git-dynamic-cache-clock-fn* (lambda () now)))
        (nshell.domain.completion:complete
         (nshell.domain.completion:make-empty-knowledge-base) "git checkout m" :directory "/repo")
        (nshell.domain.completion:complete
         (nshell.domain.completion:make-empty-knowledge-base) "git checkout m" :directory "/repo")
        (expect 1 :to-equal call-count)
        (setf now 10)
        (nshell.domain.completion:complete
         (nshell.domain.completion:make-empty-knowledge-base) "git checkout m" :directory "/repo")
        (expect 2 :to-equal call-count)))))
(describe "third-party-completion-source-tests"
  ;; Retained: literal SSH config and known-hosts syntax are format examples.
  (it "parses-literal-ssh-hosts-and-skips-patterns-and-hashed-known-hosts"
    (expect '("another-host" "config-host" "known-host" "other-host") :to-equal
            (nshell.domain.completion::%ssh-host-names-from-text
             '("Host config-host *.example !excluded"
               "Host another-host")
             '("known-host,other-host ssh-ed25519 placeholder-key"
               "|1|hashed-host ssh-ed25519 placeholder-key"
               "@revoked |1|revoked-host ssh-ed25519 placeholder-key"))))

  ;; Retained: these Makefile lines exercise distinct literal grammar forms.
  (it "parses-make-targets-without-recipes-phony-patterns-or-assignments"
    (expect '("build" "deploy" "scenario-test") :to-equal
            (nshell.domain.completion::%makefile-target-names
             (list ".PHONY: scenario-test"
               "scenario-test: dependency"
               "build deploy:"
               (concatenate 'string (string #\Tab) "@echo ignored-target:")
               "%.o: %.c"
               "SOURCE := generated"
               "# ignored: comment"))))

  ;; Retained: pins the lister argument contract and literal rows of the SSH and Make sources: the SSH lister receives the injected "scenario-home", the Make lister receives "/repo", and only the "scenario-" rows project; no generator builds those lister outputs.
  (it "completes-ssh-hosts-and-make-targets-from-their-listers"
    (let ((nshell.domain.completion::*ssh-host-lister*
            (lambda (home)
              (expect "scenario-home" :to-equal home)
              '("scenario-build-host" "other-host")))
          (nshell.domain.completion::*make-target-lister*
            (lambda (directory)
              (expect "/repo" :to-equal directory)
              '("scenario-test" "clean"))))
      (let ((ssh-candidates
              (nshell.domain.completion:complete
               (nshell.domain.completion:make-empty-knowledge-base)
               "ssh scenario-" :home-directory "scenario-home"))
            (make-candidates
              (nshell.domain.completion:complete
               (nshell.domain.completion:make-empty-knowledge-base)
               "make scenario" :directory "/repo")))
        (expect '("scenario-build-host") :to-equal (completion-texts ssh-candidates))
        (expect '("scenario-test") :to-equal (completion-texts make-candidates)))))

  ;; Retained: pins the literal +kill-signal-names+ table for the prefix "-T" (exactly -TERM, -TSTP, -TTIN, -TTOU), the :process-ids prefix filter on "kill 12", and %username-completion-candidates' "~user/" directory form; the generated properties exercise only the variable, git, alias, tilde and directory sources.
  (it "completes-kill-signals-pids-and-usernames"
    (let ((signals
            (nshell.domain.completion:complete
             (nshell.domain.completion:make-empty-knowledge-base) "kill -T"))
          (pids
            (nshell.domain.completion:complete
             (nshell.domain.completion:make-empty-knowledge-base)
             "kill 12" :process-ids '("123" "234")))
          (users
            (nshell.domain.completion::%username-completion-candidates
             "~scenario" '(("USER" . "scenario-user")))))
      (expect '("-TERM" "-TSTP" "-TTIN" "-TTOU") :to-equal
              (completion-texts signals))
      (expect '("123") :to-equal (completion-texts pids))
      (expect '("~scenario-user/") :to-equal (completion-texts users))))

  ;; Retained: pins %unwrap-completion-context for wrapper-option shapes a generator never builds: "sudo -u 1234" skips the value-taking -u so kubectl becomes the command, and "sudo gi" plus "xargs cargo" clear the argument prefix and set command-position-p t because the inner command is the current token.
  (it "unwraps-wrapper-options-before-the-completion-target"
    (dolist (case '(("env cargo bu" "cargo" "bu" ("bu") nil)
                    ("sudo -u 1234 kubectl ge" "kubectl" "ge" ("ge") nil)
                    ("sudo gi" "gi" "" nil t)
                    ("xargs cargo" "cargo" "" nil t)))
      (destructuring-bind (line command prefix words command-position-p) case
        (let* ((raw (nshell.domain.completion:completion-context-for line))
               (context (nshell.domain.completion::%unwrap-completion-context raw)))
          (expect command :to-equal
                  (nshell.domain.completion:completion-context-command context))
          (expect prefix :to-equal
                  (nshell.domain.completion:completion-context-argument-prefix context))
          (expect words :to-equal
                  (nshell.domain.completion:completion-context-argument-words context))
          (expect command-position-p :to-equal
                  (nshell.domain.completion:completion-context-command-position-p context)))))))

(describe "completion-match-stage-tests"
  ;; Retained: places all four match stages in one candidate list, including the "s-t-a-t-u-s" subsequence row, so only the exact case-sensitive "status" survives; the generated ranking property competes only stages 0 to 2.
  (it "keeps-only-the-best-match-stage"
    (let* ((candidates (list (nshell.domain.completion:make-candidate "status")
                             (nshell.domain.completion:make-candidate "Status")
                             (nshell.domain.completion:make-candidate "the status")
                             (nshell.domain.completion:make-candidate "s-t-a-t-u-s")))
           (ranked (nshell.domain.completion::%rank-candidates "st" candidates)))
      (expect (list "status") :to-equal (completion-texts ranked))))

  ;; Retained: the fixed Status case is outside the generated zz-prefixed names.
  (it "falls-back-to-case-insensitive-prefix-matches"
    (let* ((candidates (list (nshell.domain.completion:make-candidate "Status")
                             (nshell.domain.completion:make-candidate "the Status")))
           (ranked (nshell.domain.completion::%rank-candidates "st" candidates)))
      (expect (list "Status") :to-equal (completion-texts ranked))))
  ;; Retained: pins the case-insensitive prefix fallback for the uppercase query STATUS; generated ranking queries come from lowercase gen-command-prefix values, and the generated variable query repeats its name's case in the candidate, so no generated ranking case depends on this fallback.
  (it "uppercase-query-falls-back-to-case-insensitive-prefix-match"
    (let ((ranked
            (nshell.domain.completion::%rank-candidates
             "STATUS"
             (list (nshell.domain.completion:make-candidate "status")))))
      (expect (list "status") :to-equal (completion-texts ranked))))

  ;; Retained: the fixed mixed-case substring is outside the generated names.
  (it "falls-back-to-case-insensitive-substring-matches"
    (let* ((candidates (list (nshell.domain.completion:make-candidate "staTUs")
                             (nshell.domain.completion:make-candidate "t-u-s")))
           (ranked (nshell.domain.completion::%rank-candidates "tus" candidates)))
      (expect (list "staTUs") :to-equal (completion-texts ranked))))

  ;; Retained: the mixed-case subsequence is outside the generated names.
  (it "falls-back-to-case-insensitive-subsequence-matches"
    (let* ((candidates (list (nshell.domain.completion:make-candidate "s-T-s")))
           (ranked (nshell.domain.completion::%rank-candidates "STS" candidates)))
      (expect (list "s-T-s") :to-equal (completion-texts ranked)))))

(describe "completion-insertion-tests"
  ;; Retained: pins apply-completion's whole-token replacement for the subsequence token "stt", which becomes "status" in "git status" instead of being extended; the generated subsequence property only checks candidate membership and never applies a candidate to a buffer.
  (it "replaces-input-token-when-inserting-a-subsequence-match"
    (let ((candidate (nshell.domain.completion:make-candidate "status" :kind :command)))
      (expect "git status "
              :to-equal
              (nshell.presentation:apply-completion "git stt" candidate)))))

(describe "Tool-specific argument completion"
  (it "offers only logical pass names and keeps redirect targets separate"
    (let* ((visited nil)
           (fs (nshell.domain.filesystem:make-filesystem
                :directory-files (constantly nil)
                :subdirectories (constantly nil)
                :executable-p (constantly nil)
                :completion-entries
                (lambda (directory)
                  (push directory visited)
                  (loop for (name kind) in
                        (cond ((equal directory "/vault/")
                               '(("work" :directory) ("archive" :symbolic-link)
                                 ("readme" :regular-file) (".hidden.gpg" :regular-file)))
                              ((equal directory "/vault/work/")
                               '(("mail.gpg" :regular-file) ("alias.gpg" :symbolic-link)))
                              (t '(("unrelated" :regular-file))))
                        collect (nshell.domain.filesystem:make-filesystem-completion-entry
                                 :name name :kind kind))))))
      (flet ((names (input)
               (completion-texts
                (nshell.domain.completion:complete
                 nil input :filesystem fs :home-directory "/home"
                 :variable-names '(("PASSWORD_STORE_DIR" . "/vault"))))))
        (dolist (line '("pass show " "pass show -c " "pass show --clip wml" "pass edit work/"))
          (expect (names line) :to-equal '("work/mail")))
        (expect (names "pass show -c missing") :to-be-null)
        (expect (names "pass show work/mail ") :to-be-null)
        (expect (set-difference visited '("/vault/" "/vault/work/") :test #'equal) :to-be-null)
        (let ((nshell.domain.completion::*tool-name-completion-enabled* nil))
          (expect (names "pass show ") :to-be-null))
        (expect (names "pass show work/mail > ") :to-equal '("unrelated")))))
  (it "keeps a wrapper's flags until the inner command begins"
    (with-seeded-completion-knowledge-base (kb)
      (dolist (row '(("sudo -u" "-u") ("env -i" "-i") ("time -p" "-p")
                     ("sudo git sw" "switch") ("env -i git status --sho" "--short")))
        (expect (member (second row) (completion-texts-for kb (first row)) :test #'equal)
                :to-be-truthy))))
  (it "completes nested commands without mixing in local paths"
    (with-seeded-completion-knowledge-base (kb)
      (let ((*completion-test-filesystem*
              (make-test-filesystem :directory-files (constantly '("unrelated")))))
        (dolist (row '(("codex mcp " "list") ("jj workspace " "add")
                       ("gh run " "watch") ("docker compose " "up") ("aws s3 " "sync")
                       ("pass show -" "--clip") ("ollama " "run") ("ghq " "list")))
          (let ((names (completion-texts-for kb (first row))))
            (expect (member (second row) names :test #'equal) :to-be-truthy)
            (expect (member "unrelated" names :test #'equal) :to-be-null)))))))

(describe "scenario-kill-completion-tests"
  (it "completes signal names from a bare dash"
    (assert-completion-texts-include
     (nshell.domain.completion:complete
      (nshell.domain.completion:make-empty-knowledge-base) "kill -")
     "-TERM" "-KILL")))

(describe "completion-git-subcommands-and-revisions"
  (it "offers the common git subcommands, each with a description"
    (with-seeded-completion-knowledge-base (kb)
      (flet ((candidates (line)
               (nshell.domain.completion:complete kb line :path "")))
        (let ((all (candidates "git ")))
          (assert-completion-texts-include
           all "stash" "reset" "revert" "cherry-pick" "remote" "blame" "bisect" "show"
           "reflog" "apply" "grep" "mv" "config" "describe" "clean" "submodule")
          (expect (loop for candidate in all
                        for text = (nshell.domain.completion:candidate-text candidate)
                        when (and (char/= (char text 0) #\-)
                                  (string= "" (nshell.domain.completion:candidate-description
                                               candidate)))
                          collect text)
                  :to-be-null))
        (assert-completion-texts-include (candidates "git -C folder ") "stash")
        (assert-completion-texts-include (candidates "sudo git sta") "stash" "status")
        (assert-completion-texts-exclude (candidates "git stash ") "cherry-pick" "stash")
        (assert-completion-texts-exclude (candidates "git -") "stash" "cherry-pick")
        (assert-completion-texts-include
         (candidates "git --no-") "--no-pager" "--no-replace-objects"
         "--no-optional-locks" "--no-lazy-fetch" "--no-advice"))))

  (it "offers branches and modified paths to git diff, and no branch after --"
    (clear-git-dynamic-cache)
    (let ((nshell.domain.completion::*git-branch-lister*
            (lambda (directory) (declare (ignore directory)) (list "main")))
          (nshell.domain.completion::*git-modified-path-lister*
            (lambda (directory) (declare (ignore directory)) (list "changed.txt"))))
      (flet ((candidates (line)
               (nshell.domain.completion:complete
                (nshell.domain.completion:make-empty-knowledge-base)
                line :directory "/repo")))
        (assert-completion-texts-include (candidates "git diff ") "main" "changed.txt")
        (assert-completion-texts-include (candidates "git diff --cached ma") "main")
        (assert-completion-texts-exclude (candidates "git diff -- ") "main")
        (assert-completion-texts-exclude (candidates "git add ") "main"))
      (clear-git-dynamic-cache))))

(describe "completion-git-diff-revisions"
  (labels ((git-runner (log-output log-status)
             (lambda (directory arguments)
               (declare (ignore directory))
               (cond ((string= (first arguments) "log") (values log-output log-status))
                     ((string= (first arguments) "for-each-ref")
                      (values (format nil "main~%") 0))
                     (t (values "" 0))))))
    (it "offers HEAD and recent commits to git diff after the branches, as fish does"
      (clear-git-dynamic-cache)
      (with-seeded-completion-knowledge-base (kb)
        (let ((nshell.infrastructure.acl::*git-runner*
                (git-runner (format nil "9f8e7d6~Csecond ~Ccommit  ~%1a2b3c4~Cfirst commit~%"
                                    #\Tab #\Esc #\Tab)
                            0)))
          (flet ((candidates (line)
                   (nshell.domain.completion:complete kb line :path "" :directory "/repo")))
            (expect (loop for candidate in (candidates "git diff ")
                          for text = (nshell.domain.completion:candidate-text candidate)
                          when (member text '("main" "HEAD" "9f8e7d6" "1a2b3c4") :test #'string=)
                            collect (list text (nshell.domain.completion:candidate-description
                                                candidate)))
                    :to-equal (list '("main" "branch") '("HEAD" "head")
                                    (list "9f8e7d6" (format nil "second ~Ccommit" (code-char #x241b)))
                                    '("1a2b3c4" "first commit")))
            (assert-completion-texts-include (candidates "git diff --cached HE") "HEAD")
            (assert-completion-texts-include (candidates "git diff 1a") "1a2b3c4")
            (assert-completion-texts-exclude (candidates "git diff -- ") "HEAD" "9f8e7d6")
            (assert-completion-texts-exclude (candidates "git log ") "HEAD" "9f8e7d6")
            (assert-completion-texts-exclude (candidates "git add ") "HEAD" "9f8e7d6")))
        (clear-git-dynamic-cache)))

    (it "reads no commits for the suggestion shown while typing"
      (clear-git-dynamic-cache)
      (with-seeded-completion-knowledge-base (kb)
        (let* ((calls '())
               (nshell.infrastructure.acl::*git-runner*
                 (lambda (directory arguments)
                   (declare (ignore directory))
                   (push (first arguments) calls)
                   (cond ((string= (first arguments) "log")
                          (values (format nil "d1a2b3c~Cone~%1f00aaa~Ctwo~%" #\Tab #\Tab) 0))
                         ((string= (first arguments) "for-each-ref")
                          (values (format nil "dev~%main~%") 0))
                         (t (values "" 0))))))
          (flet ((suggestion (line)
                   (nshell.presentation::completion-suggestion
                    kb line (nshell.domain.parsing:scan-input line)
                    :path ""
                    :filesystem (%wildcard-test-filesystem '(("./")))
                    :directory "/repo")))
            (suggestion "git diff ")
            (expect (find "log" calls :test #'string=) :to-be-falsy)
            (expect (list "ev" nil nil)
                    :to-equal (mapcar #'suggestion
                                      '("git diff d" "git diff 1" "git diff h")))
            (expect (find "log" calls :test #'string=) :to-be-falsy)
            (assert-completion-texts-include
             (nshell.domain.completion:complete kb "git diff " :path "" :directory "/repo")
             "HEAD" "d1a2b3c" "1f00aaa")))
        (clear-git-dynamic-cache)))

    (it "offers no HEAD outside a repository"
      (clear-git-dynamic-cache)
      (with-seeded-completion-knowledge-base (kb)
        (let ((nshell.infrastructure.acl::*git-runner* (git-runner "" 128)))
          (assert-completion-texts-exclude
           (nshell.domain.completion:complete kb "git diff " :path "" :directory "/repo")
           "HEAD"))
        (clear-git-dynamic-cache))))

  (it "shows each subcommand's description in the list Tab opens after git"
    (with-repl-test-state
      (nshell.presentation::seed-repl-completion-knowledge-base nshell.presentation::*kb*)
      (let ((nshell.presentation::*repl-filesystem*
              (%wildcard-test-filesystem '(("./"))))
            (nshell.presentation::*input-state*
              (input-state :buffer "git che" :cursor-pos 7 :mode :insert)))
        (funcall (nshell.presentation::%process-complete-output-event))
        (let ((output (capture-standard-output
                        (funcall (nshell.presentation::%process-complete-output-event)))))
          (expect (search "find commits not yet upstream" output) :to-be-truthy)
          (expect (search "apply existing commits" output) :to-be-truthy)
          (expect (search "switch branches or restore paths" output) :to-be-truthy))))))

(describe "completion-git-subcommand-suggestions"
  (it "suggests no git subcommand from completions, as fish does not"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) nil)
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (dolist (line '("git che" "git co" "git sta" "git st" "git a" "git b"
                        "git m" "git l" "git cl" "git checko" "sudo git st"
                        "git -C folder st" "git --n" "git --no-p" "git --vers"
                        "git --no-r"))
          (expect (list line
                        (nshell.presentation:compute-suggestion
                         (history-kit:make-history) line
                         :knowledge-base kb :path ""
                         :filesystem *completion-test-filesystem*))
                  :to-equal (list line nil))))))

  (it "still suggests a git subcommand from history"
    (with-history (history "git status")
      (with-seeded-completion-knowledge-base (kb)
        (expect "atus" :to-equal
                (nshell.presentation:compute-suggestion
                 history "git st" :knowledge-base kb :path ""))))))
