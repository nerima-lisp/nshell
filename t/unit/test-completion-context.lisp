(in-package #:nshell/test)

;; Property: a separator confines the context to the generated final command.
(progn
(defun %separator-context-property (command argument)
  (every (lambda (separator)
           (let ((context
                   (nshell.domain.completion:completion-context-for
                    (format nil "echo ignored ~a ~a ~a"
                            separator command argument))))
             (and (string= command
                           (nshell.domain.completion:completion-context-command context))
                  (string= argument
                           (nshell.domain.completion:completion-context-argument-prefix context))
                  (equal (list argument)
                         (nshell.domain.completion:completion-context-argument-words context))
                  (not (nshell.domain.completion:completion-context-command-position-p context))
                  (not (nshell.domain.completion:completion-context-redirection-target-p context)))))
         '("&&" "||" ";" "&")))
(describe "completion-context-separator-properties"
  ;; Regression input for the separator context property.
  (it "completion-context-for-respects-command-separators"
    (expect (%separator-context-property "git" "ch") :to-be-truthy))
  (it "generated-segments-use-only-the-final-command-and-argument"
    (check-property (:trials 50)
        ((command (gen-command-prefix :min-length 1 :max-length 8))
         (argument (gen-command-prefix :min-length 1 :max-length 8)))
      (%separator-context-property command argument)))))

;; Property: leading assignments do not change the final command or argument.
(progn
(defun %assignment-context-property (name value command argument)
  (let ((context (nshell.domain.completion:completion-context-for
                  (format nil "~a=~a ~a ~a" name value command argument))))
    (and (equal command (nshell.domain.completion:completion-context-command context))
         (equal argument (nshell.domain.completion:completion-context-argument-prefix context))
         (equal (list argument) (nshell.domain.completion:completion-context-argument-words context))
         (not (nshell.domain.completion:completion-context-command-position-p context))
         (not (nshell.domain.completion:completion-context-redirection-target-p context)))))
(describe "completion-context-assignment-properties"
  ;; Regression input for the leading-assignment context property.
  (it "completion-context-for-leading-assignment-words-uses-real-command"
    (expect (%assignment-context-property "FOO" "bar" "git" "ch") :to-be-truthy))
  (it "generated-assignment-words-do-not-become-the-command"
    (check-property (:trials 50)
        ((name (gen-shell-variable-name))
         (value (gen-command-prefix :min-length 1 :max-length 8))
         (command (gen-command-prefix :min-length 1 :max-length 8))
         (argument (gen-command-prefix :min-length 1 :max-length 8)))
      (%assignment-context-property name value command argument)))))

;; Property: generated commands replace fixed PATH order and projection examples.
(describe "completion-command-path-properties"
  (it "generated-command-names-use-path-order"
    (check-property (:trials 50)
        ((command (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((first (concatenate 'string "/one/" command))
             (last (concatenate 'string "/three/" command))
             (executable (lambda (path) (member path (list first last) :test #'string=))))
        (and (equal (list first last)
                    (nshell.domain.completion:command-path-candidates
                     command "/one:/two:/three" executable))
             (equal (list first)
                    (nshell.domain.completion:command-path-candidates
                     first "/one:/two:/three" executable)))))))

;; Property: an escaped space remains part of the logical argument prefix.
(progn
(defun %escaped-space-context-property (left right)
  (let* ((input (format nil "git ~a\\ ~a" left right))
         (expected (format nil "~a ~a" left right))
         (context (nshell.domain.completion:completion-context-for input)))
    (and (string= "git" (nshell.domain.completion:completion-context-command context))
         (string= expected (nshell.domain.completion:completion-context-argument-prefix context))
         (not (nshell.domain.completion:completion-context-command-position-p context))
         (not (nshell.domain.completion:completion-context-redirection-target-p context)))))
(describe "completion-context-escaped-space-properties"
  ;; Regression input for the escaped-space context property.
  (it "completion-context-for-escaped-space-keeps-logical-argument-prefix"
    (expect (%escaped-space-context-property "ch" "file") :to-be-truthy))
  (it "generated-escaped-spaces-stay-in-one-argument"
    (check-property (:trials 50)
        ((left (gen-command-prefix :min-length 1 :max-length 8))
         (right (gen-command-prefix :min-length 1 :max-length 8)))
      (%escaped-space-context-property left right)))))

;; Property: changing a returned argument list does not change the context.
(describe "completion-context-ownership-properties"
  (it "generated-argument-projections-are-independent"
    (check-property (:trials 50)
        ((first-arg (gen-command-prefix :min-length 1 :max-length 8))
         (second-arg (gen-command-prefix :min-length 1 :max-length 8)))
      (let* ((context (nshell.domain.completion:completion-context-for
                       (format nil "git ~a ~a" first-arg second-arg)))
             (projection (nshell.domain.completion:completion-context-argument-words context)))
        (and (= 2 (length projection))
             (progn
               (setf (first projection) "!")
               (equal (list first-arg second-arg)
                      (nshell.domain.completion:completion-context-argument-words context))))))))

;; Property: generated commands replace fixed empty PATH policy examples.
(describe "completion-empty-path-properties"
  (it "generated-commands-respect-empty-path-policy"
    (check-property (:trials 50)
        ((command (gen-command-prefix :min-length 1 :max-length 8)))
      (let ((dot-path (concatenate (quote string) "./" command))
            (bin-path (concatenate (quote string) "/bin/" command)))
        (and (equal (list command bin-path)
                    (nshell.domain.completion:command-path-candidates
                     command ":/bin" (constantly t) :empty-directory ""))
             (equal (list dot-path bin-path)
                    (nshell.domain.completion:command-path-candidates
                     command ":/bin" (constantly t) :empty-directory ".")))))))

(describe "completion-context-empty-position"
  ;; Retained: an empty input is outside the generated command domain; whole commands and arguments use gen-command-prefix with :min-length 1, and gen-shell-variable-name emits at least one character, so no generated whole input is empty.
  (it "empty-input-stays-in-command-position"
    (let ((context (nshell.domain.completion:completion-context-for "")))
      (expect "" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect (nshell.domain.completion:completion-context-command-position-p context) :to-be-truthy))))

;; Property: completing a head and completing its argument have distinct roles.
(describe "completion-context-position-properties"
  (it "generated-head-and-argument-positions"
    (check-property (:trials 50)
        ((command (gen-command-prefix :min-length 1 :max-length 8))
         (argument (gen-command-prefix :min-length 1 :max-length 8)))
      (let ((head (nshell.domain.completion:completion-context-for command))
            (arg (nshell.domain.completion:completion-context-for
                  (format nil "~a ~a" command argument)))
            (after (nshell.domain.completion:completion-context-for
                    (format nil "~a ~a " command argument))))
        (and (string= command (nshell.domain.completion:completion-context-command head))
             (nshell.domain.completion:completion-context-command-position-p head)
             (string= argument (nshell.domain.completion:completion-context-argument-prefix arg))
             (not (nshell.domain.completion:completion-context-command-position-p arg))
             (string= "" (nshell.domain.completion:completion-context-argument-prefix after))
             (not (nshell.domain.completion:completion-context-command-position-p after)))))))

(defun quoted-space-context-p (input expected)
  (let ((context (nshell.domain.completion:completion-context-for input)))
    (and (string= "git" (nshell.domain.completion:completion-context-command context))
         (string= expected (nshell.domain.completion:completion-context-argument-prefix context))
         (not (nshell.domain.completion:completion-context-command-position-p context))
         (not (nshell.domain.completion:completion-context-redirection-target-p context)))))

;; Property: inside double quotes a backslash before space remains literal.
(describe "completion-context-quoted-space-properties"
  (it "completion-context-for-double-quoted-backslash-space-keeps-literal-prefix"
    (expect (quoted-space-context-p "git \"ch\\ " "ch\\ ") :to-be-truthy))
  (it "generated-quoted-backslashes-stay-in-the-prefix"
    (check-property (:trials 50)
        ((left (gen-command-prefix :min-length 1 :max-length 8))
         (right (gen-command-prefix :min-length 0 :max-length 8)))
      (let ((expected (format nil "~a\\ ~a" left right)))
        (quoted-space-context-p (format nil "git \"~a" expected) expected)))))

(describe "completion after a trailing backslash"
  (it "completes the word before the backslash"
    (dolist (row '(("cat My\\" "cat" "My" ("My"))
                   ("ls My\\" "ls" "My" ("My"))
                   ("cd My\\" "cd" "My" ("My"))
                   ("cat My\\ n\\" "cat" "My n" ("My n"))
                   ("cat x && ls My\\" "ls" "My" ("My"))))
      (destructuring-bind (input command prefix words) row
        (let ((context (nshell.domain.completion:completion-context-for input)))
          (expect (list input command prefix words nil) :to-equal
                  (list input
                        (nshell.domain.completion:completion-context-command context)
                        (nshell.domain.completion:completion-context-argument-prefix context)
                        (nshell.domain.completion:completion-context-argument-words context)
                        (nshell.domain.completion:completion-context-command-position-p
                         context)))))))

  (it "keeps a backslash that follows a blank or a quote as the prefix"
    (dolist (row '(("cat \\" "\\") ("cat My \\" "\\") ("cat \"My\\" "My\\")))
      (expect (second row) :to-equal
              (nshell.domain.completion:completion-context-argument-prefix
               (nshell.domain.completion:completion-context-for (first row))))))

  (it "offers the files that match the word before the backslash"
    (host-kit:with-temporary-directory (directory)
      (let ((base (namestring (host-kit:ensure-directory-pathname directory))))
        (dolist (name '("My Documents/" "My Music/"))
          (host-kit:ensure-directory-tree
           (sb-ext:parse-native-namestring (concatenate 'string base name))))
        (host-kit:write-file-string
         "note" (sb-ext:parse-native-namestring
                 (concatenate 'string base "My notes.txt")))
        (nshell.infrastructure.acl:clear-directory-listing-cache)
        (unwind-protect
             (with-repl-test-state
               (flet ((names (command word)
                        (let ((text (concatenate 'string command base word)))
                          (multiple-value-bind (state candidates)
                              (nshell.presentation::%refresh-completion-session-state
                               (nshell.presentation:make-input-state
                                :buffer text :cursor-pos (length text)))
                            (declare (ignore state))
                            (sort (mapcar #'nshell.domain.completion:candidate-text
                                          candidates)
                                  #'string<))))
                      (paths (&rest names)
                        (mapcar (lambda (name) (concatenate 'string base name))
                                names)))
                 (let ((all (paths "My Documents/" "My Music/" "My notes.txt")))
                   (expect all :to-equal (names "cat " "My\\"))
                   (expect all :to-equal (names "ls " "My\\"))
                   (expect all :to-equal (names "cat x && ls " "My\\")))
                 (expect (paths "My Documents/" "My Music/") :to-equal
                         (names "cd " "My\\"))
                 (expect (paths "My notes.txt") :to-equal
                         (names "cat " "My\\ n\\"))))
          (nshell.infrastructure.acl:clear-directory-listing-cache))))))

(describe "completion-rules-tests"
  ;; Retained: pins the FOO=bar gi shape, where the cursor sits on the partial command after an assignment, so command-position stays true with an empty argument-words list and a nil redirection flag; the generated assignment property always appends an argument and asserts non-command position.
  (it "completion-context-for-leading-assignment-command-prefix-stays-command-position"
    (let ((context (nshell.domain.completion:completion-context-for "FOO=bar gi")))
      (expect "gi" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect "" :to-equal (nshell.domain.completion:completion-context-argument-prefix context))
      (expect '() :to-equal (nshell.domain.completion:completion-context-argument-words context))
      (expect (nshell.domain.completion:completion-context-command-position-p context) :to-be-truthy)
      (expect (nshell.domain.completion:completion-context-redirection-target-p context) :to-be-null)))

  ;; Retained: pins the --color option word that must stay ahead of the cursor argument a in argument-words; generated command prefixes are lowercase letters only, so the assignment property never puts a dash-led token before the argument.
  (it "completion-context-keeps-segment-local-argument-words"
    (let ((context (nshell.domain.completion:completion-context-for
                    "FOO=bar git --color a")))
      (expect "git" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect "a" :to-equal (nshell.domain.completion:completion-context-argument-prefix context))
      (expect '("--color" "a") :to-equal (nshell.domain.completion:completion-context-argument-words context))))

  ;; Retained: pins the ignored; shape, where a semicolon glued to the previous word plus the -o option and a trailing space must give an empty argument prefix while argument-words keeps ("-o"); the generated separator property surrounds the separator with spaces and ends on a non-empty argument.
  (it "completion-context-argument-words-respect-command-separators"
    (let ((context (nshell.domain.completion:completion-context-for
                    "echo ignored; kubectl -o ")))
      (expect "kubectl" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect "" :to-equal (nshell.domain.completion:completion-context-argument-prefix context))
      (expect '("-o") :to-equal (nshell.domain.completion:completion-context-argument-words context))))

  (it "pbt-redirection-target-completion-does-not-leak-command-options"
    (check-property (:trials 50)
        ((suffix (gen-command-prefix :min-length 1 :max-length 8) nil)
         (stem (gen-command-prefix :min-length 1 :max-length 4) nil))
      (let* ((command (concatenate 'string "zz-nshell-" suffix))
             (option (concatenate 'string stem "-option"))
             (kb (nshell.domain.completion:make-empty-knowledge-base)))
        (nshell.domain.completion:kb-add-command kb command :flags (list option))
        (with-test-file-filesystem ((constantly nil) (constantly nil))
          (let ((candidates
                  (nshell.domain.completion:complete
                   kb
                   (format nil "~a > ~a" command stem)
                   :filesystem *completion-test-filesystem*)))
            (null candidates))))))

  ;; Retained: the empty input boundary is outside the generated command domain; the generated position property draws command and argument with :min-length 1, so none of its inputs is empty.
  (it "completion-command-position-p-classifies-word-state"
    (let ((empty (nshell.domain.completion:completion-context-for ""))
          (command (nshell.domain.completion:completion-context-for "git"))
          (argument (nshell.domain.completion:completion-context-for "git status"))
          (after-argument (nshell.domain.completion:completion-context-for "git status ")))
      (expect "" :to-equal (nshell.domain.completion:completion-context-command empty))
      (expect (nshell.domain.completion:completion-context-command-position-p empty) :to-be-truthy)
      (expect "git" :to-equal (nshell.domain.completion:completion-context-command command))
      (expect (nshell.domain.completion:completion-context-command-position-p command) :to-be-truthy)
      (expect "status" :to-equal (nshell.domain.completion:completion-context-argument-prefix argument))
      (expect (nshell.domain.completion:completion-context-command-position-p argument) :to-be-falsy)
      (expect "" :to-equal (nshell.domain.completion:completion-context-argument-prefix after-argument))
      (expect (nshell.domain.completion:completion-context-command-position-p after-argument) :to-be-falsy)))

  ;; Retained: pins FOO=bar git, where the command word ends at the cursor, so %command-word skips the assignment and %argument-word-values-after-command returns (); the generated assignment property always appends an argument and asserts command-position nil.
  (it "completion-context-skips-leading-assignments-for-command-word"
    (let ((context (nshell.domain.completion:completion-context-for "FOO=bar git")))
      (expect "git" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect (nshell.domain.completion:completion-context-command-position-p context) :to-be-truthy)
      (expect '() :to-equal (nshell.domain.completion:completion-context-argument-words context))))

  ;; Retained: pins the trailing-space boundary where %current-completion-word-at-cursor returns nil, emptying the prefix while the finished word status stays in argument-words; the generated position property never inspects argument-words and so cannot catch that split.
  (it "completion-context-uses-latest-word-only-at-cursor-boundary"
    (let ((at-argument (nshell.domain.completion:completion-context-for "git status"))
          (after-argument (nshell.domain.completion:completion-context-for "git status ")))
      (expect "status" :to-equal (nshell.domain.completion:completion-context-argument-prefix at-argument))
      (expect '("status") :to-equal (nshell.domain.completion:completion-context-argument-words at-argument))
      (expect "" :to-equal (nshell.domain.completion:completion-context-argument-prefix after-argument))
      (expect '("status") :to-equal (nshell.domain.completion:completion-context-argument-words after-argument))))

  ;; Retained: constructor input ownership is not exercised by the public parser.
  (it "completion-context-argument-words-list-is-domain-owned"
    "Completion contexts should not expose mutable aggregate storage."
    (let* ((words (list "status" "--short"))
           (context (nshell.domain.completion::%make-completion-context
                     :command "git"
                     :argument-prefix "--short"
                     :argument-words words
                     :command-position-p nil
                     :redirection-target-p nil))
           (projected
             (nshell.domain.completion:completion-context-argument-words context)))
      (setf (first words) "mutated-input")
      (setf (first projected) "mutated-projection")
      (expect '("status" "--short") :to-equal (nshell.domain.completion:completion-context-argument-words context))))

  ;; Retained: these exact symbol names define the constructor namespace boundary.
  (it "completion-context-constructors-are-internal-boundaries"
    "Completion context construction should not expose legacy unprefixed helper names."
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (dolist (name '("%MAKE-COMPLETION-CONTEXT"
                      "%MAKE-RAW-COMPLETION-CONTEXT"
                      "%COMPLETION-CONTEXT-COMMAND"
                      "%COMPLETION-CONTEXT-ARGUMENT-PREFIX"
                      "%COMPLETION-CONTEXT-ARGUMENT-WORDS"
                      "%COMPLETION-CONTEXT-COMMAND-POSITION-P"
                      "%COMPLETION-CONTEXT-REDIRECTION-TARGET-P"
                      "%MAKE-COMPLETION-WORD"
                      "%MAKE-COMPLETION-INPUT-ANALYSIS"
                      "%STARTS-WITH-P"
                      "%WORD-LIKE-TOKEN-P"
                      "%REDIRECTION-TOKEN-P"
                      "%COMMAND-SEGMENT-TOKENS"
                      "%SHELL-COMPLETION-WORDS"
                      "%TOKEN-ENDING-BEFORE-POSITION"
                      "%REDIRECTION-TARGET-POSITION-P"
                      "%COMMAND-WORD"
                      "%ARGUMENT-WORD-VALUES-AFTER-COMMAND"
                      "%LATEST-COMPLETION-WORD"
                      "%CURRENT-COMPLETION-WORD-AT-CURSOR"
                      "%ANALYZE-COMPLETION-INPUT"
                      "%COMPLETION-COMMAND-POSITION-P"
                      "%COMPLETION-ANALYSIS-COMMAND-POSITION-P"
                      "%COMPLETION-ANALYSIS-COMMAND"
                      "%COMPLETION-ANALYSIS-ARGUMENT-PREFIX"
                      "%COMPLETION-ANALYSIS-ARGUMENT-WORDS"
                      "%COMPLETION-ANALYSIS-REDIRECTION-TARGET-P"
                      "%COMPLETION-CONTEXT-FROM-ANALYSIS"
                      "%COMPLETION-WORD-VALUE"
                      "%COMPLETION-WORD-START"
                      "%COMPLETION-WORD-END"
                      "%COMPLETION-INPUT-ANALYSIS-COMMAND-WORD"))
        (expect (fboundp (find-symbol name '#:nshell.domain.completion)) :to-be-truthy))
      (dolist (name '("MAKE-COMPLETION-CONTEXT"
                      "MAKE-COMPLETION-WORD"
                      "MAKE-COMPLETION-INPUT-ANALYSIS"
                      "COMPLETION-WORD-VALUE"
                      "COMPLETION-WORD-START"
                      "COMPLETION-WORD-END"
                      "COMPLETION-INPUT-ANALYSIS-COMMAND-WORD"))
        (expect (defined-symbol-p name) :to-be-falsy))
      (dolist (name '("STARTS-WITH-P"
                      "WORD-LIKE-TOKEN-P"
                      "REDIRECTION-TOKEN-P"
                      "COMMAND-SEGMENT-TOKENS"
                      "SHELL-COMPLETION-WORDS"
                      "TOKEN-ENDING-BEFORE-POSITION"
                      "REDIRECTION-TARGET-POSITION-P"
                      "COMMAND-WORD"
                      "ARGUMENT-WORD-VALUES-AFTER-COMMAND"
                      "LATEST-COMPLETION-WORD"
                      "CURRENT-COMPLETION-WORD-AT-CURSOR"
                      "ANALYZE-COMPLETION-INPUT"
                      "COMPLETION-COMMAND-POSITION-P"
                      "COMPLETION-ANALYSIS-COMMAND-POSITION-P"
                      "COMPLETION-ANALYSIS-COMMAND"
                      "COMPLETION-ANALYSIS-ARGUMENT-PREFIX"
                      "COMPLETION-ANALYSIS-ARGUMENT-WORDS"
                      "COMPLETION-ANALYSIS-REDIRECTION-TARGET-P"
                      "COMPLETION-CONTEXT-FROM-ANALYSIS"))
        (multiple-value-bind (symbol status)
            (find-symbol name '#:nshell.domain.completion)
          (expect (and status (fboundp symbol)) :to-be-falsy)))))

  ;; Retained: the exact constructor symbols enforce the query namespace boundary.
  (it "completion-query-constructor-is-internal-boundary"
    "Completion query construction should stay behind completion-query-for."
    (expect (fboundp 'nshell.domain.completion::make-completion-query) :to-be-falsy)
    (expect (fboundp 'nshell.domain.completion::%make-completion-query) :to-be-truthy))

  ;; Retained: pins the private predicate's exact T/NIL contract for :word, :error, and :pipe tokens with :to-be t; generated tokens are only observed through callers that coerce the result in if, so a non-canonical true would pass.
  (it "completion-context-word-like-token-p-returns-canonical-booleans"
    (expect t :to-be (nshell.domain.completion::%word-like-token-p
               (nshell.domain.parsing:make-token :word "git")))
    (expect t :to-be (nshell.domain.completion::%word-like-token-p
               (nshell.domain.parsing:make-token :error "git")))
    (expect (nshell.domain.completion::%word-like-token-p
               (nshell.domain.parsing:make-token :pipe "|")) :to-be-null))

  ;; Retained: pins the length guard where the prefix gitx is longer than the text git; candidate-prefix-match-p rejects a longer prefix before reaching %starts-with-p, and generated candidates extend their prefix, so no generated pair reaches that guard. The case-folded GIT match is also exercised by the generated candidate-prefix property, which upcases its prefix against a lowercase candidate.
  (it "completion-context-starts-with-p-performs-case-insensitive-prefix-match"
    "%starts-with-p returns true when text starts with prefix (case-folded)."
    (flet ((swp (prefix text)
             (nshell.domain.completion::%starts-with-p prefix text)))
      (expect (swp "" "anything") :to-be-truthy)
      (expect (swp "git" "git checkout") :to-be-truthy)
      (expect (swp "GIT" "git checkout") :to-be-truthy)
      (expect (swp "gitx" "git") :to-be-falsy)
      (expect (swp "checkout" "git") :to-be-falsy)))

  ;; Retained: pins the per-type truth table of %redirection-token-p (:redirect true; :pipe, :word, :newline false) on make-token values; generated input reaches redirection only through a > character, which yields a single token type.
  (it "completion-context-redirection-token-p-recognizes-redirect-type"
    "%redirection-token-p returns true only for :redirect tokens."
    (flet ((redir (type)
             (nshell.domain.completion::%redirection-token-p
              (nshell.domain.parsing:make-token type ""))))
      (expect (redir :redirect) :to-be-truthy)
      (expect (redir :pipe) :to-be-falsy)
      (expect (redir :word) :to-be-falsy)
      (expect (redir :newline) :to-be-falsy)))

  ;; Retained: pins the token-count contract of %command-segment-tokens: the whole list when no separator exists, the separator excluded after &&, and one token left after a semicolon, while the generated separator property always follows one separator with two words and checks only projected strings.
  (it "completion-context-command-segment-tokens-returns-tokens-after-last-separator"
    "%command-segment-tokens strips everything up to and including the last separator."
    (flet ((tokens (input)
             (nshell.domain.parsing:tokenization-result-tokens
              (nshell.domain.parsing:tokenize input))))
      (flet ((seg (input)
               (nshell.domain.completion::%command-segment-tokens
                (tokens input))))
        ;; no separator: whole token list returned
        (expect 2 :to-equal (length (seg "git checkout")))
        ;; after &&: only "git" and "ch" returned
        (expect 2 :to-equal (length (seg "echo a && git ch")))
        ;; after semicolon
        (expect 1 :to-equal (length (seg "a ; b"))))))

  ;; Retained: pins the flush contract of %shell-completion-words, where a :pipe token ends the current word so ls and foo stay separate and gap-separated words keep their order; completion-context-for first cuts the tokens with %command-segment-tokens, and :pipe is one of its separator types, so a pipe never survives into the segment whose command and argument strings the generated properties read.
  (it "completion-context-shell-completion-words-merges-adjacent-word-tokens"
    "%shell-completion-words combines adjacent word-like tokens into single logical words."
    (flet ((tokens (input)
             (nshell.domain.parsing:tokenization-result-tokens
              (nshell.domain.parsing:tokenize input))))
      (flet ((words (input)
               (mapcar #'nshell.domain.completion::%completion-word-value
                       (nshell.domain.completion::%shell-completion-words
                        (tokens input)))))
        (expect '("git" "checkout") :to-equal (words "git checkout"))
        ;; pipe is not word-like so it triggers a flush
        (expect '("ls" "foo") :to-equal (words "ls | foo"))
        ;; multiple args
        (expect '("git" "--color" "status") :to-equal (words "git --color status")))))

  (it "pbt-filesystem-redirection-completion-preserves-prefix"
    (check-property (:trials 50)
        ((prefix (gen-command-prefix :min-length 1 :max-length 4) nil))
      (with-test-file-filesystem
          ((lambda (dir)
             (declare (ignore dir))
             (list (concatenate 'string prefix "-out.log")
                   "unrelated.log"))
           (lambda (dir)
             (declare (ignore dir))
             (list (concatenate 'string prefix "-dir/"))))
        (let ((candidates
                (nshell.domain.completion:complete
                 nshell.domain.completion::*built-in-rule-knowledge-base*
                 (concatenate 'string "git > " prefix)
                 :filesystem *completion-test-filesystem*)))
          (and candidates
               (every (lambda (candidate)
                        (completion-prefix-p
                         prefix
                         (nshell.domain.completion:candidate-text candidate)))
                      candidates)
               (every (lambda (candidate)
                        (member (nshell.domain.completion:candidate-kind candidate)
                                '(:file :directory)))
                      candidates))))))

;; Retained: fixes the /one:/two:/three probe log where /two/git is the first hit, so /three/git must not be probed and calls are (/one/git /two/git); the generated PATH property calls command-path-candidates, which probes every entry and never records calls.
(it "first-command-path-candidate-stops-at-first-executable"
    "The first-candidate lookup does not inspect later PATH entries."
    (let ((calls nil))
      (flet ((executable-p (path)
               (push path calls)
               (string= path "/two/git")))
        (expect "/two/git" :to-equal
                (nshell.domain.completion::%first-command-path-candidate
                 "git" "/one:/two:/three" #'executable-p))
        (expect '("/one/git" "/two/git") :to-equal (nreverse calls)))))

;; Retained: fixes the all-miss PATH /one:/two:/three where each entry must be probed exactly once in order before nil; the generated PATH property builds command names that exist in an entry, so the exhausting loop is never taken.
(it "first-command-path-candidate-checks-each-path-entry-on-miss"
    "A missing command checks every PATH entry exactly once."
    (let ((calls nil))
      (flet ((executable-p (path)
               (push path calls)
               nil))
        (expect (nshell.domain.completion::%first-command-path-candidate
                 "git" "/one:/two:/three" #'executable-p) :to-be-null)
        (expect '("/one/git" "/two/git" "/three/git")
                :to-equal (nreverse calls)))))

;; Retained: fixes the :empty-directory "." projection ./git for an empty PATH element and the qualified command ./bin/git probed as itself without splitting PATH; the generated empty-PATH property drives only the plural command-path-candidates and never the qualified-command branch or the probe log.
(it "first-command-path-candidate-preserves-path-projection-rules"
    "Empty PATH elements and qualified commands preserve existing semantics."
    (let ((calls nil))
      (flet ((executable-p (path)
               (push path calls)
               (member path '("./git" "./bin/git") :test #'string=)))
        (expect "./git" :to-equal
                (nshell.domain.completion::%first-command-path-candidate
                 "git" "" #'executable-p :empty-directory "."))
        (expect '("./git") :to-equal (nreverse calls))
        (setf calls nil)
        (expect "./bin/git" :to-equal
                (nshell.domain.completion::%first-command-path-candidate
                 "./bin/git" "/one:/two" #'executable-p))
        (expect '("./bin/git") :to-equal (nreverse calls)))))

;; Retained: actual filesystem permissions and missing paths require OS interaction.
(it "executable-file-p-handles-file-modes-and-missing-paths"
    "Executable lookup accepts executable files and rejects other paths."
    (let ((path (format nil "/tmp/nshell-executable-test-~d" (get-universal-time))))
      (unwind-protect
           (progn
             (with-open-file (stream path :direction :output
                                     :if-exists :supersede
                                     :if-does-not-exist :create)
               (write-line "test" stream))
             (sb-posix:chmod path #o600)
             (expect (nshell.infrastructure.acl:executable-file-p path) :to-be-null)
             (sb-posix:chmod path #o700)
             (expect (nshell.infrastructure.acl:executable-file-p path) :to-be-truthy))
        (when (probe-file path) (delete-file path)))
      (expect (nshell.infrastructure.acl:executable-file-p
               (concatenate 'string path "-missing")) :to-be-null)))


  ;; Retained: the missing qualified command tests the negative boundary.
  (it "command-path-candidates-honors-directory-command"
    "command-path-candidates checks directory-qualified commands directly."
    (flet ((executable-p (path)
             (string= path "./git")))
      (expect '("./git") :to-equal (nshell.domain.completion:command-path-candidates
                  "./git" "/bin:/usr/bin" #'executable-p))
      (expect (nshell.domain.completion:command-path-candidates
            "./missing" "/bin:/usr/bin" #'executable-p) :to-be-null)))

  ;; Retained: exact helper symbols define the path-command namespace boundary.
  (it "path-command-helpers-are-internal-boundaries"
    "Path command helper functions should not expose unprefixed legacy names."
    (expect :external :to-be (nth-value 1
                       (find-symbol "COMMAND-PATH-CANDIDATES"
                                    '#:nshell.domain.completion)))
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (dolist (name '("%PATH-SEPARATOR-P"
                      "%COMMAND-PREFIX-HAS-DIRECTORY-P"
                      "%SPLIT-PATH"
                      "%JOIN-DIRECTORY-COMMAND"
                      "%ENTRY-COMMAND-NAME"
                      "%EXECUTABLE-CANDIDATE-P"
                      "%PATH-COMMAND-DIRECTORY-PATHNAME"
                      "%LIST-PATH-COMMAND-DIRECTORY"
                      "%PATH-COMMAND-ENTRY-CANDIDATE"
                      "%PATH-COMMAND-CANDIDATES-FROM-ENTRIES"
                      "%COMMAND-CANDIDATES-FROM-PATH"))
        (expect (fboundp (find-symbol name '#:nshell.domain.completion)) :to-be-truthy))
      (dolist (name '("PATH-SEPARATOR-P"
                      "COMMAND-PREFIX-HAS-DIRECTORY-P"
                      "SPLIT-PATH"
                      "JOIN-DIRECTORY-COMMAND"
                      "ENTRY-COMMAND-NAME"
                      "EXECUTABLE-CANDIDATE-P"
                      "PATH-COMMAND-DIRECTORY-PATHNAME"
                      "LIST-PATH-COMMAND-DIRECTORY"
                      "PATH-COMMAND-ENTRY-CANDIDATE"
                      "PATH-COMMAND-CANDIDATES-FROM-ENTRIES"
                      "COMMAND-CANDIDATES-FROM-PATH"))
        (expect (defined-symbol-p name) :to-be-falsy))))

  ;; Retained: pins the only-separator boundary /, which must stay one character because the loop only trims while end > 1, next to an already-trimmed input; generated file completion does hand trailing-slash strings to %entry-path-name (the redirection property lists <prefix>-dir/), but the prefix keeps every name longer than one character, so the lone / needs this literal.
  (it "trim-trailing-path-separators-removes-trailing-slashes"
    "trim-trailing-path-separators strips trailing / unless the string is only slashes."
    (flet ((trim (s) (nshell.domain.completion::%trim-trailing-path-separators s)))
      (expect "/usr/bin" :to-equal (trim "/usr/bin/"))
      (expect "/usr/bin" :to-equal (trim "/usr/bin"))
      ;; single slash preserved (only-separator case)
      (expect "/" :to-equal (trim "/"))))

  ;; Retained: generated directory-only pathnames such as the trailing-slash folder/ entries still carry a name, so only this literal (:absolute) pathname covers the keyword guard in %pathname-last-directory-component where a root without a name must yield nil instead of :ABSOLUTE.
  (it "entry-path-name-falls-back-to-directory-tail-component"
    "entry-path-name uses the final directory component when no file component exists."
    (flet ((entry-name (path) (nshell.domain.completion::%entry-path-name path)))
      (expect "project" :to-equal (entry-name (make-pathname :directory '(:absolute "tmp" "project"))))
      (expect (entry-name (make-pathname :directory '(:absolute))) :to-be-null)))

  ;; Retained: exact constructor symbols define the filesystem query boundary.
  (it "filesystem-query-constructors-are-internal-boundaries"
    "Filesystem completion query construction should not expose unprefixed helpers."
    (expect (fboundp 'nshell.domain.completion::%make-file-completion-prefix-projection) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%make-path-command-query) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%make-file-completion-query) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%make-empty-filesystem-candidate-set) :to-be-truthy)
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (expect (defined-symbol-p "MAKE-FILE-COMPLETION-PREFIX-PROJECTION") :to-be-falsy)
      (expect (defined-symbol-p "MAKE-PATH-COMMAND-QUERY") :to-be-falsy)
      (expect (defined-symbol-p "MAKE-FILE-COMPLETION-QUERY") :to-be-falsy)
      (expect (defined-symbol-p "MAKE-FILESYSTEM-CANDIDATE-SET") :to-be-falsy)))

  ;; Retained: exact accessor symbols define the filesystem query boundary.
  (it "filesystem-query-state-accessors-are-internal-boundaries"
    "Filesystem query state should be read through internal accessors only."
    (expect (fboundp 'nshell.domain.completion::%path-command-query-path) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%path-command-query-prefix) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-query-directory-prefix) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-query-name-prefix) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-query-directory) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-query-include-files) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-query-include-directories) :to-be-truthy)
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (expect (defined-symbol-p "PATH-COMMAND-QUERY-PATH") :to-be-falsy)
      (expect (defined-symbol-p "PATH-COMMAND-QUERY-PREFIX") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-DIRECTORY-PREFIX") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-NAME-PREFIX") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-DIRECTORY") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-INCLUDE-FILES") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-INCLUDE-DIRECTORIES") :to-be-falsy)
      (expect (defined-symbol-p "PATH-COMMAND-QUERY-ACTIVE-P") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-QUERY-FROM-PREFIX") :to-be-falsy)))

  ;; Retained: fixes the slash-free foo input (directory prefix "", file prefix foo) and the trailing-slash src/ input (directory prefix src/, file prefix ""); generated file prefixes split only the slash-free form or ~/<stem> (the tilde property), so the empty file prefix after a trailing slash needs this literal.
  (it "split-file-completion-prefix-splits-on-last-slash"
    "split-file-completion-prefix returns (dir-prefix . file-prefix) split at last /."
    (flet ((split (s)
             (multiple-value-list
              (nshell.domain.completion::%split-file-completion-prefix s))))
      (expect '("" "foo") :to-equal (split "foo"))
      (expect '("/usr/" "bin") :to-equal (split "/usr/bin"))
      (expect '("src/" "") :to-equal (split "src/")))
    (let ((projection
            (nshell.domain.completion::%project-file-completion-prefix "src/main")))
      (expect "src/" :to-equal (nshell.domain.completion::%file-completion-prefix-projection-directory-prefix
                    projection))
      (expect "main" :to-equal (nshell.domain.completion::%file-completion-prefix-projection-file-prefix
                    projection))))

  ;; Retained: exact projection accessor symbols define the namespace boundary.
  (it "file-completion-prefix-projection-accessors-are-internal-boundaries"
    "File prefix projection readers should stay internal to the filesystem boundary."
    (expect (fboundp 'nshell.domain.completion::%file-completion-prefix-projection-directory-prefix) :to-be-truthy)
    (expect (fboundp 'nshell.domain.completion::%file-completion-prefix-projection-file-prefix) :to-be-truthy)
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (expect (defined-symbol-p "FILE-COMPLETION-PREFIX-PROJECTION-DIRECTORY-PREFIX") :to-be-falsy)
      (expect (defined-symbol-p "FILE-COMPLETION-PREFIX-PROJECTION-FILE-PREFIX") :to-be-falsy)))

  ;; Retained: exact filesystem helper symbols define the namespace boundary.
  (it "file-completion-helpers-are-internal-boundaries"
    "File completion helper functions should not expose unprefixed legacy names."
    (flet ((defined-symbol-p (name)
             (nth-value 1 (find-symbol name '#:nshell.domain.completion))))
      (dolist (name '("%TRIM-TRAILING-PATH-SEPARATORS"
                      "%PATHNAME-DIRECTORY-TAIL-COMPONENT"
                      "%PATHNAME-LAST-DIRECTORY-COMPONENT"
                      "%PATHNAME-FILE-COMPONENT-NAME"
                      "%ENTRY-PATH-NAME"
                      "%PROJECT-FILE-COMPLETION-PREFIX"
                      "%SPLIT-FILE-COMPLETION-PREFIX"
                      "%FILE-COMPLETION-DIRECTORY-STRING"
                      "%SAFE-FILE-COMPLETION-LIST"
                      "%ENSURE-DIRECTORY-CANDIDATE-SUFFIX"
                      "%FILE-COMPLETION-ENTRY-CANDIDATE"
                      "%ADD-FILE-COMPLETION-ENTRIES"
                      "%FILE-CANDIDATES-FROM-DIRECTORY"))
        (expect (fboundp (find-symbol name '#:nshell.domain.completion)) :to-be-truthy))
      (dolist (name '("TRIM-TRAILING-PATH-SEPARATORS"
                      "PATHNAME-DIRECTORY-TAIL-COMPONENT"
                      "PATHNAME-LAST-DIRECTORY-COMPONENT"
                      "PATHNAME-FILE-COMPONENT-NAME"
                      "ENTRY-PATH-NAME"
                      "PROJECT-FILE-COMPLETION-PREFIX"
                      "SPLIT-FILE-COMPLETION-PREFIX"
                      "FILE-COMPLETION-DIRECTORY-PATHNAME"
                      "FILE-COMPLETION-DIRECTORY-STRING"
                      "SAFE-FILE-COMPLETION-LIST"
                      "ENSURE-DIRECTORY-CANDIDATE-SUFFIX"
                      "FILE-COMPLETION-ENTRY-CANDIDATE"
                      "ADD-FILE-COMPLETION-ENTRIES"
                      "FILE-CANDIDATES-FROM-DIRECTORY"))
        (expect (defined-symbol-p name) :to-be-falsy))))

  ;; Retained: pins the duplicate listing (#p"tool" #p"tool") reduced to one :file candidate by candidate text; the generated filesystem fixtures list distinct names, so the dedup branch of %filesystem-candidate-set-add is never taken.
  (it "file-candidates-from-directory-deduplicates-by-candidate-text"
    (with-test-file-filesystem
        ((lambda (dir)
           (declare (ignore dir))
           (list #p"tool" #p"tool"))
         (lambda (dir)
           (declare (ignore dir))
           nil))
      (let* ((candidates
               (nshell.domain.completion::%file-candidates-from-directory
                *completion-test-filesystem*
                "to"
                :include-files t
                :include-directories nil))
             (texts (completion-texts candidates)))
        (expect '("tool") :to-equal texts)
        (expect :file :to-be (nshell.domain.completion:candidate-kind
                       (first candidates))))))

  ;; Retained: pins the accumulator contract that %filesystem-candidate-set-add returns the same set object, conses newest-first (entry-<size-1> first), and keeps the original :file kind when the same text is re-added as :directory, at populations of 81, 289, and 1089; the generated properties read only final candidate texts and kinds, never the seen index or insertion order.
  (it "filesystem-candidate-set-indexes-and-reuses-accumulator"
    (dolist (size (list 81 289 1089))
      (let ((set (nshell.domain.completion::%make-empty-filesystem-candidate-set)))
        (expect (eq set
                    (nshell.domain.completion::%filesystem-candidate-set-add
                     set nil))
                :to-be-truthy)
        (expect 0 :to-equal
                (hash-table-count
                 (nshell.domain.completion::%filesystem-candidate-set-seen set)))
        (expect nil :to-be
                (nshell.domain.completion::%filesystem-candidate-set-candidates set))
        (dotimes (index size)
          (let* ((text (format nil "entry-~D" index))
                 (candidate (nshell.domain.completion:make-candidate text :kind :file))
                 (result (nshell.domain.completion::%filesystem-candidate-set-add
                          set candidate)))
            (expect (eq set result) :to-be-truthy)))
        (expect (hash-table-p
                 (nshell.domain.completion::%filesystem-candidate-set-seen set))
                :to-be-truthy)
        (expect size :to-equal
                (hash-table-count
                 (nshell.domain.completion::%filesystem-candidate-set-seen set)))
        (let ((candidates
                (nshell.domain.completion::%filesystem-candidate-set-candidates set)))
          (expect size :to-equal (length candidates))
          (expect (format nil "entry-~D" (1- size)) :to-equal
                  (nshell.domain.completion:candidate-text (first candidates)))
          (let* ((first-text (format nil "entry-~D" 0))
                 (duplicate
                   (nshell.domain.completion:make-candidate
                    (copy-seq first-text)
                    :kind :directory))
                 (result
                   (nshell.domain.completion::%filesystem-candidate-set-add
                    set duplicate)))
            (expect (eq set result) :to-be-truthy)
            (expect size :to-equal
                    (hash-table-count
                     (nshell.domain.completion::%filesystem-candidate-set-seen set)))
            (let* ((candidates-after-duplicate
                     (nshell.domain.completion::%filesystem-candidate-set-candidates set))
                   (retained-first (car (last candidates-after-duplicate))))
              (expect size :to-equal (length candidates-after-duplicate))
              (expect first-text :to-equal
                      (nshell.domain.completion:candidate-text retained-first))
              (expect :file :to-be
                      (nshell.domain.completion:candidate-kind retained-first))))))))
  ;; Retained: fixed input sizes verify the measured membership probe count.
  (it "filesystem-candidate-membership-probes-scale-linearly"
    (let ((probe-count 0)
          (original-probe
            (symbol-function
             (quote nshell.domain.completion::%filesystem-candidate-set-contains-p))))
      (labels ((run-size (size)
                 (let ((entries
                         (loop for index below size
                               collect (format nil "entry-~D" index))))
                   (with-test-filesystem
                       (:directory-files
                        (lambda (directory)
                          (declare (ignore directory))
                          entries)
                        :subdirectories (constantly nil))
                     (let ((before probe-count)
                           (candidates
                             (nshell.domain.completion::%file-candidates-from-directory
                              *completion-test-filesystem*
                              ""
                              :include-files t
                              :include-directories nil)))
                       (expect size :to-equal (length candidates))
                       (- probe-count before))))))
        (with-rebound-function
            (nshell.domain.completion::%filesystem-candidate-set-contains-p
             (lambda (set text)
               (incf probe-count)
               (funcall original-probe set text)))
          (let ((small-probes (run-size 2000))
                (large-probes (run-size 20000)))
            (expect 2000 :to-equal small-probes)
            (expect 20000 :to-equal large-probes)
            (expect (* 10 small-probes) :to-equal large-probes))))))
  ;; Retained: fixes the sources (git status), (cat > out), (cat > , (progn ...), and (progn ; note whose real scan-input roles :command-head, :argument, :redirect-target, :host-form, :comment, and :none each project a distinct context, including $TARGET/variable- expansion; generated input goes through completion-context-for, which never sees a scan-result or a reader-context role.
  (it "completion-context-for-scan-projects-each-cursor-role"
  (labels ((classify-head (head)
             (if (member (string-upcase head) '("PROGN" "+") :test #'string=)
                 :host-form
                 :command-island))
           (scan-context (source cursor)
             (let* ((scan
                      (nshell.domain.parsing:scan-input
                       source
                       :cursor cursor
                       :reader-context :auto
                       :head-classifier #'classify-head))
                    (context
                      (nshell.domain.completion:completion-context-for-scan
                       scan cursor)))
               (values scan context)))
           (expect-empty-context (context)
             (expect "" :to-equal
                     (nshell.domain.completion:completion-context-command context))
             (expect "" :to-equal
                     (nshell.domain.completion:completion-context-argument-prefix
                      context))
             (expect '() :to-equal
                     (nshell.domain.completion:completion-context-argument-words
                      context))
             (expect nil :to-be
                     (nshell.domain.completion:completion-context-command-position-p
                      context))
             (expect nil :to-be
                     (nshell.domain.completion:completion-context-redirection-target-p
                      context))))
    (multiple-value-bind (scan context) (scan-context "(git status)" 3)
      (expect :command-head :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "gi" :to-equal
              (nshell.domain.completion:completion-context-command context))
      (expect "" :to-equal
              (nshell.domain.completion:completion-context-argument-prefix context))
      (expect '() :to-equal
              (nshell.domain.completion:completion-context-argument-words context))
      (expect t :to-be
              (nshell.domain.completion:completion-context-command-position-p context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-redirection-target-p context)))
    (multiple-value-bind (scan context) (scan-context "(git status)" 8)
      (expect :argument :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "git" :to-equal
              (nshell.domain.completion:completion-context-command context))
      (expect "sta" :to-equal
              (nshell.domain.completion:completion-context-argument-prefix context))
      (expect '("sta") :to-equal
              (nshell.domain.completion:completion-context-argument-words context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-command-position-p context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-redirection-target-p context)))
    (multiple-value-bind (scan context) (scan-context "(cat > out)" 9)
      (expect :argument :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "cat" :to-equal
              (nshell.domain.completion:completion-context-command context))
      (expect "ou" :to-equal
              (nshell.domain.completion:completion-context-argument-prefix context))
      (expect (list "ou") :to-equal
              (nshell.domain.completion:completion-context-argument-words context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-command-position-p context))
      (expect t :to-be
              (nshell.domain.completion:completion-context-redirection-target-p context)))
    (multiple-value-bind (scan context) (scan-context "(cat > " 7)
      (expect :redirect-target :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "cat" :to-equal
              (nshell.domain.completion:completion-context-command context))
      (expect "" :to-equal
              (nshell.domain.completion:completion-context-argument-prefix context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-argument-words context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-command-position-p context))
      (expect t :to-be
              (nshell.domain.completion:completion-context-redirection-target-p context)))
    (multiple-value-bind (scan context)
        (scan-context "(progn (+ 1 2))" 8)
      (expect :host-form :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect-empty-context context))
    (multiple-value-bind (scan context)
        (scan-context "(progn ; note" 9)
      (expect :comment :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect-empty-context context))
    (multiple-value-bind (scan context)
        (scan-context "(progn)" 7)
      (expect :none :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect-empty-context context))
    (with-test-file-filesystem
        ((lambda (directory)
           (when (search "/home/user/target" (namestring directory))
             (list #p"variable-note.txt")))
         (constantly nil))
      (let* ((source "(cat $TARGET/variable-)")
             (cursor (1- (length source))))
        (multiple-value-bind (scan context) (scan-context source cursor)
          (expect :argument :to-be
                  (nshell.domain.parsing:scan-result-cursor-role scan))
          (expect "cat" :to-equal
                  (nshell.domain.completion:completion-context-command context))
          (expect "$TARGET/variable-" :to-equal
                  (nshell.domain.completion:completion-context-argument-prefix context))
          (let ((candidates
                  (nshell.domain.completion:complete-in-context
                   (nshell.domain.completion:make-empty-knowledge-base)
                   source
                   context
                   :filesystem *completion-test-filesystem*
                   :variable-names (list (cons "TARGET" "/home/user/target")))))
            (expect (list "$TARGET/variable-note.txt") :to-equal
                    (mapcar
                     (lambda (candidate)
                       (nshell.domain.completion:candidate-text candidate))
                     candidates))))))))
  ;; Retained: fixes the bare ch source whose scanner reports the :argument role while the reconstructed segment is a bare head, so the (and (eq role :argument) ...) clause must still set command-position true; generated properties never give completion-context-for-scan an :argument role for a bare head.
  (it "completion-context-for-scan-preserves-command-position-for-bare-head"
    (let* ((source "ch")
           (cursor (length source))
           (scan
             (nshell.domain.parsing:scan-input
              source
              :cursor cursor
              :reader-context :auto))
           (context
             (nshell.domain.completion:completion-context-for-scan scan cursor)))
      (expect :argument :to-be
              (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "ch" :to-equal
              (nshell.domain.completion:completion-context-command context))
      (expect "" :to-equal
              (nshell.domain.completion:completion-context-argument-prefix context))
      (expect (list) :to-equal
              (nshell.domain.completion:completion-context-argument-words context))
      (expect t :to-be
              (nshell.domain.completion:completion-context-command-position-p context))
      (expect nil :to-be
              (nshell.domain.completion:completion-context-redirection-target-p context)))))

(describe "unfinished sexp completion"
  (it "completes a command in an unfinished sexp"
    (let* ((source "(progn (git st")
           (cursor (length source))
           (scan (nshell.domain.parsing:scan-input
                  source :cursor cursor :reader-context :auto
                  :head-classifier (lambda (head)
                                     (if (string-equal head "progn")
                                         :host-form :command-island))))
           (context (nshell.domain.completion:completion-context-for-scan scan cursor)))
      (expect :argument :to-be (nshell.domain.parsing:scan-result-cursor-role scan))
      (expect "git" :to-equal (nshell.domain.completion:completion-context-command context))
      (expect "st" :to-equal (nshell.domain.completion:completion-context-argument-prefix context))
      (with-seeded-completion-knowledge-base (kb)
        (with-test-file-filesystem ((constantly nil) (constantly nil))
          (assert-completion-texts-include
           (nshell.domain.completion:complete-in-context
            kb source context :filesystem *completion-test-filesystem*)
           "status"))))))

;; Replaces the PTY scenarios J03 (CDPATH) and J04 (relative $TARGET): candidate
;; generation runs against the injected filesystem, never a real directory.
(describe "completion in context with variable-backed paths"
  (labels ((context-for (source cursor)
             (nshell.domain.completion:completion-context-for-scan
              (nshell.domain.parsing:scan-input
               source
               :cursor cursor
               :reader-context :auto
               :head-classifier (constantly :command-island))
              cursor))
           (candidate-texts (source variable-names)
             (let ((context (context-for source (1- (length source)))))
               (mapcar #'nshell.domain.completion:candidate-text
                       (nshell.domain.completion:complete-in-context
                        (nshell.domain.completion:make-empty-knowledge-base)
                        source
                        context
                        :filesystem *completion-test-filesystem*
                        :variable-names variable-names)))))
    (it "cd-completes-directories-under-cdpath-entries"
      (with-test-file-filesystem
          ((constantly nil)
           (lambda (directory)
             (when (let ((name (namestring directory)))
                     (and (>= (length name) 7)
                          (string= "parent/" name :start2 (- (length name) 7))))
               (list #p"nested/"))))
        (let ((source "cd ne"))
          (expect (list "parent/nested/") :to-equal
                  (let ((context (context-for source (length source))))
                    (mapcar #'nshell.domain.completion:candidate-text
                            (nshell.domain.completion:complete-in-context
                             (nshell.domain.completion:make-empty-knowledge-base)
                             source
                             context
                             :filesystem *completion-test-filesystem*
                             :variable-names (list (cons "CDPATH" "parent"))))))
          (expect '() :to-equal
                  (let ((context (context-for source (length source))))
                    (mapcar #'nshell.domain.completion:candidate-text
                            (nshell.domain.completion:complete-in-context
                             (nshell.domain.completion:make-empty-knowledge-base)
                             source
                             context
                             :filesystem *completion-test-filesystem*
                             :variable-names nil)))))))
    (it "completes-a-relative-variable-path-before-the-closing-paren"
      (with-test-file-filesystem
          ((lambda (directory)
             (when (search "home/target" (namestring directory))
               (list #p"variable-note.txt")))
           (constantly nil))
        (expect (list "$TARGET/variable-note.txt") :to-equal
                (candidate-texts "(cat $TARGET/variable-)"
                                 (list (cons "TARGET" "../home/target"))))))))
