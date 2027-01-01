(in-package #:nshell.domain.completion)

;;; Variable completion: a token starting with $ or ${ completes from the
;;; live shell environment instead of the command/argument knowledge base.

(defun %variable-completion-word-prefix (word)
  "Return the lead-in string (\"$\" or \"${\") when WORD denotes a variable completion token, or NIL otherwise. Candidate TEXT keeps this lead-in because APPLY-COMPLETION replaces the whole shell token verbatim."
  (unless (position #\/ word)
    (cond
      ((and (<= 2 (length word)) (char= (char word 0) #\$) (char= (char word 1) #\{))
       (subseq word 0 2))
      ((and (<= 1 (length word)) (char= (char word 0) #\$))
       (subseq word 0 1)))))

(defun %truncate-variable-value (value &optional (limit 40))
  (if (> (length value) limit)
      (subseq value 0 limit)
      value))

(defun %variable-directory-p (value filesystem directory)
  (and filesystem
       (plusp (length value))
       (funcall (nshell.domain.filesystem:filesystem-directory-p filesystem)
                (if (or (char= (char value 0) #\/) (null directory))
                    value
                    (format nil "~A/~A"
                            (string-right-trim "/" (if (pathnamep directory)
                                                       (namestring directory)
                                                       directory))
                            value)))))

(defun %variable-candidate (lead-in name value filesystem directory)
  (make-candidate (concatenate 'string lead-in name)
                  :kind :variable
                  :description (%truncate-variable-value (or value ""))
                  :directory-p (%variable-directory-p (or value "") filesystem directory)))

(defun %variable-completion-candidates (word variable-names &key filesystem directory)
  "Return :VARIABLE candidates for WORD (a token starting with $ or ${)
against VARIABLE-NAMES, an alist of (NAME . VALUE) shell bindings. A value that
FILESYSTEM reports as a directory, relative to DIRECTORY, marks the candidate."
  (let ((lead-in (%variable-completion-word-prefix word)))
    (when lead-in
      (let ((name-prefix (subseq word (length lead-in))))
        (sort
         (loop for entry in variable-names
               for name = (car entry)
               for value = (cdr entry)
               when (and (stringp name)
                         (%candidate-match-stage name-prefix name))
                 collect (%variable-candidate lead-in name value filesystem directory))
         (function string<)
         :key (function candidate-text))))))

;;; git-aware dynamic completion: local branch names for checkout/switch/
;;; merge/rebase/branch -d, and modified paths for add/restore/diff. The
;;; domain performs no process I/O -- *GIT-BRANCH-LISTER* and
;;; *GIT-MODIFIED-PATH-LISTER* are hooks the composition root
;;; (packages/feature/repl/src/presentation/repl-completion-seed.lisp) installs with the real git
;;; runner, mirroring NSHELL.DOMAIN.PROMPTING:*GIT-STATUS-RESOLVER*.

(defvar *git-branch-lister* nil
  "NIL, or a function of one argument (a directory) returning a list of
local git branch name strings for that directory.")

(defvar *git-modified-path-lister* nil
  "NIL, or a function of one argument (a directory) returning a list of
modified or staged path strings for that directory.")

(defvar *git-revision-lister* nil
  "NIL, or a function of one argument (a directory) returning (HASH . SUBJECT)
pairs for its recent commits, newest first, or NIL outside a repository.")

(defparameter *git-dynamic-cache-ttl-seconds* 5
  "Seconds a cached git branch or modified-path listing stays valid, so
pressing Tab repeatedly does not fork a git subprocess per keystroke.")

(defparameter *git-dynamic-cache-clock-fn* (function get-universal-time)
  "Function of no arguments returning the current time; tests rebind it for
a deterministic clock.")

(defvar *git-dynamic-cache* (make-hash-table :test #'equal :synchronized t)
  "Directory- and kind-keyed cache of git dynamic completion listings.
Synchronized because Tab completion and the autosuggestion worker share it.")

(defun %git-dynamic-cache-key (kind directory)
  (list kind (princ-to-string directory)))

(defun %git-dynamic-cached-listing (lister kind directory)
  (when (functionp lister)
    (let* ((key (%git-dynamic-cache-key kind directory))
           (now (funcall *git-dynamic-cache-clock-fn*))
           (entry (gethash key *git-dynamic-cache*)))
      (if (and entry (< (- now (car entry)) *git-dynamic-cache-ttl-seconds*))
          (cdr entry)
          (let ((listing (or (ignore-errors (funcall lister directory)) nil)))
            (setf (gethash key *git-dynamic-cache*) (cons now listing))
            listing)))))

(defun %git-branches-for-directory (directory)
  (%git-dynamic-cached-listing *git-branch-lister* :branches directory))

(defun %git-modified-paths-for-directory (directory)
  (%git-dynamic-cached-listing *git-modified-path-lister* :modified-paths directory))

(defun %git-revisions-for-directory (directory)
  (%git-dynamic-cached-listing *git-revision-lister* :revisions directory))

(defparameter +git-branch-argument-subcommands+ '("checkout" "switch" "merge" "rebase")
  "git subcommands whose first argument is a branch name.")

(defparameter +git-path-argument-subcommands+ '("add" "restore" "diff")
  "git subcommands whose arguments are working-tree paths.")

(defun %git-branch-argument-position-p (argument-words)
  (let ((subcommand (first argument-words)))
    (and (not (member "--" argument-words :test #'string=))
         (or (member subcommand +git-branch-argument-subcommands+ :test #'string=)
             (and (equal subcommand "branch")
                  (member "-d" argument-words :test #'string=))))))

(defun %git-path-argument-position-p (argument-words)
  (member (first argument-words) +git-path-argument-subcommands+ :test #'string=))

(defun %git-diff-revision-position-p (argument-words)
  (and (equal (first argument-words) "diff")
       (not (member "--" argument-words :test #'string=))))

(defun %git-branch-candidate (name)
  (make-candidate name :kind :command :description "branch"))

(defun %git-modified-path-candidate (path)
  (make-candidate path :kind :file :description "modified"))

(defun %git-modified-path-candidates (prefix directory)
  (loop for path in (%git-modified-paths-for-directory directory)
        when (and (stringp path) (%candidate-match-stage prefix path))
          collect (%git-modified-path-candidate path)))

(defun %git-branch-candidates (prefix directory)
  (loop for name in (%git-branches-for-directory directory)
        when (and (stringp name) (%candidate-match-stage prefix name))
          collect (%git-branch-candidate name)))

(defun %git-revision-candidates (prefix directory)
  "HEAD and the recent commits, ranked after the files and branches in that order."
  (let ((revisions (%git-revisions-for-directory directory)))
    (when revisions
      (loop for (name . description) in (cons '("HEAD" . "head") revisions)
            for rank downfrom -1
            when (%candidate-match-stage prefix name)
              collect (make-candidate name :kind :command
                                           :score rank
                                           :description description)))))

(defun %git-subcommand-position-p (argument-words prefix)
  (multiple-value-bind (positionals value-expected-p)
      (%scan-argument-words
       "git" (%argument-words-without-value-prefix argument-words prefix))
    (not (or positionals value-expected-p))))

(defun completion-git-subcommand-word-p (partial-input)
  "True where the last word of PARTIAL-INPUT names git's subcommand, or an
option before it."
  (let* ((context (%unwrap-completion-context (completion-context-for partial-input)))
         (prefix (completion-context-argument-prefix context)))
    (and (not (completion-context-command-position-p context))
         (not (completion-context-redirection-target-p context))
         (string= (completion-context-command context) "git")
         (not (find #\/ prefix))
         (%git-subcommand-position-p (completion-context-argument-words context)
                                     prefix))))

(defun %git-described-subcommands (command argument-words prefix candidates)
  "The CANDIDATES that name a catalogued git subcommand, with its description.
The knowledge base holds those names without one."
  (when (and (string= command "git")
             (%git-subcommand-position-p argument-words prefix))
    (loop with subcommands = (%catalog-command-entry-subcommands
                              (find "git" +external-command-catalog+
                                    :key #'%catalog-command-entry-command
                                    :test #'string=))
          for candidate in candidates
          for subcommand = (find (candidate-text candidate) subcommands
                                 :key #'%catalog-subcommand-name
                                 :test #'string=)
          when subcommand
            collect (make-candidate
                     (candidate-text candidate)
                     :kind (candidate-kind candidate)
                     :score (candidate-score candidate)
                     :description (%catalog-subcommand-description subcommand)))))

(defun %git-dynamic-candidates (command argument-words prefix directory)
  (when (and directory (string= command "git"))
    (cond
      ((%git-branch-argument-position-p argument-words)
       (nconc
        (%git-branch-candidates prefix directory)
        (when (equal (first argument-words) "checkout")
          (%git-modified-path-candidates prefix directory))))
      ((%git-path-argument-position-p argument-words)
       (nconc
        (when (%git-diff-revision-position-p argument-words)
          (%git-branch-candidates prefix directory))
        (%git-modified-path-candidates prefix directory)
        (when (%git-diff-revision-position-p argument-words)
          (%git-revision-candidates prefix directory)))))))

;;; Pure text parsing for the git plumbing output the composition root feeds
;;; into *GIT-BRANCH-LISTER* / *GIT-MODIFIED-PATH-LISTER*. Kept here, rather
;;; than in the presentation seed, so it is testable without process I/O.

(defun %git-output-lines (output)
  "Split OUTPUT into non-blank lines, trimming a trailing carriage return."
  (let ((lines nil) (start 0) (length (length (or output ""))))
    (loop
      (let ((newline (position #\Newline output :start start)))
        (push (string-right-trim '(#\Return) (subseq output start (or newline length))) lines)
        (if newline
            (setf start (1+ newline))
            (return))))
    (remove-if (lambda (line) (zerop (length line))) (nreverse lines))))

(defun %git-revision-lines (output)
  "(HASH . SUBJECT) for each tab-separated line of OUTPUT."
  (loop for line in (%git-output-lines output)
        for tab = (position #\Tab line)
        when tab
          collect (cons (subseq line 0 tab)
                        (string-right-trim " " (subseq line (1+ tab))))))

(defun %git-porcelain-status-path (line)
  "Return the path named by one `git status --porcelain` LINE, following a
rename's arrow to its destination path."
  (when (> (length line) 3)
    (let* ((rest (subseq line 3))
           (arrow (search " -> " rest)))
      (if arrow (subseq rest (+ arrow 4)) rest))))

(defun %git-porcelain-status-paths (output)
  (remove-if #'null (mapcar (function %git-porcelain-status-path) (%git-output-lines output))))

(defvar *tool-name-completion-enabled* t)

(defun %tool-name-roots (source variables home)
  (flet ((under-home (suffix)
           (when (and (stringp home) (plusp (length home)))
             (concatenate 'string (%ensure-directory-candidate-suffix home) suffix)))
         (setting (name)
           (let ((value (cdr (assoc name variables :test #'string=))))
             (and (stringp value) (plusp (length value)) value))))
    (case source
      (:pass (list (or (setting "PASSWORD_STORE_DIR") (under-home ".password-store"))))
      (:repo (list (or (setting "GHQ_ROOT") (under-home "ghq"))))
      (:app (list "/Applications" "/System/Applications" "/System/Applications/Utilities"
                  (under-home "Applications")))
      (:model
       (let ((models (or (setting "OLLAMA_MODELS") (under-home ".ollama/models"))))
         (when models
           (list (concatenate 'string (%ensure-directory-candidate-suffix models)
                              "manifests/registry.ollama.ai/library"))))))))

(defvar *project-target-lister* nil)

(defun %tool-name-candidates (query variables home directory)
  (let* ((source (%tool-name-source (completion-query-context query)))
         (prefix (completion-query-arg-prefix query))
         (fs (completion-query-filesystem query))
         (entries (and (nshell.domain.filesystem:filesystem-p fs)
                       (nshell.domain.filesystem:filesystem-completion-entries fs)))
         (directories 256)
         (remaining 8192)
         (result nil))
    (labels ((offer (name description)
               (when (and (plusp (length name)) (not (find (char name 0) "-~"))
                          (%candidate-match-stage prefix name))
                 (push (make-candidate name :kind :option :description description) result)))
             (ordered-entries (root relative)
               (let ((items (%safe-file-completion-list
                             entries (concatenate 'string root relative))))
                 (if (or (string= prefix "") (not (member source '(:pass :repo))))
                     items
                     (loop for entry in items repeat remaining
                           for name = (nshell.domain.filesystem:filesystem-completion-entry-name entry)
                           for path = (concatenate 'string relative name)
                           if (or (%starts-with-p path prefix) (%starts-with-p prefix path))
                             collect entry into direct
                           else collect entry into others
                           finally (return (nconc direct others))))))
             (visit (root relative depth)
               (when (and root (plusp directories) (plusp remaining))
                 (decf directories)
                 (dolist (entry (ordered-entries root relative))
                   (when (minusp (decf remaining)) (return))
                   (let* ((name (nshell.domain.filesystem:filesystem-completion-entry-name entry))
                          (kind (nshell.domain.filesystem:filesystem-completion-entry-kind entry))
                          (dir (eq kind :directory)))
                     (when (and (plusp (length name)) (char/= (char name 0) #\.)
                                (not (find #\/ name)) (every #'graphic-char-p name))
                       (let ((path (concatenate 'string relative name)))
                         (case source
                           (:pass
                            (cond ((and dir (< depth 16))
                                   (visit root (concatenate 'string path "/") (1+ depth)))
                                  ((and (eq kind :regular-file) (uiop:string-suffix-p name ".gpg"))
                                   (offer (subseq path 0 (- (length path) 4)) "pass"))))
                           (:repo
                            (when dir
                              (cond ((uiop:string-suffix-p name ".git")
                                     (offer (subseq path 0 (- (length path) 4)) "ghq"))
                                    ((= depth 2) (offer path "ghq"))
                                    (t (visit root (concatenate 'string path "/") (1+ depth))))))
                           (:app
                            (when (and (member kind '(:directory :symbolic-link))
                                       (uiop:string-suffix-p name ".app"))
                              (offer (subseq name 0 (- (length name) 4)) "application")))
                           (:model
                            (cond ((and dir (zerop depth))
                                   (visit root (concatenate 'string path "/") 1))
                                  ((and (= depth 1) (member kind '(:regular-file :symbolic-link)))
                                   (offer (concatenate 'string (string-right-trim "/" relative)
                                                       ":" name) "Ollama"))))))))))))
      (when (and *tool-name-completion-enabled* (member source '(:recipe :script))
                 directory (functionp *project-target-lister*))
        (dolist (name (ignore-errors (funcall *project-target-lister* directory source)))
          (offer name (if (eq source :recipe) "recipe" "script"))))
      (when (and *tool-name-completion-enabled* entries)
        (dolist (root (%tool-name-roots source variables home))
          (when root (visit (%ensure-directory-candidate-suffix root) "" 0))))
      (%merge-candidates result))))
(progn
  (defvar *ssh-host-lister* nil)
  (defvar *make-target-lister* nil)
  (defvar *username-lister* nil)

  (defparameter +kill-signal-names+
    '("-HUP" "-INT" "-QUIT" "-KILL" "-TERM" "-USR1" "-USR2"
      "-STOP" "-CONT" "-TSTP" "-TTIN" "-TTOU"))

  (defparameter +completion-wrappers+ '("sudo" "env" "time" "xargs" "nohup"))

  (defun %completion-text-words (line)
    (loop with start = 0
          for word-start = (position-if-not
                            (lambda (character)
                              (member character '(#\Space #\Tab #\Return)))
                            line :start start)
          while word-start
          for end = (position-if
                     (lambda (character)
                       (member character '(#\Space #\Tab #\Return)))
                     line :start word-start)
          collect (subseq line word-start (or end (length line)))
          while end
          do (setf start end)))

  (defun %literal-host-name-p (name)
    (and (plusp (length name))
         (every (lambda (character)
                  (or (alphanumericp character)
                      (member character '(#\- #\_ #\.))))
                name)))

  (defun %host-list-names (field)
    (loop with start = 0
          for end = (position #\, field :start start)
          for name = (subseq field start (or end (length field)))
          when (%literal-host-name-p name) collect name
          while end
          do (setf start (1+ end))))

  (defun %ssh-host-names-from-text (config-lines known-host-lines)
    (let ((names nil))
      (dolist (line config-lines)
        (let ((words (%completion-text-words
                      (subseq line 0 (or (position #\# line) (length line))))))
          (when (and words (string-equal (first words) "Host"))
            (dolist (name (rest words))
              (when (%literal-host-name-p name)
                (push name names))))))
      (dolist (line known-host-lines)
        (let* ((words (%completion-text-words
                       (subseq line 0 (or (position #\# line) (length line)))))
               (host-field (cond
                             ((and words (char= (char (first words) 0) #\@))
                              (second words))
                             (words (first words)))))
          (when (and host-field
                     (not (%starts-with-p "|1|" host-field)))
            (dolist (name (%host-list-names host-field))
              (push name names)))))
      (sort (remove-duplicates names :test #'string-equal) #'string<)))

  (defun %makefile-target-names (lines)
  (let ((targets nil))
    (dolist (line lines)
      (unless (and (plusp (length line)) (char= (char line 0) #\Tab))
        (let* ((comment (position #\# line))
               (content (string-trim '(#\Space #\Tab #\Return)
                                     (subseq line 0 (or comment (length line)))))
               (colon (position #\: content)))
          (when (and colon
                     (plusp colon)
                     (not (and (< (1+ colon) (length content))
                               (char= #\= (char content (1+ colon))))))
            (let ((header (subseq content 0 colon)))
              (unless (or (position #\= header)
                          (position #\% header)
                          (member header '(".PHONY" ".SUFFIXES" ".DEFAULT" ".PRECIOUS"
                                           ".INTERMEDIATE" ".SECONDARY" ".DELETE_ON_ERROR")
                                  :test #'string=))
                (dolist (target (%completion-text-words header))
                  (when (and (plusp (length target))
                             (not (position #\% target))
                             (not (position #\= target)))
                    (push target targets)))))))))
    (sort (remove-duplicates targets :test #'string=) #'string<)))


  (defun %username-name-p (name)
    (and (stringp name)
         (plusp (length name))
         (every (lambda (character)
                  (or (alphanumericp character)
                      (member character '(#\_ #\- #\.))))
                name)))

  (defun %username-completion-candidates (prefix variable-names)
    (when (and (plusp (length prefix))
               (char= (char prefix 0) #\~)
               (not (position #\/ prefix)))
      (let ((names (when (functionp *username-lister*)
                     (ignore-errors (funcall *username-lister*))))
            (name-prefix (subseq prefix 1)))
        (dolist (variable '("USER" "LOGNAME"))
          (let ((value (cdr (assoc variable variable-names :test #'string=))))
            (when (%username-name-p value)
              (push value names))))
        (sort (remove-duplicates
               (loop for name in names
                     when (and (%username-name-p name)
                               (%candidate-match-stage name-prefix name))
                       collect (make-candidate (concatenate 'string "~" name "/")
                                               :kind :directory
                                               :description "user"))
               :key #'candidate-text :test #'string=)
              #'string< :key #'candidate-text))))

  (defun %ssh-host-candidates (command prefix home-directory)
    (when (and (string= command "ssh") home-directory (functionp *ssh-host-lister*))
      (loop for name in (or (ignore-errors (funcall *ssh-host-lister* home-directory)) nil)
            when (and (stringp name)
                      (%candidate-match-stage prefix name))
              collect (make-candidate name :kind :command :description "SSH host"))))

  (defun %make-target-candidates (command prefix directory)
    (when (and (member command '("make" "gmake") :test #'string=)
               directory (functionp *make-target-lister*))
      (loop for name in (or (ignore-errors (funcall *make-target-lister* directory)) nil)
            when (and (stringp name)
                      (%candidate-match-stage prefix name))
              collect (make-candidate name :kind :command :description "make target"))))

  (defun %kill-dynamic-candidates (command prefix process-ids)
    (when (string= command "kill")
      (if (%starts-with-p "-" prefix)
          (loop for name in +kill-signal-names+
                when (%candidate-match-stage prefix name)
                  collect (make-candidate name :kind :option :description "signal"))
          (loop for pid in process-ids
                for text = (if (stringp pid) pid (princ-to-string pid))
                when (%candidate-match-stage prefix text)
                  collect (make-candidate text :kind :command :description "process id")))))

  (defun %wrapper-option-value-p (wrapper word)
    (member word
            (cond
              ((string= wrapper "sudo") '("-u" "-g" "-h" "-p" "-C" "-T" "-R" "-r" "-t" "-D"))
              ((string= wrapper "env") '("-u" "--unset" "-C" "--chdir"))
              ((string= wrapper "time") '("-f" "--format" "-o" "--output"))
              ((string= wrapper "xargs") '("-n" "--max-args" "-I" "--replace" "-d" "--delimiter"
                                            "-s" "--max-chars" "-P" "--max-procs"))
              (t nil))
            :test #'string=))

  (defun %wrapper-flag-p (wrapper word)
    (and (%starts-with-p "-" word)
         (or (member word
                     (cond
                       ((string= wrapper "sudo") '("-E" "-H" "-n" "-S" "-s" "-i" "--"))
                       ((string= wrapper "env") '("-i" "--ignore-environment" "-0" "--null" "--"))
                       ((string= wrapper "time") '("-p" "-v" "--verbose" "--"))
                       ((string= wrapper "xargs") '("-0" "-r" "-t" "-p" "-x" "--"))
                       ((string= wrapper "nohup") '("--"))
                       (t nil))
                     :test #'string=)
             (and (> (length word) 2)
                  (member wrapper '("sudo" "env" "xargs") :test #'string=)
                  (char= (char word 0) #\-)
                  (not (char= (char word 1) #\-))))))

  (defun %wrapper-command-index (wrapper words)
    (loop with index = 0
          while (< index (length words))
          for word = (nth index words)
          do (cond
               ((string= word "--")
                (return (1+ index)))
               ((and (string= wrapper "env")
                     (search "=" word)
                     (not (%starts-with-p "-" word)))
                (incf index))
               ((%wrapper-option-value-p wrapper word)
                (incf index 2))
               ((%wrapper-flag-p wrapper word)
                (incf index))
               (t (return index)))
          finally (return nil)))

  (defun %unwrap-completion-context (context)
    (let ((wrapper
            (nshell.domain.completion:completion-context-command context)))
      (or
       (when (member wrapper +completion-wrappers+ :test (function string=))
         (let* ((words
                  (nshell.domain.completion:completion-context-argument-words context))
                (index (%wrapper-command-index wrapper words)))
           (when (and (%starts-with-p "-" (completion-context-argument-prefix context))
                      (or (null index) (= index (1- (length words))))
                      (not (member "--" (butlast words) :test #'string=)))
             (return-from %unwrap-completion-context context))
           (if (or (null index) (>= index (length words)))
               (%make-completion-context
                :command ""
                :command-position-p t
                :redirection-target-p
                (nshell.domain.completion:completion-context-redirection-target-p context))
               (let* ((command (nth index words))
                      (current-command-p
                        (and (= index (1- (length words)))
                             (not (string=
                                   ""
                                   (nshell.domain.completion:completion-context-argument-prefix
                                    context)))))
                      (arguments (nthcdr (1+ index) words)))
                 (%make-completion-context
                  :command command
                  :argument-prefix
                  (if current-command-p
                      ""
                      (nshell.domain.completion:completion-context-argument-prefix
                       context))
                  :argument-words (if current-command-p nil arguments)
                  :command-position-p current-command-p
                  :redirection-target-p
                  (nshell.domain.completion:completion-context-redirection-target-p
                   context))))))
       context))))
