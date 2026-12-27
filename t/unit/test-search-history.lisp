(in-package #:nshell/test)

(defun search-suggestion-equals-p (history input expected &key cwd)
  (equal expected (nshell.application:history-suggestion history input :cwd cwd)))

(defun search-results-equal-p (history query mode expected &key (exit-code :any))
  (equal (sort (copy-list expected) (function string<))
         (sort (history-kit:history-entry-texts
                (nshell.application:search-history-use-case history query mode :exit-code exit-code))
               (function string<))))

(defun interactive-search-results-equal-p (history query expected &key unordered)
  (let ((actual (history-kit:history-entry-texts
                 (nshell.application:interactive-history-search-use-case history query))))
    (if unordered
        (equal (sort (copy-list expected) (function string<))
               (sort actual (function string<)))
        (equal expected actual))))
(describe "search-history-service-tests"
  ;; Retained: the multiline suffix spans a continuation boundary.
  ;; Property: newest matching entry supplies its suffix.
  (it "history-suggestion-returns-suffix"
  ;; Keep the multiline regression whose tail includes another complete line.
  (with-history (history "if true
echo I04_MULTILINE_TAIL
end")
    (expect (search-suggestion-equals-p history "if" (format nil " true~%echo I04_MULTILINE_TAIL~%end")) :to-be-truthy))
  ;; Replaced: generated entries check suffix selection across multiple candidates.
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (expected (concatenate (quote string) " newer-" word)))
      (history-kit:history-add history (concatenate (quote string) "git older-" word))
      (history-kit:history-add history (concatenate (quote string) "git" expected))
      (history-kit:history-add history (concatenate (quote string) "echo " word))
      (search-suggestion-equals-p history "git" expected))))

  ;; Replaced: generated histories cover the unmatched prefix across multiple entries.
  ;; Property: unmatched prefixes have no suggestion.
  (it "history-suggestion-returns-nil-without-match"
    (check-property (:trials 100)
        ((word (gen-shell-word)))
      (let ((history (history-kit:make-history)))
        (history-kit:history-add history (concatenate (quote string) "alpha " word))
        (history-kit:history-add history (concatenate (quote string) "beta " word))
        (search-suggestion-equals-p history "missing" nil))))

  ;; Retained: an exact match has a zero-length suffix.
  ;; Property: exact matches have no suffix.
  (it "history-suggestion-returns-nil-for-exact-match"
  ;; Preserve the exact match boundary where the suffix has zero length.
  (with-history (history "git status" "echo done")
    (expect (search-suggestion-equals-p history "git status" nil) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (exact (concatenate (quote string) "git " word)))
      (history-kit:history-add history "echo unrelated")
      (history-kit:history-add history exact)
      (search-suggestion-equals-p history exact nil))))

  ;; Retained: the newer failed typo must lose to the older successful command.
  ;; Property: successful candidates outrank newer failures.
  (it "history-suggestion-ranks-success-before-recent-failure"
  ;; The original typo regression remains alongside generated suffixes.
  (let ((history (history-kit:make-history)))
    (history-kit:history-add history "git status" :exit-code 0)
    (history-kit:history-add history "git stahs" :exit-code 1)
    (expect (search-suggestion-equals-p history "git sta" "tus") :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (expected (concatenate (quote string) " older-" word)))
      (history-kit:history-add history (concatenate (quote string) "git" expected) :exit-code 0)
      (history-kit:history-add history (concatenate (quote string) "git newer-" word) :exit-code 1)
      (search-suggestion-equals-p history "git" expected))))
  ;; Retained: cwd, success and recency compete across four entries.
  ;; Property: cwd, success and recency rank candidates.
  (it "history-suggestion-ranks-current-cwd-before-other-cwds"
  ;; Preserve the four-way success, recency and cwd ordering regression.
  (let ((history (history-kit:make-history)))
    (add-history-record history "git status --short" :cwd "/repo" :exit-code 0)
    (add-history-record history "git status --porcelain" :cwd "/repo" :exit-code 0)
    (add-history-record history "git status --verbose" :cwd "/repo" :exit-code 1)
    (add-history-record history "git status --branch" :cwd "/elsewhere" :exit-code 0)
    (expect (search-suggestion-equals-p history "git status" " --porcelain" :cwd "/repo") :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (expected (concatenate (quote string) " local-" word)))
      (add-history-record history (concatenate (quote string) "git old-" word) :cwd "/repo" :exit-code 0)
      (add-history-record history (concatenate (quote string) "git" expected) :cwd "/repo" :exit-code 0)
      (add-history-record history (concatenate (quote string) "git failed-" word) :cwd "/repo" :exit-code 1)
      (add-history-record history (concatenate (quote string) "git remote-" word) :cwd "/elsewhere" :exit-code 0)
      (search-suggestion-equals-p history "git" expected :cwd "/repo"))))
  ;; Retained: the current cwd has no matching metadata.
  ;; Property: candidates in other directories remain available.
  (it "history-suggestion-falls-back-when-no-current-cwd-matches"
  ;; Keep the absent-current-cwd regression; generated entries exercise ordering.
  (let ((history (history-kit:make-history)))
    (add-history-record history "git status --branch" :cwd "/elsewhere" :exit-code 0)
    (expect (search-suggestion-equals-p history "git status" " --branch" :cwd "/repo") :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (expected (concatenate (quote string) " newer-" word)))
      (add-history-record history (concatenate (quote string) "git older-" word)
                          :cwd "/first" :exit-code 0)
      (add-history-record history (concatenate (quote string) "git" expected)
                          :cwd "/second" :exit-code 0)
      (add-history-record history (concatenate (quote string) "git failed-" word)
                          :cwd "/second" :exit-code 1)
      (search-suggestion-equals-p history "git" expected :cwd "/missing"))))

  ;; Retained: every matching entry has a nonzero exit status.
  ;; Property: failed matches remain available.
  (it "history-suggestion-falls-back-to-failed-match"
  ;; Preserve the failed-command fallback regression.
  (let ((history (history-kit:make-history)))
    (history-kit:history-add history "git stahs" :exit-code 1)
    (expect (search-suggestion-equals-p history "git sta" "hs") :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (expected (concatenate (quote string) " newer-" word)))
      (history-kit:history-add history (concatenate (quote string) "git older-" word) :exit-code 1)
      (history-kit:history-add history (concatenate (quote string) "git" expected) :exit-code 2)
      (history-kit:history-add history (concatenate (quote string) "echo " word) :exit-code 0)
      (search-suggestion-equals-p history "git" expected))))

  (it "history-suggestion-asks-only-about-127-lines-whether-the-command-is-unknown"
    (let ((history (history-kit:make-history))
          (asked nil))
      (history-kit:history-add history "gti status" :exit-code 127)
      (history-kit:history-add history "gt log" :exit-code 1)
      (flet ((unknown-p (text) (push text asked) t))
        (expect nil :to-be
                (nshell.application:history-suggestion
                 history "gti" :unknown-command-line-p #'unknown-p))
        (expect " log" :to-equal
                (nshell.application:history-suggestion
                 history "gt" :unknown-command-line-p #'unknown-p)))
      (expect (list "gti status" "gti status") :to-equal asked)
      (expect " status" :to-equal
              (nshell.application:history-suggestion
               history "gti" :unknown-command-line-p (constantly nil)))))

  ;; Retained: the prefix begins after a newline in the history entry.
  ;; Property: continuation-line matches return only their suffix.
  (it "history-suggestion-uses-continuation-line-prefix"
  ;; Keep the continuation-line regression and incidental substring distractor.
  (with-history (history "echo setup
git status --short" "printf 'not a prefix git'")
    (expect (search-suggestion-equals-p history "git st" "atus --short") :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (suffix (concatenate (quote string) " newer-" word))
           (older (format nil "echo older~%git older-~a" word))
           (newer (format nil "echo newer~%git~a" suffix)))
      (history-kit:history-add history older)
      (history-kit:history-add history newer)
      (history-kit:history-add history (concatenate (quote string) "printf incidental-git-" word))
      (search-suggestion-equals-p history "git" suffix))))

  ;; Retained: a continuation-line match excludes text from the preceding line.
  (it "history-suggestion-does-not-return-prefix-before-continuation-line"
    "Continuation-line suggestions expose only the matching line suffix."
    (with-history (history "echo setup
git status")
      (expect (search-suggestion-equals-p history "git" " status") :to-be-truthy)))

  ;; Retained: an exact continuation-line match has an empty suffix.
  ;; Property: an exact continuation-line match has no suffix.
  (it "history-suggestion-returns-nil-for-exact-continuation-line-match"
  ;; Preserve the zero-length continuation suffix boundary.
  (with-history (history "echo setup
git status")
    (expect (search-suggestion-equals-p history "git status" nil) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (line (concatenate (quote string) "git " word)))
      (history-kit:history-add history "echo unrelated")
      (history-kit:history-add history (format nil "echo setup~%~a" line))
      (search-suggestion-equals-p history line nil))))

  ;; Retained: empty, whitespace and operator-only input produce no suggestion.
  (it "history-suggestion-ignores-blank-input"
    "Empty prompts should not ghost the newest command from history."
    (with-history (history "git status" "echo done" "| trailing" "&& trailing")
      (expect (search-suggestion-equals-p history "" nil) :to-be-truthy)
      (expect (search-suggestion-equals-p history "   " nil) :to-be-truthy)
      (expect (search-suggestion-equals-p history "|" nil) :to-be-truthy)
      (expect (search-suggestion-equals-p history "&&" nil) :to-be-truthy)))

  ;; Retained: the query ends one command and precedes a space in another.
  ;; Property: contains mode returns all matching records.
  (it "search-history-use-case-delegates-mode"
  ;; Preserve the original contains-mode example alongside generated records.
  (with-history (history "git status" "make test" "grep status log")
    (expect (search-results-equal-p history "status" :contains (list "git status" "grep status log")) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (first-match (concatenate (quote string) "git status-" word))
           (second-match (concatenate (quote string) "grep status-" word)))
      (history-kit:history-add history first-match)
      (history-kit:history-add history "echo unrelated")
      (history-kit:history-add history second-match)
      (search-results-equal-p history "status" :contains (list first-match second-match)))))

  ;; Retained: typed success and agent failure carry distinct origins.
  ;; Property: failed-status filtering selects nonzero exit codes.
  (it "search-history-use-case-filters-failed-records"
  ;; Retain the nonzero-status filter regression.
  (let ((history (history-kit:make-history)))
    (add-history-record history "git status" :exit-code 0 :origin :typed)
    (add-history-record history "git deploy" :exit-code 7 :origin :agent)
    (expect (search-results-equal-p history "git" :contains (quote ("git deploy")) :exit-code :failed) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (first-failure (concatenate (quote string) "git fail-a-" word))
           (second-failure (concatenate (quote string) "git fail-b-" word)))
      (add-history-record history first-failure :exit-code 1)
      (add-history-record history (concatenate (quote string) "git success-" word) :exit-code 0)
      (add-history-record history second-failure :exit-code 7)
      (add-history-record history "echo failed" :exit-code 1)
      (search-results-equal-p history "git" :contains (list first-failure second-failure) :exit-code :failed))))

  ;; Retained: the status token selects a nonzero exit code.
  ;; Property: the status token filters interactive results.
  (it "interactive-history-search-filters-failed-records"
  ;; Keep the typed status token regression.
  (let ((history (history-kit:make-history)))
    (add-history-record history "git status" :exit-code 0 :origin :typed)
    (add-history-record history "git deploy" :exit-code 7 :origin :agent)
    (expect (interactive-search-results-equal-p history "status:failed git" (quote ("git deploy"))) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (first-failure (concatenate (quote string) "git fail-a-" word))
           (second-failure (concatenate (quote string) "git fail-b-" word)))
      (add-history-record history first-failure :exit-code 1)
      (add-history-record history (concatenate (quote string) "git success-" word) :exit-code 0)
      (add-history-record history second-failure :exit-code 7)
      (add-history-record history "echo failed" :exit-code 1)
      (interactive-search-results-equal-p history "status:failed git" (list first-failure second-failure) :unordered t))))
  ;; Retained: host matching and duration limits include both endpoints and reject missing values.
  (it "interactive-history-search-filters-host-and-duration-bounds"
    "Ctrl-R host and duration tokens use exact hosts and inclusive bounds."
    (let ((history (history-kit:make-history)))
      (add-history-record history "echo lower bound" :host "alpha" :duration-ms 100)
      (add-history-record history "echo middle" :host "alpha" :duration-ms 125)
      (add-history-record history "echo upper bound" :host "alpha" :duration-ms 150)
      (add-history-record history "echo too fast" :host "alpha" :duration-ms 99)
      (add-history-record history "echo too slow" :host "alpha" :duration-ms 151)
      (add-history-record history "echo no duration" :host "alpha")
      (add-history-record history "echo other host" :host "beta" :duration-ms 125)
      (expect (list "echo lower bound" "echo middle" "echo upper bound")
              :to-equal
              (sort
               (history-kit:history-entry-texts
                (nshell.application:interactive-history-search-use-case
                 history "host:alpha duration-min:100 duration-max:150"))
               (function string<)))))
  ;; Retained: quoted cwd values contain spaces and the last repeated filter wins.
  (it "interactive-history-search-supports-quoted-metadata-values"
    "Quoted token values preserve whitespace and combine with free-text terms."
    (let ((history (history-kit:make-history)))
      (add-history-record history "echo target" :cwd "/workspace/My Project")
      (add-history-record history "printf target" :cwd "/workspace/My Project")
      (add-history-record history "echo elsewhere" :cwd "/workspace/Other")
      (expect (interactive-search-results-equal-p history "cwd:\"/workspace/My Project\" echo" '("echo target")) :to-be-truthy)
      (expect '("echo target" "printf target")
              :to-equal
              (sort
               (history-kit:history-entry-texts
                (nshell.application:interactive-history-search-use-case
                 history "cwd:\"/workspace/My Project\""))
               #'string<))
      (expect (interactive-search-results-equal-p history "cwd:\"/workspace/My Project\" cwd:/workspace/Other" '("echo elsewhere")) :to-be-truthy)))
  ;; Retained: UTC output and usage text are literal output contracts.
  (it "history-builtin-filters-metadata-and-renders-utc-timestamps"
    "The history builtin supports host and duration filters and displays UTC timestamps on request."
    (with-builtins-context (context)
      (let* ((history (nshell.application:shell-context-history context))
             (timestamp (encode-universal-time 5 4 3 2 1 2000 0)))
        (add-history-record history "history lower" :host "alpha"
                            :duration-ms 100 :timestamp timestamp)
        (add-history-record history "history upper" :host "alpha"
                            :duration-ms 150 :timestamp nil)
        (add-history-record history "history other host" :host "beta"
                            :duration-ms 125 :timestamp timestamp)
        (add-history-record history "history too fast" :host "alpha"
                            :duration-ms 99 :timestamp timestamp)
        (add-history-record history "history too slow" :host "alpha"
                            :duration-ms 151 :timestamp timestamp)
        (add-history-record history "history missing duration" :host "alpha"
                            :timestamp timestamp)
        (assert-builtin-call
         (context "history"
                  (list "--host" "alpha" "--duration-min=100"
                        "--duration-max" "150"))
         :code 0
         :output (format nil "history lower~%history upper~%"))
        (assert-builtin-call
         (context "history"
                  (list "--timestamps" "--host=alpha" "--duration-min" "100"
                        "--duration-max=150"))
         :code 0
         :output (format nil
                         "2000-01-02T03:04:05Z history lower~%- history upper~%"))
        (assert-builtin-call
         (context "history" (list "--host" "--timestamps"))
         :code 1
         :contains (list "usage")))))

  ;; Retained: a continuation-line prefix outranks an incidental substring.
  ;; Property: line prefixes precede incidental substrings.
  (it "interactive-history-search-prefers-line-prefix-before-contains"
  ;; Preserve the continuation-line and incidental-substring ranking regression.
  (with-history (history "echo setup
git status" "printf 'not a prefix git'" "git push")
    (expect (interactive-search-results-equal-p history "git" (list "git push" (format nil "echo setup~%git status") "printf 'not a prefix git'")) :to-be-truthy))
  (check-property (:trials 100)
      ((word (gen-shell-word)))
    (let* ((history (history-kit:make-history))
           (continuation (format nil "echo setup~%git old-~a" word))
           (contains (concatenate (quote string) "printf prefix-git-" word))
           (newest (concatenate (quote string) "git new-" word)))
      (history-kit:history-add history continuation)
      (history-kit:history-add history contains)
      (history-kit:history-add history newest)
      (interactive-search-results-equal-p history "git" (list newest continuation contains)))))

  ;; Retained: the 4500-entry gapped history is a regression boundary.
  (it "interactive-history-search-handles-large-gapped-history"
    "Interactive reverse search keeps ranking with many nonmatching entries."
    (let ((history (history-kit:make-history :capacity 7000)))
      (history-kit:history-add history "echo setup
git old")
      (loop for index below 1500
            do (history-kit:history-add
                history
                (format nil "make target-~d" index)))
      (history-kit:history-add history "printf GIT middle")
      (loop for index below 1500
            do (history-kit:history-add
                history
                (format nil "cargo test-~d" index)))
      (history-kit:history-add history "git newest")
      (loop for index below 1500
            do (history-kit:history-add
                history
                (format nil "echo unrelated-~d" index)))
      (expect (interactive-search-results-equal-p history "git" '("git newest"
                   "echo setup
git old"
                   "printf GIT middle")) :to-be-truthy)))


  (it "interactive-history-search-lists-recent-history-for-empty-query"
    "Empty search shows recent entries; operator-only queries match nothing."
    (with-history (history "git status" "docker ps" "| trailing" "&& trailing")
      (expect '("&& trailing" "| trailing" "docker ps" "git status") :to-equal
              (mapcar #'history-kit:history-entry-text
                      (nshell.application:interactive-history-search-use-case history "")))
      (expect (nshell.application:interactive-history-search-use-case history "|") :to-be-null)
      (expect (nshell.application:interactive-history-search-use-case history "&&") :to-be-null))))

(describe "history-suggestion letter case"
  (flet ((history-of (&rest lines)
           (let ((history (history-kit:make-history)))
             (dolist (line lines history)
               (add-history-record history line)))))
    (it "prefers the newest line spelled as typed"
      (let ((history (history-of "echo Capital aa" "echo capital bb"
                                 "echo Capital cc")))
        (expect "apital bb" :to-equal
                (nshell.application:history-suggestion history "echo c")))
      (let ((history (history-of "echo Zeta one" "echo zeta two"
                                 "echo ZETA three")))
        (expect "eta two" :to-equal
                (nshell.application:history-suggestion history "echo z"))
        (expect "ta one" :to-equal
                (nshell.application:history-suggestion history "echo Ze"))))

    (it "prefers a continuation line spelled as typed"
      (let ((history (history-of (format nil "ls~%echo cat") "echo Capital")))
        (expect "at" :to-equal
                (nshell.application:history-suggestion history "echo c"))))

    (it "suggests nothing when the line spelled as typed is complete"
      (let ((history (history-of "echo c" "echo Capital")))
        (expect (nshell.application:history-suggestion history "echo c")
                :to-be-null)))

    (it "prefers the typed spelling over the current directory"
      (let ((history (history-kit:make-history)))
        (add-history-record history "echo cargo" :cwd "/other")
        (add-history-record history "echo Capital" :cwd "/here")
        (expect "argo" :to-equal
                (nshell.application:history-suggestion history "echo c"
                                                       :cwd "/here"))))

    (it "ignores letter case only when no line is spelled as typed"
      (expect "apital" :to-equal
              (nshell.application:history-suggestion
               (history-of "echo Capital") "echo c"))
      (multiple-value-bind (suffix line)
          (nshell.application:history-suggestion (history-of "git status") "GIT")
        (expect " status" :to-equal suffix)
        (expect "git status" :to-equal line)))))
