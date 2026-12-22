(in-package #:nshell/test)

(defun fuzzy-search-texts (history query &key cwd)
  (history-kit:history-entry-texts
   (nshell.application:interactive-history-search-use-case
    history query :cwd cwd)))

(describe "history-fuzzy-search"
  (it "ranks prefix, then substring, then subsequence matches"
    (let ((history (history-kit:make-history)))
      (add-history-record history "grep -r gst src")
      (add-history-record history "git status --short")
      (add-history-record history "echo gst")
      (add-history-record history "gst")
      (add-history-record history "ls")
      (expect (fuzzy-search-texts history "gst")
              :to-equal '("gst" "echo gst" "grep -r gst src"
                          "git status --short"))))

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

(describe "Ctrl-R Tab filter cycle"
  (it "steps through :here, :fail, :ai and back to no filter"
    (let ((query "make"))
      (dolist (expected '(":here make" ":fail make" ":ai make" "make"))
        (setf query (nshell.presentation::history-search-query-with-next-filter query))
        (expect expected :to-equal query))))
  (it "replaces a filter typed anywhere in the query"
    (expect ":fail make test" :to-equal
            (nshell.presentation::history-search-query-with-next-filter "make :here test")))
  (it "starts from :here on an empty query"
    (expect ":here" :to-equal
            (nshell.presentation::history-search-query-with-next-filter "")))
  (it "Tab in search mode rewrites the query and restarts at the newest match"
    (let ((state (input-state :mode :search :search-query "git" :search-index 3)))
      (multiple-value-bind (next output) (reduce-once state :tab)
        (expect ":here git" :to-equal (nshell.presentation:input-state-search-query next))
        (expect 0 :to-be (nshell.presentation:input-state-search-index next))
        (expect :search-update :to-be output)))))
