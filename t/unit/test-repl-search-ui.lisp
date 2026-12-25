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

(defun %replace-newlines (text replacement)
  (with-output-to-string (output)
    (loop for character across text
          do (if (char= character #\Newline)
                 (write-string replacement output)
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
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver* nil))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (match-prefix (nshell.presentation::theme-color->ansi theme :search-match))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "log" '("git status" "git log") 0
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     "  "
                                     (nshell.presentation::theme-color->ansi theme :command)
                                     "git"
                                     (esc-sequence "[0m")
                                     " "
                                     match-prefix
                                     "log"
                                     (esc-sequence "[0m"))
                        output)
                :to-be-truthy))))

  ;; Retained: the exact displayed text or theme role is the contract.
  (it "render-search-results-highlights-matched-substring-case-insensitively-for-lowercase-query"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver* nil))
      (let* ((theme (nshell.domain.configuration:default-theme))
             (match-prefix (nshell.presentation::theme-color->ansi theme :search-match))
             (output (capture-standard-output
                       (nshell.presentation::render-search-results
                        "log" '("git LOG" "tail -f x.log") 1
                        :terminal-width 80 :theme theme))))
        (expect (search (concatenate 'string
                                     "  "
                                     (nshell.presentation::theme-color->ansi theme :command)
                                     "git"
                                     (esc-sequence "[0m")
                                     " "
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
      (expect (search (format nil "~%  beta~%") (%strip-sgr-sequences output))
              :to-be-truthy)))

  (it "render-search-results-colors-unselected-rows-by-syntax"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
          (theme (nshell.domain.configuration:default-theme)))
      (flet ((paint (role text)
               (concatenate 'string (nshell.presentation::theme-color->ansi theme role)
                            text (esc-sequence "[0m"))))
        (let ((output (capture-standard-output
                        (nshell.presentation::render-search-results
                         "ec" '("pwd" "echo --all hi" "(echo \"x\")") 0
                         :terminal-width 80 :theme theme))))
          (expect (search (concatenate 'string "  " (paint :search-match "ec")
                                       (paint :command "ho") " " (paint :option "--all")
                                       " " (paint :argument "hi"))
                          output)
                  :to-be-truthy)
          (expect (search (concatenate 'string (paint :bracket-1 "(")
                                       (paint :search-match "ec"))
                          output)
                  :to-be-truthy)
          (expect (search (paint :quote "\"x\"") output) :to-be-truthy)))))

  (it "render-search-results-reads-an-entry-once-and-only-as-far-as-it-shows"
    (let ((nshell.presentation::*highlight-command-resolver* nil)
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
          (tokenizer #'nshell.domain.parsing::%tokenize-here-doc-aware)
          (scanner #'nshell.presentation::%repl-input-scan-result)
          (lengths nil)
          (words (loop for index below 1000 collect index))
          (width 40)
          (height 5))
      (with-temporary-functions
          (('nshell.domain.parsing::%tokenize-here-doc-aware
            (lambda (input cursor)
              (push (length input) lengths)
              (funcall tokenizer input cursor)))
           ('nshell.presentation::%repl-input-scan-result
            (lambda (source &rest arguments)
              (push (length source) lengths)
              (apply scanner source arguments))))
        (dolist (entry (list (format nil "echo~{ w~d~}" words)
                             (format nil "echo start~{~%echo w~d~}" words)
                             (format nil "(echo~{ w~d~})" words)
                             (format nil "(echo~{~%  w~d~})" words)))
          (setf lengths nil)
          (let ((output (make-string-output-stream)))
            (expect (+ 2 1 (count #\Newline entry)) :to-equal
                    (let ((*standard-output* output))
                      (nshell.presentation::render-search-results
                       "w" (list "pwd" entry) 0
                       :terminal-width width :height height
                       :theme (nshell.domain.configuration:default-theme)))))
          (expect 1 :to-equal (length lengths))
          (expect (<= 1 (first lengths) (* width height)) :to-be-truthy)))))

  (it "render-search-results-marks-no-error-in-a-valid-multi-line-entry"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (nshell.presentation::*highlight-command-resolver*
            (lambda (word)
              (and (member word '("docker" "cat" "git" "echo"
                                  "/opt/$(uname -m)/x") :test #'string=)
                   :external)))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
          (theme (nshell.domain.configuration:default-theme)))
      (flet ((render (entry width height)
               (capture-standard-output
                 (nshell.presentation::render-search-results
                  "" (list "pwd" entry) 0
                  :terminal-width width :height height :theme theme)))
             (lines (&rest lines)
               (format nil "~{~a~^~%~}" lines))
             (error-p (output)
               (not (null (search (nshell.presentation::theme-color->ansi theme :error)
                                  output)))))
        (dolist (entry (list (lines "docker run \\" "  --rm \\" "  alpine")
                             (lines "cat <<EOF" "hello world" "EOF")
                             (lines "git commit -m \"subject" "body line\"")
                             (lines "cat a && \\" "  git log")
                             (lines "git add ." "git log")
                             "/opt/$(uname -m)/x a b"
                             (lines "(echo \"first" "second\"" "  third)")))
          ;; A height counts the window's rows, the first of which is "pwd".
          (dolist (size '((80 24) (80 3) (12 3) (4 2)))
            (expect (list entry size nil) :to-equal
                    (list entry size
                          (error-p (render entry (first size) (second size))))))
          (expect (search (format nil "~%  ~a~%"
                                  (%replace-newlines entry (format nil "~%↳ ")))
                          (%strip-sgr-sequences (render entry 80 24)))
                  :to-be-truthy))
        (dolist (entry (list "nosuch x" (lines "git add ." "nosuch x") "echo a\\"))
          (expect (list entry t) :to-equal
                  (list entry (error-p (render entry 80 24)))))
        (dolist (row (list (list (lines "git add ." "nosuch" "x") 80 3)
                           (list "nosuch x" 8 2)))
          (expect (list row t) :to-equal
                  (list row (error-p (apply #'render row)))))
        (expect (error-p (render "(nosuch x)" 80 24)) :to-equal
                (error-p (render "(nosuch x)" 9 2)))
        (let ((nshell.presentation::*highlight-path-exists-p*
                (lambda (path) (string= path "/etc/hosts"))))
          (expect (search (concatenate 'string
                                       (nshell.presentation::theme-color->ansi theme :path)
                                       "/etc/")
                          (render "cat /etc/hosts" 11 2))
                  :to-be-truthy))
        (expect (search (format nil "~%  echo a\\~%")
                        (%strip-sgr-sequences (render "echo a\\" 80 24)))
                :to-be-truthy)
        (expect :error :to-be
                (nshell.presentation:highlight-span-role
                 (first (last (nshell.presentation:highlight-line "docker run \\"))))))))

  (it "render-search-results-keeps-the-match-distinct-without-colors"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
          (nshell.presentation::*highlight-command-resolver* nil))
      (expect (search (concatenate 'string "  " (esc-sequence "[1m") "ec"
                                   (esc-sequence "[0m") "ho hello world")
                      (capture-standard-output
                        (nshell.presentation::render-search-results
                         "ec" '("pwd" "echo hello world") 0 :terminal-width 80
                         :theme (nshell.domain.configuration:default-theme))))
              :to-be-truthy)))

  (it "render-search-results-styles-only-the-match-as-a-match"
    (let ((nshell.presentation::*highlight-command-resolver*
            (lambda (word)
              (cond ((string= word "nosuch") nil)
                    ((member word '("for" "end") :test #'string=) :keyword)
                    (t :external))))
          (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil)))
      (dolist (theme (cons (nshell.domain.configuration:theme-set-color
                            (nshell.domain.configuration:default-theme)
                            :command "f1fa8c --bold")
                           (mapcar #'nshell.domain.configuration:find-theme-preset
                                   (nshell.domain.configuration:theme-preset-names))))
        (dolist (depth '(:truecolor :256 :16 :none))
          (let* ((nshell.infrastructure.terminal:*terminal-color-depth* depth)
                 (prefix (nshell.presentation::theme-color->ansi theme :search-match)))
            (dolist (line '("echo --all \"$x\" *.c && nosuch | cat # c"
                            "for x in rec; echo $x; end" "(echo \"x\")"))
              (let ((output (capture-standard-output
                              (nshell.presentation::render-search-results
                               "ec" (list "pwd" line) 0
                               :terminal-width 80 :theme theme))))
                (expect (list depth line 1) :to-equal
                        (list depth line
                              (loop for start = (search prefix output)
                                      then (search prefix output :start2 (1+ start))
                                    while start count t)))
                (expect (search (concatenate 'string prefix "ec" (esc-sequence "[0m"))
                                output)
                        :to-be-truthy))))))))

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
  (it "render-search-results-limits-to-twelve-visible-matches"
    (let* ((theme (nshell.domain.configuration:default-theme))
           (matches (loop for i from 1 to 20 collect (format nil "git cmd~2,'0d" i))))
      (expect 13 :to-equal (nshell.presentation::render-search-results
                             "git" matches 0
                             :terminal-width 80 :theme theme))
      (let ((output (capture-standard-output
                      (nshell.presentation::render-search-results
                       "git" matches 0
                       :terminal-width 80 :theme theme))))
        (expect (search "cmd12" output) :to-be-truthy)
        (expect (search "cmd13" output) :to-be-falsy))))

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
        (dolist (depth '(:none :truecolor))
          (let* ((nshell.infrastructure.terminal:*terminal-color-depth* depth)
                 (output (panel "echo" (list (%hostile-history-text) "echo x") selected))
                 (visible-output
                   (panel "echo" (list (%hostile-history-visible-text) "echo x") selected)))
            (expect (search (%hostile-history-visible-text)
                            (%strip-sgr-sequences output))
                    :to-be-truthy)
            (expect (%strip-sgr-sequences visible-output)
                    :to-equal (%strip-sgr-sequences output))
            (when (or (eq depth :none) (eql selected 0))
              (expect visible-output :to-equal output))))))
    (it "colors an unselected row holding control characters exactly"
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
            (nshell.presentation::*highlight-command-resolver* nil)
            (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
            (theme (nshell.domain.configuration:default-theme)))
        (flet ((paint (role text)
                 (concatenate 'string
                              (nshell.presentation::theme-color->ansi theme role)
                              text
                              (esc-sequence "[0m"))))
          (expect (format nil "~%~a~%  ~a ~a ~a~%~a~%"
                          (paint :comment "search: echo")
                          (paint :search-match "echo")
                          (paint :argument (format nil "a~Cb" (code-char #x241b)))
                          (paint :option (format nil "-x~Cy" (code-char #x2407)))
                          (paint :completion-selected "► echo x"))
                  :to-equal
                  (capture-standard-output
                    (nshell.presentation::render-search-results
                     "echo"
                     (list (format nil "echo a~Cb -x~Cy" #\Esc (code-char 7))
                           "echo x")
                     1 :terminal-width 80 :theme theme))))))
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

(describe "history search pages"
  (flet ((render (selected &optional (height 24))
           (let ((matches (loop for i from 1 to 30
                                collect (format nil "cmd~2,'0d" i))))
             (%strip-sgr-sequences
              (capture-standard-output
                (nshell.presentation::render-search-results
                 "cmd" matches selected :terminal-width 80 :height height
                 :theme (nshell.domain.configuration:default-theme)))))))
    (it "cuts an unselected list to a low screen from its top"
      (expect (nshell.presentation::%search-panel-window
               '("header" "a" "b" "c" "d" "e") '("a" "b" "c" "d" "e") -1 5)
              :to-equal '("header" "a" "b" "c" "d")))
    (it "selects the last match when the list shrank below the selection"
      (let ((output (render 40)))
        (expect (search "► cmd30" output) :to-be-truthy)
        (expect (search "cmd25" output) :to-be-truthy)
        (expect (search "cmd24" output) :to-be-falsy)))
    (it "shows the twelve matches of the page holding the selection"
      (let ((output (render 12)))
        (expect (search "► cmd13" output) :to-be-truthy)
        (expect (search "cmd24" output) :to-be-truthy)
        (expect (search "cmd12" output) :to-be-falsy)
        (expect (search "cmd25" output) :to-be-falsy)))

    (it "shows the first page with no mark when nothing is selected"
      (let ((output (render -1 5)))
        (expect (search "cmd01" output) :to-be-truthy)
        (expect (search "►" output) :to-be-falsy)))))

(describe "history-search-visible-row-colors"
  (labels ((paint (theme role text)
             (let ((ansi (nshell.presentation::theme-color->ansi theme role)))
               (if (string= ansi "")
                   text
                   (concatenate 'string ansi text (esc-sequence "[0m")))))
           (command-line (theme word argument)
             (format nil "~a ~a" (paint theme :command word) (paint theme :argument argument)))
           (rendered (theme query matches selected height)
             (capture-standard-output
               (nshell.presentation::render-search-results
                query matches selected
                :terminal-width 80 :height height :theme theme))))
    (it "colors the rows the window shows of an entry it scrolled into"
      (dolist (depth '(:truecolor :none))
        (let ((nshell.infrastructure.terminal:*terminal-color-depth* depth)
              (nshell.presentation::*highlight-command-resolver* nil)
              (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
              (theme (nshell.domain.configuration:default-theme)))
          (expect (format nil "~%~a~%  echo a~%↳ echo b~%↳ ~a~%↳ ~a~%~a~%"
                          (paint theme :comment "search: ")
                          (command-line theme "echo" "c")
                          (command-line theme "echo" "d")
                          (paint theme :completion-selected "► git status"))
                  :to-equal
                  (rendered theme ""
                            (list (format nil "echo a~%echo b~%echo c~%echo d") "git status")
                            1 3)))))

    (it "reads no entry that the window does not show"
      (let ((nshell.presentation::*highlight-command-resolver* nil)
            (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
            (tokenizer #'nshell.domain.parsing::%tokenize-here-doc-aware)
            (read nil))
        (with-temporary-functions
            (('nshell.domain.parsing::%tokenize-here-doc-aware
              (lambda (input cursor)
                (push input read)
                (funcall tokenizer input cursor))))
          (rendered (nshell.domain.configuration:default-theme) ""
                    (loop for index below 8 collect (format nil "echo ~d" index))
                    0 3))
        (expect '("echo 2" "echo 1") :to-equal read)))

    (it "keeps a color that looks like the match on a row without a match"
      (dolist (depth '(:truecolor :none))
        (let* ((nshell.infrastructure.terminal:*terminal-color-depth* depth)
               (nshell.presentation::*highlight-command-resolver* nil)
               (nshell.presentation::*highlight-path-exists-p* (%constant-path-exists-p nil))
               (theme (nshell.domain.configuration:theme-set-color
                       (nshell.domain.configuration:default-theme)
                       :command "f1fa8c --bold"))
               (theme (nshell.domain.configuration:theme-set-color
                       theme :search-match "f1fa8c --bold")))
          (expect (format nil "~%~a~%  ~a~%~a~%"
                          (paint theme :comment "search: ")
                          (command-line theme "echo" "a")
                          (paint theme :completion-selected "► pwd"))
                  :to-equal
                  (rendered theme "" (list "echo a" "pwd") 1 24))
          (expect (format nil "~%~a~%  ~a~%↳ echo ~a~%~a~%"
                          (paint theme :comment "search: zz")
                          (command-line theme "echo" "a")
                          (paint theme :search-match "zz")
                          (paint theme :completion-selected "► pwd"))
                  :to-equal
                  (rendered theme "zz" (list (format nil "echo a~%echo zz") "pwd") 1 24)))))))
