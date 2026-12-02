(in-package #:nshell/test)

;;; The closed-world safety model of P1-5 (D-P1-5 2.1-2.5): a command is safe
;;; only when its name, every option, every operand, every redirect, and
;;; every assignment prefix match the allowed form in the spec table.
;;;
;;; Retained rows are the frozen policy contract: each `;; Retained:` line
;;; names the spec row, wrapper row, assignment table, redirect rule, or
;;; builtin row it pins.  The properties add generated coverage of table
;;; invariants and never regenerate a policy table from the implementation.

(defun %closed-world-classify (line)
  (let ((parsed (nshell.domain.parsing:parse-command-line line)))
    (unless (nshell.domain.parsing:parse-complete-p parsed)
      (error "test input does not parse: ~S" line))
    (%test-classify-ast
     (nshell.domain.parsing:parse-result-ast parsed))))

(defun %closed-world-level (line)
  (nshell.feature.assistant:assistant-safety-result-classification
   (%closed-world-classify line)))

(defun %closed-world-rule-names (line)
  (mapcar #'car (nshell.feature.assistant:assistant-safety-result-reasons
                 (%closed-world-classify line))))

(defun %closed-world-expect-levels (cases)
  (dolist (case cases)
    (expect (list (first case) (%closed-world-level (first case)))
            :to-equal (list (first case) (second case)))))

