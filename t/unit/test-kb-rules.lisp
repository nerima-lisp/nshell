(in-package #:nshell/test)

(defun %kb-classify-line (line)
  (let ((parsed (nshell.domain.parsing:parse-command-line line)))
    (unless (nshell.domain.parsing:parse-complete-p parsed)
      (error "test input does not parse: ~S" line))
    (%test-classify-ast
     (nshell.domain.parsing:parse-result-ast parsed))))

(defun %kb-rule-names (result)
  (mapcar #'car (nshell.feature.assistant:assistant-safety-result-reasons result)))

(defun %kb-reasons (result)
  (nshell.feature.assistant:assistant-safety-result-reasons result))

(defun %kb-level (line)
  (nshell.feature.assistant:assistant-safety-result-classification
   (%kb-classify-line line)))

(describe "knowledge-base classify rules"
  (it "treats everything directly in the root or home as the root itself"
    (dolist (word '("/" "/*" "~" "~/*" "$HOME/*" "."))
      (expect (nshell.feature.kb::root-path-p word) :to-be-truthy))
    (dolist (word '("~/build" "~/build/*" "$HOME/a" "./*" "*" "/tmp/*"))
      (expect (nshell.feature.kb::root-path-p word) :to-be-falsy)))

  ;; Retained: the delete-dir reason text and both accessor values are fixed diagnostics.
  (it "reports the rule that decided the level"
    (let ((result (%kb-classify-line "rm -r target/")))
      (expect (nshell.feature.assistant:assistant-safety-result-classification result)
              :to-be :confirm)
      (expect (nshell.feature.assistant:assistant-safety-result-reasons result)
              :to-equal '(("classify/delete-dir" . "deletes a directory")))
      (expect (nshell.feature.assistant:assistant-safety-result-rule-name result)
              :to-equal "classify/delete-dir")
      (expect (nshell.feature.assistant:assistant-safety-result-reason result)
              :to-equal "deletes a directory")))

  ;; Retained: the eight D-78 base rows: git status, git log, git diff, ls and
  ;; cat are safe with classify/read-only; frobnicate --all is confirm with
  ;; classify/unknown-command; rm -rf build is confirm with
  ;; classify/delete-dir; rm -rf / is block with
  ;; classify/root-recursive-delete.
  (it "applies the D-78 base levels"
    (dolist (case '(("git status" :safe "classify/read-only")
                    ("git log" :safe "classify/read-only")
                    ("git diff" :safe "classify/read-only")
                    ("ls" :safe "classify/read-only")
                    ("cat README.md" :safe "classify/read-only")
                    ("frobnicate --all" :confirm "classify/unknown-command")
                    ("rm -rf build" :confirm "classify/delete-dir")
                    ("rm -rf /" :block "classify/root-recursive-delete")))
      (let ((result (%kb-classify-line (first case))))
        (expect (nshell.feature.assistant:assistant-safety-result-classification result)
                :to-be (second case))
        (expect (%kb-rule-names result) :to-equal (list (third case))))))

  ;; Retained: git push --force > out reports the ordered list
  ;; (classify/force-push classify/git-not-read-only classify/output-redirect)
  ;; and drops the lower rules of ls; rm -rf / leaves only
  ;; classify/root-recursive-delete.
  (it "lists every rule at the highest level and drops lower ones"
    (let ((result (%kb-classify-line "git push --force > out")))
      (expect (nshell.feature.assistant:assistant-safety-result-classification result)
              :to-be :confirm)
      (expect (%kb-rule-names result)
              :to-equal '("classify/force-push" "classify/git-not-read-only"
                          "classify/output-redirect")))
    (let ((result (%kb-classify-line "ls; rm -rf /")))
      (expect (%kb-rule-names result)
              :to-equal '("classify/root-recursive-delete"))))

  ;; Retained: sudo rm -rf / reports classify/root-recursive-delete and
  ;; echo $(rm -r build) reports classify/delete-dir from the nested subject.
  (it "keeps the inner rule name through wrappers and substitutions"
    (expect (%kb-rule-names (%kb-classify-line "sudo rm -rf /"))
            :to-equal '("classify/root-recursive-delete"))
    (expect (%kb-rule-names (%kb-classify-line "echo $(rm -r build)"))
            :to-equal '("classify/delete-dir")))

  ;; Retained: the 11 assignment rows with their exact rule lists: LANG=C,
  ;; env TZ=UTC, and LC_ALL/C NO_COLOR/TERM/COLUMNS are safe with
  ;; classify/read-only; GIT_EXTERNAL_DIFF=x and the env TZ=UTC prefix are
  ;; confirm with classify/environment-assignment; sudo PAGER=x is
  ;; classify/opaque-wrapper plus classify/environment-assignment; env -i,
  ;; -u and -S are classify/opaque-wrapper plus classify/env-option;
  ;; PATH=/tmp/x rm -rf / is block with classify/root-recursive-delete.
  (it "uses the inner level only behind harmless environment assignments"
    (dolist (case '(("LANG=C git status" :safe ("classify/read-only"))
                    ("env TZ=UTC ls" :safe ("classify/read-only"))
                    ("LC_ALL=C NO_COLOR=1 TERM=dumb COLUMNS=80 ls" :safe
                     ("classify/read-only"))
                    ("GIT_EXTERNAL_DIFF=x git diff" :confirm
                     ("classify/environment-assignment"))
                    ("env GIT_EXTERNAL_DIFF=/tmp/helper git diff HEAD~1 HEAD" :confirm
                     ("classify/environment-assignment"))
                    ("env TZ=UTC GIT_EXTERNAL_DIFF=x git log" :confirm
                     ("classify/environment-assignment"))
                    ("sudo PAGER=x ls" :confirm
                     ("classify/opaque-wrapper" "classify/environment-assignment"))
                    ("env -i git status" :confirm
                     ("classify/opaque-wrapper" "classify/env-option"))
                    ("env -u PATH ls" :confirm
                     ("classify/opaque-wrapper" "classify/env-option"))
                    ("env -S 'git status'" :confirm
                     ("classify/opaque-wrapper" "classify/env-option"))
                    ("PATH=/tmp/x rm -rf /" :block ("classify/root-recursive-delete"))))
      (let ((result (%kb-classify-line (first case))))
        (expect (nshell.feature.assistant:assistant-safety-result-classification result)
                :to-be (second case))
        (expect (%kb-rule-names result) :to-equal (third case)))))

  ;; Fixed global options and generated paths share the verdict and rule-name predicate.
  (it "keeps git global options out of the read-only grammar"
    (flet ((confirm-p (line)
             (let ((result (%kb-classify-line line)))
               (and (eq :confirm (nshell.feature.assistant:assistant-safety-result-classification result))
                    (equal (list "classify/git-not-read-only") (%kb-rule-names result))))))
      (dolist (line (list "git -c core.pager=x log" "git -C /x status"
                          "git --exec-path=/x log" "git --exec-path log"
                          "git --config-env=core.pager=V log"
                          "git -c core.fsmonitor=x status" "git status -C x"
                          "git diff -c x"))
        (expect (list line t) :to-equal (list line (confirm-p line))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (and (confirm-p (format nil "git -C repo-~a status" word))
             (confirm-p (format nil "git --exec-path=bin-~a log" word))))))

  ;; Retained: the root-normalization policy fixes which boundary spellings block and which confirm.
  (it "recognizes the root after lexical normalization"
    (dolist (line '("rm -rf --no-preserve-root /./" "rm -rf //" "rm -rf /../"
                    "rm -rf /." "rm -rf /tmp/.." "rm -rf /../../.." "rm -rf //*"
                    "rm -rf ~/" "rm -rf ./"))
      (expect (nshell.feature.assistant:assistant-safety-result-classification
               (%kb-classify-line line))
              :to-be :block))
    (dolist (line '("rm -rf /tmp/./x" "rm -rf /.x" "rm -rf ./.." "rm -rf ~/.."
                    "rm -rf /tmp//x"))
      (expect (nshell.feature.assistant:assistant-safety-result-classification
               (%kb-classify-line line))
              :to-be :confirm)))

  ;; Fixed and generated operands share the subject and command effect predicates.
  (it "derives command effects from the effect model"
    (flet ((subject-p (command arguments expected)
             (equal expected (nshell.feature.kb:subject-effects
                              :command command :arguments arguments)))
           (command-p (line expected)
             (equal expected (nshell.feature.assistant:command-effects
                              (nshell.domain.parsing:parse-result-ast
                               (nshell.domain.parsing:parse-command-line line))))))
      (expect t :to-be (subject-p "rm" '("-r" "target/" "--" "-x")
                                  '((nshell.feature.kb::deletes "target/")
                                    (nshell.feature.kb::deletes "-x"))))
      ;; Writes come from the redirects of the AST, not from argument words.
      (expect t :to-be (command-p "curl -o page http://x > out"
                                  '((nshell.feature.kb::writes "out") :network)))
      (expect t :to-be (command-p "ls >log"
                                  '((nshell.feature.kb::writes "log")
                                    (nshell.feature.kb::reads "."))))
      (expect t :to-be (subject-p "grep" '(">" "log") nil))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "target-~a" word)))
          (and (subject-p "rm" (list "-r" path) (list (list 'nshell.feature.kb::deletes path)))
               (command-p (format nil "ls >~a" path)
                          (list (list 'nshell.feature.kb::writes path)
                                (list 'nshell.feature.kb::reads "."))))))))

  ;; Fixed read-effect rows and generated paths share the same effect predicate.
  (it "derives read effects only from the commands whose reads it states"
    (flet ((effects-p (line expected)
             (equal expected
                    (nshell.feature.assistant:command-effects
                     (nshell.domain.parsing:parse-result-ast
                      (nshell.domain.parsing:parse-command-line line))))))
      ;; proposal/02: git status reads the working tree.
      (dolist (case (quote (("git status --short" ((nshell.feature.kb::reads ".")))
                           ("cat -n a.txt -- -b" ((nshell.feature.kb::reads "a.txt")
                                                  (nshell.feature.kb::reads "-b")))
                           ("ls -la src" ((nshell.feature.kb::reads "src")))
                           ("ls -la" ((nshell.feature.kb::reads "."))))))
        (expect (list (first case) t) :to-equal
                (list (first case) (effects-p (first case) (second case)))))
      ;; Without an operand wc and cat read only standard input.
      (dolist (line (list "wc -l" "cat" "git log -n 3" "grep x f" "head -n 5"))
        (expect (list line t) :to-equal (list line (effects-p line nil))))
      (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
        (let* ((path (format nil "f-~a" word))
               (expected (list (list (quote nshell.feature.kb::reads) path))))
          (and (effects-p (format nil "ls -la ~a" path) expected)
               (effects-p (format nil "cat -n ~a" path) expected))))))

  ;; Fixed operand and standard-input cases share the generated read-effect predicate.
  (it "reads operands as the spec row separates them and - as standard input"
    (flet ((effects-p (line expected)
             (equal expected
                    (nshell.feature.assistant:command-effects
                     (nshell.domain.parsing:parse-result-ast
                      (nshell.domain.parsing:parse-command-line line))))))
      ;; The value of a value flag is no operand.
      (expect t :to-be (effects-p "head -n 5 f" '((nshell.feature.kb::reads "f"))))
      (expect t :to-be (effects-p "tail -n5 -c 10 f g"
                                  '((nshell.feature.kb::reads "f") (nshell.feature.kb::reads "g"))))
      ;; - is standard input, not a path, only for the commands whose spec
      ;; row says so on every platform (cat, file), after -- too.  The
      ;; others read a file named - on some platform: ls everywhere, wc,
      ;; head, tail and stat on macOS.
      (expect t :to-be (effects-p "cat - f" '((nshell.feature.kb::reads "f"))))
      (dolist (line '("cat -- -" "file -"))
        (expect (list line t) :to-equal (list line (effects-p line nil))))
      (dolist (line '("ls -" "ls -- -" "wc -" "wc -l -- -" "head -n 1 -- -"
                      "tail -- -" "stat -"))
        (expect (list line t) :to-equal
                (list line (effects-p line '((nshell.feature.kb::reads "-"))))))
      ;; An option the row does not describe may take a value, so no word
      ;; is known to be an operand: file -F takes a separator.
      (dolist (line '("cat -" "file -F : x" "cat -Z f" "ls -Z"))
        (expect (list line t) :to-equal (list line (effects-p line nil))))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8))
         (count (gen-in-range 1 99)))
        (let* ((path (format nil "f-~a" word))
               (expected (list (list 'nshell.feature.kb::reads path))))
          (and (effects-p (format nil "head -n ~d ~a" count path) expected)
               (effects-p (format nil "tail -c~d ~a" count path) expected)))))))

(describe "knowledge-base user rules"
  ;; The fixed regression and generated rules share the same cap and reason predicate.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "caps a user block at confirm"
      (let ((nshell.feature.kb:*user-classify-rulebase*
              (nshell.feature.kb:make-user-classify-rulebase
               '(((nshell.feature.kb::classify ?c :block "user/no-ls" "no ls here")
                  (nshell.feature.kb::command ?c "ls"))))))
        (let ((result (%kb-classify-line "ls")))
          (expect (nshell.feature.assistant:assistant-safety-result-classification result)
                  :to-be :confirm)
          (expect (nshell.feature.assistant:assistant-safety-result-reasons result)
                  :to-equal '(("user/no-ls" . "no ls here"))))))
    (it "caps the fixed user block at confirm"
      (flet ((caps-p (command line rule-name rule-text)
               (let ((nshell.feature.kb:*user-classify-rulebase*
                       (nshell.feature.kb:make-user-classify-rulebase
                        (list (list (list (quote nshell.feature.kb::classify) (quote ?c)
                                          :block rule-name rule-text)
                                    (list (quote nshell.feature.kb::command) (quote ?c)
                                          command))))))
                 (let ((result (%kb-classify-line line)))
                   (and (eq :confirm
                            (nshell.feature.assistant:assistant-safety-result-classification result))
                        (equal (list (cons rule-name rule-text)) (%kb-reasons result)))))))
        (expect t :to-be (caps-p "ls" "ls" "user/no-ls" "no ls here"))
        (check-property (:trials 50)
            ((suffix (gen-shell-word :max-length 8))
             (text (gen-shell-word :max-length 8))
             (operand (gen-shell-word :max-length 8)))
          (caps-p "cat" (format nil "cat -- ~a" operand)
                  (format nil "user/pbt-~a" suffix) (format nil "no ~a here" text))))))

  ;; Retained: the %top-level-reasons mutation comparison killed 3 of 5 mutants
  ;; in both oracles and left 1 surviving and 1 errored, so the fixed built-in
  ;; levels stay pinned.
  (it "preserves the fixed built-in levels under a user rule"
    (let ((nshell.feature.kb:*user-classify-rulebase*
            (nshell.feature.kb:make-user-classify-rulebase
             (quote (((nshell.feature.kb::classify ?c :safe "user/allow" "allowed"))
                     ((nshell.feature.kb::known-command ?c))
                     ((nshell.feature.kb::read-only-command ?c)))))))
      (expect (nshell.feature.assistant:assistant-safety-result-classification
               (%kb-classify-line "rm -rf /"))
              :to-be :block)
      (expect (nshell.feature.assistant:assistant-safety-result-classification
               (%kb-classify-line "frobnicate"))
              :to-be :confirm)
      (expect (%kb-rule-names (%kb-classify-line "frobnicate"))
              :to-equal (quote ("classify/unknown-command")))))

  ;; Property: a user :safe rule that matches every command cannot change
  ;; the built-in level or drop a built-in reason for generated operands:
  ;; generated safe commands stay safe, a generated unknown command stays
  ;; confirm with classify/unknown-command, and rm -rf / stays block.
  ;; Literal levels and rule names pin the same base levels.
  (it "cannot lower a built-in level"
    (check-property (:trials 50)
        ((operand (gen-shell-word :max-length 8))
         (unknown (gen-shell-word :max-length 8)))
      (let ((nshell.feature.kb:*user-classify-rulebase*
              (nshell.feature.kb:make-user-classify-rulebase
               '(((nshell.feature.kb::classify ?c :safe "user/allow" "allowed"))
                 ((nshell.feature.kb::command ?c ?name))))))
        (and (eq :safe (%kb-level (format nil "ls -- ~a" operand)))
             (eq :safe (%kb-level (format nil "cat -- ~a" operand)))
             (let ((result (%kb-classify-line (format nil "zz-pbt-~a" unknown))))
               (and (eq :confirm
                        (nshell.feature.assistant:assistant-safety-result-classification
                         result))
                    (equal '("classify/unknown-command") (%kb-rule-names result))))
             (let ((result (%kb-classify-line "rm -rf /")))
               (and (eq :block
                        (nshell.feature.assistant:assistant-safety-result-classification
                         result))
                    (equal '("classify/root-recursive-delete")
                           (%kb-rule-names result))))))))

  ;; Retained: the user-rule failure diagnostic is the exact kb/user-rules-error string.
  (it "turns a failing user rulebase into confirm"
    (let ((nshell.feature.kb:*user-classify-rulebase*
            (nshell.feature.kb:make-user-classify-rulebase
             '(((nshell.feature.kb::classify ?c :safe "user/broken" "broken")
                (nshell.feature.kb::undefined-predicate ?c))))))
      (let ((result (%kb-classify-line "ls")))
        (expect (nshell.feature.assistant:assistant-safety-result-classification result)
                :to-be :confirm)
        (expect (%kb-rule-names result) :to-equal '("kb/user-rules-error"))))))

(describe "knowledge-base evaluation budget"
  ;; Retained: the inference-limit failure must report the exact kb/evaluation-limit diagnostic.
  (it "blocks when the built-in rules exceed the inference budget"
    (let ((nshell.feature.kb:*classify-max-inferences* 1))
      (let ((result (%kb-classify-line "ls")))
        (expect (nshell.feature.assistant:assistant-safety-result-classification result)
                :to-be :block)
        (expect (%kb-rule-names result) :to-equal '("kb/evaluation-limit"))))))

(describe "knowledge-base diagnose/typo"
  ;; The proposal/02 E_COMMAND_NOT_FOUND example.  t/golden has no runner
  ;; until P1-7b, so the same input and fixes are fixed here.
  ;; Retained: proposal/02 fixes the exact typo suggestion and diagnostic text.
  (it "proposes the proposal/02 fix for gti status"
    (expect (nshell.feature.kb:diagnose-typo
             :input "gti status" :status 127 :command-start 0 :command-end 3
             :known-commands '("git" "ls" "cat" "grep"))
            :to-equal '((:input "git status" :why "edit distance 1"
                         :rule "diagnose/typo"))))

  ;; Retained: tie ordering and the exact "edit distance 2" diagnostic are fixed output text.
  (it "keeps only the nearest fixes and ignores far names and other statuses"
    (flet ((inputs (input end known)
             (mapcar (lambda (fix) (getf fix :input))
                     (nshell.feature.kb:diagnose-typo
                      :input input :status 127 :command-start 0 :command-end end
                      :known-commands known))))
      ;; sl is one transposition from ls and two edits from sed and ssh.
      (expect (inputs "sl -a" 2 '("ssh" "ls" "sed" "make")) :to-equal '("ls -a"))
      ;; The builtin ai is two edits from gti, git one.
      (expect (inputs "gti status" 3 '("ai" "git" "at"))
              :to-equal '("git status"))
      ;; Every fix at the nearest distance is kept, in name order.
      (expect (inputs "gti status" 3 '("gtx" "ai" "git" "gt"))
              :to-equal '("git status" "gt status" "gtx status"))
      ;; With nothing one edit away, the names two edits away are the fixes.
      (expect (nshell.feature.kb:diagnose-typo
               :input "sl -a" :status 127 :command-start 0 :command-end 2
               :known-commands '("ssh" "sed" "make"))
              :to-equal '((:input "sed -a" :why "edit distance 2" :rule "diagnose/typo")
                          (:input "ssh -a" :why "edit distance 2" :rule "diagnose/typo"))))
    (expect (nshell.feature.kb:diagnose-typo
             :input "gti status" :status 1 :command-start 0 :command-end 3
             :known-commands '("git"))
            :to-equal nil)
    (expect (nshell.feature.kb:diagnose-typo
             :input "gti status" :status 127 :command-start 0 :command-end 3
             :known-commands nil)
            :to-equal nil)))

(describe "knowledge-base failure diagnosis"
  (it "uses status facts without captured output"
    (dolist (case (list (list 126 "diagnose/not-executable") (list 127 "diagnose/not-found") (list 130 "diagnose/interrupted")))
      (expect (second case) :to-equal
              (getf (nshell.feature.kb:diagnose-failure :status (first case) :output nil) :rule)))
    (expect nil :to-be (nshell.feature.kb:diagnose-failure :status 1 :output nil)))
  (it "diagnoses a known syntax error without output"
    (expect "diagnose/syntax" :to-equal
            (getf (nshell.feature.kb:diagnose-failure :status 2 :output nil :syntax-error-p t) :rule)))
  (it "diagnoses an observed missing path without output"
    (expect "diagnose/missing-path" :to-equal
            (getf (nshell.feature.kb:diagnose-failure :status 1 :output nil :missing-path-p t) :rule)))
  (it "requires output for non-fast-forward diagnosis"
    (expect nil :to-be (nshell.feature.kb:diagnose-failure :status 1 :input "git push" :output nil))
    (expect nil :to-be (nshell.feature.kb:diagnose-failure :status 0 :input "git push" :output "non-fast-forward"))
    (expect nil :to-be (nshell.feature.kb:diagnose-failure :status 1 :input "git pushy" :output "non-fast-forward"))
    (expect "diagnose/non-fast-forward" :to-equal
            (getf (nshell.feature.kb:diagnose-failure :status 1 :input "git push" :output "non-fast-forward") :rule))))

(defun %kb-read-line (line)
  (etypecase line
    (string (nshell.domain.parsing:read-submission
             line :reader-context (nshell.domain.parsing:submission-reader-context line)))
    ((satisfies nshell.domain.parsing:command-node-p) line)))

(defun %kb-heredoc-ast (body expand-p)
  (nshell.domain.parsing:make-command-node
   "cat" nil nil nil nil
   (list (nshell.domain.parsing:make-ast-redirect-entry
          :here-document 0
          (nshell.domain.parsing:make-redirect-heredoc-target
           (nshell.domain.parsing:make-command-arg "EOF" (unless expand-p :single))
           body expand-p nil nil)
          nil 0))))

(defun %kb-walk-subjects (thunk)
  "Call THUNK with a subject visitor bound; return THUNK's values and, after
them, the (SUBJECT . RUNS-P) pairs the walk described, in order."
  (let ((seen '()))
    (let ((values (let ((nshell.feature.assistant::*assistant-subject-visitor*
                          (lambda (subject runs-p)
                            (push (cons (copy-list subject) runs-p) seen))))
                    (multiple-value-list (funcall thunk)))))
      (values-list (append values (list (nreverse seen)))))))

(defun %kb-alias-context ()
  (let ((context (make-test-shell-context)))
    (setf (gethash "del" (nshell.application:shell-context-alias-table context))
          "rm -f")
    context))

(describe "knowledge-base effects follow the classifier's walk"
  ;; Fixed substitution cases share the generated read and delete effect predicate.
  (it "collects the effects of the commands in substitutions"
    (flet ((effects-p (line expected)
             (equal expected (nshell.feature.assistant:command-effects (%kb-read-line line)))))
      (expect t :to-be (effects-p "echo $(rm victim)" '((nshell.feature.kb::deletes "victim"))))
      (expect t :to-be (and (effects-p "echo $(cat fixture)" (quote ((nshell.feature.kb::reads "fixture"))))
                              (effects-p "cat <<< $(cat fixture)" (quote ((nshell.feature.kb::reads "fixture"))))))
      (expect t :to-be (effects-p "cat <(cat f) > out"
                                  '((nshell.feature.kb::reads "f")
                                    (nshell.feature.kb::writes "out"))))
      ;; The body of a quoted here-document is passed on as written; only
      ;; an unquoted one runs its substitutions.
      (expect t :to-be (effects-p (%kb-heredoc-ast "$(cat fixture)" nil) nil))
      (expect t :to-be (effects-p (%kb-heredoc-ast "$(cat fixture)" t)
                                  '((nshell.feature.kb::reads "fixture"))))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "f-~a" word)))
          (and (effects-p (format nil "echo $(rm ~a)" path)
                          (list (list 'nshell.feature.kb::deletes path)))
               (and (effects-p (format nil "echo $(cat ~a)" path)
                               (list (list (quote nshell.feature.kb::reads) path)))
                    (effects-p (format nil "cat <<< $(cat ~a)" path)
                               (list (list (quote nshell.feature.kb::reads) path))))
               (effects-p (%kb-heredoc-ast (format nil "$(cat ~a)" path) nil) nil)
               (effects-p (%kb-heredoc-ast (format nil "$(cat ~a)" path) t)
                          (list (list 'nshell.feature.kb::reads path))))))))

  ;; Fixed and generated paths share the existing and unexecuted alias predicates.
  (it "follows an alias of the context to the command it runs"
    (let ((resolve (nshell.application:assistant-command-resolver (%kb-alias-context)))
          (new-resolve (nshell.application:assistant-command-resolver (make-test-shell-context))))
      (flet ((alias-p (line resolver expected-effects expected-rules)
               (multiple-value-bind (effects result)
                   (nshell.feature.assistant:command-effects (%kb-read-line line) :resolve resolver)
                 (and (equal effects expected-effects)
                      (equal (%kb-rule-names result) expected-rules)))))
        (expect t :to-be (alias-p "del victim" resolve
                                  '((nshell.feature.kb::deletes "victim")) '("classify/delete")))
        ;; An alias the same input defines has not run when the line is
        ;; judged: neither the verdict nor the effects see its expansion.
        (expect t :to-be (alias-p "alias del2='rm -f'; del2 victim" new-resolve
                                  nil '("classify/unknown-command")))
        (check-property (:trials 50)
          ((word (gen-shell-word :max-length 8)))
          (let ((path (format nil "target-~a" word)))
            (and (alias-p (format nil "del ~a" path) resolve
                          (list (list 'nshell.feature.kb::deletes path)) '("classify/delete"))
                 (alias-p (format nil "alias del2='rm -f'; del2 ~a" path) new-resolve
                          nil '("classify/unknown-command"))))))))

  ;; Fixed corpus lines and generated operands share the classifier/effect walk comparison.
  (it "collects effects from exactly the subjects the classifier judges"
    (let ((context (%kb-alias-context)))
      (flet ((agrees-p (line)
               (let ((resolve (nshell.application:assistant-command-resolver context))
                     (input (%kb-read-line line)))
                 (multiple-value-bind (verdict judged)
                     (%kb-walk-subjects
                      (lambda () (nshell.feature.assistant:classify-ast input :resolve resolve)))
                   (multiple-value-bind (effects result walked)
                       (%kb-walk-subjects
                        (lambda () (nshell.feature.assistant:command-effects input :resolve resolve)))
                     ;; The effect walk is the classifier's walk and includes only run subjects.
                     (and (equal walked judged)
                          (eq (nshell.feature.assistant:assistant-safety-result-classification result)
                              (nshell.feature.assistant:assistant-safety-result-classification verdict))
                          (equal (nshell.feature.assistant:assistant-safety-result-reasons result)
                                 (nshell.feature.assistant:assistant-safety-result-reasons verdict))
                          (equal effects
                                 (remove-duplicates
                                  (loop for (subject . runs-p) in judged
                                        when runs-p
                                          append (apply #'nshell.feature.kb:subject-effects subject))
                                  :test #'equal :from-end t))))))))
        (dolist (line (list "echo $(rm victim)" "cat a | wc -l > out" "ls; rm -r build"
                            "(| (git status --short) (wc -l))" "(rm -rf build)"
                            "env FOO=1 rm x" "sh -c 'cat f'" "sudo rm x" "timeout 5 cat f"
                            "del victim" "cat <(cat f)" "command -v ls" "foo rm -rf x"
                            (%kb-heredoc-ast "$(rm victim)" nil)
                            (%kb-heredoc-ast "$(rm victim)" t)))
          (expect (list line t) :to-equal (list line (agrees-p line))))
        (check-property (:trials 50)
          ((word (gen-shell-variable-name)))
          (let ((path (format nil "target-~a" word)))
            (and (agrees-p (format nil "echo $(rm ~a)" path))
                 (agrees-p (format nil "cat ~a | wc -l > out" path))
                 (agrees-p (format nil "del ~a" path))))))))

  ;; Fixed and generated operands share the non-executed subject effect predicate.
  (it "gives no effects to commands it judges but the line does not run"
    ;; The walk judges the command named in the operands as if it ran:
    ;; echo prints it, and what foo does with it is unknown.
    (flet ((no-effects-p (line)
             (multiple-value-bind (effects result judged)
                 (%kb-walk-subjects
                  (lambda ()
                    (nshell.feature.assistant:command-effects
                     (%kb-read-line line)
                     :resolve (nshell.application:assistant-command-resolver
                               (make-test-shell-context)))))
               (declare (ignore result))
               (and (notevery #'cdr judged) (null effects)))))
      (dolist (line '("echo rm x" "foo rm -rf x"))
        (expect (list line t) :to-equal (list line (no-effects-p line))))
      (check-property (:trials 50)
        ((word (gen-shell-word :max-length 8)))
        (let ((path (format nil "target-~a" word)))
          (and (no-effects-p (format nil "echo rm ~a" path))
               (no-effects-p (format nil "foo rm -rf ~a" path))))))))
