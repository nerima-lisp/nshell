(in-package #:nshell/test)

(describe "history-expansion-domain-tests"
  (it "h1-history-expand-line-expands-double-bang"
      "`!!` is replaced by the newest entry; the source map has one span per output char."
    (check-property (:trials 100)
        ((entry (gen-shell-word))
         (prefix (gen-prompt-text :min-length 0))
         (suffix (gen-prompt-text :min-length 0)))
      (let* ((line (concatenate 'string prefix "!!" suffix))
             ;; Older, clearly distinct entries (each contains a space, which
             ;; GEN-SHELL-WORD never emits) so a mutation that returns the
             ;; oldest entry instead of the newest cannot pass by coincidence.
             (history (history-with-lines "echo first" "printf second" entry)))
        (multiple-value-bind (expanded error source-map)
            (nshell.domain.history:history-expand-line history line)
          (and (string= expanded (concatenate 'string prefix entry suffix))
               (null error)
               (vectorp source-map)
               (= (length source-map) (length expanded)))))))

  (it "h2-history-expand-line-keeps-bang-free-lines-literal"
      "A line with no ! ' or \\ is unchanged and maps each char to itself."
    (check-property (:trials 100)
        ((line (gen-prompt-text)))
      (let ((history (history-with-lines "echo first")))
        (multiple-value-bind (expanded error source-map)
            (nshell.domain.history:history-expand-line history line)
          (and (string= expanded line)
               (null error)
               (equalp source-map
                       (coerce (loop for position below (length line)
                                     collect (list position (1+ position)))
                               'vector)))))))

  (it "h3-expand-history-input-keeps-bang-free-and-host-form-input-literal"
      "Presentation leaves non-history input unchanged with an identity span map."
    (check-property (:trials 100)
        ((source (gen-prompt-text))
         (a (gen-in-range 0 24))
         (b (gen-in-range 0 24)))
      (let ((nshell.presentation::*history* (history-with-lines "echo first")))
        (multiple-value-bind (expanded source-map)
            (nshell.presentation:expand-history-input source)
          (let* ((hi (min (max a b) (length source)))
                 (lo (min (min a b) hi)))
            (and (string= expanded source)
                 (= (length source-map) (length source))
                 (equal (nshell.presentation:source-span-to-origin-span
                         source-map (list lo hi))
                        (list lo hi)))))))
    (check-property (:trials 100)
        ((source (gen-sexp-source))
         (kind (gen-in-range 0 4)))
      (let ((nshell.presentation::*history* (history-with-lines "echo first")))
        (every (lambda (input)
                 (multiple-value-bind (expanded source-map)
                     (nshell.presentation:expand-history-input input)
                   (and (string= expanded input)
                        (equalp source-map
                                (coerce (loop for position below (length input)
                                              collect (list position (1+ position)))
                                        (quote vector))))))
               (list source
                     (format nil "(list ~a ~a)"
                             (nth kind (list "!!" "!$" "!-1" "!echo" "!?first?"))
                             source))))))

  (it "h4-expansion-span-maps-to-the-bang-designator"
      "The inserted entry spans back to the two-char `!!` designator; prefix and suffix keep identity spans."
    (check-property (:trials 100)
        ((entry (gen-shell-word))
         (prefix (gen-prompt-text :min-length 0))
         (suffix (gen-prompt-text :min-length 0)))
      (let* ((line (concatenate 'string prefix "!!" suffix))
             (nshell.presentation::*history* (history-with-lines entry))
             (prefix-length (length prefix))
             (entry-length (length entry))
             (line-length (length line)))
        (multiple-value-bind (expanded source-map)
            (nshell.presentation:expand-history-input line)
          (and (string= expanded (concatenate 'string prefix entry suffix))
               (= (length source-map) (length expanded))
               ;; The unexpanded prefix maps each output char to itself.
               (equal (nshell.presentation:source-span-to-origin-span
                       source-map (list 0 prefix-length))
                      (list 0 prefix-length))
               ;; The unexpanded suffix maps to its own origin, shifted by the
               ;; two chars the `!!` designator occupied in the input.
               (equal (nshell.presentation:source-span-to-origin-span
                       source-map
                       (list (+ prefix-length entry-length) (length expanded)))
                      (list (+ prefix-length 2) line-length))
               ;; The inserted entry maps back to the `!!` designator.
               (equal (nshell.presentation:source-span-to-origin-span
                       source-map
                       (list prefix-length (+ prefix-length entry-length)))
                      (list prefix-length (+ prefix-length 2)))
               ;; A span across prefix + insertion + suffix covers the whole line.
               (equal (nshell.presentation:source-span-to-origin-span
                       source-map (list 0 (length expanded)))
                      (list 0 line-length)))))))

  (it "h5-quoted-and-escaped-bangs-stay-literal"
      "A single-quoted or backslash-escaped ! is not expanded."
    (check-property (:trials 100)
        ((inner (gen-prompt-text)))
      (let ((history (history-with-lines "echo first")))
        (flet ((literal-p (input)
                 (multiple-value-bind (expanded error source-map)
                     (nshell.domain.history:history-expand-line history input)
                   (and (string= expanded input) (null error)
                        (equalp source-map
                                (coerce (loop for position below (length input)
                                              collect (list position (1+ position)))
                                        (quote vector)))))))
          (and (literal-p (concatenate 'string inner " '!" inner "'"))
               (literal-p (concatenate 'string inner " \\!"))
               ;; A mid-line escaped ! followed by a matching designator: the
               ;; backslash must suppress the !designator expansion.
               (literal-p (concatenate 'string inner " \\!echo")))))))

  (it "h6-last-argument-designator-expands-with-next-position"
    (check-property (:trials 100)
        ((word (gen-shell-word)))
      (let ((history (history-with-lines (format nil "echo ~a" word))))
        (and (equal (list word 4 nil t)
                    (multiple-value-list
                     (nshell.domain.history::%history-expansion-at history "x !$ tail" 2)))
             (multiple-value-bind (expanded error)
                 (nshell.domain.history:history-expand-line history "x !$ tail")
               (and (string= expanded (format nil "x ~a tail" word))
                    (null error)))))))
  ;; 回帰の固定入力: 引用とエスケープの併置、host form の ! を含む例を押さえる。
  (it "leaves-quoted-and-escaped-exclamations-literal"
      "Quoted and backslash-escaped exclamation marks are not expanded."
    (with-history (history "echo first")
      (multiple-value-bind (expanded error)
          (nshell.domain.history:history-expand-line history
                                                      "echo '!echo' \\!echo")
        (expect "echo '!echo' \\!echo" :to-equal expanded)
        (expect error :to-be-null))
      (let ((nshell.presentation::*history* history))
        (dolist (source '("echo '!echo' \\!echo" "(list !!)"))
          (multiple-value-bind (expanded source-map)
              (nshell.presentation:expand-history-input source)
            (expect source :to-equal expanded)
            (expect (coerce
                     (loop for position below (length source)
                           collect (list position (1+ position)))
                     'vector)
                    :to-equalp source-map))))))

  ;; 固定入力のまま: 生成器が出さないデザイネータ (!-2, !$, !git, !?status?) を押さえる回帰例。
  (it "expands-relative-history-and-the-last-argument"
    "Relative recall and `!$` use the current history ordering."
    (with-history (history "echo first" "printf second")
      (multiple-value-bind (relative relative-error)
          (handler-case
              (nshell.domain.history:history-expand-line history "!-2")
            (error () (values nil :unexpected-error)))
        (expect "echo first" :to-equal relative)
        (expect relative-error :to-be-null))
      (progn
        (expect (list "second" 4 nil t) :to-equal
                (multiple-value-list
                 (nshell.domain.history::%history-expansion-at history "x !$ tail" 2)))
        (multiple-value-bind (argument argument-error)
            (nshell.domain.history:history-expand-line history "!$")
          (expect "second" :to-equal argument)
          (expect argument-error :to-be-null)))))

  (it "expands-prefix-and-containing-history-designators"
    "Prefix and `!?query?` recall resolve the newest matching entry."
    (with-history (history "git status" "echo first" "git diff")
      (multiple-value-bind (prefix prefix-error)
          (nshell.domain.history:history-expand-line history "!git")
        (expect "git diff" :to-equal prefix)
        (expect prefix-error :to-be-null))
      (multiple-value-bind (contains contains-error)
          (nshell.domain.history:history-expand-line history "!?status?")
        (expect "git status" :to-equal contains)
        (expect contains-error :to-be-null))))

  (it "expands-last-argument-designator-in-presentation"
    "The `!$` designator resolves through expand-history-input with an origin span."
    (let ((nshell.presentation::*history* (history-with-lines "echo first" "echo second")))
      (multiple-value-bind (expanded source-map)
          (nshell.presentation:expand-history-input "echo !$")
        (expect "echo second" :to-equal expanded)
        (expect '(5 7) :to-equal
                (nshell.presentation:source-span-to-origin-span source-map '(5 11))))))

  ;; 例のまま: エラーメッセージの文面 (history expansion failed: ...) と未解決デザイネータ境界の検査のため
  (it "reports-unresolvable-designators-and-literal-boundaries"
    "Recognized but unresolved designators report an error, while delimiter boundaries remain literal."
    (with-history (history)
      (dolist (case '( ("!!" "history expansion failed: !!")
                       ("!$" "history expansion failed: !$")
                       ("!-0" "history expansion failed: !-0")
                       ("!-1" "history expansion failed: !-1")
                       ("!?missing?" "history expansion failed: !?missing?")
                       ("!??" "history expansion failed: !??")
                       ("!?missing" "history expansion failed: !?missing")
                       ("!unknown" "history expansion failed: unknown")))
        (multiple-value-bind (expanded error)
            (handler-case
                (nshell.domain.history:history-expand-line history (first case))
              (error () (values nil :unexpected-error)))
          (expect expanded :to-be-null)
          (expect (second case) :to-equal error))))
    (with-history (history "echo first")
      (multiple-value-bind (expanded error)
          (handler-case
              (nshell.domain.history:history-expand-line history "echo !")
            (error () (values nil :unexpected-error)))
        (expect "echo !" :to-equal expanded)
        (expect error :to-be-null))
      (progn
        (dolist (source (list "echo ! next" "echo !- next"))
          (expect (list source nil) :to-equal
                  (handler-case
                      (multiple-value-bind (expanded error)
                          (nshell.domain.history:history-expand-line history source)
                        (list expanded error))
                    (error () nil))))
        (progn
          (multiple-value-bind (expanded error)
              (nshell.domain.history:history-expand-line history "!??")
            (expect expanded :to-be-null)
            (expect "history expansion failed: !??" :to-equal error))
          (let ((nshell.presentation::*history* history))
            (multiple-value-bind (expanded error)
                (nshell.presentation:expand-history-input "!missing")
              (expect expanded :to-be-null)
              (expect "history expansion failed: missing" :to-equal error))))))))