(describe "closed-world safety: wrappers keep argv and quoting"
  ;; Retained: the fixed wrapper policy preserves the inner delete rule and its diagnostic name.
  (it "blocks a root delete that sudo runs through sh -c"
    (expect (%closed-world-level "sudo sh -c 'rm -rf /'") :to-be :block)
    (expect (%closed-world-rule-names "sudo sh -c 'rm -rf /'")
            :to-equal '("classify/root-recursive-delete")))

  ;; Retained: the opaque-wrapper diagnostic name is a fixed output contract.
  (it "treats opaque wrappers as confirm at least"
    (expect (%closed-world-rule-names "nohup ls")
            :to-equal (list "classify/opaque-wrapper")))

  ;; Retained: the fixed wrapper policy requires nested destructive commands to remain blocked.
  (it "finds a block inside opaque wrappers"
    (%closed-world-expect-levels
     '(("nohup rm -rf /" :block) ("xargs -n 1 rm -rf /" :block)
       ("sudo -u root sh -c 'rm -rf /'" :block)
       ("bash -c 'ls; rm -rf /'" :block) ("/usr/bin/time -o FILE rm -rf /" :block)
       ("eval 'rm -rf /'" :block) ("exec rm -rf /" :block))))

  ;; Retained: the transparent-wrapper policy fixes option grammar and the time -o diagnostic name.
  (it "reads transparent wrapper options with the wrapper spec"
    (%closed-world-expect-levels
     '(("nice -n 10 ls" :safe) ("timeout 5 ls" :safe)
       ("timeout -s KILL -k 1 5 ls -la" :safe) ("time -p ls" :safe)
       ("time -o FILE ls" :confirm) ("time -a ls" :confirm)
       ("nice -n -5 ls" :confirm) ("timeout --foreground 5 ls" :confirm)
       ("nice -n 10 rm -rf /" :block) ("time -o FILE rm -rf /" :block)))
    (expect (%closed-world-rule-names "time -o FILE ls")
            :to-equal '("classify/argument-not-allowed"))))

(describe "closed-world safety: assignment prefixes"
  ;; Fixed and generated assignment values share the harmless-name verdict predicate.
  (it "matches assignment names against the harmless table only"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case '(("env TZ=UTC ls" :safe) ("LC_ALL=C TZ=UTC ls" :safe)
                      ("env LC_MESSAGES=C ls" :safe)
                      ("env GIT_EXTERNAL_DIFF=/tmp/helper git diff HEAD~1 HEAD" :confirm)
                      ("env FOO+=x ls" :confirm) ("env LANG+=C ls" :confirm)
                      ("env 1=x ls" :confirm) ("env '=x' ls" :confirm)
                      ("env LC_=x ls" :confirm) ("env LC_ALL+=x ls" :confirm)))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (dolist (line '("env FOO+=x ls" "env LANG+=C ls" "env 1=x ls" "env '=x' ls"))
        (expect (list line (%closed-world-rule-names line))
                :to-equal (list line '("classify/environment-assignment"))))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (and (level-p (format nil "env TZ=~a ls" word) :safe)
             (level-p (format nil "env LC_ALL=~a ls" word) :safe)
             (level-p (format nil "env FOO+=~a ls" word) :confirm))))))

(describe "closed-world safety: argument specs"
  ;; Fixed and generated excluded options share the confirmation predicate.
  (it "closes the options the review found"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line '("rg --hostname-bin=/tmp/helper needle"
                      "rg --hyperlink-format=x needle" "rg -z needle"
                      "rg --pre=helper needle" "rg --pre-glob=x needle"
                      "rg --search-zip needle"
                      "file -C -m magic x" "file -m magic x"
                      "file --compile x" "file -i x"
                      "find -- . -name a -delete" "find . -fprint0 x"
                      "find . -name a -exec rm {} \\;" "find . -name a stray"
                      "git log --format=%G?" "git show --pretty=format:%GS"
                      "git log --show-signature" "git show --output=x"
                      "ls --hyperlink" "ls -G" "cat -u x"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (expect (%closed-world-rule-names "rg --hostname-bin=/tmp/helper needle")
              :to-equal '("classify/argument-not-allowed"))
      (expect (search "--hostname-bin=/tmp/helper"
                      (nshell.feature.assistant:assistant-safety-result-reason
                       (%closed-world-classify "rg --hostname-bin=/tmp/helper needle")))
              :to-be-truthy)
      (expect (%closed-world-rule-names "git log --format=%G?")
              :to-equal '("classify/git-not-read-only"))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (and (confirm-p (format nil "rg --pre=helper ~a" word))
             (confirm-p (format nil "rg -z ~a" word))
             (confirm-p (format nil "file -m magic ~a" word))
             (confirm-p (format nil "cat -u ~a" word))))))

  ;; Fixed allowlist rows and generated operands share the same level predicate.
  (it "accepts the allowed forms"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case '(("ls --color=auto" :safe) ("ls --color" :safe) ("ls -la src" :safe)
                    ("ls -1 -- -odd-name" :safe) ("cat -n README.md" :safe)
                    ("file -b --mime-type x" :safe)
                    ("rg -i -e -pattern -g '*.lisp' -A3 needle src" :safe)
                    ("rg --glob=*.lisp --type lisp --color=never needle" :safe)
                    ("find . -name '*.lisp' -type f -print" :safe)
                    ("find -L src ! -name a -o -name b -prune" :safe)
                    ("git status -sb" :safe) ("git status -uno --porcelain=v2" :safe)
                    ("git log --oneline -n 5" :safe) ("git log --pretty=fuller" :safe)
                    ("git log --format=%h%x09%s" :safe) ("git branch --" :safe)
                    ("git branch -a" :safe) ("git remote -v" :safe)))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "ls -- f-~a" operand) :safe)
             (level-p (format nil "cat -- f-~a" operand) :safe)))))

  ;; Fixed grep grammar rows and generated patterns share the same level predicate.
  (it "matches grep against its spec row without long-name prefixes"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("grep needle file" :safe)
                           ("grep -rn --include=*.lisp -e needle src" :safe)
                           ("grep --inclu=*.lisp needle src" :confirm)
                           ("grep -P needle file" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (and (level-p (format nil "grep p-~a file" word) :safe)
             (level-p (format nil "grep -P p-~a file" word) :confirm)
             (level-p (format nil "grep --inclu=*.lisp p-~a src" word) :confirm)))))

  ;; Fixed branch grammar rows and generated names share the same level predicate.
  (it "keeps the git branch listing grammar"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("git branch -- new-name" :confirm) ("git branch -a new-name" :confirm)
                           ("git branch --list -- -topic" :safe) ("git branch -d topic" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((branch (gen-shell-word :max-length 8)))
        (and (level-p (format nil "git branch --list -- b-~a" branch) :safe)
             (level-p (format nil "git branch -- b-~a" branch) :confirm)
             (level-p (format nil "git branch -d b-~a" branch) :confirm)))))

  ;; Fixed escape cases and generated arguments share the same verdict predicate.
  (it "closes echo and printf escapes"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case '(("echo hello world" :safe) ("echo -n hello" :safe) ("printf '%s' x" :safe)
                      ("echo -e hello" :confirm) ("echo -E hello" :confirm)
                      ("printf '\\e]52;c;aGk=\\a'" :confirm) ("printf '%s\\n' x" :confirm)
                      ("echo 'a\\b'" :confirm) ("printf -v x y" :confirm)))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (expect t :to-be
              (level-p (format nil "echo '~a]52;c;aGk=~a'" (code-char 27) (code-char 7))
                       :confirm))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((arg (format nil "x-~a" word)))
          (and (level-p (format nil "echo ~a" arg) :safe)
               (level-p (format nil "echo -n ~a" arg) :safe)
               (level-p (format nil "echo -e ~a" arg) :confirm)
               (level-p (format nil "printf '%s' ~a" arg) :safe))))))

  ;; Fixed inputs and generated paths share the same confirmation predicate.
  (it "matches only the bare command name"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "/bin/ls" "./ls -la" "/usr/bin/git status"))
        (expect t :to-be (confirm-p line)))
      (check-property (:trials 50)
          ((directory (gen-shell-word :max-length 8)))
        (and (confirm-p (format nil "/~a/ls -la" directory))
             (confirm-p (format nil "./~a/git status" directory))
             (confirm-p (format nil "/~a/cat README.md" directory))))))

  ;; The fixed name and generated names share the extension and isolation predicate.
  (it "changes no other command when the table grows by one row"
    (flet ((extension-p (name)
             (let* ((others (if (string= name "frobnicate")
                                (list "ls -la" "git status")
                                (list "ls -la" "frobnicate" "git status")))
                    (before (mapcar (function %closed-world-level) others))
                    (name-before (%closed-world-level name)))
               (let ((nshell.feature.kb::+safe-command-specs+
                       (cons (list name :flags "q" :positionals 0)
                             nshell.feature.kb::+safe-command-specs+)))
                 (and (eq :confirm name-before)
                      (eq :safe (%closed-world-level (format nil "~a -q" name)))
                      (eq :confirm (%closed-world-level (format nil "~a x" name)))
                      (equal before (mapcar (function %closed-world-level) others)))))))
      (expect t :to-be (extension-p "frobnicate"))
      (check-property (:trials 50)
          ((suffix (gen-shell-word :max-length 8)))
        (extension-p (format nil "zz-pbt-~a" suffix)))))
  ;; Fixed head grammar rows and generated operands share the same level predicate.
  (it "matches head against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("head README.md" :safe) ("head -n 2 a b" :safe)
                           ("head -n2 a" :safe) ("head -c 2 a" :safe) ("head -c2 a" :safe)
                           ("head -n -2 a" :confirm) ("head -c 1K a" :confirm)
                           ("head -n a" :confirm) ("head -n" :confirm)
                           ("head --lines=2 a" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8))
           (count (gen-in-range 1 99)))
        (and (level-p (format nil "head -n ~d f-~a" count operand) :safe)
             (level-p (format nil "head -c~d f-~a" count operand) :safe)
             (level-p (format nil "head --lines=~d f-~a" count operand) :confirm)))))

  ;; Fixed tail grammar rows and generated operands share the same level predicate.
  (it "matches tail against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("tail README.md" :safe) ("tail -n 2 a b" :safe)
                           ("tail -n 2 a" :safe) ("tail -n2 a" :safe)
                           ("tail -c 2 a" :safe) ("tail -c2 a" :safe)
                           ("tail +1f a" :confirm) ("tail +2 a" :confirm)
                           ("tail -n +2 a" :confirm) ("tail -c 1K a" :confirm)
                           ("tail -n" :confirm) ("tail -f a" :confirm) ("tail -F a" :confirm)
                           ("tail --follow a" :confirm) ("tail --retry a" :confirm)
                           ("tail -fn 2 a" :confirm) ("tail a -f" :confirm)
                           ("tail --follow=name a" :confirm) ("tail -n 2 -f a" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8))
           (count (gen-in-range 1 99)))
        (and (level-p (format nil "tail -n ~d f-~a" count operand) :safe)
             (level-p (format nil "tail -c~d f-~a" count operand) :safe)
             (level-p (format nil "tail -f f-~a" operand) :confirm)))))

  ;; Fixed wc grammar rows and generated operands share the same level predicate.
  (it "matches wc against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("wc a b" :safe) ("wc -l a" :safe) ("wc -w a" :safe)
                           ("wc -c a" :safe) ("wc -m a" :safe) ("wc -lwcm a" :safe)
                           ("wc -L a" :confirm) ("wc --files0-from=x" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "wc -lwcm f-~a" operand) :safe)
             (level-p (format nil "wc -L f-~a" operand) :confirm)
             (level-p (format nil "wc --files0-from=f-~a" operand) :confirm)))))

  ;; Fixed stat grammar rows and generated operands share the same level predicate.
  (it "matches stat against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("stat a b" :safe) ("stat -L a" :safe)
                           ("stat -f a" :confirm) ("stat --format=x a" :confirm)
                           ("stat -c x a" :confirm) ("stat -t a" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "stat -L f-~a" operand) :safe)
             (level-p (format nil "stat -f f-~a" operand) :confirm)
             (level-p (format nil "stat --format=x f-~a" operand) :confirm)))))

  ;; Fixed du grammar rows and generated operands share the same level predicate.
  (it "matches du against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("du a b" :safe) ("du -s a" :safe) ("du -h a" :safe)
                           ("du -k a" :safe) ("du -a a" :safe) ("du -c a" :safe)
                           ("du -d 2 a" :safe) ("du -d2 a" :safe) ("du -x a" :safe)
                           ("du -d -1 a" :confirm) ("du -d" :confirm)
                           ("du -L a" :confirm) ("du --max-depth=2 a" :confirm)
                           ("du --files0-from=x" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8))
           (count (gen-in-range 1 99)))
        (and (level-p (format nil "du -d ~d f-~a" count operand) :safe)
             (level-p (format nil "du -L f-~a" operand) :confirm)
             (level-p (format nil "du --max-depth=~d f-~a" count operand) :confirm)))))

  ;; Fixed df grammar rows and generated operands share the same level predicate.
  (it "matches df against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("df a b" :safe) ("df -h a" :safe) ("df -k a" :safe)
                           ("df -l a" :safe) ("df -i a" :safe) ("df -P a" :safe)
                           ("df -T a" :confirm) ("df -a a" :confirm) ("df -t a" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "df -h f-~a" operand) :safe)
             (level-p (format nil "df -T f-~a" operand) :confirm)
             (level-p (format nil "df -a f-~a" operand) :confirm)))))

  ;; Fixed pwd grammar rows and generated operands share the same level predicate.
  (it "matches builtin pwd against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("pwd" :safe) ("pwd -L" :confirm) ("pwd -P" :confirm)
                           ("pwd extra" :confirm))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (level-p (format nil "pwd f-~a" operand) :confirm))))

  ;; Fixed which grammar rows and generated query names share the same level predicate.
  (it "matches builtin which against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("which ls git" :safe) ("which -a ls" :confirm)
                           ("which -- -a" :safe))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "which -a f-~a" operand) :confirm)
             (level-p (format nil "which -- -f-~a" operand) :safe)))))

  ;; Fixed type grammar rows and generated query names share the same level predicate.
  (it "matches builtin type against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case (quote (("type ls git" :safe) ("type -a ls" :confirm)
                           ("type -- -a" :safe))))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "type -a f-~a" operand) :confirm)
             (level-p (format nil "type -- -f-~a" operand) :safe)))))

  ;; Fixed and generated query operands share the command grammar verdict predicate.
  (it "matches command query options against its spec row"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case '(("command -v ls" :safe) ("command -V ls git" :safe)
                      ("command -v -- ls" :safe)
                      ("command ls" :confirm) ("command -p ls" :confirm)
                      ("command -vV ls" :confirm) ("command -v" :confirm)
                      ("command -v --unknown ls" :confirm)))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (let ((context (make-test-shell-context)))
        (multiple-value-bind (plain plain-status)
            (nshell.application::%builtin-command context '("-v" "ls"))
          (multiple-value-bind (sentinel sentinel-status)
              (nshell.application::%builtin-command context '("-v" "--" "ls"))
            (expect plain-status :to-equal 0)
            (expect sentinel-status :to-equal 0)
            (expect (> (length plain) 0) :to-be-truthy)
            (expect sentinel :to-equal plain))))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (and (level-p (format nil "command -v ~a" word) :safe)
             (level-p (format nil "command -V ~a" word) :safe)
             (level-p (format nil "command -v -- ~a" word) :safe)
             (level-p (format nil "command ~a" word) :confirm)
             (level-p (format nil "command -p ~a" word) :confirm)))))

  ;; Fixed excluded options and generated operands share the same confirmation predicate.
  (it "confirms each excluded ls option in the policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "ls --hyperlink" "ls -@" "ls -G"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (every (lambda (flag)
                 (confirm-p (format nil "ls ~a f-~a" flag operand)))
               (list "--hyperlink" "-@" "-G")))))

  ;; Fixed excluded options and generated operands share the same confirmation predicate.
  (it "confirms each excluded file option in the policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "file -C x" "file --compile x"
                          "file -m magic x" "file -M magic x" "file -z x" "file -i x"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (every (lambda (flag)
                 (confirm-p (format nil "file ~a f-~a" flag operand)))
               (list "-C" "--compile" "-z" "-i")))))

  ;; Fixed find primaries and generated paths share the same confirmation predicate.
  (it "confirms each excluded find primary in the policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "find . -exec echo x \\;" "find . -execdir echo x \\;"
                          "find . -ok echo x \\;" "find . -okdir echo x \\;"
                          "find . -delete" "find . -fprint out"
                          "find . -fprint0 out" "find . -fprintf out %p"
                          "find . -fls out" "find -- . -unknown-primary"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (confirm-p (format nil "find f-~a -delete" operand))
             (confirm-p (format nil "find f-~a -fprint output" operand))))))

  ;; Fixed signing/output options and generated paths share the same confirmation predicate.
  (it "confirms signing and output options for both git log and git show"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (subcommand (list "log" "show"))
        (dolist (option (list "--format=%G?" "--pretty=format:%GS"
                              "--show-signature" "--output=out"))
          (let ((line (format nil "git ~a ~a" subcommand option)))
            (expect (list line t) :to-equal (list line (confirm-p line))))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (every (lambda (subcommand)
                 (confirm-p (format nil "git ~a --output=f-~a" subcommand operand)))
               (list "log" "show")))))

  ;; Fixed diff/show options and generated output paths share the same level predicate.
  (it "matches git diff and git show against their spec rows"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (line (list "git diff --stat HEAD -- src" "git show --stat HEAD"))
        (expect (list line t) :to-equal (list line (level-p line :safe))))
      (dolist (subcommand (list "diff" "show"))
        (dolist (option (list "--output=out" "--ext-diff" "--textconv"))
          (let ((line (format nil "git ~a ~a" subcommand option)))
            (expect (list line t) :to-equal (list line (level-p line :confirm))))))
      (check-property (:trials 50)
          ((operand (gen-shell-word :max-length 8)))
        (and (level-p (format nil "git diff --stat HEAD -- f-~a" operand) :safe)
             (level-p (format nil "git diff --output=f-~a" operand) :confirm)
             (level-p (format nil "git show --output=f-~a" operand) :confirm)))))

  ;; Fixed branch mutations and generated branch names share the same confirmation predicate.
  (it "confirms each branch mutation in the policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "git branch topic" "git branch -d topic" "git branch -D topic"
                          "git branch -m old new" "git branch -M old new"
                          "git branch -c old new" "git branch -C old new"
                          "git branch -f topic" "git branch -u origin/topic"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((branch (gen-shell-word :max-length 8)))
        (every (lambda (flag)
                 (confirm-p (format nil "git branch ~a b-~a" flag branch)))
               (list "-d" "-D" "-f")))))

  ;; Fixed global options and generated paths share the same confirmation predicate.
  (it "confirms each git global option in the policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "git -c core.pager=x log" "git -C repo status"
                          "git --config-env=core.pager=V log"
                          "git --exec-path=bin log" "git --git-dir=repo status"
                          "git --work-tree=tree status" "git -p log"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (and (confirm-p (format nil "git -C repo-~a status" word))
             (confirm-p (format nil "git --git-dir=repo-~a status" word))
             (confirm-p (format nil "git --work-tree=tree-~a status" word))))))

  ;; Fixed and generated unspecified commands share the same confirmation predicate.
  (it "keeps commands without a spec in the confirm policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "sed -n p a" "awk 1 a" "less a" "man ls" "tee out" "sort a" "uniq a"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (confirm-p (format nil "zz-pbt-~a" word)))))

  ;; Fixed wrappers and generated wrapped commands share the same confirmation predicate.
  (it "keeps every opaque wrapper in the confirm policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line (list "nohup ls" "sudo ls" "xargs ls" "ls | xargs git diff"
                          "bash -c 'git status'" "eval git status" "eval ls" "exec ls"
                          "builtin echo hi" "command ls" "env -i ls"
                          "/usr/bin/time -o FILE ls" "/usr/bin/nice ls" "/usr/bin/env TZ=UTC ls"
                          "doas ls" "sh -c ls"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (confirm-p (format nil "nohup ~a" word)))))

  ;; Fixed and generated non-root recursive deletes share the confirmation predicate.
  (it "confirms non-root recursive deletes in the D-78 policy row"
    (flet ((confirm-p (line) (eq :confirm (%closed-world-level line))))
      (dolist (line '("rm -r target/" "rm -rf build"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "target-~a" word)))
          (and (confirm-p (format nil "rm -r ~a" path))
               (confirm-p (format nil "rm -rf ~a" path)))))))

  ;; Fixed and generated forced-external queries share the confirmation predicate.
  (it "keeps forced pwd, which, type, and command outside builtin specs"
    (flet ((confirm-p (source)
             (eq :confirm
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (%test-classify-ast
                   (nshell.domain.parsing:read-submission source :reader-context :auto))))))
      (dolist (source '("(^pwd)" "(^which ls)" "(^type ls)" "(^command -v ls)"))
        (expect (list source t) :to-equal (list source (confirm-p source))))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (and (confirm-p (format nil "(^which ~a)" word))
             (confirm-p (format nil "(^type ~a)" word))
             (confirm-p (format nil "(^command -v ~a)" word)))))))

