(in-package #:nshell/test)

(defun %test-classify-ast (node &rest options)
  "Classify NODE as it would run in a fresh shell context, with no shell
functions or aliases: the executor's resolution of that context decides
which commands are builtins."
  (apply #'nshell.feature.assistant:classify-ast node
         :resolve (nshell.application:assistant-command-resolver
                   (make-test-shell-context))
         options))

(defun %test-safety-stage-node (code)
  "Return the command node for CODE: s is ls (safe), c is rm -f file
(confirm), b is rm -rf / (block)."
  (ecase code
    (#\s (nshell.domain.parsing:make-command-node "ls" '()))
    (#\c (nshell.domain.parsing:make-command-node "rm" '("-f" "file")))
    (#\b (nshell.domain.parsing:make-command-node "rm" '("-rf" "/")))))

(defun %test-safety-stage-level (codes)
  "Return the most restrictive level for CODES, an independent rank model
over the s/c/b stages: safe < confirm < block."
  (let ((ranks (map 'list (lambda (code)
                            (ecase code
                              (#\s 0)
                              (#\c 1)
                              (#\b 2)))
                    codes)))
    (nth (reduce #'max ranks) '(:safe :confirm :block))))


(describe "assistant-safety-classifier-contracts"
  ;; Retained: 20 spellings (rm -rf / > out, rm -fr /, rm -R /, rm -fR /,
  ;; rm -ifr /, rm --recursive /, rm -fr ., rm -R ~, rm -fr /*, rm -R $HOME,
  ;; "rm" -fr /, the sudo/command/env/DUMMY wrapper rows, sh -c 'rm -fr /',
  ;; eval 'rm -fr /', and the $(git push)/$(rm -fr /) substitution rows) all
  ;; classify :block.
  (it "P1 preserves block across redirects wrappers and recursive short options"
    (let ((cases '("rm -rf / > out" "rm -fr /" "rm -R /" "rm -fR /"
                   "rm -ifr /" "rm --recursive /" "rm -fr ." "rm -R ~"
                   "rm -fr /*" "rm -R $HOME" "\"rm\" -fr /"
                   "sudo -u root rm -fr / > out" "command rm -R / > out"
                   "env DUMMY=1 rm -fr / > out" "DUMMY=1 rm -fr / > out"
                   "sh -c 'rm -fr /' > out" "eval 'rm -fr /' > out"
                   "rm -rf / $(git push)" "ls > out $(rm -fr /)"
                   "ls | rm -fr / > out")))
      (cl-weave:expect-assertions (* 2 (length cases)))
      (dolist (line cases)
        (let ((parsed (nshell.domain.parsing:parse-command-line line)))
          (expect (nshell.domain.parsing:parse-complete-p parsed) :to-be-truthy)
          (expect :block :to-be
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast
                    (nshell.domain.parsing:parse-result-ast parsed))))))))

  ;; Retained: the eight-row table ls :safe, ls > out :confirm, rm -f / :confirm,
  ;; rm -- -rf / :confirm, rm -- --recursive / :confirm, rm -fr file :confirm,
  ;; command ls > out :confirm and echo $(ls) :safe keeps "--" operands out of
  ;; option grammar.
  (it "P1 keeps safe and confirm controls without treating operands as options"
    (let ((cases '(("ls" :safe) ("ls > out" :confirm) ("rm -f /" :confirm)
                   ("rm -- -rf /" :confirm) ("rm -- --recursive /" :confirm)
                   ("rm -fr file" :confirm)
                   ("command ls > out" :confirm) ("echo $(ls)" :safe))))
      (cl-weave:expect-assertions (* 2 (length cases)))
      (dolist (case cases)
        (let ((parsed (nshell.domain.parsing:parse-command-line (first case))))
          (expect (nshell.domain.parsing:parse-complete-p parsed) :to-be-truthy)
          (expect (second case) :to-be
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast
                    (nshell.domain.parsing:parse-result-ast parsed))))))))

  ;; Retained: the eight required AST shapes rm -rf / and rm -rf $HOME :block,
  ;; git push --force, dd if=input of=/dev/disk1 and curl | sh :confirm, and
  ;; ls, git status, grep needle file :safe.
  ;; Property: grep with generated ordinary operands remains safe.
  (it "classifies the required command AST cases"
    (flet ((command (name &rest args)
             (nshell.domain.parsing:make-command-node name args))
           (classified-p (node expected)
             (eq expected
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (%test-classify-ast node)))))
      (expect t :to-be (classified-p (command "rm" "-rf" "/") :block))
      (expect t :to-be (classified-p (command "rm" "-rf" "$HOME") :block))
      (expect t :to-be (classified-p (command "git" "push" "--force") :confirm))
      (expect t :to-be (classified-p (command "dd" "if=input" "of=/dev/disk1") :confirm))
      (expect t :to-be
              (classified-p (nshell.domain.parsing:make-pipeline-node
                             (list (command "curl" "https://example.invalid/script")
                                   (command "sh")))
                            :confirm))
      (expect t :to-be (classified-p (command "ls") :safe))
      (expect t :to-be (classified-p (command "git" "status") :safe))
      (expect t :to-be (classified-p (command "grep" "needle" "file") :safe))
      (check-property (:trials 50)
          ((needle (gen-shell-variable-name)) (path (gen-shell-variable-name)))
        (classified-p (command "grep" needle path) :safe))))

  ;; Retained: "/bin/rm -rf /", "/usr/bin/rm -rf ~", "git push" and
  ;; "/usr/bin/git push" keep their block/confirm decision despite the path.
  ;; Property: an absolute parent path generated from a shell word keeps the rm
  ;; basename rule, so "<generated>/rm -rf /" is :block.
  (it "matches named rules by command basename"
    (dolist (case '( ("/bin/rm -rf /" :block)
                     ("/usr/bin/rm -rf ~" :block)
                     ("git push" :confirm)
                     ("/usr/bin/git push" :confirm)))
      (with-complete-ast (ast (first case))
        (expect (second case) :to-be
                (nshell.feature.assistant:assistant-safety-result-classification
                 (%test-classify-ast ast)))))
    (check-property (:trials 100)
        ((component (gen-shell-word :min-length 1 :max-length 8)))
      (eq :block
          (nshell.feature.assistant:assistant-safety-result-classification
           (%test-classify-ast
            (nshell.domain.parsing:make-command-node
             (format nil "/tmp/~A/rm" component) '("-rf" "/")))))))

  ;; Retained: rm -rf / is :block, so the root-recursive delete rule wins over
  ;; the generic delete :confirm row.
  (it "keeps root-recursive delete ahead of generic delete"
    (let ((result
            (%test-classify-ast
             (nshell.domain.parsing:make-command-node "rm" '("-rf" "/")))))
      (expect :block :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               result))))

  ;; Retained: a pipeline of ls (safe) and rm file (confirm) is :confirm.
  ;; Property: for a generated string over s/c/b stages, the pipeline verdict is
  ;; the independent max rank safe < confirm < block.
  (it "uses the most restrictive stage in a pipeline"
    (flet ((check-pipeline (nodes expected)
             (eq expected
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (nshell.feature.assistant:classify-pipeline
                   (nshell.domain.parsing:make-pipeline-node nodes))))))
      (expect t :to-be
              (check-pipeline
               (list (nshell.domain.parsing:make-command-node "ls" nil)
                     (nshell.domain.parsing:make-command-node "rm" '("file")))
               :confirm))
      (check-property (:trials 100)
          ((stages (gen-string :min-length 1 :max-length 6
                               :characters "scb")))
        (check-pipeline (map 'list #'%test-safety-stage-node stages)
                        (%test-safety-stage-level stages)))))

  ;; Retained: "git log && ls" is :safe, "ls && rm -rf /" is :block and
  ;; "git status; curl http://example.com" is :confirm.
  ;; Property: a generated s/c/b stage sequence with generated :semi/:and/:or
  ;; separators is classified at the independent max rank.
  (it "classifies parsed command sequences by their most restrictive stage"
    (with-complete-ast (safe-ast "git log && ls")
      (expect (nshell.domain.parsing:sequence-node-p safe-ast)
              :to-be-truthy)
      (expect :safe :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast safe-ast))))
    (with-complete-ast (blocked-ast "ls && rm -rf /")
      (expect :block :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast blocked-ast))))
    (with-complete-ast (confirmed-ast "git status; curl http://example.com")
      (expect :confirm :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast confirmed-ast))))
    (check-property (:trials 100)
        ((stages (gen-string :min-length 1 :max-length 6
                             :characters "scb"))
         (separator-codes (gen-string :min-length 5 :max-length 5
                                      :characters "soa")))
      (let* ((commands (map 'list #'%test-safety-stage-node stages))
             (separators
               (map 'list (lambda (code)
                            (ecase code
                              (#\s :semi) (#\o :or) (#\a :and)))
                    (subseq separator-codes 0 (1- (length stages)))))
             (sequence
               (nshell.domain.parsing:make-sequence-node commands separators)))
        (eq (%test-safety-stage-level stages)
            (nshell.feature.assistant:assistant-safety-result-classification
             (%test-classify-ast sequence))))))

  ;; Retained: NIL is the single unsupported AST input this test specifies.
  (it "returns block as a value for unsupported AST input"
    (let ((result (%test-classify-ast nil)))
      (expect :block :to-be
               (nshell.feature.assistant:assistant-safety-result-classification
               result))))
  ;; Retained: the 25 reader-form verdicts include (^ls) :safe, (rm -rf /)
  ;; :block, (^rm -rf marker-dir) :confirm, (|rm| -rf /) :block,
  ;; (^ls > /tmp/marker) :confirm, (unknown-form value) :confirm, the :unknown
  ;; list :confirm and (^ls) (^rm -rf /) :block.
  (it "classifies S-expression command forms before execution"
    (labels ((classification (source)
               (nshell.feature.assistant:assistant-safety-result-classification
                (%test-classify-ast
                 (first
                  (nshell.domain.parsing:read-submission
                   source :reader-context :sexp)))))
             (reader-result (source)
               (first
                (nshell.domain.parsing:read-submission
                 source :reader-context :auto)))
             (reader-result-classification (reader-result)
               (nshell.feature.assistant:assistant-safety-result-classification
                (%test-classify-ast reader-result)))
             (legacy-classification (source)
               (nshell.feature.assistant:assistant-safety-result-classification
                (%test-classify-ast
                 (nshell.domain.parsing:parse-result-ast
                  (nshell.domain.parsing:parse-command-line source))))))
      (cl-weave:expect-assertions 25)
      (expect :confirm :to-be (classification "(ls)"))
      (expect :safe :to-be (classification "(^ls)"))
      (expect :block :to-be (classification "(rm -rf /)"))
      (expect :block :to-be (classification "(| (ls) (rm -rf /))"))
      (expect :block :to-be (classification "(cat <(rm -rf /))"))
      (progn
        (expect :block :to-be (classification "(^rm -rf /)"))
        (expect :confirm :to-be (classification "(^rm -rf marker-dir)"))
        (expect :confirm :to-be (legacy-classification "rm -rf marker-dir"))
        (expect :confirm :to-be (classification "(^rm -- -rf marker-dir)")))
      (expect :block :to-be (classification "(|rm| -rf /)"))
      (expect :confirm :to-be (classification "(^ls > /tmp/marker)"))
      (expect :confirm :to-be
              (classification "(^printf value >> /tmp/marker)"))
      (expect :confirm :to-be
              (classification "(| (^ls > /tmp/marker) (^cat))"))
      (expect :confirm :to-be (classification "(unknown-form value)"))
      (expect :block :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast
                (nshell.domain.parsing:read-submission
                 "(^ls) (^rm -rf /)" :reader-context :sexp))))
      (expect :confirm :to-be (legacy-classification "ls > /tmp/marker"))
      (expect :confirm :to-be (nshell.feature.assistant:assistant-safety-result-classification (%test-classify-ast (list :unknown "form"))))
      (let* ((result (reader-result "ls"))
             (form (nshell.domain.parsing:reader-result-form result)))
        (expect (nshell.domain.parsing:command-node-p form) :to-be-truthy)
        (expect :safe :to-be (reader-result-classification result)))
      (let* ((result (reader-result "ls > /tmp/marker"))
             (form (nshell.domain.parsing:reader-result-form result)))
        (expect (nshell.domain.parsing:command-node-p form) :to-be-truthy)
        (expect :confirm :to-be (reader-result-classification result)))
      (let* ((result (reader-result "ls > /tmp/marker | cat"))
             (form (nshell.domain.parsing:reader-result-form result)))
        (expect (nshell.domain.parsing:pipeline-node-p form) :to-be-truthy)
        (expect :confirm :to-be (reader-result-classification result)))
      (let* ((result (reader-result "ls ; cat > /tmp/marker"))
             (form (nshell.domain.parsing:reader-result-form result)))
        (expect (nshell.domain.parsing:sequence-node-p form) :to-be-truthy)
        (expect :confirm :to-be (reader-result-classification result)))))
  ;; Retained: the 18-row value-form table keeps ,(f)/,@(f)/,(CLOSE ...) at
  ;; :confirm, ,HOME/,"x"/,42/:key at :safe, and ,(^rm -rf /)/,@(^rm -rf /)
  ;; at :block.
  (it "classifies the Lisp value forms of bare-line commands by their contents"
    (labels ((classification (source)
               (let ((results (nshell.domain.parsing:read-submission
                               source :reader-context :auto)))
                 (nshell.feature.assistant:assistant-safety-result-classification
                  (%test-classify-ast (if (rest results) results (first results)))))))
      (dolist (case '(("echo ,(CLOSE (OPEN \"m\" :DIRECTION :OUTPUT))" :confirm)
                      ("echo ,@(LIST (CLOSE (OPEN \"m\" :DIRECTION :OUTPUT)))" :confirm)
                      ("cat ,(f)" :confirm)
                      ("ls ,@(f)" :confirm)
                      ("printf %s ,(f)" :confirm)
                      ("echo \",(f)\"" :confirm)
                      ("ls | cat ,(f)" :confirm)
                      ("echo ,@(f) | cat" :confirm)
                      ("ls ; echo ,(f)" :confirm)
                      ("echo ,(f) && ls" :confirm)
                      ("echo ,(^rm -rf /)" :block)
                      ("echo ,@(^rm -rf /)" :block)
                      ("(^echo ,(^rm -rf /))" :block)
                      ("echo ,HOME" :safe)
                      ("echo ,\"x\"" :safe)
                      ("echo ,42" :safe)
                      ("echo ,:key" :safe)
                      ("echo $HOME" :safe)))
        (destructuring-bind (source expected) case
          (expect (list source (classification source))
                  :to-equal (list source expected))))))
  ;; Fixed cases cover command substitutions and Lisp reader evaluation.
  ;; Property: command substitution with a generated operand is never safe.
  (it "keeps every other form that runs code at confirm or above"
    ;; The Enter verdict: input the reader refuses (#.) is block.
    (labels ((classification (source)
               (with-repl-test-state
                 (nshell.presentation::%assistant-proposal-level source)))
             (at-least-confirm-p (source)
               (not (null (member (classification source) '(:confirm :block))))))
      (dolist (source (list "echo $(touch m)" "cat <(touch m)" "echo x | tee >(touch m)"
                            "echo `touch m`"
                            (format nil "cat <<EOF~%$(touch m)~%EOF")
                            "(progn (f))" "(let ((x 1)) (f x))" "(eval '(f))"
                            "(echo #.(f))"))
        (expect (list source (at-least-confirm-p source))
                :to-equal (list source t)))
      (check-property (:trials 50)
          ((name (gen-shell-variable-name)))
        (at-least-confirm-p (format nil "echo $(touch ~a)" name)))))
  ;; Retained: this verifies the fixed order and shape of reader/classifier calls.
  ;; The mocked read-submission/classify-ast wiring fixes the reader
  ;; contexts (:sexp :auto :bare-line :auto :auto), four reader-result inputs,
  ;; (^rm -rf /) :block, "ls > /tmp/marker" :confirm and "(^ls) (^rm -rf /)"
  ;; :parse-error.
  (it "routes S-expression proposals and agent steps through reader results"
    (let ((original-reader
            (symbol-function
             (find-symbol "READ-SUBMISSION" "NSHELL.DOMAIN.PARSING")))
          (original-classifier
            (symbol-function
             (find-symbol "CLASSIFY-AST" "NSHELL.FEATURE.ASSISTANT")))
          (reader-contexts nil)
          (classified-inputs nil)
          (classification-depth 0))
      (with-temporary-function
          ('nshell.domain.parsing:read-submission
           (lambda (source &key reader-context)
             (push reader-context reader-contexts)
             (funcall original-reader source :reader-context reader-context)))
        (with-temporary-function
            ('nshell.feature.assistant:classify-ast
             (lambda (input &rest options)
               (when (zerop classification-depth)
                 (push input classified-inputs))
               (incf classification-depth)
               (unwind-protect
                    (apply original-classifier input options)
                 (decf classification-depth))))
          (cl-weave:expect-assertions 19)
          (multiple-value-bind (status classification reason)
              (nshell.presentation::%assistant-proposal-assessment
               "(^rm -rf /)")
            (expect :classified :to-be status)
            (expect nil :to-be reason)
            (expect :block :to-be
                    (nshell.feature.assistant:assistant-safety-result-classification
                     classification)))
          (let ((step (nshell.application::%agent-step-from-text "(^rm -rf /)")))
            (expect :awaiting-approval :to-be
                    (nshell.application:agent-step-status step))
            (expect :block :to-be
                    (nshell.feature.assistant:assistant-safety-result-classification
                     (nshell.application:agent-step-classification step)))
            (expect (nshell.domain.parsing:command-node-p
                     (nshell.application:agent-step-ast step)) :to-be-truthy)
            (expect "rm" :to-equal
                    (nshell.domain.parsing:command-node-command
                     (nshell.application:agent-step-ast step)))
            (expect (nshell.domain.parsing:command-node-force-external-p
                     (nshell.application:agent-step-ast step)) :to-be-truthy))
          (multiple-value-bind (status classification reason)
              (nshell.presentation::%assistant-proposal-assessment
               "ls > /tmp/marker")
            (expect :classified :to-be status)
            (expect nil :to-be reason)
            (expect :confirm :to-be
                    (nshell.feature.assistant:assistant-safety-result-classification
                     classification)))
          (let ((step (nshell.application::%agent-step-from-text
                       "ls > /tmp/marker")))
            (expect :awaiting-approval :to-be
                    (nshell.application:agent-step-status step))
            (expect :confirm :to-be
                    (nshell.feature.assistant:assistant-safety-result-classification
                     (nshell.application:agent-step-classification step)))
            (expect
              (and
               (nshell.domain.parsing:command-node-p
                (nshell.application:agent-step-ast step))
               (nshell.domain.parsing:command-node-redirects
                (nshell.application:agent-step-ast step)))
              :to-be-truthy))
          (let ((step (nshell.application::%agent-step-from-text
                       "(^ls) (^rm -rf /)")))
            (expect :parse-error :to-be
                    (nshell.application:agent-step-status step))
            (expect nil :to-be
                    (nshell.application:agent-step-ast step)))
          (expect (list :sexp :auto :bare-line :auto :auto) :to-equal
                  (nreverse reader-contexts))
          (let ((reader-result-inputs (nreverse classified-inputs)))
            (expect 4 :to-equal (length reader-result-inputs))
            (expect
              (every
               (lambda (input)
                 (and (consp input)
                      (every (function nshell.domain.parsing:reader-result-p)
                             input)))
               reader-result-inputs)
              :to-be-truthy))))))
)

  ;; Retained: command rm -rf / and builtin eval rm -rf / are :block, find
  ;; . -delete and ls > out.txt are :confirm, git log, git branch --list and
  ;; git remote -v stay :safe.
  (it "fails closed through command wrappers and strictens the safe allowlist"
    (dolist (case '( ("command rm -rf /" :block)
                     ("builtin eval rm -rf /" :block)
                     ("find . -delete" :confirm)
                     ("ls > out.txt" :confirm)
                     ("git log" :safe)
                     ("git branch --list" :safe)
                     ("git remote -v" :safe)))
      (with-complete-ast (ast (first case))
        (expect (second case) :to-be
                 (nshell.feature.assistant:assistant-safety-result-classification
                 (%test-classify-ast ast))))))

  ;; Fixed cases cover the git read-only allowlist and unsafe options.
  ;; Property: diff output options with generated destinations require confirmation.
  (it "keeps git read-only safety as an argument allowlist"
    (flet ((classified-p (command expected)
             (let ((parsed (nshell.domain.parsing:parse-command-line command)))
               (and (nshell.domain.parsing:parse-complete-p parsed)
                    (eq expected
                        (nshell.feature.assistant:assistant-safety-result-classification
                         (%test-classify-ast
                          (nshell.domain.parsing:parse-result-ast parsed))))))))
      (dolist (case '(("git status" :safe)
                      ("git log" :safe)
                      ("git diff" :safe)
                      ("git diff --output=x" :confirm)
                      ("git diff -o x" :confirm)
                      ("git diff --output-directory=x" :confirm)
                      ("git diff --ext-diff" :confirm)
                      ("git diff --textconv" :confirm)
                      ("git log --output=x" :confirm)
                      ("git -c core.fsmonitor=true status" :confirm)
                      ("git status --exec-path" :confirm)
                      ("git status --upload-pack=helper" :confirm)
                      ("git commit -m message" :confirm)))
        (expect t :to-be (classified-p (first case) (second case))))
      (check-property (:trials 50)
          ((name (gen-shell-variable-name)))
        (classified-p (format nil "git diff --output=~a" name) :confirm))))

  ;; Fixed cases cover the branch listing grammar and mutation options.
  ;; Property: generated branch names are safe as list patterns and otherwise
  ;; require confirmation after the option terminator.
  (it "limits git branch safety to an explicit listing grammar"
    (flet ((classified-p (command expected)
             (let ((parsed (nshell.domain.parsing:parse-command-line command)))
               (and (nshell.domain.parsing:parse-complete-p parsed)
                    (eq expected
                        (nshell.feature.assistant:assistant-safety-result-classification
                         (%test-classify-ast
                          (nshell.domain.parsing:parse-result-ast parsed))))))))
      (let ((cases '(("git branch" :safe)
                     ("git branch --list" :safe)
                     ("git branch --list feature/*" :safe)
                     ("git branch --list -- -topic" :safe)
                     ("git branch new-name" :confirm)
                     ("git branch new-name HEAD" :confirm)
                     ("git branch -l new-name" :confirm)
                     ("git branch --" :safe)
                     ("git branch -- new-name" :confirm)
                     ("git branch --list -d topic" :confirm)
                     ("git branch -m old new" :confirm)
                     ("git branch --set-upstream-to=origin/main topic" :confirm))))
        (cl-weave:expect-assertions (length cases))
        (dolist (case cases)
          (expect t :to-be (classified-p (first case) (second case)))))
      (check-property (:trials 50)
          ((name (gen-shell-variable-name)))
        (and (classified-p (format nil "git branch --list ~a" name) :safe)
             (classified-p (format nil "git branch -- ~a" name) :confirm)))))

  ;; Fixed cases cover the remote listing and subcommand grammar.
  ;; Property: removing any generated remote name requires confirmation.
  (it "limits git remote safety to listing without a subcommand"
    (flet ((classified-p (command expected)
             (let ((parsed (nshell.domain.parsing:parse-command-line command)))
               (and (nshell.domain.parsing:parse-complete-p parsed)
                    (eq expected
                        (nshell.feature.assistant:assistant-safety-result-classification
                         (%test-classify-ast
                          (nshell.domain.parsing:parse-result-ast parsed))))))))
      (let ((cases '(("git remote" :safe)
                     ("git remote -v" :safe)
                     ("git remote --verbose" :safe)
                     ("git remote remove origin" :confirm)
                     ("git remote rm origin" :confirm)
                     ("git remote add origin local-repo" :confirm)
                     ("git remote rename origin backup" :confirm)
                     ("git remote set-url origin local-repo" :confirm)
                     ("git remote -v remove origin" :confirm)
                     ("git remote update" :confirm)
                     ("git remote get-url origin" :confirm))))
        (cl-weave:expect-assertions (length cases))
        (dolist (case cases)
          (expect t :to-be (classified-p (first case) (second case)))))
      (check-property (:trials 50)
          ((name (gen-shell-variable-name)))
        (classified-p (format nil "git remote remove ~a" name) :confirm))))

  ;; Retained: source echo, source ls, source git log, source, source
  ;; script.sh, source rm -rf /, command source echo and builtin source echo
  ;; are :confirm, source $(echo echo) is :confirm and source $(rm -rf /) is
  ;; :block.
  (it "requires confirmation for source without treating filenames as commands"
    (let ((cases '(("source echo" :confirm)
                   ("source ls" :confirm)
                   ("source git log" :confirm)
                   ("source" :confirm)
                   ("source script.sh" :confirm)
                   ("source rm -rf /" :confirm)
                   ("command source echo" :confirm)
                   ("builtin source echo" :confirm)
                   ("source $(echo echo)" :confirm)
                   ("source $(rm -rf /)" :block))))
      (cl-weave:expect-assertions (* 2 (length cases)))
      (dolist (case cases)
        (let ((parsed (nshell.domain.parsing:parse-command-line (first case))))
          (expect (nshell.domain.parsing:parse-complete-p parsed) :to-be-truthy)
          (expect (second case) :to-be
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast
                    (nshell.domain.parsing:parse-result-ast parsed))))))))

  ;; Fixed cases cover safe git log and show argument grammar.
  ;; Property: generated path operands remain safe after the option terminator.
  (it "preserves the existing safe git log and show argument grammar"
    (flet ((safe-p (text)
             (let ((parsed (nshell.domain.parsing:parse-command-line text)))
               (and (nshell.domain.parsing:parse-complete-p parsed)
                    (eq :safe
                        (nshell.feature.assistant:assistant-safety-result-classification
                         (%test-classify-ast
                          (nshell.domain.parsing:parse-result-ast parsed))))))))
      (let ((cases '("git log" "git log --oneline -n 5"
                     "git log --format=%h HEAD -- file"
                     "git log --graph --all"
                     "git show" "git show --pretty=oneline HEAD"
                     "git show --format %h -- file")))
        (cl-weave:expect-assertions (length cases))
        (dolist (text cases)
          (expect t :to-be (safe-p text))))
      (check-property (:trials 50)
          ((path (gen-shell-variable-name)))
        (and (safe-p (format nil "git log --format=%h HEAD -- ~a" path))
             (safe-p (format nil "git show --format %h -- ~a" path))))))

  ;; Retained: find -fprint/-fprintf/-fls/-okdir, rg --pre=helper and
  ;; rg --search-zip are :confirm, as are "$(echo rm) -rf /", "`echo rm` -rf /"
  ;; and "echo `rm -rf /`".
  (it "blocks find output actions and command substitutions in command position"
    (dolist (text '("find . -fprint output" "find . -fprintf output %p"
                    "find . -fls output" "find . -okdir rm {} \\;"
                    "rg --pre=helper needle" "rg --search-zip needle"))
      (with-complete-ast (ast text)
        (expect :confirm :to-be
                (nshell.feature.assistant:assistant-safety-result-classification
                 (%test-classify-ast ast)))))
    (with-complete-ast (ast "$(echo rm) -rf /")
      (expect :confirm :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast ast))))
    (dolist (text '("`echo rm` -rf /" "echo `rm -rf /`"))
      (with-complete-ast (ast text)
        (expect :confirm :to-be
                (nshell.feature.assistant:assistant-safety-result-classification
                 (%test-classify-ast ast))))))

  ;; Retained: echo $(ls) :safe, echo $(rm -rf /) :block, echo (rm -rf /)
  ;; :block and echo $(git push --force) :confirm follow the inner command.
  (it "classifies dangerous command substitutions by their inner command"
    (with-complete-ast (ast "echo $(ls)")
      (unless (eq :safe
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast ast)))
        (error "safe command substitution was not classified as safe")))
    (with-complete-ast (ast "echo $(rm -rf /)")
      (unless (eq :block
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast ast)))
        (error "destructive command substitution was not blocked")))
    (with-complete-ast (ast "echo (rm -rf /)")
      (unless (eq :block
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast ast)))
        (error "destructive fish-style command substitution was not blocked")))
    (with-complete-ast (ast "echo $(git push --force)")
      (unless (eq :confirm
                  (nshell.feature.assistant:assistant-safety-result-classification
                   (%test-classify-ast ast)))
        (error "confirmable command substitution was not classified as confirm"))))
  ;; Retained: echo $(ls) :safe, echo $(rm -rf /) :block, echo (rm -rf /)
  ;; :block and echo $(git push --force) :confirm follow the inner command.
  (it "classifies bare substitutions as S-expression evaluation"
    (with-complete-ast (ast "echo (delete-file \"x\")")
      (let ((subjects nil))
        (let* ((nshell.feature.assistant::*assistant-subject-visitor*
                 (lambda (subject runs-p) (declare (ignore runs-p)) (push (getf subject :command) subjects)))
               (result (%test-classify-ast ast)))
          (expect :confirm :to-be (nshell.feature.assistant:assistant-safety-result-classification result))
          (expect (assoc "classify/unclassifiable-form" (nshell.feature.assistant:assistant-safety-result-reasons result) :test (function equal)) :to-be-truthy)
          (expect (member "delete-file" subjects :test (function equal)) :to-be-falsy)))))

  ;; The evaluator runs a command-island body as command-substitution text, so
  ;; a newline in it separates commands where the S-expression reader sees
  ;; whitespace.  MV is outside the embedded-command list, so only a read of
  ;; the body as that text visits it.
  (it "classifies a command-island substitution body as the evaluator runs it"
    (flet ((subjects-of (source)
             (let* ((subjects nil)
                    (nshell.feature.assistant::*assistant-subject-visitor*
                      (lambda (subject runs-p)
                        (declare (ignore runs-p))
                        (push (getf subject :command) subjects)))
                    (results (nshell.domain.parsing:read-submission
                              source :reader-context :auto)))
               (%test-classify-ast (if (rest results) results (first results)))
               subjects)))
      (dolist (source (list (format nil "echo (echo hi ;~%mv a b)")
                            (format nil "echo (echo a > f ;~%mv a b)")
                            (format nil "echo (echo a &&~%mv a b)")
                            "echo (echo a && mv a b)"
                            (format nil "echo $(echo hi ;~%mv a b)")))
        (expect (list source (and (member "mv" (subjects-of source) :test #'equal) t))
                :to-equal (list source t)))
      (expect (member "ls" (subjects-of "echo $(echo (ls))") :test #'equal)
              :to-be-truthy)
      (expect (member "echo" (subjects-of "echo $((1+2))") :test #'equal)
              :to-be-truthy)))

  ;; Retained: sudo -u root, nice -n 10, time -p, env FOO=bar --,
  ;; /usr/bin/env and unknown-wrapper with rm -rf / are all :block.
  (it "blocks destructive commands through option-bearing wrappers"
    (flet ((expect-blocked (command)
             (with-complete-ast (ast command)
               (unless (eq :block
                           (nshell.feature.assistant:assistant-safety-result-classification
                            (%test-classify-ast ast)))
                 (error "destructive wrapper was not blocked: ~a" command)))))
      (expect-blocked "sudo -u root rm -rf /")
      (expect-blocked "nice -n 10 rm -rf /")
      (expect-blocked "time -p rm -rf /")
      (expect-blocked "env FOO=bar -- rm -rf /")
      (expect-blocked "/usr/bin/env rm -rf /")
      (expect-blocked "unknown-wrapper rm -rf /")))

  ;; Retained: cat <(rm -rf /) is :block.
  (it "blocks destructive commands inside process substitutions"
    (with-complete-ast (ast "cat <(rm -rf /)")
      (expect :block :to-be
              (nshell.feature.assistant:assistant-safety-result-classification
               (%test-classify-ast ast)))))

  ;; Retained: alias x -> "rm -rf" on the agent path returns exit code 4 and a
  ;; "blocked" panel.
  (it "classifies aliases by the command they expand to at the execution gate"
    (let ((context (nshell.application:make-shell-context))
          (ast (nshell.domain.parsing:make-command-node "x" '("/"))))
      (setf (gethash "x" (nshell.application:shell-context-alias-table context))
            "rm -rf")
      (let ((nshell.application::*execution-origin* :agent)
            (nshell.application::*execution-approval* nil))
        (multiple-value-bind (output code)
            (nshell.application:execute-ast-in-context context ast)
          (expect 4 :to-equal code)
          (expect (search "blocked" output) :to-be-truthy)))))

  ;; Fixed and generated eval operands share the nested confirmation predicate.
  (it "does not let outer confirmation approve an inner eval command"
    (flet ((gated-p (inner)
             (with-repl-test-state
               (let ((context (make-test-shell-context))
                     (ast (nshell.domain.parsing:make-command-node "eval" (list inner))))
                 (let ((nshell.application::*execution-origin* :agent)
                       (nshell.application::*execution-approval* :confirm))
                   (multiple-value-bind (output code)
                       (nshell.application:execute-ast-in-context context ast)
                     (and (= 3 code) (not (null (search "confirmation" output))))))))))
      (expect t :to-be (gated-p "git push --force"))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (gated-p (format nil "git push --force ~a" word)))))

  ;; Retained: $NSHELL_AGENT_CMD expanding to rm with args -rf / under
  ;; :confirm approval returns exit code 4 and a "blocked" panel.
  (it "re-gates an agent command after command-name expansion"
    (let ((context (nshell.application:make-shell-context
                    :environment (nshell.domain.environment:make-environment)))
          (ast (nshell.domain.parsing:make-command-node "$NSHELL_AGENT_CMD"
                                                          '("-rf" "/"))))
      (setf (nshell.application:shell-context-environment context)
            (nshell.domain.environment:env-set
             (nshell.application:shell-context-environment context)
             "NSHELL_AGENT_CMD" "rm" nil))
      (let ((nshell.application::*execution-origin* :agent)
            (nshell.application::*execution-approval* :confirm))
        (multiple-value-bind (output code)
            (nshell.application:execute-ast-in-context context ast)
          (expect 4 :to-equal code)
          (expect (search "blocked" output) :to-be-truthy)))))

  ;; Fixed and generated typed paths share the executor bypass predicate.
  (it "does not gate commands entered directly by a person"
    (flet ((runs-p (path)
             (let ((context (nshell.application:make-shell-context))
                   (ast (nshell.domain.parsing:make-command-node "rm" (list "-f" path)))
                   (executed-p nil))
               (let ((nshell.application::*execution-origin* :typed))
                 (with-temporary-function
                     ('nshell.application::execute-command-node-in-context
                      (lambda (ignored-context ignored-ast)
                        (declare (ignore ignored-context ignored-ast))
                        (setf executed-p t)
                        (values "executed" 0)))
                   (multiple-value-bind (output code)
                       (nshell.application:execute-ast-in-context context ast)
                     (and executed-p (string= "executed" output) (= 0 code))))))))
      (expect t :to-be (runs-p "file"))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (runs-p (format nil "target-~a" word)))))
