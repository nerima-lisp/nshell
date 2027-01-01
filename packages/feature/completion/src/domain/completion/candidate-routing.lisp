(in-package #:nshell.domain.completion)

;;; DYNAMIC-SOURCES.LISP loads after this file (see nshell.asd), so its
;;; functions are forward-declared here rather than called blind -- the same
;;; pattern SEARCH-HISTORY.LISP uses for a later-loaded file's functions.
(declaim (ftype function %variable-completion-word-prefix
                %variable-completion-candidates
                %tool-name-candidates
                %git-branch-argument-position-p
                %git-described-subcommands
                %git-dynamic-candidates
                %ssh-host-candidates
                %make-target-candidates
                %kill-dynamic-candidates
                %username-completion-candidates
                %unwrap-completion-context))



(defun %knowledge-base-command-candidates (kb path command filesystem)
  (%merge-candidates
    (knowledge-base-command-candidates kb command)
    (%command-candidates-from-path path command filesystem)
    (builtin-command-candidates command)))

(defun %filesystem-option-value-candidates (kind prefix filesystem home-directory)
  (let* ((attached (%parse-attached-option-value-prefix prefix))
         (value-prefix (if attached (%attached-option-value-prefix-value-prefix attached) prefix))
         (candidates (filesystem-candidates-for-value-kind kind value-prefix filesystem
                                                          :home-directory home-directory)))
    (if attached
        (mapcar (lambda (candidate)
                  (make-candidate
                   (%attached-option-value-candidate-text
                    (%attached-option-value-prefix-option attached) (candidate-text candidate))
                   :kind (candidate-kind candidate) :description (candidate-description candidate)
                   :score (candidate-score candidate)))
                candidates)
        candidates)))

(defun %knowledge-base-argument-candidates
    (kb command arg-prefix argument-words filesystem &key home-directory)
  (or
   (let ((kind (knowledge-base-option-value-kind kb command argument-words arg-prefix)))
     (when kind
       (%filesystem-option-value-candidates kind arg-prefix filesystem home-directory)))
   (knowledge-base-argument-candidates kb command arg-prefix :argument-words argument-words)))

(defun %completion-query-command-position-p (query)
  (completion-context-command-position-p (completion-query-context query)))

(defun %completion-query-argument-position-p (query)
  (not (%completion-query-command-position-p query)))

(defun %completion-query-redirection-target-p (query)
  (completion-context-redirection-target-p (completion-query-context query)))

(defun %runtime-name-candidates (table prefix description)
  (let ((candidates nil))
    (when (hash-table-p table)
      (maphash
       (lambda (name definition)
         (declare (ignore definition))
         (when (and (stringp name) (%candidate-match-stage prefix name))
           (push (make-candidate name :kind :command :description description) candidates)))
       table))
    (sort candidates (function string<) :key (function candidate-text))))

(defun %runtime-command-candidates (alias-table function-table prefix)
  (%merge-candidates
   (%runtime-name-candidates alias-table prefix "alias")
   (%runtime-name-candidates function-table prefix "function")))

(defun %query-candidates (query command-candidates-fn argument-candidates-fn)
  (if (%completion-query-command-position-p query)
      (%merge-candidates (funcall command-candidates-fn)
                         (completion-query-filesystem-candidates query))
      (funcall argument-candidates-fn)))

(defparameter +value-taking-options+
  '((("git") "-C" "-c" "-b" "-B" "--git-dir" "--work-tree" "--namespace")
    (("make" "gmake") "-f" "--file" "--makefile" "-C" "--directory" "-I" "--include-dir"
     "-o" "--old-file" "-W" "--what-if")
    (("ssh") "-b" "-c" "-D" "-E" "-e" "-F" "-I" "-i" "-J" "-L" "-l" "-m" "-O" "-o" "-p"
     "-Q" "-R" "-S" "-W" "-w"))
  "Per command, the options whose value is the following word.")

(defparameter +name-argument-commands+
  '("kill" "export" "unset" "unalias" "fg" "bg" "disown" "theme" "prompt")
  "Commands none of whose arguments is a path.")

(defparameter +name-first-argument-commands+ '("ssh" "history" "string")
  "Commands whose first positional argument is not a path.")

(defparameter +argument-name-kinds+
  '(("type" . :command) ("which" . :command) ("command" . :command)
    ("builtin" . :builtin)
    ("functions" . :function) ("function" . :function)
    ("help" . :none) ("wait" . :none) ("exit" . :none))
  "Commands whose arguments are names, with the kind of name to offer.")

(defparameter +name-then-arguments-commands+ '("command" "builtin")
  "Commands that take one name, followed by the arguments of what it names.")

