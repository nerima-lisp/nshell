(in-package #:nshell/test)

(defun fuzzy-search-texts (history query &key cwd)
  (history-kit:history-entry-texts
   (nshell.application:interactive-history-search-use-case
    history query :cwd cwd)))

(describe "history-fuzzy-search"
  (it "matches terms in any order while retaining filters and smart case"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git checkout main" :exit-code 1)
      (add-history-record history "git log" :exit-code 1)
      (add-history-record history "git switch Main" :exit-code 0)
      (expect (fuzzy-search-texts history "main git")
              :to-equal '("git switch Main" "git checkout main"))
      (expect (fuzzy-search-texts history "main :fail git")
              :to-equal '("git checkout main"))
      (expect (fuzzy-search-texts history "Main git")
              :to-equal '("git switch Main"))
      (expect (fuzzy-search-texts history "mn gco")
              :to-equal '("git checkout main"))))

  (it "keeps literal phrases first and still finds reordered terms"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git main")
      (add-history-record history "echo git main")
      (add-history-record history "main git")
      (expect (fuzzy-search-texts history "git main")
              :to-equal '("git main" "echo git main" "main git"))))

  (it "ranks prefix, then substring matches"
    (let ((history (history-kit:make-history)))
      (add-history-record history "grep -r gst src")
      (add-history-record history "git status --short")
      (add-history-record history "echo gst")
      (add-history-record history "gst")
      (add-history-record history "ls")
      (expect (fuzzy-search-texts history "gst")
              :to-equal '("gst" "echo gst" "grep -r gst src"))))

  (it "matches in order only when no line contains the query"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git status --short")
      (expect (fuzzy-search-texts history "gst")
              :to-equal '("git status --short"))
      (add-history-record history "echo gst")
      (expect (fuzzy-search-texts history "gst") :to-equal '("echo gst"))))

  (it "matches in order when the filters leave no line containing the query"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git status" :exit-code 2)
      (add-history-record history "echo gst" :exit-code 0)
      (expect (fuzzy-search-texts history ":fail gst")
              :to-equal '("git status"))))

  (it "matches the characters in order across the line"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git checkout main")
      (add-history-record history "cargo build")
      (expect (fuzzy-search-texts history "gcm")
              :to-equal '("git checkout main"))
      (expect (fuzzy-search-texts history "mcg") :to-equal nil)))

  (it "follows smart case for subsequence matches"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git Status")
      (expect (fuzzy-search-texts history "gS") :to-equal '("git Status"))
      (expect (fuzzy-search-texts history "gs") :to-equal '("git Status"))
      (add-history-record history "git status")
      (expect (fuzzy-search-texts history "gS") :to-equal '("git Status"))))

  (it "lists subsequence matches newest first"
    (let ((history (history-kit:make-history)))
      (add-history-record history "make test")
      (add-history-record history "mk-test")
      (expect (fuzzy-search-texts history "mktest")
              :to-equal '("mk-test" "make test"))))

  (it "narrows with :fail, :here and :ai"
    (let ((history (history-kit:make-history)))
      (add-history-record history "make a" :exit-code 0 :cwd "/p" :origin :typed)
      (add-history-record history "make b" :exit-code 2 :cwd "/q" :origin :typed)
      (add-history-record history "make c" :exit-code 0 :cwd "/p" :origin :agent)
      (add-history-record history "make d" :exit-code 0 :cwd "/q" :origin :proposal)
      (expect (fuzzy-search-texts history ":fail make") :to-equal '("make b"))
      (expect (fuzzy-search-texts history ":here make" :cwd "/p")
              :to-equal '("make c" "make a"))
      (expect (fuzzy-search-texts history ":ai make")
              :to-equal '("make d" "make c"))
      (expect (fuzzy-search-texts history ":fail :here" :cwd "/q")
              :to-equal '("make b"))))

  (it "treats :here as free text when the directory is unknown"
    (let ((history (history-kit:make-history)))
      (add-history-record history "echo :here" :cwd "/p")
      (add-history-record history "echo x" :cwd "/p")
      (expect (fuzzy-search-texts history ":here") :to-equal '("echo :here")))))
(describe "fish-history-empty-search"
  (it "shows recent history newest first when the query is empty"
    (let ((history (history-kit:make-history)))
      (add-history-record history "first")
      (add-history-record history "second")
      (expect (fuzzy-search-texts history "") :to-equal (list "second" "first")))))

(describe "history-search-literal-draft"
  (it "keeps the literal start verbatim and reads filters typed after it"
    (let ((history (history-kit:make-history)))
      (add-history-record history "make :fail" :exit-code 0)
      (add-history-record history "make :fail all" :exit-code 2)
      (add-history-record history "make all" :exit-code 2)
      (expect (history-kit:history-entry-texts
               (nshell.application:interactive-history-search-use-case
                history "make :fail status:failed" :literal-length 10))
              :to-equal '("make :fail all"))))

  (it "applies fuzzy matching only after the literal start"
    (let ((history (history-kit:make-history)))
      (add-history-record history "git  checkout main")
      (add-history-record history "git checkout main")
      (expect (history-kit:history-entry-texts
               (nshell.application:interactive-history-search-use-case
                history "git  cm" :literal-length 5))
              :to-equal '("git checkout main" "git  checkout main"))
      (expect (history-kit:history-entry-texts
               (nshell.application:interactive-history-search-use-case
                history "git  gm" :literal-length 5))
              :to-equal nil)))

  (it "matches a draft fuzzily, as typed characters are matched"
    (let ((history (history-kit:make-history)))
      (add-history-record history "echo git commit -m x")
      (loop for (query literal) in '(("gcm" 3) ("gitcom" 3))
            do (expect (history-kit:history-entry-texts
                        (nshell.application:interactive-history-search-use-case
                         history query :literal-length literal))
                       :to-equal '("echo git commit -m x")))))

  (it "searches verbatim for characters typed right after the draft"
    (let ((history (history-kit:make-history)))
      (add-history-record history "make:fail" :exit-code 0)
      (add-history-record history "make all" :exit-code 2)
      (expect (history-kit:history-entry-texts
               (nshell.application:interactive-history-search-use-case
                history "make:fail" :literal-length 4))
              :to-equal '("make:fail"))))

  (it "searches for the draft verbatim in the panel"
    (with-repl-test-state
      (with-fixed-terminal-size (24 80)
        (let ((nshell.presentation::*prompt-rendered-lines* 1))
          (add-history-record nshell.presentation::*history* "make :fail --now" :exit-code 0)
          (add-history-record nshell.presentation::*history* "make all" :exit-code 2)
          (setf nshell.presentation::*input-state*
                (reduce-once (input-state :buffer "make :fail" :cursor-pos 10) :ctrl-r))
          (let ((output (%strip-sgr-sequences
                         (capture-standard-output
                           (nshell.presentation::render-current-history-search-panel)))))
            (expect (search "make :fail --now" output) :to-be-truthy)
            (expect (search "make all" output) :to-be nil))))))

  (it "backspace into the draft shortens the literal start"
    (let ((state (reduce-once (input-state :buffer "ls" :cursor-pos 2) :ctrl-r)))
      (expect 2 :to-be (nshell.presentation::input-state-search-literal-length state))
      (let ((typed (reduce-once state :char #\a)))
        (expect 2 :to-be (nshell.presentation::input-state-search-literal-length typed))
        (let ((shorter (reduce-once (reduce-once typed :backspace) :backspace)))
          (expect "l" :to-equal (nshell.presentation:input-state-search-query shorter))
          (expect 1 :to-be (nshell.presentation::input-state-search-literal-length
                            shorter)))))))
