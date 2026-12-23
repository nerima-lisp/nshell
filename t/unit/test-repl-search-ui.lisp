(in-package #:nshell/test)

(defun %strip-sgr-sequences (text)
  (with-output-to-string (output)
    (loop for index from 0 below (length text)
          for character = (char text index)
          do (if (and (char= character #\Esc)
                      (< (1+ index) (length text))
                      (char= (char text (1+ index)) #\[))
                 (let ((end (position-if (lambda (c) (<= #x40 (char-code c) #x7e))
                                         text :start (+ index 2))))
                   (if (and end (char= (char text end) #\m))
                       (setf index end)
                       (write-char character output)))
                 (write-char character output)))))

(describe "repl-search-ui-tests"
  (it "keeps the originating vi indicator during search and ask"
    (:tags '(:fish-ab-vi))
    (let ((nshell.presentation::*vi-mode-enabled* t))
      (dolist (case '((:insert "[I]") (:vi-command "[N]")
                      (:vi-visual "[V]") (:vi-replace "[R]")))
        (let ((nshell.presentation::*input-state*
                (nshell.presentation:make-input-state :mode (first case))))
          (expect (second case) :to-equal (nshell.presentation::%vi-mode-prompt-text))))
      (dolist (case '((:insert "[I]") (:vi-command "[N]")))
        (let ((nshell.presentation::*input-state*
                (nshell.presentation:make-input-state
                 :mode :search :search-original-mode (first case))))
          (expect (second case) :to-equal (nshell.presentation::%vi-mode-prompt-text))))
      (dolist (case '((:insert "[I]") (:vi-command "[N]")
                      (:vi-visual "[V]") (:vi-replace "[R]")))
        (let ((nshell.presentation::*input-state*
                (nth-value 0 (nshell.presentation::%start-ask-input-state
                              (nshell.presentation:make-input-state :mode (first case))))))
          (expect (second case) :to-equal (nshell.presentation::%vi-mode-prompt-text))))))
  (it "strips SGR colors without consuming cursor controls or text"
    (let ((text (format nil "a~c[31mred~c[0m~c[2Ktail" #\Esc #\Esc #\Esc)))
      (expect (format nil "ared~c[2Ktail" #\Esc) :to-equal
              (%strip-sgr-sequences text))))
  (it "clears the saved ask mode on cancellation"
    (let* ((started (nth-value 0 (nshell.presentation::%start-ask-input-state
                                  (nshell.presentation:make-input-state :mode :vi-command))))
           (cancelled (nth-value 0 (reduce-once started :ctrl-c))))
      (expect :insert :to-be (nshell.presentation:input-state-mode cancelled))
      (expect :insert :to-be (nshell.presentation::input-state-ask-original-mode cancelled))))
  ;; Retained: the exact displayed text or theme role is the contract.
  (it "keeps the header of a multi-line query on one row"
    (expect "search: a↳b" :to-equal
            (nshell.presentation::%search-header-text (format nil "a~%b") 1))
    (expect "search: a↳b (no matches)" :to-equal
            (nshell.presentation::%search-header-text (format nil "a~%b") 0)))

  (it "writes the continuation mark into the header of a base-string query"
    (let ((query (coerce (format nil "a~%b") 'base-string)))
      (expect (typep query 'base-string) :to-be-truthy)
      (expect "search: a↳b" :to-equal
              (nshell.presentation::%search-header-text query 1))))

  (it "render-search-results-prints-header-with-match-count"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (output (capture-standard-output
                     (nshell.presentation::render-search-results
                      "git" '("git status" "git log") 0
                      :terminal-width 80 :theme theme))))
      (expect (search "search: git" output) :to-be-truthy)))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-prints-header-for-no-matches"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (output (capture-standard-output
                     (nshell.presentation::render-search-results
                      "zzz" nil 0
                      :terminal-width 80 :theme theme))))
      (expect (search "search: zzz (no matches)" output) :to-be-truthy)))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-header-uses-comment-role"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (prefix (nshell.presentation::theme-color->ansi theme :comment))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "git" '("git status") 0
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     prefix
                                     (nshell.presentation::%truncate-string-to-width
                                      (nshell.presentation::%search-header-text
                                       "git" 1)
                                      80)
                                     (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-highlights-matched-substring-with-search-match-role"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (match-prefix (nshell.presentation::theme-color->ansi theme :search-match))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "log" '("git status" "git log") 0
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     "  git "
                                     match-prefix
                                     "log"
                                     (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-highlights-matched-substring-case-insensitively-for-lowercase-query"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (match-prefix (nshell.presentation::theme-color->ansi theme :search-match))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "log" '("git LOG") 1
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     "  git "
                                     match-prefix
                                     "LOG"
                                     (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-wraps-selected-row-in-completion-selected-role"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (selected-prefix
               (nshell.presentation::theme-color->ansi theme :completion-selected))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "git" '("git status" "git log") 0
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     selected-prefix
                                     "► git status"
                                     (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-marks-unselected-rows-with-two-space-indent"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (output (capture-standard-output
                     (nshell.presentation::render-search-results
                      "zzz" '("alpha" "beta") 0
                      :terminal-width 80 :theme theme))))
      (expect (search (format nil "~%  beta~%") output) :to-be-truthy)))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-shows-origin-and-failure-badges-with-theme-roles"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (assistant-prefix
               (nshell.presentation::theme-color->ansi theme :prompt-assistant))
             (error-prefix
               (nshell.presentation::theme-color->ansi theme :prompt-error))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "deploy"
                        '((:text "deploy production" :origin :proposal :exit-code 7))
                        0 :terminal-width 80 :theme theme))))
        (expect (search "[提案]" output) :to-be-truthy)
        (expect (search "[終了 7]" output) :to-be-truthy)
        (expect (search assistant-prefix output) :to-be-truthy)
        (expect (search error-prefix output) :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-omits-filter-instructions"
    (let ((output (capture-standard-output
                    (nshell.presentation::render-search-results
                     "" nil 0 :terminal-width 180
                     :theme (nshell.domain.configuration:default-theme)))))
      (expect (search "search:" output) :to-be-truthy)
      (expect (search "status:failed" output) :to-be-falsy)
      (expect (search "origin:typed|proposal|agent" output) :to-be-falsy)))

  ;; Retained: this fixed input covers a display boundary or multiline layout.
  (it "render-search-results-truncates-rows-to-terminal-width"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (output (capture-standard-output
                     (nshell.presentation::render-search-results
                      "git" '("git status --long-flag-name-here") 0
                      :terminal-width 10 :theme theme))))
      (expect (search "git status --long-flag-name-here" output) :to-be-falsy)))

  ;; Retained: widths 3 and 10 exercise badge truncation boundaries.
  (it "render-search-result-row-fits-badges-within-terminal-width"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
          (theme (nshell.domain.configuration:make-theme)))
      (dolist (width '(10 3))
        (let ((output (capture-standard-output
                        (nshell.presentation::%search-result-row
                         '(:text "deploy production"
                           :origin :agent
                           :exit-code 7)
                         "deploy" t width theme))))
          (expect
           (<= (nshell.infrastructure.terminal:string-display-width
                (%strip-sgr-sequences output))
               width)
           :to-be-truthy)))))

  ;; Retained: this fixed input covers a display boundary or multiline layout.
  (it "render-search-results-truncates-the-header-at-width-40-and-80"
    (dolist (width (quote (40 80)))
      (let* ((query (make-string 100 :initial-element #\x))
             (theme (nshell.domain.configuration:default-theme))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        query (quote ("git status")) 0 :terminal-width width :theme theme)))
             (expected (nshell.presentation::%truncate-string-to-width
                        (concatenate (quote string) "search: " query) width)))
        (expect (search expected output) :to-be-truthy)
        (expect 3 :to-equal (count #\Newline output)))))

  ;; Retained: this fixed input covers a display boundary or multiline layout.
  (it "render-search-results-limits-to-eight-visible-matches"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (matches (loop for i from 1 to 12 collect (format nil "git cmd~d" i))))
      (expect 9 :to-equal (nshell.presentation::render-search-results
                            "git" matches 0
                            :terminal-width 80 :theme theme))
      (let ((output (capture-standard-output
                      (nshell.presentation::render-search-results
                       "git" matches 0
                       :terminal-width 80 :theme theme))))
        (expect (search "cmd8" output) :to-be-truthy)
        (expect (search "cmd9" output) :to-be-falsy))))

  ;; Retained: this fixed input covers a display boundary or multiline layout.
  (it "render-search-results-returns-line-count-for-no-matches"
    (let ((*standard-output* (make-string-output-stream)))
      (expect 1 :to-equal (nshell.presentation::render-search-results
                            "zzz" nil 0
                            :terminal-width 80))))

  ;; Property: returned line count matches rendered newlines for generated result counts.
  (it "render-search-results-returns-line-count-for-visible-matches"
    (check-property (:trials 50) ((count (gen-in-range 1 12)))
      (let* ((matches (loop for i below count collect (format nil "item~d" i)))
             (stream (make-string-output-stream))
             (*standard-output* stream)
             (lines (nshell.presentation::render-search-results
                     "" matches 0 :terminal-width 80)))
        (= lines (1- (count #\Newline (get-output-stream-string stream)))))))
  ;; Retained: this fixed input covers a display boundary or multiline layout.
  (it "render-search-results-counts-multiline-command-lines"
    (let* ((output (make-string-output-stream))
           (line-count
             (let ((*standard-output* output)
                   (nshell.infrastructure.terminal:*terminal-color-depth* :none))
               (nshell.presentation::render-search-results
                "SECOND_LINE"
                (list (format nil "echo FIRST_LINE~%echo SECOND_LINE")
                      "echo SINGLE_LINE")
                0 :terminal-width 80
                :theme (nshell.domain.configuration:default-theme))))
           (rendered (get-output-stream-string output)))
      (expect 4 :to-equal line-count)
      (expect 5 :to-equal (count #\Newline rendered))))
  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-prefixes-multiline-history-lines"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
           (rendered
             (%strip-sgr-sequences
              (capture-standard-output
                (nshell.presentation::render-search-results
                 ""
                 (list (list :text (format nil "echo FIRST_LINE~%echo SECOND_LINE")
                             :origin :typed)
                       (format nil "echo OTHER_FIRST~%echo OTHER_SECOND"))
                 0 :terminal-width 80
                 :theme (nshell.domain.configuration:default-theme))))))
      (expect (search (format nil
                              "► echo FIRST_LINE~%↳ echo SECOND_LINE~%  echo OTHER_FIRST~%↳ echo OTHER_SECOND~%")
                      rendered)
              :to-be-truthy)))

  ;; Property: lowercase queries select the first match regardless of case.
  (it "history-search-match-start-is-case-insensitive-for-lowercase-query"
    (check-property (:trials 50) ((offset (gen-in-range 1 12))
                                  (letter (gen-in-range 0 25))
                                  (size (gen-in-range 2 8)))
      (let* ((lower (concatenate (quote string)
                                 (string (code-char (+ (char-code #\a) letter)))
                                 (make-string (1- size) :initial-element #\q)))
             (upper (string-upcase lower))
             (text (concatenate (quote string) (make-string offset :initial-element #\0)
                                upper "00" lower)))
        (eql offset (nshell.presentation::history-search-match-start text lower)))))

  ;; Property: uppercase queries select only matching case.
  (it "history-search-match-start-is-case-sensitive-for-uppercase-query"
    (check-property (:trials 50) ((offset (gen-in-range 1 12))
                                  (letter (gen-in-range 0 25))
                                  (size (gen-in-range 2 8)))
      (let* ((lower (concatenate (quote string)
                                 (string (code-char (+ (char-code #\a) letter)))
                                 (make-string (1- size) :initial-element #\q)))
             (upper (string-upcase lower))
             (prefix (make-string offset :initial-element #\0))
             (text (concatenate (quote string) prefix lower "00" upper)))
        (and (null (nshell.presentation::history-search-match-start lower upper))
             (eql (+ offset size 2)
                  (nshell.presentation::history-search-match-start text upper))))))

  ;; Retained: this absent multi-character query checks the no-match boundary.
  (it "history-search-match-start-returns-nil-when-query-does-not-occur"
    (expect (nshell.presentation::history-search-match-start "git status" "nope")
            :to-be-null)))

(defun %hostile-history-text ()
  "A command holding ESC, BEL, CR, CSI (0x9B), TAB, DEL and U+202E."
  (format nil "echo a~C]0;t~Cb~Cc~C2Jd~Ce~Cf~Cg"
          #\Esc (code-char 7) (code-char 13) (code-char #x9b)
          (code-char 9) (code-char 127) (code-char #x202e)))

(defun %hostile-history-visible-text ()
  "The characters the screen shows for %HOSTILE-HISTORY-TEXT."
  (format nil "echo a~C]0;t~Cb~Cc~C2Jd~Ce~Cf~Cg"
          (code-char #x241b) (code-char #x2407) (code-char #x240d) (code-char #xfffd)
          (code-char #x2409) (code-char #x2421) (code-char #xfffd)))

(describe "terminal-visible-text"
  (it "replaces every control character one for one and nothing else"
    (loop for code in '(#x00 #x07 #x09 #x0d #x1b #x1f #x7f #x80 #x9b #x9f #x061c
                        #x200e #x200f #x2028 #x2029 #x202a #x202e #x2066 #x2069)
          for char = (code-char code)
          for shown = (nshell.infrastructure.terminal:terminal-visible-text (string char))
          do (expect (list code t) :to-equal
                     (list code (and (nshell.infrastructure.terminal:terminal-control-char-p
                                      char)
                                     t)))
             (expect (list code 1 1) :to-equal
                     (list code (length shown)
                           (nshell.infrastructure.terminal:string-display-width shown)))
             (expect (some #'nshell.infrastructure.terminal:terminal-control-char-p shown)
                     :to-be-falsy))
    (dolist (code '(#x20 #x7e #xa0 #x061b #x061d #x200d #x2010 #x202f #x2065 #x206a
                    #x3042 #x1f600))
      (let ((text (string (code-char code))))
        (expect text :to-equal
                (nshell.infrastructure.terminal:terminal-visible-text text)))))
  (it "keeps newlines"
    (let ((text (format nil "a~%b")))
      (expect text :to-equal
              (nshell.infrastructure.terminal:terminal-visible-text text)))))

(describe "Ctrl-R panel with control characters in history"
  (flet ((panel (query matches selected)
           (with-repl-test-state
             (with-fixed-terminal-size (24 80)
               (let ((nshell.presentation::*prompt-rendered-lines* 1))
                 (capture-standard-output
                   (nshell.presentation::render-search-results-below-prompt
                    query matches selected)))))))
    (it "draws them as visible characters, selected or not"
      (dolist (selected '(0 1))
        (let ((output (panel "echo" (list (%hostile-history-text) "echo x") selected)))
          (expect (search (%hostile-history-visible-text)
                          (%strip-sgr-sequences output))
                  :to-be-truthy)
          (expect (panel "echo" (list (%hostile-history-visible-text) "echo x") selected)
                  :to-equal output))))
    (it "draws them as visible characters in the query"
      (expect (panel (%hostile-history-visible-text) nil 0)
              :to-equal (panel (%hostile-history-text) nil 0)))
    (it "still highlights a query that matches after a control character"
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
            (theme (nshell.domain.configuration:default-theme)))
        (expect (search (concatenate 'string
                                     (nshell.presentation::theme-color->ansi
                                      theme :search-match)
                                     (string (code-char #x241b)) "]0"
                                     (esc-sequence "[0m"))
                        (capture-standard-output
                          (nshell.presentation::render-search-results
                           (format nil "~C]0" #\Esc)
                           (list "echo x" (%hostile-history-text)) 0
                           :terminal-width 80 :theme theme)))
                :to-be-truthy)))))