(describe "closed-world safety: redirects from the AST"
  ;; Fixed redirect cases and generated paths share the same verdict predicate.
  (it "allows only /dev/null and the stdout/stderr duplications"
    (flet ((level-p (line expected) (eq expected (%closed-world-level line))))
      (dolist (case '(("ls > /dev/null" :safe) ("ls 2>/dev/null" :safe) ("ls &> /dev/null" :safe)
                      ("ls 2>&1" :safe) ("ls 1>&2" :safe) ("cat < README.md" :safe)
                      ("ls > out" :confirm) ("ls >> out" :confirm) ("ls 2> err" :confirm)
                      ("ls 3>&1" :confirm) ("ls >(cat)" :confirm)))
        (expect (list (first case) t) :to-equal
                (list (first case) (level-p (first case) (second case)))))
      (expect (%closed-world-rule-names "ls > out")
              :to-equal '("classify/output-redirect"))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "out-~a" word)))
          (and (level-p (format nil "ls > ~a" path) :confirm)
               (level-p (format nil "ls >> ~a" path) :confirm)
               (level-p (format nil "ls 2> ~a" path) :confirm)
               (level-p (format nil "cat < ~a" path) :safe))))))

  ;; Retained: the five here-document and here-string rows: an unquoted
  ;; here-document body and a literal here-string body are safe, $(rm -rf /)
  ;; blocks in either, and a backquoted ls in a here-string is confirm.
  (it "judges substitutions inside here-documents and here-strings"
    (%closed-world-expect-levels
     (list (list (format nil "cat <<EOF~%hello~%EOF") :safe)
           (list (format nil "cat <<EOF~%$(rm -rf /)~%EOF") :block)
           (list "cat <<< hello" :safe)
           (list "cat <<< $(rm -rf /)" :block)
           (list "cat <<< `ls`" :confirm))))

  ;; Fixed and generated redirect paths share the write and network effect predicate.
  (it "builds write effects from the AST redirects"
    (flet ((effects-p (source expected)
             (with-complete-ast (ast source)
               (equal expected (nshell.feature.assistant:command-effects ast)))))
      (expect t :to-be (effects-p "curl -o page http://x > out"
                                  '((nshell.feature.kb::writes "out") :network)))
      (expect t :to-be (effects-p "grep x f" nil))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "out-~a" word)))
          (effects-p (format nil "curl -o page http://x > ~a" path)
                     (list (list 'nshell.feature.kb::writes path) :network)))))))

;;; R-P1-5: the classifier must read assignments from the AST the way the
;;; executors split them, not from the `=' in a word.  A quoted or forced
;;; NAME=value word, and every word after one, names a command.
(describe "closed-world safety: assignments come from the AST"
  ;; Fixed and generated quoted assignments share the command interpretation predicate.
  (it "treats quoted and forced NAME=value words as commands"
    (flet ((confirm-p (reader source)
             (eq :confirm
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (if (eq reader :bare)
                      (%closed-world-classify source)
                      (%test-classify-ast
                       (nshell.domain.parsing:read-submission source :reader-context :auto)))))))
      (dolist (case '((:bare "\"LANG=C\" ls") (:bare "'LANG=C' cat")
                      (:bare "LANG=C \"TZ=UTC\" ls") (:auto "(^LANG=C ls)")))
        (destructuring-bind (reader source) case
          (expect (list source t) :to-equal (list source (confirm-p reader source)))))
      (check-property (:trials 50)
        ((value (gen-shell-variable-name)))
        (and (confirm-p :bare (format nil "\"LANG=~a\" ls" value))
             (confirm-p :bare (format nil "'LANG=~a' cat" value))
             (confirm-p :auto (format nil "(^LANG=~a ls)" value))))))

  ;; Fixed and generated alias expansions share the real AST gate predicate.
  (it "stops an alias whose expansion starts with a NAME=value word"
    ;; On the AST path the executor splits the prefix before it expands the
    ;; alias, so an alias ls='LANG=C ls' runs a command named LANG=C.
    (flet ((stops-p (value)
             (let ((context (make-test-shell-context)))
               (setf (gethash "ls" (nshell.application:shell-context-alias-table context))
                     (format nil "LANG=~a ls" value))
               (let ((nshell.application:*execution-origin* :proposal)
                     (nshell.application:*execution-approval* :safe)
                     (nshell.application:*execution-gate-stopped-p* nil))
                 (multiple-value-bind (output code)
                     (nshell.application:execute-ast-in-context
                      context (nshell.domain.parsing:make-command-node "ls" nil))
                   (declare (ignore output))
                   (and (= 3 code) nshell.application:*execution-gate-stopped-p*))))))
      (expect t :to-be (stops-p "C"))
      (check-property (:trials 50)
        ((value (gen-shell-variable-name)))
        (stops-p value)))))

;;; R-P1-5: a forced (^name) command runs the external program, so specs and
;;; wrapper rows written for the builtin of that name must not apply.
(describe "closed-world safety: builtin rows apply only to builtins"
  ;; Fixed and generated forced boolean forms share the external-command predicate.
  (it "judges forced and, or, and not as external commands"
    (flet ((confirm-p (source)
             (eq :confirm
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (%test-classify-ast
                   (nshell.domain.parsing:read-submission source :reader-context :auto))))))
      (dolist (source '("(^and ls)" "(^or ls)" "(^not ls)"))
        (expect (list source t) :to-equal (list source (confirm-p source))))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (every #'confirm-p (list (format nil "(^and ~a)" word)
                                 (format nil "(^or ~a)" word)
                                 (format nil "(^not ~a)" word))))))

  ;; Fixed registry rows and generated names share the executor resolution predicate.
  (it "marks exactly the rows whose names the executors run as builtins"
    ;; A row for a builtin name must say so, or a forced (^name) would match
    ;; it; a row marked builtin must name one, or it would never apply.
    ;; The executor's own resolution decides, in a context with no functions
    ;; or aliases.
    (let ((context (make-test-shell-context))
          (builtin-rows
            (remove-if-not (lambda (row)
                             (eq :builtin (getf (rest row) :resolution)))
                           nshell.feature.kb::+safe-command-specs+)))
      (flet ((agrees-p (name expected)
               (let ((node (nshell.domain.parsing:make-command-node name nil)))
                 (every (lambda (kind)
                          (eq expected (if (eq kind :builtin) :builtin :external)))
                        (list (nshell.application::%resolve-command-by-name context name)
                              (nth-value 0 (nshell.application::%resolve-command-stage-binding
                                            context node)))))))
        (dolist (row nshell.feature.kb::+safe-command-specs+)
          (expect (list (first row) t) :to-equal
                  (list (first row) (agrees-p (first row) (getf (rest row) :resolution :external)))))
        ;; A builtin row must not apply to a forced external command.
        (check-property (:trials 50)
            ((operand (gen-shell-word :max-length 8)))
          (and (agrees-p (format nil "pbt_external_~a" operand) :external)
               (every (lambda (row)
                        (eq :confirm
                            (nshell.feature.assistant:assistant-safety-result-classification
                             (%test-classify-ast
                              (nshell.domain.parsing:read-submission
                               (format nil "(^~a ~a)" (first row) operand)
                               :reader-context :auto)))))
                      builtin-rows)))))))
