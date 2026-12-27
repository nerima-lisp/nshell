(in-package #:nshell/test)

(describe "repl-tests"
  (it "autosuggest-history-wins-over-completion"
    (with-history (history "git clone")
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb
                                                 "git"
                                                 :subcommands '("clean"))
        (expect "one" :to-equal (nshell.presentation:compute-suggestion
                      history
                      "git cl"
                      :knowledge-base kb)))))

  (it "autosuggest-completes-command-from-knowledge-base"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "git")
      (expect "t" :to-equal (nshell.presentation:compute-suggestion
                    history
                    "gi"
                    :knowledge-base kb))))
  (it "autosuggest-history-case-insensitive-suffix"
    (with-history (history "echo first one")
      (multiple-value-bind (suffix replacement)
          (nshell.presentation::compute-history-suggestion history "ECHO f")
        (expect "irst one" :to-equal suffix)
        (expect "echo first one" :to-equal replacement))
      (expect (nshell.presentation::compute-history-suggestion history "unknown")
              :to-be-null)))

  (it "autosuggest-completes-argument-from-rules"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "tool" :flags '("status"))
      (expect "atus" :to-equal (nshell.presentation:compute-suggestion
                    history
                    "tool st"
                    :knowledge-base kb))))

  (it "autosuggest-extends-command-prefix-across-multiple-candidates"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "git")
      (nshell.domain.completion:kb-add-command kb "gite")
      (expect "t" :to-equal (nshell.presentation:compute-suggestion
                    history
                    "gi"
                    :knowledge-base kb))))

  (it "autosuggest-does-not-repeat-exact-candidate"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (expect (nshell.presentation:compute-suggestion
                 history
                 "git status"
                 :knowledge-base kb) :to-be-null)))

  (it "autosuggest-does-not-repeat-exact-history-entry"
    (with-history (history "git status")
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (expect (nshell.presentation:compute-suggestion
                   history
                   "git status"
                   :knowledge-base kb) :to-be-null))))

  (it "autosuggest-completes-continuation-line-from-history"
    (with-history (history "echo setup
git status --short")
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb
                                                 "git"
                                                 :subcommands '("stash"))
        (expect "atus --short" :to-equal (nshell.presentation:compute-suggestion
                      history
                      "git st"
                      :knowledge-base kb)))))

  (it "autosuggest-does-not-suggest-on-blank-input"
    (with-history (history "git status")
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb "git")
        (expect (nshell.presentation:compute-suggestion
                   history
                   ""
                   :knowledge-base kb) :to-be-null)
        (expect (nshell.presentation:compute-suggestion
                   history
                   "   "
                   :knowledge-base kb) :to-be-null))))

  (it "autosuggest-does-not-suggest-on-operator-only-input"
    (with-history (history "git status")
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb "git")
        (dolist (input '("|" "&&" ">" ";"))
          (expect (nshell.presentation:compute-suggestion
                     history
                     input
                     :knowledge-base kb) :to-be-null)))))

  (it "pbt-autosuggest-does-not-suggest-on-operator-only-input"
    "Any shell-operator-only input should behave like blank input."
    (with-history (history "git status")
        (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
          (nshell.domain.completion:kb-add-command kb "git")
          (check-property (:trials 50)
            ((input (gen-shell-operator-only-input :min-length 1 :max-length 8
                                                   :include-return-p nil)))
          (null (nshell.presentation:compute-suggestion
                 history
                 input
                 :knowledge-base kb))))))

  (it "autosuggest-completes-filesystem-argument"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             nil)
           (lambda (dir)
             (declare (ignore dir))
             (list #p"src/" #p"tests/")))
        (expect "rc/" :to-equal (nshell.presentation:compute-suggestion
                      history
                      "cd s"
                      :knowledge-base kb
                      :filesystem *completion-test-filesystem*)))))

  (it "autosuggest-escapes-filesystem-argument-tail"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             (list #p"my file.lisp"))
           (lambda (dir)
             (declare (ignore dir))
             nil))
        (expect "\\ file.lisp" :to-equal (nshell.presentation:compute-suggestion
                      history
                      "source my"
                      :knowledge-base kb
                      :filesystem *completion-test-filesystem*)))))

  (it "autosuggest-keeps-quoted-filesystem-argument-raw"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             (list #p"my file.lisp"))
           (lambda (dir)
             (declare (ignore dir))
             nil))
        (dolist (input '("source 'my" "source \"my"))
          (expect " file.lisp" :to-equal (nshell.presentation:compute-suggestion
                        history
                        input
                        :knowledge-base kb
                        :filesystem *completion-test-filesystem*))))))

  (it "autosuggest-keeps-double-quoted-literal-backslash-prefix"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             (list (make-pathname :name "my\\ file" :type "lisp")))
           (lambda (dir)
             (declare (ignore dir))
             nil))
        (expect "file.lisp" :to-equal (nshell.presentation:compute-suggestion
                      history
                      "source \"my\\ "
                      :knowledge-base kb
                      :filesystem *completion-test-filesystem*)))))

  (it "autosuggest-does-not-append-outside-closed-quoted-token"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             (list #p"my file.lisp"))
           (lambda (dir)
             (declare (ignore dir))
             nil))
        (dolist (input '("source 'my'" "source \"my\""))
          (expect (nshell.presentation:compute-suggestion
                     history
                     input
                     :knowledge-base kb
                     :filesystem *completion-test-filesystem*) :to-be-null))))))

  (it "autosuggest-completes-source-filesystem-arguments"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             nil)
           (lambda (dir)
             (declare (ignore dir))
             (list #p"src/" #p"scripts.sh")))
        (dolist (input '("source sr" ". sr"))
          (expect "c/" :to-equal (nshell.presentation:compute-suggestion
                        history
                        input
                        :knowledge-base kb
                        :filesystem *completion-test-filesystem*))))))

  (it "autosuggest-completes-source-filesystem-arguments-after-trailing-space"
    (let ((history (history-kit:make-history))
          (kb (nshell.domain.completion:make-empty-knowledge-base)))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             nil)
           (lambda (dir)
             (declare (ignore dir))
             (list #p"src/" #p"scripts.sh")))
        (dolist (input '("source " ". "))
          (expect "scripts.sh/" :to-equal (nshell.presentation:compute-suggestion
                        history
                        input
                        :knowledge-base kb
                        :filesystem *completion-test-filesystem*))))))

  (it "autosuggest-respects-scanner-context-boundaries"
    (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
      (nshell.domain.completion:kb-add-command kb "tool" :subcommands '("status"))
      (with-history (history "tool # comment")
        (dolist (input '("tool # co" "tool #"))
          (expect (nshell.presentation:compute-suggestion
                   history
                   input
                   :knowledge-base kb)
                  :to-be-null)))
      (with-history (history "(tool status")
        (expect (nshell.presentation:compute-suggestion
                 history
                 "(tool st"
                 :knowledge-base kb)
                :to-be-null))
      (let ((history (history-kit:make-history)))
        (expect "atus" :to-equal
                (nshell.presentation:compute-suggestion
                 history
                 "tool st"
                 :knowledge-base kb)))))

  (it "accept-suggestion-appends-suggestion-to-input"
    "accept-suggestion concatenates current input with the tab-suggestion suffix."
    (expect "git checkout" :to-equal (nshell.presentation:accept-suggestion "git " "checkout"))
    (expect "git " :to-equal (nshell.presentation:accept-suggestion "git " "")))
  (it "autosuggest-preserves-cwd-ranked-branch-suggestions"
    (clear-git-dynamic-cache)
    (let ((nshell.domain.completion::*git-branch-lister*
            (lambda (directory)
              (expect "/repo" :to-equal directory)
              '("feature-x"))))
      (expect "ture-x" :to-equal
              (nshell.presentation:compute-suggestion
               (history-kit:make-history)
               "git checkout fea"
               :knowledge-base
               (nshell.domain.completion:make-empty-knowledge-base)
               :directory "/repo")))
    (clear-git-dynamic-cache))
  (it "autosuggest-forwards-directory-to-history-ranking"
    (let ((history (history-kit:make-history))
          (knowledge-base (nshell.domain.completion:make-empty-knowledge-base)))
      (add-history-record history "git status --short" :cwd "/repo" :exit-code 0)
      (add-history-record history "git status --branch" :cwd "/elsewhere" :exit-code 0)
      (expect "atus --short"
              :to-equal
              (nshell.presentation:compute-suggestion
               history
               "git st"
               :knowledge-base knowledge-base
               :directory "/repo"))))
  (describe "autosuggest-process-completion-arguments"
  (it "passes-process-ids-through-to-completion"
    (expect "15" :to-equal
            (nshell.presentation:compute-suggestion
             (history-kit:make-history)
             "kill 314"
             :knowledge-base
             (nshell.domain.completion:make-empty-knowledge-base)
             :process-ids '("31415")))))

(describe "autosuggest-empty-word"
  (it "does not suggest a file name before the word has any character"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "victim"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (flet ((suggest (line)
                 (nshell.presentation::completion-suggestion
                  kb line (nshell.domain.parsing:scan-input line)
                  :filesystem *completion-test-filesystem* :path "")))
          (expect (suggest "rm ") :to-be-null)
          (expect (suggest "rm vic") :to-equal "tim")))))
  (it "suggests a file or a history line right after a redirection"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "victim"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (flet ((suggest (history line)
                 (nshell.presentation:compute-suggestion
                  history line :knowledge-base kb :path ""
                  :filesystem *completion-test-filesystem*)))
          (dolist (line '("echo hi > " "echo hi >" "echo hi >> " "cat < "
                          "echo a; echo hi > "))
            (expect (list line (suggest (history-kit:make-history) line))
                    :to-equal (list line "victim")))
          (expect (suggest (history-with-lines "echo hi > out.txt") "echo hi > ")
                  :to-equal "out.txt")
          (expect (nshell.presentation::compute-history-suggestion
                   (history-with-lines "echo hi > out.txt") "echo hi > ")
                  :to-equal "out.txt")
          (expect (suggest (history-kit:make-history) "rm ") :to-be-null)))))
  (it "suggests no file where a redirection does not take one"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "victim"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (dolist (line '("cat << " "cat <<- " "cat <<< " "echo hi >& " "echo hi 2>& "))
          (expect (list line
                        (nshell.presentation:compute-suggestion
                         (history-kit:make-history) line
                         :knowledge-base kb :path ""
                         :filesystem *completion-test-filesystem*))
                  :to-equal (list line nil))))))
  (it "suggests nothing after a redirection when the line is already wrong"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "victim"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (dolist (line '("echo ) > " "echo a | | cat > " "echo hi > > " "> "))
          (expect (list line
                        (nshell.presentation:compute-suggestion
                         (history-with-lines (concatenate 'string line "out.txt"))
                         line :knowledge-base kb :path ""
                         :filesystem *completion-test-filesystem*))
                  :to-equal (list line nil)))))))
(describe "autosuggest-literal-tilde-name"
  (it "does not offer a directory named ~ as a ghost that would name HOME"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) nil)
         (lambda (directory) (declare (ignore directory)) (list "~/")))
      (with-seeded-completion-knowledge-base (kb)
        (expect (nshell.presentation::completion-suggestion
                 kb "cd " (nshell.domain.parsing:scan-input "cd ")
                 :filesystem *completion-test-filesystem* :path "")
                :to-equal "\\~/")))))

(defmacro with-dash-named-file (&body body)
  "Run BODY where the only entry is a file named -rf."
  `(with-test-file-filesystem
       ((lambda (directory) (declare (ignore directory)) (list "-rf"))
        (lambda (directory) (declare (ignore directory)) nil))
     ,@body))

(describe "completion-of-names-starting-with-a-dash"
  (it "completes a file named -rf with Tab as ./-rf"
    (with-dash-named-file
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (dolist (row '(("rm " "rm ./-rf ")
                       ("rm -" "rm ./-rf ")
                       ("rm \"" "rm \"./-rf\" ")
                       ("rm '" "rm './-rf' ")))
          (destructuring-bind (input expected) row
            (with-repl-input-state (:buffer input :cursor-pos (length input))
              (expect (list input
                            (nshell.presentation::input-state-buffer
                             (nshell.presentation::%refresh-completion-session-state
                              nshell.presentation::*input-state*)))
                      :to-equal (list input expected))))))))
  (it "keeps the name as it is after --"
    (with-dash-named-file
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (dolist (row '(("rm -- " "rm -- -rf ")
                       ("rm -- -" "rm -- -rf ")
                       ("rm -- \"" "rm -- \"-rf\" ")
                       ("rm -- a -" "rm -- a -rf ")
                       ("sudo rm -- " "sudo rm -- -rf ")
                       ("sudo -- rm " "sudo -- rm ./-rf ")
                       ("sudo env -- rm " "sudo env -- rm ./-rf ")
                       ("sudo env rm -- " "sudo env rm -- -rf ")
                       ("command -- rm " "command -- rm ./-rf ")
                       ("sudo -k -- rm " "sudo -k -- rm ./-rf ")
                       ("sudo -b -- rm " "sudo -b -- rm ./-rf ")
                       ("sudo --preserve-env -- rm " "sudo --preserve-env -- rm ./-rf ")
                       ("/usr/bin/sudo -- rm " "/usr/bin/sudo -- rm ./-rf ")
                       ("/usr/bin/env -- rm " "/usr/bin/env -- rm ./-rf ")
                       ("env -v -- rm " "env -v -- rm ./-rf ")
                       ("env -P /bin -- rm " "env -P /bin -- rm ./-rf ")
                       ("env --unset=FOO -- rm " "env --unset=FOO -- rm ./-rf ")
                       ("time -l -- rm " "time -l -- rm ./-rf ")
                       ("xargs -L 1 -- rm " "xargs -L 1 -- rm ./-rf ")
                       ("xargs -E x -- rm " "xargs -E x -- rm ./-rf ")
                       ("watch -- rm " "watch -- rm ./-rf ")
                       ("caffeinate -- rm " "caffeinate -- rm ./-rf ")
                       ("gtimeout 5 -- rm " "gtimeout 5 -- rm ./-rf ")
                       ("sudo -nu bob -- rm " "sudo -nu bob -- rm ./-rf ")
                       ("env -iu FOO -- rm " "env -iu FOO -- rm ./-rf ")
                       ("xargs -rn 1 -- rm " "xargs -rn 1 -- rm ./-rf ")
                       ("sudo FOO=1 -- rm " "sudo FOO=1 -- rm ./-rf ")
                       ("sudo rm -fr -- " "sudo rm -fr -- -rf ")
                       ("/bin/rm -- " "/bin/rm -- -rf ")
                       ("rm -- a; rm " "rm -- a; rm ./-rf ")
                       ("rm --" "rm --")))
          (destructuring-bind (input expected) row
            (with-repl-input-state (:buffer input :cursor-pos (length input))
              (expect (list input
                            (nshell.presentation::input-state-buffer
                             (nshell.presentation::%refresh-completion-session-state
                              nshell.presentation::*input-state*)))
                      :to-equal (list input expected))))))))
  (it "reads -- only from the form that holds the word"
    (dolist (row '(("(rm -- " "(rm -- -rf ")
                   ("(rm -- a (cat " "(rm -- a (cat ./-rf ")
                   ("(rm (cat -- a) " "(rm (cat -- a) ./-rf ")))
      (destructuring-bind (input expected) row
        (expect (list input
                      (nth-value 0 (nshell.presentation:apply-completion
                                    input
                                    (nshell.domain.completion:make-candidate
                                     "-rf" :kind :file))))
                :to-equal (list input expected)))))
  (it "extends to the common prefix of dash-named files as a path"
    (let ((files (list (nshell.domain.completion:make-candidate "-ra" :kind :file)
                       (nshell.domain.completion:make-candidate "-rb" :kind :file)))
          (options (list (nshell.domain.completion:make-candidate "--all" :kind :option)
                         (nshell.domain.completion:make-candidate "--almost-all" :kind :option))))
      (dolist (row (list (list "rm " files "rm ./-r")
                         (list "rm -" files "rm ./-r")
                         (list "rm \"" files "rm \"./-r")
                         (list "rm -- " files "rm -- -r")
                         (list "ls -" options "ls --al")))
        (destructuring-bind (input candidates expected) row
          (expect (list input
                        (nshell.presentation:input-state-buffer
                         (nth-value 0
                                    (nshell.presentation::maybe-extend-completion-common-prefix
                                     (input-state :buffer input :cursor-pos (length input))
                                     candidates))))
                  :to-equal (list input expected)))))
    (expect (nth-value 0 (nshell.presentation:apply-completion
                          "rm ./-r"
                          (nshell.domain.completion:make-candidate "-ra" :kind :file)))
            :to-equal "rm ./-ra "))
  (it "does not insert an option as the common prefix of an option and dash-named files"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "-pa" "-pb"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-seeded-completion-knowledge-base (kb)
        (flet ((candidates (input)
                 (nshell.domain.completion:complete
                  kb input :path "" :filesystem *completion-test-filesystem*)))
          (expect (sort (completion-texts (candidates "read ")) #'string<)
                  :to-equal '("-p" "-pa" "-pb"))
          (dolist (row '(("read " "read ")
                         ("read -" "read -")
                         ("read -- " "read -- -p")))
            (destructuring-bind (input expected) row
              (expect (list input
                            (nshell.presentation:input-state-buffer
                             (nth-value
                              0
                              (nshell.presentation::maybe-extend-completion-common-prefix
                               (input-state :buffer input :cursor-pos (length input))
                               (candidates input)))))
                      :to-equal (list input expected))))))))
  (it "keeps every dash-named file on offer when Tab is pressed inside the word"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "-ra" "-rb"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (with-repl-input-state (:buffer "rm -r" :cursor-pos 4)
          (multiple-value-bind (state candidates)
              (nshell.presentation::%refresh-completion-session-state
               nshell.presentation::*input-state*)
            (expect (completion-texts candidates) :to-equal '("-ra" "-rb"))
            (expect (nshell.presentation:input-state-buffer state) :to-equal "rm -r")
            (expect (nth-value 0 (nshell.presentation:apply-completion
                                  "rm -r" (first candidates) :cursor 4))
                    :to-equal "rm ./-ra "))))))
  (it "inserts ./ when a file named -rf is chosen from the list"
    (let ((state (input-state
                  :buffer "rm "
                  :cursor-pos 3
                  :completion-base-buffer "rm "
                  :completion-base-cursor 3
                  :last-candidates
                  (list (nshell.domain.completion:make-candidate "-rf" :kind :file)
                        (nshell.domain.completion:make-candidate "plain" :kind :file))
                  :completion-pager (nshell.presentation::make-completion-pager :tab :index -1))))
      (expect (nshell.presentation:input-state-buffer
               (nth-value 0 (nshell.presentation:reduce-input-state
                             state (input-key-event :tab))))
              :to-equal "rm ./-rf ")))
  (it "leaves options and values attached to options as they are"
    (dolist (row '(("ls -" "--all" :option "ls --all ")
                   ("tool --file=" "--file=notes" :file "tool --file=notes ")
                   ("tool --dir=s" "--dir=src/" :directory "tool --dir=src/")
                   ("cat " "a-b" :file "cat a-b ")
                   ("cd " "-dir/" :directory "cd ./-dir/")))
      (destructuring-bind (input text kind expected) row
        (expect (list input
                      (nth-value 0 (nshell.presentation:apply-completion
                                    input
                                    (nshell.domain.completion:make-candidate
                                     text :kind kind))))
                :to-equal (list input expected)))))
  (it "suggests ./-rf and never the rest of an option-like name"
    (with-dash-named-file
      (with-empty-completion-knowledge-base (kb)
        (dolist (row '(("source " "./-rf")
                       ("source \"" "./-rf")
                       ("source '" "./-rf")
                       ("echo hi > " "./-rf")
                       ("source -- " "-rf")
                       ("rm -- -r" "f")
                       ("rm " nil)
                       ("rm -r" nil)
                       ("sudo -- rm -r" nil)
                       ("sudo env -- rm -r" nil)
                       ("command -- rm -r" nil)))
          (destructuring-bind (input expected) row
            (expect (list input
                          (nshell.presentation:compute-suggestion
                           (history-kit:make-history) input
                           :knowledge-base kb :path ""
                           :filesystem *completion-test-filesystem*))
                    :to-equal (list input expected)))))))
  (it "still suggests an option beside a file whose name starts with a dash"
    (with-dash-named-file
      (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb "ls" :flags '("--all"))
        (expect (nshell.presentation:compute-suggestion
                 (history-kit:make-history) "ls -"
                 :knowledge-base kb :path ""
                 :filesystem *completion-test-filesystem*)
                :to-equal "-all")))))

(describe "autosuggest-literal-mark-name"
  (it "quotes a leading comma or caret that nshell would read as a mark"
    (loop for (name ghost) in '((",c/" "\\,c/") ("^c/" "\\^c/"))
          do (with-test-file-filesystem
                 ((lambda (directory) (declare (ignore directory)) nil)
                  (lambda (directory) (declare (ignore directory)) (list name)))
               (with-seeded-completion-knowledge-base (kb)
                 (expect ghost :to-equal
                         (nshell.presentation::completion-suggestion
                          kb "cd " (nshell.domain.parsing:scan-input "cd ")
                          :filesystem *completion-test-filesystem* :path "")))))))