(defparameter +subcommand-only-commands+
  '("git" "jj" "nix" "docker" "kubectl" "cargo" "gh" "go" "npm" "pip" "ai"
    "pnpm" "yarn" "bun" "aws" "gcloud" "ghq" "tmux" "ollama" "codex" "claude"
    "ccusage" "opencode" "terraform" "brew" "deno" "wrangler" "devenv" "uv"
    "launchctl" "buf" "composer" "orb" "paredit" "aitools" "zoxide" "direnv"
    "tailscale" "aerospace" "rustup" "supabase" "sqlx" "ngrok" "swift"
    "darwin-rebuild" "nixos-rebuild" "home-manager" "systemctl" "helm" "podman"
    "gbrain" "cachix" "tofu" "pipx" "pip3" "gem" "bundle"
    "rails" "poetry" "pyenv" "corepack" "docker-compose" "ast-grep" "kitten")
  "Commands whose subcommand slot takes no path, including nested subcommands.")

(defun %option-awaits-value-p (word value-options)
  "True when WORD is a value option, alone or closing a group of short options."
  (flet ((takes-value-p (character)
           (member (format nil "-~c" character) value-options :test #'string=)))
    (or (and (member word value-options :test #'string=) t)
        (and (> (length word) 2)
             (char= (char word 0) #\-)
             (char/= (char word 1) #\-)
             (eql (position-if #'takes-value-p word :start 1)
                  (1- (length word)))))))

(defun %scan-argument-words (command words)
  "Return the positional words of WORDS and whether an option still awaits its value."
  (let ((value-options (rest (assoc command +value-taking-options+
                                    :test (lambda (name names)
                                            (member name names :test #'string=)))))
        (positionals nil)
        (value-expected-p nil))
    (dolist (word words (values (nreverse positionals) value-expected-p))
      (cond
        (value-expected-p (setf value-expected-p nil))
        ((%option-awaits-value-p word value-options) (setf value-expected-p t))
        ((not (%starts-with-p "-" word)) (push word positionals))))))

(defun %subcommand-position-p (kb command words prefix positionals)
  (and (typep kb 'rule-knowledge-base)
       (member command +subcommand-only-commands+ :test #'string=)
       (let ((resolved (%resolved-kb-command kb command words prefix)))
         (and (kb-command-subcommands kb resolved)
              (null (nthcdr (count #\Space resolved) positionals))))))

(defun %name-argument-position-p (kb query)
  "True when the word being completed names something only a command-specific source knows."
  (let* ((command (completion-query-command query))
         (prefix (completion-query-arg-prefix query))
         (all-words (completion-query-argument-words query))
         (words (%argument-words-without-value-prefix all-words prefix)))
    (multiple-value-bind (positionals value-expected-p)
        (%scan-argument-words command words)
      (cond
        (value-expected-p nil)
        ((member command +name-argument-commands+ :test #'string=) t)
        ((member command +name-first-argument-commands+ :test #'string=)
         (null positionals))
        ((string= command "set")
         (or (null positionals)
             (member (first (last words)) '("-o" "+o") :test #'equal)))
        ((member command '("make" "gmake") :test #'string=)
         (not (position #\= prefix)))
        ((and (string= command "git")
              (%git-branch-argument-position-p words)
              (not (and (equal (first words) "checkout") (rest positionals))))
         t)
        (t (%subcommand-position-p kb command all-words prefix positionals))))))

(defun %argument-name-kind (query)
  "The kind of name the word being completed takes, or NIL where paths are allowed."
  (let* ((command (completion-query-command query))
         (prefix (completion-query-arg-prefix query))
         (entry (assoc command +argument-name-kinds+ :test #'string=)))
    (when (and entry
               (not (%command-prefix-has-directory-p prefix))
               (not (and (member command +name-then-arguments-commands+ :test #'string=)
                         (%scan-argument-words
                          command
                          (%argument-words-without-value-prefix
                           (completion-query-argument-words query) prefix)))))
      (cdr entry))))

(defun %candidates-of-name-kind (kind query path alias-table function-table)
  "The names of KIND for the word being completed. Command names come with
directories, as in fish."
  (let ((prefix (completion-query-arg-prefix query)))
    (unless (%starts-with-p "-" prefix)
      (ecase kind
        (:command
         (%merge-candidates
          (%runtime-command-candidates alias-table function-table prefix)
          (%command-candidates-from-path path prefix (completion-query-filesystem query))
          (builtin-command-candidates prefix)
          (remove-if-not (lambda (candidate) (eq (candidate-kind candidate) :directory))
                         (completion-query-filesystem-candidates query))))
        (:builtin (builtin-command-candidates prefix))
        (:function (%runtime-name-candidates function-table prefix "function"))
        (:none nil)))))

(defun %merge-filesystem-argument-candidates (kb query filesystem-candidates candidates)
  "A name position takes files only for an explicit path, or for a typed word no name matches."
  (let ((prefix (completion-query-arg-prefix query)))
    (cond
      ((and (%name-argument-position-p kb query)
            (or (string= prefix "")
                (and (not (find-if #'%path-separator-p prefix))
                     (some (lambda (candidate)
                             (%starts-with-p prefix (candidate-text candidate)))
                           candidates))))
       candidates)
      (filesystem-candidates
       (let ((others (remove "" candidates :key #'candidate-text :test #'string=)))
         (if others
             (%merge-candidates filesystem-candidates others)
             (%merge-distinct-candidates filesystem-candidates))))
      (t candidates))))

(defun %specific-kb-option-value-p (kb command words prefix)
  (let* ((resolved (%resolved-kb-command kb command words prefix))
         (attached (%parse-attached-option-value-prefix prefix))
         (separate (%parse-separate-option-value-prefix words prefix))
         (option (if attached (%attached-option-value-prefix-option attached)
                     (and separate (%separate-option-value-prefix-option separate)))))
    (and option
         (or (%kb-option-value-kind-for-option kb resolved option)
             (%kb-option-values kb resolved option)))))

(defun %knowledge-base-candidates (kb query path &key home-directory)
  (let ((command (completion-query-command query))
        (arg-prefix (completion-query-arg-prefix query))
        (filesystem (completion-query-filesystem query)))
    (if (and (%completion-query-argument-position-p query)
             (%specific-kb-option-value-p kb command (completion-query-argument-words query) arg-prefix))
        (%knowledge-base-argument-candidates kb command arg-prefix
                                             (completion-query-argument-words query)
                                             filesystem :home-directory home-directory)
        (%query-candidates query
      (lambda () (%knowledge-base-command-candidates kb path command filesystem))
      (lambda () (%knowledge-base-argument-candidates kb command arg-prefix
                                                       (completion-query-argument-words query)
                                                       filesystem
                                                       :home-directory home-directory))))))

(defun %rule-knowledge-base-candidates (kb query &key home-directory)
  (let ((command (completion-query-command query))
        (prefix (completion-query-arg-prefix query))
        (words (completion-query-argument-words query)))
    (if (and (%completion-query-argument-position-p query)
             (%specific-kb-option-value-p kb command words prefix))
        (let ((kind (knowledge-base-option-value-kind kb command words prefix))
              (resolved (%resolved-kb-command kb command words prefix)))
          (if kind
              (%filesystem-option-value-candidates kind prefix (completion-query-filesystem query)
                                                   home-directory)
              (or (%attached-kb-option-value-candidates kb resolved prefix)
                  (%separate-kb-option-value-candidates
                   kb resolved (%parse-separate-option-value-prefix words prefix)))))
        (labels ((rule-candidates () (%rule-complete-query kb query)))
          (%query-candidates query #'rule-candidates #'rule-candidates)))))

(defun %fallback-candidates (query path)
  (%query-candidates query
    (lambda () (%command-candidates-from-path path (completion-query-command query)
                                               (completion-query-filesystem query)))
    (lambda () nil)))

(defun %redirection-target-candidates (query)
  (completion-query-filesystem-candidates query))

(defun %completion-ranking-prefix (query)
  (if (%completion-query-command-position-p query) (completion-query-command query)
      (completion-query-arg-prefix query)))

(defun %completion-candidates
    (kb query path alias-table function-table &key variable-names directory home-directory process-ids)
  (let ((active-word (%completion-ranking-prefix query)))
    (if (%variable-completion-word-prefix active-word)
        (%variable-completion-candidates active-word variable-names
                                         :filesystem (completion-query-filesystem query)
                                         :directory directory)
        (let* ((redirection-p (%completion-query-redirection-target-p query))
               (command-position-p (%completion-query-command-position-p query))
               (command (completion-query-command query))
               (arg-prefix (completion-query-arg-prefix query))
               (candidates (cond
                             (redirection-p (%redirection-target-candidates query))
                             (t (typecase kb
                                  (knowledge-base (%knowledge-base-candidates
                                                    kb query path :home-directory home-directory))
                                  (rule-knowledge-base (%rule-knowledge-base-candidates kb query :home-directory home-directory))
                                  (t (%fallback-candidates query path)))))))
          (cond
            (redirection-p candidates)
            ((%tool-name-source (completion-query-context query))
             (%tool-name-candidates query variable-names home-directory directory))
            (command-position-p
             (%merge-candidates candidates
                                (%runtime-command-candidates alias-table function-table command)))
            ((and (typep kb 'rule-knowledge-base)
                  (%specific-kb-option-value-p kb command (completion-query-argument-words query) arg-prefix))
             candidates)
            (t
             (let ((name-kind (%argument-name-kind query))
                   (candidates
                     (%merge-candidates
                      candidates
                      (%git-described-subcommands command
                                                  (completion-query-argument-words query)
                                                  arg-prefix candidates)
                      (%git-dynamic-candidates command
                                               (completion-query-argument-words query)
                                               arg-prefix directory)
                      (%ssh-host-candidates command arg-prefix home-directory)
                      (%make-target-candidates command arg-prefix directory)
                      (%kill-dynamic-candidates command arg-prefix process-ids)
                      (%username-completion-candidates active-word variable-names))))
               (if name-kind
                   (%merge-candidates candidates
                                      (%candidates-of-name-kind name-kind query path
                                                                alias-table function-table))
                   (%merge-filesystem-argument-candidates
                    kb query (completion-query-filesystem-candidates query)
                    candidates)))))))))
