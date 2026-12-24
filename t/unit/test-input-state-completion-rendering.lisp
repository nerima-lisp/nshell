(in-package #:nshell/test)

(defun %completion-rows-after-tab (rows prompt-rows &rest keys)
  (with-repl-test-state
    (let ((nshell.presentation::*input-state* (input-state :buffer "cat " :cursor-pos 4))
          (nshell.presentation::*prompt-rendered-lines* prompt-rows)
          (nshell.presentation::*prompt-rendered-cursor-row* 0)
          (nshell.presentation::*completion-rendered-lines* 0))
      (with-fixed-terminal-size (rows 80)
        (with-temporary-functions
            (('nshell.presentation::%completion-session-valid-p
              (lambda (state)
                (declare (ignore state))
                nil))
             ('nshell.presentation::%refresh-completion-session-state
              (lambda (state)
                (values state (list "alpha" "beta")))))
          (capture-standard-output
            (nshell.presentation::%process-complete-output-event)
            (dolist (key keys)
              (setf nshell.presentation::*input-state*
                    (nth-value 0 (reduce-once nshell.presentation::*input-state* key))))
            (setf nshell.presentation::*prompt-rendered-lines* prompt-rows
                  nshell.presentation::*prompt-rendered-cursor-row* 0)
            (nshell.presentation::%render-current-completion-results))))
      nshell.presentation::*completion-rendered-lines*)))

(describe "input-state-tests"
  ;; Retained: Terminal sizing is outside the reducer; 120 columns pass through unchanged.
  (it "terminal-width-preserves-positive-terminal-columns"
    (with-rebound-function (nshell.infrastructure.acl:get-terminal-size
                            (lambda () (values 24 120)))
      (expect 120 :to-equal (nshell.presentation::terminal-width))))
  (it "fish-pager-clipped-candidates-retain-colors"
    (:tags (quote (:fish-pager)))
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
           (candidates (list (nshell.domain.completion:make-candidate "alpha" :kind :file :description "first description")
                             (nshell.domain.completion:make-candidate "alpine" :kind :file :description "second description")))
           (output (capture-standard-output (nshell.presentation:render-completions candidates :selected-index 0 :terminal-width 12))))
      (expect (search (concatenate (quote string) (esc-sequence "[48;2;68;71;90m") (esc-sequence "[38;2;139;233;253m") "alp") output) :to-be-truthy)
      (expect (search (concatenate (quote string) (esc-sequence "[38;2;98;114;164m") " (fir") output) :to-be-truthy)
      (progn
        (expect (search (concatenate (quote string) (esc-sequence "[38;2;139;233;253m") "alp") output
                        :start2 (1+ (position #\Newline output :start 1))) :to-be-truthy)
        (expect (search (concatenate (quote string) (esc-sequence "[38;2;98;114;164m") " (se") output) :to-be-truthy))))
  (it "fish-pager-preserves-graphemes-and-terminal-depth"
    (let* ((cluster (format nil "e~c" (code-char #x301)))
           (other (format nil "e~c" (code-char #x300)))
           (candidates (list (nshell.domain.completion:make-candidate (concatenate (quote string) cluster "a") :kind :file)
                             (nshell.domain.completion:make-candidate (concatenate (quote string) other "b") :kind :file))))
      (dolist (depth (quote (:none :16 :256 :truecolor)))
        (let* ((nshell.infrastructure.terminal:*terminal-color-depth* depth)
               (output (capture-standard-output (nshell.presentation:render-completions candidates :selected-index 0 :terminal-width 80))))
          (expect (search cluster output) :to-be-truthy)
          (expect (search other output) :to-be-truthy)
          (expect (not (null (find #\Esc output))) :to-equal (not (eq depth :none)))))))
  (it "fish-pager-no-color-keeps-output-plain"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
           (candidates (list (nshell.domain.completion:make-candidate "alpha" :kind :file)
                             (nshell.domain.completion:make-candidate "alpine" :kind :file)))
           (output (capture-standard-output (nshell.presentation:render-completions candidates :selected-index 0 :selection-marker-p t :terminal-width 80))))
      (expect (find #\Esc output) :to-be-null)
      (expect (search "► alpha" output) :to-be-truthy)
      (expect (search "alpine" output) :to-be-truthy)))
  (it "fish-pager-colors"
    (:tags (quote (:fish-pager)))
    (let* ((theme (nshell.domain.configuration:default-theme))
           (candidate (nshell.domain.completion:make-candidate "alpha" :kind :file :description "first"))
           (nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (expect "f1fa8c" :to-equal (nshell.domain.configuration:theme-color theme :prompt-path))
      (expect (search (esc-sequence "[48;2;68;71;90m")
                      (nshell.presentation::theme-color->ansi theme :completion-selected)) :to-be-truthy)
      (expect "alpha (first)" :to-equal (nshell.presentation::%format-candidate candidate))
      (let ((output (capture-standard-output
                      (nshell.presentation::render-search-results "al" (list "alpha") 0
                                                                   :terminal-width 80 :theme theme))))
        (expect (search "search: al" output) :to-be-truthy)
        (expect (search "► alpha" output) :to-be-truthy))))

  ;; Retained: terminal size 0 yields the fallback literal 80, not an input-state relation.
  (it "terminal-width-falls-back-for-zero-terminal-columns"
    (with-rebound-function (nshell.infrastructure.acl:get-terminal-size
                            (lambda () (values 24 0)))
      (expect 80 :to-equal (nshell.presentation::terminal-width))))

  ;; Retained: pins truecolor SGR literals; rendered output, not an input relation.
  (it "completion-rendering-highlights-selected-candidate"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
           (candidates (list (nshell.domain.completion:make-candidate "status" :kind :command :description "show working tree status")
                             (nshell.domain.completion:make-candidate "stash" :kind :command :description "store local modifications")))
           (output (capture-standard-output
                     (nshell.presentation:render-completions candidates :selected-index 1
                       :theme (nshell.domain.configuration:default-theme)))))
      (expect (search (concatenate (quote string) (esc-sequence "[38;2;139;233;253m") "sta" (esc-sequence "[0m")) output) :to-be-truthy)
      (expect (search (concatenate (quote string) (esc-sequence "[38;2;98;114;164m") " (show working tree status)" (esc-sequence "[0m")) output) :to-be-truthy)
      (expect (search (concatenate (quote string) (esc-sequence "[48;2;68;71;90m") (esc-sequence "[38;2;139;233;253m") "sta") output) :to-be-truthy)))

  ;; Retained: pins the truecolor SGR literal 38;2;139;233;253; theme colors are an output contract.
  (it "completion-rendering-colors-command-text-with-theme"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((candidates (list (nshell.domain.completion:make-candidate
                                "ls" :kind :command)))
             (output (capture-standard-output
                       (nshell.presentation:render-completions
                        candidates
                        :terminal-width 80
                        :theme (nshell.domain.configuration:default-theme)))))
        (expect (search (concatenate 'string
                                      (esc-sequence "[38;2;139;233;253m")
                                      "ls"
                                      (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: pins the truecolor SGR literal 38;2;98;114;164; theme colors are an output contract.
  (it "completion-rendering-colors-description-with-theme"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((candidates (list (nshell.domain.completion:make-candidate
                                "ls" :kind :command :description "list files")))
             (output (capture-standard-output
                       (nshell.presentation:render-completions
                        candidates
                        :terminal-width 80
                        :theme (nshell.domain.configuration:default-theme)))))
        (expect (search (concatenate 'string
                                      (esc-sequence "[38;2;98;114;164m")
                                      " (list files)"
                                      (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: pins the literal trailing / and no double slash for :directory; an output contract.
  (it "completion-rendering-appends-trailing-slash-to-directory-candidates"
    (let* ((candidates (list (nshell.domain.completion:make-candidate
                              "beta" :kind :directory)
                             (nshell.domain.completion:make-candidate
                              "gamma/" :kind :directory)))
           (output (capture-standard-output
                     (nshell.presentation:render-completions
                      candidates
                      :terminal-width 80
                      :theme (nshell.domain.configuration:find-theme-preset "mono")))))
      (expect (search "beta/" output) :to-be-truthy)
      (expect (search "gamma//" output) :to-be-falsy)
      (expect (search "gamma/" output) :to-be-truthy)))

  ;; Retained: pins row counts for ASCII, wide chars and width 1; the layout table is fixed.
  (it "completion-render-line-count-uses-rendered-column-layout"
    (expect 0 :to-equal (nshell.presentation::completion-render-line-count nil :terminal-width 80))
    (expect 1 :to-equal (nshell.presentation::completion-render-line-count (quote ("a" "b" "c" "d")) :terminal-width 12))
    (expect 1 :to-equal (nshell.presentation::completion-render-line-count (quote ("a" "あ")) :terminal-width 10))
    (expect 65 :to-equal (nshell.presentation::completion-render-line-count
                          (loop for index from 1 to 65 collect (format nil "cmd~d" index)) :terminal-width 1)))

  ;; Retained: mocked terminal width 80 gives 1 row; the width source is the terminal, not input.
  (it "completion-default-terminal-width-uses-terminal-columns"
    (with-rebound-function (nshell.infrastructure.acl:get-terminal-size
                            (lambda () (values 24 80)))
      (expect 1 :to-equal (nshell.presentation::completion-render-line-count
                            '("123456789012345"
                              "abcdefghijklmno"
                              "zzzzzzzzzzzzzzz"
                              "yyyyyyyyyyyyyyy")))))

  ;; Retained: a terminal-size error falls back to one row; width 80 is pinned above.
  (it "completion-rendering-falls-back-when-terminal-size-fails"
    (with-rebound-function (nshell.infrastructure.acl:get-terminal-size
                            (lambda () (error "terminal size unavailable")))
      (expect 1 :to-equal (nshell.presentation::completion-render-line-count
                            '("fallback")))))

  ;; Retained: candidate names and directory slash are an output contract.
  (it "completion-rendering-omits-candidate-kind-icons"
    (let* ((candidates (list (nshell.domain.completion:make-candidate "directory" :kind :directory)
                             (nshell.domain.completion:make-candidate "--option" :kind :option)
                             (nshell.domain.completion:make-candidate "VARIABLE" :kind :variable)
                             (nshell.domain.completion:make-candidate "unknown" :kind :unknown)))
           (nshell.infrastructure.terminal:*terminal-color-depth* :none)
           (output (capture-standard-output (nshell.presentation:render-completions candidates :terminal-width 80))))
      (dolist (value (quote ("directory/" "--option" "VARIABLE" "unknown")))
        (expect (search value output) :to-be-truthy))
      (dolist (icon (quote ("λ " "∙ " "· ")))
        (expect (search icon output) :to-be-falsy))))

  ;; Retained: candidate-100 shows and the '… and ' truncation marker is absent.
  (it "completion-rendering-renders-candidates-beyond-sixty-four"
    (let* ((candidates (loop for index from 1 to 100
                             collect (nshell.domain.completion:make-candidate
                                      (format nil "candidate-~d" index)
                                      :kind :file)))
           (output (capture-standard-output
                     (nshell.presentation:render-completions
                      candidates
                      :terminal-width 80)))
           (expected-lines
             (nshell.presentation::completion-render-line-count
              candidates
              :terminal-width 80)))
      (expect (search "candidate-100" (%strip-sgr-sequences output)) :to-be-truthy)
      (expect (search "… and " output) :to-be-falsy)
      (expect expected-lines :to-equal
              (let ((*standard-output* (make-string-output-stream)))
                (nshell.presentation:render-completions
                 candidates
                 :terminal-width 80)))))
  ;; Retained: pins pager rows 85..100, 6 newlines and footer 100/100; an output contract.
  (it "completion-rendering-bounds-rows-and-keeps-selection-visible"
    (let* ((candidates (loop for index from 1 to 100
                             collect (nshell.domain.completion:make-candidate
                                      (format nil "candidate-~3,'0d" index)
                                      :kind :file)))
           (max-rows 5)
           (output (capture-standard-output
                     (nshell.presentation:render-completions
                      candidates
                      :selected-index 99
                      :terminal-width 80
                      :max-rows max-rows
                      :footer "100/100"))))
      (expect 5 :to-equal
              (nshell.presentation::completion-render-line-count
               candidates
               :terminal-width 80
               :max-rows max-rows
               :footer-p t))
      (expect 6 :to-equal
              (count #\Newline output))
      (expect (search "candidate-085" (%strip-sgr-sequences output)) :to-be-truthy)
      (expect (search "candidate-100" (%strip-sgr-sequences output)) :to-be-truthy)
      (expect (search "candidate-001" (%strip-sgr-sequences output)) :to-be-falsy)
      (expect (search "100/100" output) :to-be-truthy)))
  ;; Retained: max-rows 1 emits the selected row and drops the 1/1 footer; a row-budget contract.
  (it "completion-rendering-keeps-candidate-row-when-max-rows-is-one"
    (let* ((candidates (list (nshell.domain.completion:make-candidate
                              "alpha"
                              :kind :file)))
           (rendered-lines nil)
           (output
             (with-output-to-string (stream)
               (let ((*standard-output* stream))
                 (setf rendered-lines
                       (nshell.presentation:render-completions
                        candidates
                        :terminal-width 80
                        :max-rows 1
                        :footer "1/1"))))))
      (expect 1 :to-equal
              (nshell.presentation::completion-render-line-count
               candidates
               :terminal-width 80
               :max-rows 1
               :footer-p t))
      (expect 1 :to-equal rendered-lines)
      (expect (search "alpha" output) :to-be-truthy)
      (expect (search "1/1" output) :to-be-falsy)))
  ;; Retained: 30 candidates at 24x80 stay under 23 rows and do not page; height is not generated.
  (it "completion-rendering-keeps-fitting-list-nonmodal-on-24-row-terminal"
    (with-repl-test-state
      (let* ((candidates (loop for index from 1 to 30
                               collect (nshell.domain.completion:make-candidate
                                        (format nil "candidate-~3,'0d" index)
                                        :kind :file)))
             (nshell.presentation::*input-state*
               (nshell.presentation:make-input-state
                :buffer "echo "
                :last-candidates candidates))
             (nshell.presentation::*prompt-rendered-lines* 1)
             (nshell.presentation::*prompt-rendered-cursor-row* 0)
             (output
               (with-fixed-terminal-size (24 80)
                 (capture-standard-output
                   (nshell.presentation::%render-current-completion-results)))))
        (expect nil :to-equal
                (nshell.presentation::input-state-completion-pager
                 nshell.presentation::*input-state*))
        (expect (search "candidate-030" (%strip-sgr-sequences output)) :to-be-truthy)
        (expect (search "arrows move" output) :to-be-falsy)
        (expect (<= nshell.presentation::*completion-rendered-lines* 23)
                :to-be-truthy))))
  ;; Retained: 20000 candidates page before line-count runs; a stub counts 0 calls.
  (it "completion-event-pages-large-results-before-counting-rows"
    (with-repl-test-state
      (let* ((base-state
               (nshell.presentation:make-input-state :buffer "complete "))
             (candidates (loop repeat 20000 collect :candidate))
             (line-count-calls 0))
        (setf nshell.presentation::*input-state* base-state)
        (with-temporary-functions
            (('nshell.presentation::%completion-session-valid-p
              (lambda (state)
                (declare (ignore state))
                nil))
             ('nshell.presentation::%refresh-completion-session-state
              (lambda (state)
                (declare (ignore state))
                (values base-state candidates)))
             ('nshell.presentation::%completion-pager-row-budget
              (lambda () 10))
             ('nshell.presentation::terminal-width
              (lambda () 80))
             ('nshell.presentation::completion-render-line-count
              (lambda (&rest arguments)
                (declare (ignore arguments))
                (incf line-count-calls)
                1)))
          (nshell.presentation::%process-complete-output-event)
          (expect 0 :to-equal line-count-calls)
          (expect (nshell.presentation::input-state-completion-pager
                   nshell.presentation::*input-state*)
                  :to-be-truthy)))))
  (it "counts zero rendered rows for Tab when the terminal has no room for a list"
    (loop for (rows prompt-rows) in '((1 1) (2 1) (3 1) (8 7))
          do (expect (typep (%completion-rows-after-tab rows prompt-rows) '(integer 0))
                     :to-be-truthy)))
  (it "counts zero rendered rows for Ctrl-S after Tab when the terminal has no room for a list"
    (loop for rows in '(3 1)
          do (expect (typep (%completion-rows-after-tab rows 1 :ctrl-s) '(integer 0))
                     :to-be-truthy)))
  (it "returns a row count from render-completions when nothing fits"
    (loop for candidates in '(() ("alpha" "beta"))
          do (loop for max-rows from 0 to 3
                   do (let ((count nil))
                        (capture-standard-output
                          (setf count (nshell.presentation:render-completions
                                       candidates :terminal-width 80 :max-rows max-rows)))
                        (expect (typep count '(integer 0)) :to-be-truthy)))))
  ;; Retained: preview content comes from a temp file's exact body.
  (it "completion-rendering-omits-file-preview-without-an-index"
    (host-kit:with-temporary-directory (directory)
      (let* ((path (merge-pathnames "preview.txt" directory))
             (candidates
               (list (nshell.domain.completion:make-candidate
                      (namestring path) :kind :file)
                     (nshell.domain.completion:make-candidate
                      "later-command" :kind :command))))
        (host-kit:write-file-string
         (format nil "first body~%second body~%") path)
        (with-repl-test-state
          (let* ((nshell.presentation::*input-state*
                   (nshell.presentation:make-input-state
                    :buffer "preview " :last-candidates candidates))
                 (nshell.presentation::*prompt-rendered-lines* 1)
                 (nshell.presentation::*prompt-rendered-cursor-row* 0)
                 (nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
                 (output
                   (with-fixed-terminal-size (24 80)
                     (capture-standard-output
                       (nshell.presentation::%render-current-completion-results)))))
            (expect (search "first body" output) :to-be-falsy)
            (expect (search "second body" output) :to-be-falsy)
            (expect (search "later-command" output) :to-be-truthy)
            (expect (plusp nshell.presentation::*completion-rendered-lines*) :to-be-truthy))))))

  (it "completion-rendering-budgets-pager-without-preview"
    (host-kit:with-temporary-directory (directory)
      (let ((path (merge-pathnames "preview.txt" directory))
            (long-text (make-string 72 :initial-element #\x)))
        (host-kit:write-file-string (format nil "preview-one~%preview-two") path)
        (loop for extra-count in (quote (5 6))
              for expect-pager = (= extra-count 6)
              for candidates = (cons (nshell.domain.completion:make-candidate
                                      (namestring path) :kind :file)
                                     (loop for index from 1 to extra-count
                                           collect (nshell.domain.completion:make-candidate
                                                    (format nil "candidate-~d-~a" index long-text)
                                                    :kind :command)))
              do (with-repl-test-state
                   (let* ((nshell.presentation::*input-state*
                            (nshell.presentation:make-input-state :buffer "preview "
                                                                  :last-candidates candidates))
                          (nshell.presentation::*prompt-rendered-lines* 1)
                          (nshell.presentation::*prompt-rendered-cursor-row* 0)
                          (row-budget nil)
                          (output (with-fixed-terminal-size (8 80)
                                    (setf row-budget (nshell.presentation::%completion-pager-row-budget))
                                    (capture-standard-output
                                      (nshell.presentation::%render-current-completion-results)))))
                     (expect (not (null (nshell.presentation::input-state-completion-pager
                                         nshell.presentation::*input-state*)))
                             :to-equal expect-pager)
                     (expect (search "preview-one" output) :to-be-falsy)
                     (expect (search "preview-two" output) :to-be-falsy)
                     (expect (not (null (search "arrows move" output))) :to-equal expect-pager)
                     (expect (<= nshell.presentation::*completion-rendered-lines* row-budget)
                             :to-be-truthy)))))))
  ;; Retained: max-lines 2 and max-width 4 are literals; the UTF-8 byte input is fixed.
  (it "file-preview-formatting-bounds-lines-and-width"
    (let* ((bytes
             (sb-ext:string-to-octets
              (format nil "alpha~%bravo~%charlie") :external-format :utf-8))
           (lines
             (nshell.presentation::format-file-preview-lines
              bytes :max-lines 2 :max-width 4)))
      (expect 2 :to-equal (length lines))
      (expect (every (lambda (line)
                       (<= (nshell.infrastructure.terminal:string-display-width line) 4))
                     lines) :to-be-truthy)))
  ;; Retained: pins \u202e \u2066 \u2028 \u2029 escapes, no raw codepoints; not in prompt alphabet.
  (it "file-preview-formatting-escapes-bidi-and-line-separator-controls"
    (let* ((text
             (coerce
              (list #\A (code-char #x202e)
                    #\B (code-char #x2066)
                    #\C (code-char #x2028)
                    #\D (code-char #x2029)
                    #\E)
              (quote string)))
           (lines
             (nshell.presentation::format-file-preview-lines
              (sb-ext:string-to-octets text :external-format :utf-8)
              :max-lines 3
              :max-width 80))
           (line (first lines)))
      (expect 1 :to-equal (length lines))
      (expect (loop for escape in (list "\\u202e"
                                        "\\u2066"
                                        "\\u2028"
                                        "\\u2029")
                    always (search escape line))
              :to-be-truthy)
      (expect (loop for code in (list #x202e #x2066 #x2028 #x2029)
                    always (null (position (code-char code) line)))
              :to-be-truthy)))
  ;; Retained: pins \x1b escape, tab-to-spaces, NUL rejection and five invalid UTF-8 inputs.
  (it "file-preview-formatting-escapes-controls-and-rejects-invalid-utf8"
    (let* ((control-bytes
             (make-array
              9 :element-type (quote (unsigned-byte 8))
              :initial-contents (list #x41 #x1b #x42 #x09 #x43 #x7f #x44 #xc2 #x85)))
           (lines
             (nshell.presentation::format-file-preview-lines
              control-bytes :max-lines 3 :max-width 80))
           (line (first lines))
           (nul-bytes
             (make-array
              3 :element-type (quote (unsigned-byte 8))
              :initial-contents (list #x41 #x00 #x42)))
           (invalid-utf8
             (make-array
              2 :element-type (quote (unsigned-byte 8))
              :initial-contents (list #xc3 #x28)))
           (invalid-utf8-cases
             (list
              invalid-utf8
              (make-array
               2 :element-type (quote (unsigned-byte 8))
               :initial-contents (list #xc0 #xaf))
              (make-array
               3 :element-type (quote (unsigned-byte 8))
               :initial-contents (list #xed #xa0 #x80))
              (make-array
               2 :element-type (quote (unsigned-byte 8))
               :initial-contents (list #xe2 #x82))
              (let ((bytes
                      (make-array
                       0 :element-type (quote (unsigned-byte 8))
                       :adjustable t :fill-pointer 0)))
                (loop repeat 4095 do
                  (vector-push-extend #x61 bytes))
                (vector-push-extend #xc3 bytes)
                bytes))))
      (expect 1 :to-equal (length lines))
      (expect (search "\\x1b" line) :to-be-truthy)
      (expect nil :to-equal (position #\Tab line))
      (expect (loop for character across line
                    for code = (char-code character)
                    always (and (>= code #x20)
                                (not (<= #x7f code #x9f)))) :to-be-truthy)
      (expect (let ((before-tab (position #\B line))
                    (after-tab (position #\C line)))
                (and before-tab after-tab
                     (> after-tab (1+ before-tab))
                     (loop for index from (1+ before-tab) below after-tab
                           always (char= (char line index) #\Space))))
              :to-be-truthy)
      (expect nil :to-equal
              (nshell.presentation::format-file-preview-lines
               nul-bytes :max-lines 3 :max-width 80))
      (expect
       (loop for bytes in invalid-utf8-cases
             always
             (null
              (nshell.presentation::format-file-preview-lines
               bytes :max-lines 3 :max-width 80)))
       :to-be-truthy)))

  ;; Retained: preview-only-body must be absent for :command and :directory; a temp-file preview.
  (it "completion-rendering-skips-preview-for-command-and-directory"
    (host-kit:with-temporary-directory (directory)
      (let ((path (merge-pathnames "preview.txt" directory)))
        (host-kit:write-file-string "preview-only-body" path)
        (loop for kind in (list :command :directory)
              do (with-repl-test-state
                   (let* ((nshell.presentation::*input-state*
                            (nshell.presentation:make-input-state
                             :buffer "preview "
                             :completion-index 0
                             :last-candidates
                             (list (nshell.domain.completion:make-candidate
                                    (namestring path) :kind kind))))
                          (nshell.presentation::*prompt-rendered-lines* 1)
                          (nshell.presentation::*prompt-rendered-cursor-row* 0)
                          (output
                            (with-fixed-terminal-size (24 80)
                              (capture-standard-output
                                (nshell.presentation::%render-current-completion-results)))))
                     (expect nil :to-equal
                             (search "preview-only-body" output))))))))

  ;; Retained: exact output 'λ あ  ' pins display-width padding; candidates are the input.
  (it "completion-rendering-pads-wide-candidates-to-column-width"
    (let* ((candidates (list (nshell.domain.completion:make-candidate
                              "λ あ"
                              :kind :file)))
           (output (capture-standard-output
                     (nshell.presentation:render-completions
                      candidates
                      :terminal-width 80))))
      (expect (concatenate 'string
                                (string #\Newline)
                                "λ あ  "
                                (string #\Newline)) :to-equal (%strip-sgr-sequences output))))
  ;; Retained: pins 12-column truncation to five 界; display width, not length, is the contract.
  (it "completion-rendering-truncates-wide-candidates-by-display-width"
    (let* ((wide-text (make-string 20 :initial-element #\界))
           (candidates (list (nshell.domain.completion:make-candidate
                              wide-text
                              :kind :file)))
           (output (capture-standard-output
                     (nshell.presentation:render-completions
                      candidates
                      :terminal-width 12
                      :max-rows 2
                      :footer "status")))
           (line-end (position #\Newline output :start 1))
           (candidate-line (%strip-sgr-sequences (subseq output 1 line-end))))
      (expect 2 :to-equal
              (let ((*standard-output* (make-string-output-stream)))
                (nshell.presentation:render-completions
                 candidates
                 :terminal-width 12
                 :max-rows 2
                 :footer "status")))
      (expect 12 :to-equal
              (nshell.infrastructure.terminal:string-display-width candidate-line))
      (expect (search "界界界界界" candidate-line) :to-be-truthy)
      (expect (search "界界界界界界" candidate-line) :to-be-falsy)))

  ;; Retained: return one row for four names at width 12; the line-count return value is the contract.
  (it "completion-rendering-returns-rendered-line-count"
    (let ((*standard-output* (make-string-output-stream)))
      (expect 1 :to-equal (nshell.presentation:render-completions
                '("a" "b" "c" "d")
                :terminal-width 12))))

  ;; Retained: descriptions must not enter the prefix; literal 'check' comes from the names.
  (it "completion-common-prefix-uses-candidate-text"
    (let ((candidates (list
                       (nshell.domain.completion:make-candidate
                        "checkout"
                        :kind :command
                        :description "switch branch")
                       (nshell.domain.completion:make-candidate
                        "check-ignore"
                        :kind :command
                        :description "debug ignores"))))
      (expect "check" :to-equal (nshell.presentation::completion-common-prefix candidates))))

  ;; Retained: pins buffer/cursor pairs for midword and suffixed extension; a multi-slot state.
  (it "completion-common-prefix-extension-preserves-suffix-and-completes-midword"
    (let* ((state (input-state
                   :buffer "git ch --dry-run"
                   :cursor-pos 6))
           (candidates '("checkout" "check-ignore")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "git check --dry-run"
                        :cursor-pos 9
                        :completion-index -1
                        :suggestion nil)))
    (let* ((buffer "cat nested/sexp-pathZZ")
           (typed-prefix "cat nested/sexp-path")
           (state (input-state
                   :buffer buffer
                   :cursor-pos (length typed-prefix)))
           (candidates '("nested/sexp-path.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-truthy)
        (is-input-state new-state
                        :buffer buffer
                        :cursor-pos (length typed-prefix)
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins the literal escape '\ ' in 'cat my\ file-'; gen-shell-word excludes space.
  (it "completion-common-prefix-extension-shell-escapes-insertion"
    (let* ((state (input-state
                   :buffer "cat my"
                   :cursor-pos 6))
           (candidates '("my file-a.txt" "my file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "cat my\\ file-"
                        :cursor-pos 13
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins 'cat 'my file-': spaces stay raw inside single quotes; the quote is input.
  (it "completion-common-prefix-extension-quoted-token-keeps-spaces-raw"
    (let* ((state (input-state
                   :buffer "cat 'my"
                   :cursor-pos 7))
           (candidates '("my file-a.txt" "my file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "cat 'my file-"
                        :cursor-pos 13
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins 'cat 'my\ file-' with a raw backslash in single quotes; gen-shell-word has none.
  (it "completion-common-prefix-extension-single-quoted-token-keeps-backslash-raw"
    (let* ((state (input-state
                   :buffer "cat 'my\\ "
                   :cursor-pos 9))
           (candidates '("my\\ file-a.txt" "my\\ file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "cat 'my\\ file-"
                        :cursor-pos 14
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins 'cat "my file-"' with the closing quote; the quote is part of the input.
  (it "completion-common-prefix-extension-closed-quoted-token-keeps-closing-quote"
    (let* ((state (input-state
                   :buffer "cat \"my\""
                   :cursor-pos 8))
           (candidates '("my file-a.txt" "my file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "cat \"my file-\""
                        :cursor-pos 13
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins 'cat my\ file-' from an escaped token; gen-prompt-text has no backslash.
  (it "completion-common-prefix-extension-matches-escaped-token"
    (let* ((state (input-state
                   :buffer "cat my\\ "
                   :cursor-pos 8))
           (candidates '("my file-a.txt" "my file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect (null extended-p) :to-be-falsy)
        (is-input-state new-state
                        :buffer "cat my\\ file-"
                        :cursor-pos 13
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins the no-op 'cat my"' with extended-p nil; a trailing quote stays literal.
  (it "completion-common-prefix-extension-keeps-unquoted-trailing-quote-literal"
    (let* ((state (input-state
                   :buffer "cat my\""
                   :cursor-pos 7))
           (candidates '("my file-a.txt" "my file-b.txt")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state
                                                                      candidates)
        (expect extended-p :to-be-null)
        (is-input-state new-state
                        :buffer "cat my\""
                        :cursor-pos 7
                        :completion-index -1
                        :suggestion nil))))

  ;; Retained: pins %completion-insertion-text per quote context, with newline/tab/return escapes.
  (it "completion-insertion-text-escapes-by-quote-context"
    "insertion text preserves filename characters in each quote context."
    (flet ((ins (text &key (ctx nil))
             (nshell.presentation::%completion-insertion-text text :quote-context ctx))
           (word-value (input)
             (with-complete-command-line (result ast input)
               (declare (ignore result))
               (first (nshell.domain.parsing:command-node-arg-values ast)))))
      (expect "foo" :to-equal (ins "foo"))
      (expect "foo\\ bar" :to-equal (ins "foo bar"))
      (expect "foo\\$bar" :to-equal (ins "foo$bar"))
      (expect "foo bar" :to-equal (ins "foo bar" :ctx :double))
      (expect "foo\\$bar" :to-equal (ins "foo$bar" :ctx :double))
      (expect "foo'\\''bar" :to-equal (ins "foo'bar" :ctx :single))
      (expect "foo bar" :to-equal (ins "foo bar" :ctx :single))
      (expect (format nil "'foo~cbar'" #\Newline)
              :to-equal (ins (format nil "foo~cbar" #\Newline)))
      (expect (format nil "foo~cbar" #\Newline)
              :to-equal (ins (format nil "foo~cbar" #\Newline) :ctx :double))
      (expect (format nil "foo~cbar" #\Newline)
              :to-equal (ins (format nil "foo~cbar" #\Newline) :ctx :single))
      (let* ((control-text (format nil "tab~creturn~cend" #\Tab #\Return))
             (escaped-control-text
               (format nil "tab\\~creturn\\~cend" #\Tab #\Return))
             (linefeed-text (format nil "line'!~cfeed" #\Newline))
             (linefeed-insertion (ins linefeed-text))
             (input (concatenate 'string "echo " linefeed-insertion))
             (context (nshell.presentation::%completion-token-context
                       input (length input)))
             (double-linefeed (format nil "double~cquoted" #\Newline))
             (double-insertion (ins double-linefeed :ctx :double)))
        (expect escaped-control-text :to-equal (ins control-text))
        (expect control-text :to-equal (ins control-text :ctx :double))
        (expect control-text :to-equal (word-value
                                        (concatenate 'string
                                                     "echo "
                                                     escaped-control-text)))
        (expect linefeed-text :to-equal (word-value input))
        (expect linefeed-text
                :to-equal
                (nshell.presentation::completion-token-context-raw-token
                 context))
        (expect double-linefeed
                :to-equal
                (word-value (concatenate 'string
                                         "echo \""
                                         double-insertion
                                         "\""))))))

  ;; Retained: pins 'foo\ bar' vs 'foo bar' per quote context; unescape follows the context table.
  (it "completion-unescape-token-strips-backslashes-by-context"
    "unescape-token strips \\ in unquoted/double only for escapable chars."
    (flet ((un (text &key (ctx nil))
             (nshell.presentation::%completion-unescape-token text :quote-context ctx)))
      ;; unquoted: any char after \ has its backslash consumed
      (expect "foo bar" :to-equal (un "foo\\ bar"))
      ;; double-quoted: only double-quote-escapable chars have backslash consumed
      (expect "foo$bar" :to-equal (un "foo\\$bar" :ctx :double))
      ;; backslash + space in double-quote keeps the backslash (space is not special)
      (expect "foo\\ bar" :to-equal (un "foo\\ bar" :ctx :double))
      ;; single-quoted: backslash is never consumed
      (expect "foo\\bar" :to-equal (un "foo\\bar"  :ctx :single))))


  ;; Retained: pins :single, :double and nil token starts; gen-prompt-text has no quote characters.
  (it "completion-quote-context-returns-quote-style-from-token-start"
    "quote-context returns :single/:double at quote char, nil for plain start."
    (flet ((ctx (input start &optional (end 99))
             (nshell.presentation::%completion-quote-context input start end)))
      (expect :single :to-be (ctx "'foo" 0))
      (expect :double :to-be (ctx "\"foo" 0))
      (expect (ctx "foo"  0) :to-be-null)))

  ;; Retained: pins bounds 5..14, body 6..13, empty 5..5; completion-token-slice-p stays unexported.
  (it "completion-token-bounds-return-slices"
    "completion token bounds are explicit slices; body bounds remove quote delimiters."
    (let* ((token-bounds (nshell.presentation::%completion-token-bounds
                          "echo \"foo bar\""
                          7))
           (body-bounds (nshell.presentation::%completion-token-body-bounds
                         "echo \"foo bar\""
                         token-bounds))
           (empty-bounds (nshell.presentation::%completion-token-bounds
                          "echo "
                          5)))
      (expect (nshell.presentation::%completion-token-slice-p token-bounds) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::completion-token-slice-p) :to-be-falsy)
      (expect 5 :to-equal (nshell.presentation::completion-token-slice-start token-bounds))
      (expect 14 :to-equal (nshell.presentation::completion-token-slice-end token-bounds))
      (expect (nshell.presentation::%completion-token-slice-p body-bounds) :to-be-truthy)
      (expect 6 :to-equal (nshell.presentation::completion-token-slice-start body-bounds))
      (expect 13 :to-equal (nshell.presentation::completion-token-slice-end body-bounds))
      (expect 5 :to-equal (nshell.presentation::completion-token-slice-start empty-bounds))
      (expect 5 :to-equal (nshell.presentation::completion-token-slice-end empty-bounds))))

  ;; Retained: pins :single, raw 'my\ ' and body 5..9; %completion-token-context stays unexported.
  (it "completion-token-context-captures-raw-token-and-quote-state"
    "completion-token-context centralizes bounds, quote state, and raw token extraction."
    (let ((context (nshell.presentation::%completion-token-context "cat 'my\\ " 9)))
      (expect (nshell.presentation::%completion-token-context-p context) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::completion-token-context-p) :to-be-falsy)
      (expect :single :to-be (nshell.presentation::completion-token-context-quote-context context))
      (expect "my\\ " :to-equal (nshell.presentation::completion-token-context-raw-token context))
      (expect 5 :to-equal (nshell.presentation::completion-token-slice-start
                (nshell.presentation::completion-token-context-body-bounds context)))
      (expect 9 :to-equal (nshell.presentation::completion-token-slice-end
                (nshell.presentation::completion-token-context-body-bounds context)))))

  ;; Retained: %completion-token-context-bounds vs the unexported slot reader; symbol identity.
  (it "completion-token-raw-accessors-stay-internal"
    "completion token structs expose explicit readers; generated slot readers remain internal."
    (let ((context (nshell.presentation::%completion-token-context "cat foo" 7)))
      (expect (fboundp 'nshell.presentation::%completion-token-context-bounds) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%completion-token-slice-start) :to-be-truthy)
      (expect (eq (symbol-function
                    'nshell.presentation::completion-token-context-bounds)
                   (symbol-function
                    'nshell.presentation::%completion-token-context-bounds)) :to-be-falsy)
      (expect (eq (symbol-function
                    'nshell.presentation::completion-token-slice-start)
                   (symbol-function
                    'nshell.presentation::%completion-token-slice-start)) :to-be-falsy)
      (expect 4 :to-equal (nshell.presentation::completion-token-slice-start
              (nshell.presentation::completion-token-context-bounds context)))
      (expect 7 :to-equal (nshell.presentation::completion-token-slice-end
              (nshell.presentation::completion-token-context-bounds context)))))

  ;; Retained: pins the literal "", "check" and "abc" from %common-prefix-two.
  (it "common-prefix-two-finds-shared-leading-substring"
    "common-prefix-two returns the longest common prefix of two strings."
    (flet ((pre (a b) (nshell.presentation::%common-prefix-two a b)))
      (expect "" :to-equal (pre "" "abc"))
      (expect "" :to-equal (pre "abc" "def"))
      (expect "check" :to-equal (pre "checkout" "check-ignore"))
      (expect "abc" :to-equal (pre "abc" "abc"))))

  ;; Retained: pins the escape table: space $ * \ true, a - false; a literal dispatch table.
  (it "completion-escape-character-p-identifies-shell-special-chars"
    "escape-character-p returns true for chars requiring backslash in unquoted context."
    (flet ((esc (ch) (nshell.presentation::%completion-escape-character-p ch)))
      (expect (esc #\Space) :to-be-truthy)
      (expect (esc #\$) :to-be-truthy)
      (expect (esc #\*) :to-be-truthy)
      (expect (esc #\\) :to-be-truthy)
      (expect (esc #\a) :to-be-falsy)
      (expect (esc #\-) :to-be-falsy)))

  ;; Retained: pins delimiter pairs for closed/open single, double and unquoted; a fixed table.
  (it "completion-quote-delimiters-extracts-open-and-close-quote"
    "quote-delimiters returns the opening and closing quote strings for a token range."
    (flet ((delims (input start end)
             (multiple-value-list
              (nshell.presentation::%completion-quote-delimiters input start end))))
      ;; closed single-quoted token
      (expect '("'" "'") :to-equal (delims "'foo'" 0 5))
      ;; open single-quoted token (no closing quote)
      (expect '("'" "") :to-equal (delims "'foo"  0 4))
      ;; closed double-quoted token
      (expect '("\"" "\"") :to-equal (delims "\"foo\"" 0 5))
      ;; unquoted token
      (expect '("" "") :to-equal (delims "foo" 0 3))))

  ;; Retained: pins the splice results ("cat bar" 7) and ("cat 'bar'" 8); the range is fixed.
  (it "completion-splice-with-quote-context-inserts-replacement-at-range"
    "splice-with-quote-context replaces [start,end) with the replacement string."
    (flet ((splice (input start end replacement &key ctx)
             (multiple-value-list
              (nshell.presentation::%completion-splice-with-quote-context
               input start end replacement :quote-context ctx))))
      ;; unquoted: no delimiters added
      (expect '("cat bar" 7) :to-equal (splice "cat foo" 4 7 "bar"))
      ;; single-quoted closed: keep surrounding quotes; cursor = start + 1(quote) + 3(bar) = 8
      (expect '("cat 'bar'" 8) :to-equal (splice "cat 'foo'" 4 9 "bar" :ctx :single)))))

(describe "completion-variable-insertion-tests"
  ;; Retained: pins 'echo $HOME': a :variable candidate keeps the dollar sigil; a literal output.
  (it "variable-candidates-insert-their-sigil-unescaped"
    "A $VAR candidate must stay an expansion after insertion, not a literal."
    (let ((candidate (nshell.domain.completion:make-candidate
                      "$HOME" :kind :variable :description "/home/tester")))
      (expect "echo $HOME "
              :to-equal
              (nshell.presentation:apply-completion "echo $HO" candidate))))

  ;; Retained: pins 'cat my\ file.txt': :file escapes the space; gen-shell-word has no space.
  (it "non-variable-candidates-keep-shell-escaping"
    (let ((candidate (nshell.domain.completion:make-candidate
                      "my file.txt" :kind :file)))
      (expect "cat my\\ file.txt "
              :to-equal
              (nshell.presentation:apply-completion "cat my" candidate))))

  ;; Retained: pins 'echo $XDG_C' from two $XDG_* variables; the dollar sigil is a literal.
  (it "variable-common-prefix-extension-keeps-the-sigil-unescaped"
    (let* ((state (input-state :buffer "echo $X" :cursor-pos 7))
           (candidates (list (nshell.domain.completion:make-candidate
                              "$XDG_CACHE" :kind :variable)
                             (nshell.domain.completion:make-candidate
                              "$XDG_CONFIG" :kind :variable))))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state candidates)
        (expect extended-p :to-be-truthy)
        (expect "echo $XDG_C" :to-equal (nshell.presentation:input-state-buffer new-state)))))
  ;; Retained: pins 'cat $TARGET/file\ name.txt' and ${TARGET}; prefix kept, suffix escaped.
  (it "file-candidates-preserve-variable-directory-prefix-and-escape-suffix"
    (dolist (case '(("cat $TARGET/fi" "$TARGET/file name.txt"
                    "cat $TARGET/file\\ name.txt ")
                   ("cat \${TARGET}/fi" "\${TARGET}/file name.txt"
                    "cat \${TARGET}/file\\ name.txt ")))
      (destructuring-bind (input candidate-text expected) case
        (let ((candidate
                (nshell.domain.completion:make-candidate
                 candidate-text :kind :file)))
          (expect expected :to-equal
                  (nshell.presentation:apply-completion input candidate)))))
    (let* ((state (input-state
                   :buffer "cat $TARGET/"
                   :cursor-pos (length "cat $TARGET/")))
           (candidates
             (list (nshell.domain.completion:make-candidate
                    "$TARGET/file-a" :kind :file)
                   (nshell.domain.completion:make-candidate
                    "$TARGET/file-b" :kind :file))))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix
           state candidates)
        (expect extended-p :to-be-truthy)
        (expect "cat $TARGET/file-"
                :to-equal
                (nshell.presentation:input-state-buffer new-state))))))
(describe "completion preview placement"
  (it "places preview beside the candidate within terminal width"
    (let* ((candidate (nshell.domain.completion:make-candidate "release/0.8" :kind :command))
           (output (capture-standard-output
                     (nshell.presentation::render-completions
                      (list candidate) :selected-index 0 :terminal-width 60
                      :preview-lines (list "a1f3e2c tidy reader"))))
           (candidate-pos (search "release/0.8" output))
           (preview-pos (search "a1f3e2c tidy reader" output)))
      (expect candidate-pos :to-be-truthy)
      (expect preview-pos :to-be-truthy)
      (expect (position #\Newline output :start candidate-pos :end preview-pos) :to-be-falsy)))
  (it "preserves candidate styling beside previews"
    (with-temporary-function
        ((quote nshell.presentation::%format-candidate-styled)
         (lambda (candidate theme &optional common-prefix background max-width)
           (declare (ignore theme common-prefix background max-width))
           (concatenate (quote string) "STYLED:" (nshell.presentation::%format-candidate candidate))))
      (let ((output (capture-standard-output
                     (nshell.presentation::render-completions
                      (list (nshell.domain.completion:make-candidate "first" :kind :command)
                            (nshell.domain.completion:make-candidate "second" :kind :file))
                      :selected-index 0 :terminal-width 60 :preview-lines (list "preview")))))
        (expect (search "STYLED:second" output) :to-be-truthy)))))
(describe "completion preview width"
  (it "fits both columns in every supported terminal width"
    (with-temporary-function
        ((quote nshell.presentation::%write-styled)
         (lambda (text role theme &optional (stream *standard-output*))
           (declare (ignore role theme))
           (write-string text stream)))
      (loop for width from 40 to 80
            for output = (capture-standard-output
                           (nshell.presentation::render-completions
                            (list (nshell.domain.completion:make-candidate "日本語日本語日本語" :kind :file))
                            :terminal-width width :selected-index 0
                            :preview-lines (list "日本語日本語日本語日本語")))
            do (with-input-from-string (stream (%strip-sgr-sequences output))
                 (loop for line = (read-line stream nil)
                       while line
                       do (expect (< (nshell.infrastructure.terminal:string-display-width line) width)
                                  :to-be-truthy)))))))
(describe "completion preview sources"
  (it "uses a bounded git query for a branch and knowledge-base exclusions for a flag"
    (with-repl-test-state
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb* "rg"
                                              :exclusive-options (quote (("-F" "-E"))))
      (let ((args nil))
        (with-temporary-function
            ((quote nshell.infrastructure.acl:%run-git)
             (lambda (directory arguments &key timeout-seconds)
               (declare (ignore directory timeout-seconds))
               (setf args arguments)
               (values (format nil "a1f3e2c tidy reader~%") 0)))
          (let* ((branch (nshell.domain.completion:make-candidate "release/0.8" :kind :command :description "branch"))
                 (lines (nshell.presentation::%candidate-preview-lines branch "git switch re" 13 80)))
            (expect (some (lambda (line) (search "a1f3e2c tidy reader" line)) lines) :to-be-truthy)
            (expect (member "refs/heads/release/0.8" args :test (function string=)) :to-be-truthy))))
      (let* ((flag (nshell.domain.completion:make-candidate "-F" :kind :option :description "fixed strings"))
             (lines (nshell.presentation::%candidate-preview-lines flag "rg -F" 5 80)))
        (expect (some (lambda (line) (search "fixed strings" line)) lines) :to-be-truthy)
        (expect (some (lambda (line) (search "-E" line)) lines) :to-be-truthy)))))

(describe "fish-completion-search rendering"
  (it "shows the selected candidate in the actual pager without color"
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
            (nshell.presentation::*input-state*
              (input-state :buffer "echo " :cursor-pos 5
                           :completion-base-buffer "echo " :completion-base-cursor 5
                           :last-candidates (list "alpha" "beta")
                           :completion-pager (list :fish t :phase :list :query "" :index 1))))
        (with-fixed-terminal-size (24 80)
          (let ((output (capture-standard-output
                          (nshell.presentation::%render-current-completion-results))))
            (expect (search "► beta" output) :to-be-truthy)
            (expect (search "► alpha" output) :to-be-falsy))))))
  (it "marks only the selected completion without color"
    (:tags (quote (:fish-completion-search)))
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
          (theme (nshell.domain.configuration:default-theme)))
      (let ((selected (capture-standard-output
                        (nshell.presentation::render-completions
                         (list "alpha" "beta") :selected-index 1 :selection-marker-p t :theme theme)))
            (unselected (capture-standard-output
                          (nshell.presentation::render-completions
                           (list "alpha" "beta") :selected-index nil :selection-marker-p t :theme theme))))
        (expect (search "► beta" selected) :to-be-truthy)
        (expect (find #\Esc selected) :to-be-falsy)
        (expect (search "►" unselected) :to-be-falsy))))
  (it "renders the query before an empty result without a key guide"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let ((nshell.presentation::*input-state*
              (input-state :buffer "echo " :cursor-pos 5
                           :completion-base-buffer "echo " :completion-base-cursor 5
                           :last-candidates (list "alpha" "beta")
                           :completion-pager (list :fish t :phase :search :query "zz" :index -1))))
        (with-fixed-terminal-size (24 80)
          (let ((output (capture-standard-output (nshell.presentation::%render-current-completion-results))))
            (expect (search "search: zz" output) :to-be-truthy)
            (expect (search "(no matches)" output) :to-be-truthy)
            (expect (search "arrows move" output) :to-be-falsy)))))))
(describe "fish-pager-colors explicit reverse theme"
  (it "keeps the selected nord candidate in one reverse style"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
           (theme (nshell.domain.configuration:find-theme-preset "nord"))
           (candidate (nshell.domain.completion:make-candidate "alpha" :description "example"))
           (actual (capture-standard-output
                     (nshell.presentation::%write-selected-candidate candidate "alpha (example)" 15 theme "al")))
           (expected (capture-standard-output
                       (nshell.presentation::%write-styled "alpha (example)" :completion-selected theme))))
      (expect expected :to-equal actual))))

(describe "fish-completion-search scrolling"
  (it "scrolls only when the selected row leaves the viewport"
    (:tags (quote (:fish-completion-search)))
    (let ((candidates (list "alpha" "bravo" "charlie" "delta")))
      (flet ((viewport (selected previous)
               (let ((scroll nil))
                 (capture-standard-output
                   (setf scroll (nth-value 1
                     (nshell.presentation::render-completions candidates :selected-index selected
                      :terminal-width 9 :max-rows 2 :scroll-row previous))))
                 scroll)))
        (expect 0 :to-equal (viewport 0 0))
        (expect 0 :to-equal (viewport 1 0))
        (expect 1 :to-equal (viewport 2 0))))))

(describe "fish-completion-search focus"
  (it "moves to the query and restores the input position before clearing"
    (:tags (quote (:fish-completion-search)))
    (with-repl-test-state
      (let ((nshell.presentation::*input-state* (input-state :buffer "echo alpha" :cursor-pos 10))
            (nshell.presentation::*interactive-terminal-installed-p* t)
            (nshell.presentation::*prompt-rendered-lines* 1)
            (nshell.presentation::*prompt-rendered-cursor-row* 0)
            (nshell.presentation::*prompt-rendered-prompt-width* 3)
            (nshell.presentation::*prompt-rendered-terminal-width* 80)
            (nshell.presentation::*completion-search-focus-restore* nil)
            (moves nil))
        (with-temporary-functions
            (((quote nshell.infrastructure.terminal:ansi-cursor-down) (lambda (n &rest args) (declare (ignore args)) (push (list :down n) moves)))
             ((quote nshell.infrastructure.terminal:ansi-cursor-up) (lambda (n &rest args) (declare (ignore args)) (push (list :up n) moves)))
             ((quote nshell.infrastructure.terminal:ansi-cursor-column) (lambda (n &rest args) (declare (ignore args)) (push (list :column n) moves))))
          (nshell.presentation::%focus-fish-completion-search "pi" 0 80)
          (expect (list :down 1) :to-equal (first (last moves)))
          (expect (list :column 11) :to-equal (first moves))
          (nshell.presentation::%restore-fish-completion-focus)
          (expect (member (list :up 1) moves :test (function equal)) :to-be-truthy)
          (expect nil :to-be nshell.presentation::*completion-search-focus-restore*))))))

(describe "completion-insertion-on-separators-and-tilde"
  (it "keeps the neighbouring words when completing an empty word"
    (dolist (row (quote (("cat  ../victim" 4 "cat rm ../victim")
                         ("printf  keepme" 7 "printf rm keepme")
                         ("printf '[%s]'  one two" 14 "printf '[%s]' rm one two")
                         ("printf keepme" 7 "printf keepme"))))
      (destructuring-bind (input cursor expected) row
        (expect (list input (nth-value 0 (nshell.presentation:apply-completion
                                          input
                                          (nshell.domain.completion:make-candidate "rm" :kind :file)
                                          :cursor cursor)))
                :to-equal (list input expected)))))
  (it "quotes a leading tilde that the user did not type"
    (dolist (row (quote (("cat " "~" :file "cat \\~ ")
                         ("cd " "~/" :directory "cd \\~/")
                         ("cat \"" "~" :file "cat \"./~\" ")
                         ("cat '" "~" :file "cat '~' ")
                         ("cat \\~" "~x" :file "cat \\~x ")
                         ("cd ~/Do" "~/Documents/" :directory "cd ~/Documents/")
                         ("cd ~us" "~user/" :directory "cd ~user/"))))
      (destructuring-bind (input text kind expected) row
        (expect (list input text (nth-value 0 (nshell.presentation:apply-completion
                                               input
                                               (nshell.domain.completion:make-candidate text :kind kind))))
                :to-equal (list input text expected))))))

(describe "completion-inside-a-word"
  (it "never drops the characters after the cursor"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "alpha1" "alpha2" "beta"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (dolist (row (quote (("ls alx yz" 5 "ls alx yz" 5)
                             ("ls alha yz" 5 "ls alha yz" 5)
                             ("ls ala" 5 "ls ala" 5)
                             ("ls bex" 5 "ls bex" 5)
                             ("ls alph yz" 6 "ls alpha yz" 8)
                             ("ls al yz" 4 "ls alpha yz" 8)
                             ("ls bea" 5 "ls beta " 8)
                             ("ls al1" 5 "ls alpha1 " 10))))
          (destructuring-bind (input cursor expected expected-cursor) row
            (with-repl-input-state (:buffer input :cursor-pos cursor)
              (let ((state (nshell.presentation::%refresh-completion-session-state
                            nshell.presentation::*input-state*)))
                (expect (list input
                              (nshell.presentation::input-state-buffer state)
                              (nshell.presentation::input-state-cursor-pos state))
                        :to-equal (list input expected expected-cursor)))))))))
  (it "leaves the line alone when an accepted candidate would drop characters"
    (multiple-value-bind (buffer cursor)
        (nshell.presentation:apply-completion
         "ls alx yz" (nshell.domain.completion:make-candidate "alpha1" :kind :file) :cursor 5)
      (expect (list buffer cursor) :to-equal (list "ls alx yz" 5))))
  (it "treats a cursor right before a delimiter as the end of the word"
    (dolist (row (quote (("ec x" 2 "echo x")
                         ("ec~x" 2 "echo ~x")
                         ("ec%x" 2 "echo %x")
                         ("(ec)" 3 "(echo )")
                         ("(ec" 3 "(echo ")
                         ("ec(x)" 2 "echo (x)")
                         ("ec|wc" 2 "echo |wc")
                         ("ec;x" 2 "echo ;x")
                         ("ec&" 2 "echo &")
                         ("ec<f" 2 "echo <f")
                         ("ec>f" 2 "echo >f")
                         ("ec\\)x" 2 "ec\\)x"))))
      (destructuring-bind (input cursor expected) row
        (flet ((decode (line)
                 (substitute #\Tab #\~ (substitute #\Newline #\% line))))
          (expect (list input (nth-value 0 (nshell.presentation:apply-completion
                                            (decode input)
                                            (nshell.domain.completion:make-candidate "echo" :kind :command)
                                            :cursor cursor)))
                  :to-equal (list input (decode expected))))))))

(describe "completion-at-the-start-of-a-word"
  (it "never writes a candidate in front of the word that follows the cursor"
    (dolist (row (quote (("cd sub" 3 "src/" :directory)
                         ("git status" 4 "--bare" :option))))
      (destructuring-bind (input cursor text kind) row
        (expect (list input (nth-value 0 (nshell.presentation:apply-completion
                                          input
                                          (nshell.domain.completion:make-candidate text :kind kind)
                                          :cursor cursor)))
                :to-equal (list input input)))))
  (it "completes the whole word the cursor starts"
    (with-test-file-filesystem
        ((lambda (directory)
           (if (search "src" (princ-to-string directory))
               (list "a.txt" "b.txt")
               (list "alpha.txt" "out.log")))
         (lambda (directory)
           (if (search "src" (princ-to-string directory))
               nil
               (list "src/" "sub/"))))
      (with-repl-test-state
        (nshell.presentation::seed-repl-completion-knowledge-base nshell.presentation::*kb*)
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (dolist (row (quote (("cd sub" 3 "cd sub/" 7)
                             ("cd su" 3 "cd sub/" 7)
                             ("cd xyz" 3 "cd xyz" 3)
                             ("git status" 4 "git status " 11)
                             ("ls src/" 3 "ls src/" 3)
                             ("cat alp" 4 "cat alpha.txt " 14)
                             ("cat src/a" 4 "cat src/a.txt " 14)
                             ("cat \"alp\"" 4 "cat \"alpha.txt\" " 16)
                             ("echo hi > out" 10 "echo hi > out.log " 18)
                             ("(ech)" 1 "(echo )" 6)
                             ("cat  alpha.txt" 4 "cat  alpha.txt" 4))))
          (destructuring-bind (input cursor expected expected-cursor) row
            (with-repl-input-state (:buffer input :cursor-pos cursor)
              (let ((state (nshell.presentation::%refresh-completion-session-state
                            nshell.presentation::*input-state*)))
                (expect (list input
                              (nshell.presentation::input-state-buffer state)
                              (nshell.presentation::input-state-cursor-pos state))
                        :to-equal (list input expected expected-cursor))))))))))
