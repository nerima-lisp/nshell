(in-package #:nshell/test)
(describe "disabled status line"
  (it "does not measure or emit a status line when disabled"
    (with-repl-test-state
      (let ((nshell.presentation::*interactive-terminal-installed-p* t) (measurements 0))
        (with-prompt-format-environment (list (cons "NSHELL_STATUS_LINE" "off"))
          (with-temporary-functions
              (((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () t))
               ((quote nshell.presentation::%transient-panel-terminal-rows) (lambda () (incf measurements) 24))
               ((quote nshell.presentation::terminal-width) (lambda () (incf measurements) 80)))
            (expect "" :to-equal (capture-standard-output (nshell.presentation::%render-repl-status-line)))
            (expect 0 :to-equal measurements)
            (expect nil :to-be nshell.presentation::*status-line-rendered-p*)))))))
(describe "status line placement and lifecycle"
  (it "draws below wrapped input and clears without moving the editing cursor"
    (with-repl-test-state
      (with-repl-render-state (:buffer "one" :cursor-pos 1)
        (with-prompt-format-environment (list (cons "NSHELL_STATUS_LINE" "on"))
          (let ((nshell.presentation::*interactive-terminal-installed-p* t)
                (nshell.presentation::*vi-mode-enabled* nil)
                (nshell.presentation::*prompt-rendered-lines* 3)
                (nshell.presentation::*prompt-rendered-cursor-row* 0)
                (nshell.presentation::*status-line-rendered-p* nil)
                (moves nil))
            (with-temporary-functions
                (((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () t))
                 ((quote nshell.presentation::%transient-panel-terminal-rows) (lambda () 24))
                 ((quote nshell.presentation::terminal-width) (lambda () 80))
                 ((quote nshell.infrastructure.terminal:ansi-save-cursor) (lambda () (push :save moves)))
                 ((quote nshell.infrastructure.terminal:ansi-restore-cursor) (lambda () (push :restore moves)))
                 ((quote nshell.infrastructure.terminal:ansi-cursor-down) (lambda (n) (push (list :down n) moves)))
                 ((quote nshell.infrastructure.terminal:ansi-cursor-up) (lambda (n) (push (list :up n) moves)))
                 ((quote nshell.infrastructure.terminal:ansi-cursor-column) (lambda (n) (push (list :column n) moves)))
                 ((quote nshell.infrastructure.terminal:ansi-clear-line) (lambda () (push :clear moves))))
              (let ((output (capture-standard-output (nshell.presentation::%render-repl-status-line))))
                (expect (search (format nil "~c~%INSERT" #\Return) output) :to-be-truthy)
                (expect (quote ((:down 2) (:up 3) (:column 2) :save (:down 2) :restore))
                        :to-equal (reverse moves))
                (expect t :to-be nshell.presentation::*status-line-rendered-p*))
              (setf moves nil)
              (capture-standard-output (nshell.presentation::%clear-repl-status-line))
              (expect (quote (:save (:down 3) :clear :restore)) :to-equal (reverse moves))
              (expect nil :to-be nshell.presentation::*status-line-rendered-p*)
              (setf moves nil)
              (capture-standard-output (nshell.presentation::%clear-repl-status-line))
              (expect nil :to-equal moves)
              (expect "one" :to-equal (nshell.presentation::input-state-buffer nshell.presentation::*input-state*))
              (expect 1 :to-equal (nshell.presentation::input-state-cursor-pos nshell.presentation::*input-state*)))))))))
(describe "status line command lifecycle"
  (it "clears the editing status before command execution"
    (with-repl-test-state
      (with-repl-render-state (:buffer "echo ok" :cursor-pos 7)
        (let ((events nil))
          (with-temporary-functions
              (((quote nshell.presentation::clear-rendered-completions) (lambda () nil))
               ((quote nshell.presentation::clear-rendered-search-results) (lambda () nil))
               ((quote nshell.presentation::%clear-repl-status-line) (lambda () (push :clear events)))
               ((quote nshell.presentation::%execute-command-line) (lambda (text) (push (list :execute text) events))))
            (nshell.presentation::%process-execute-output-event)
            (expect (quote (:clear (:execute "echo ok"))) :to-equal (reverse events))))))))
(describe "command palette sources"
  (it "offers commands history abbreviations key bindings and settings"
    (with-repl-test-state
      (history-kit:history-add nshell.presentation::*history* "git status")
      (setf (gethash "gs" nshell.presentation::*abbreviations*) "git status")
      (with-temporary-functions
          (((quote nshell.presentation::%repl-known-command-names) (lambda () (list "echo")))
           ((quote nshell.presentation::input-dispatch-bindings-listing)
            (lambda () (list (cons "ctrl-a" "move-line-start")))))
        (let ((entries (nshell.presentation::%command-palette-entries)))
          (dolist (pair (quote ((:command "echo") (:history "git status") (:abbreviation "gs")
                               (:key "ctrl-a") (:setting "NSHELL_STATUS_LINE"))))
            (expect (find-if (lambda (entry)
                               (and (eq (getf entry :kind) (first pair))
                                    (search (second pair) (getf entry :text))))
                             entries)
                    :to-be-truthy)))))))
(describe "command palette display lifecycle"
  (it "restores the screen and inserts a selection without executing it"
    (with-repl-test-state
      (with-repl-render-state (:buffer "keep" :cursor-pos 2 :mode :palette :search-query "" :search-index 0)
        (let ((nshell.presentation::*command-palette-entries* nil)
              (events nil))
          (with-temporary-functions
              (((quote nshell.presentation::%command-palette-entries)
                (lambda () (list (list :text "echo hello" :insert "echo hello" :kind :command)))) ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () t))
               ((quote nshell.presentation::%render-command-palette) (lambda () (push :draw events)))
               ((quote nshell.infrastructure.terminal:ansi-enable-alternate-screen) (lambda () (push :enter events)))
               ((quote nshell.infrastructure.terminal:ansi-disable-alternate-screen) (lambda () (push :exit events))))
            (nshell.presentation::%process-command-palette-output-event :palette-start)
            (expect (quote (:enter :draw)) :to-equal (reverse events))
            (nshell.presentation::%process-command-palette-output-event :palette-accept)
            (expect (quote (:enter :draw :exit)) :to-equal (reverse events))
            (expect "echo hello" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))))))))
(describe "command palette vi selection"
  (it "leaves vi normal cursor on the last character of the selected text"
    (with-repl-test-state
      (with-repl-render-state (:buffer "keep" :cursor-pos 2 :mode :vi-palette)
        (let ((nshell.presentation::*command-palette-entries*
                (list (list :kind :history :text "git status" :insert "git status"))))
          (with-temporary-function
              ((quote nshell.infrastructure.terminal:ansi-disable-alternate-screen) (lambda () nil))
            (nshell.presentation::%process-command-palette-output-event :palette-accept)
            (expect :vi-command :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
            (expect "git status" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect 9 :to-equal (nshell.presentation:input-state-cursor-pos nshell.presentation::*input-state*))))))))
(describe "command palette terminal fallback"
  (it "leaves editing unchanged when terminal control is unavailable"
    (with-repl-test-state
      (with-repl-render-state (:buffer "keep" :cursor-pos 2 :mode :palette)
        (with-temporary-functions
            (((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () nil))
             ((quote nshell.infrastructure.terminal:ansi-enable-alternate-screen) (lambda () (error "unexpected terminal control"))))
          (let ((output (capture-standard-output
                          (nshell.presentation::%process-command-palette-output-event :palette-start))))
            (expect "" :to-equal output)
            (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
            (expect "keep" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos nshell.presentation::*input-state*))))))))
(describe "command palette resize"
  (it "redraws the palette instead of the prompt after resize"
    (with-repl-test-state
      (with-repl-render-state (:buffer "keep" :cursor-pos 2 :mode :palette)
        (let ((draws 0))
          (with-temporary-functions
              (((quote nshell.presentation::%render-command-palette) (lambda () (incf draws)))
               ((quote nshell.presentation::render-prompt-cont) (lambda () (error "unexpected prompt redraw"))))
            (expect (functionp (nshell.presentation::%render-prompt-after-terminal-resize)) :to-be-truthy)
            (expect 1 :to-equal draws)))))))
(describe "command palette error recovery"
  (it "restores the original input and terminal after a drawing error"
    (with-repl-test-state
      (with-repl-render-state (:buffer "keep" :cursor-pos 2 :mode :palette :search-query "")
        (let ((exits 0))
          (with-temporary-functions
              (((quote nshell.presentation::%render-command-palette) (lambda () (error "draw failed")))
               ((quote nshell.infrastructure.terminal:ansi-disable-alternate-screen) (lambda () (incf exits)))
               ((quote nshell.presentation::%record-crash-log) (lambda (&rest args) (declare (ignore args)) nil))
               ((quote nshell.presentation::%note-interactive-crash) (lambda (&rest args) (declare (ignore args)) nil)))
            (capture-standard-output (nshell.presentation::%process-input-event (input-key-event :char #\a)))
            (expect 1 :to-equal exits)
            (expect :insert :to-be (nshell.presentation:input-state-mode nshell.presentation::*input-state*))
            (expect "keep" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos nshell.presentation::*input-state*))))))))
(describe "status line environment"
  (it "respects the status line setting during interactive redraw"
    (dolist (case (quote ((nil nil) ("on" t) ("" nil) ("other" t)
                          ("off" nil) ("OFF" nil) ("0" nil) ("FaLsE" nil))))
      (with-repl-test-state
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-render-state (:buffer "" :cursor-pos 0)
              (let ((nshell.presentation::*interactive-terminal-installed-p* t))
                (with-prompt-format-environment (list (cons "NSHELL_STATUS_LINE" (first case)))
                  (with-temporary-function
                      ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                       (lambda () t))
                    (let ((output (capture-standard-output
                                    (nshell.presentation::render-prompt-cont))))
                      (expect (not (null (search "jobs 0" output))) :to-equal (second case))
                      (expect nshell.presentation::*status-line-rendered-p* :to-equal (second case))))))))))))
  (it "suppresses only the default right prompt when the status line is visible"
    (dolist (format-kind (quote (:default :environment :override)))
      (dolist (case (quote (("on" 24 t t) ("off" 24 t nil) ("on" 2 t nil) ("on" 24 nil nil))))
        (destructuring-bind (setting rows supported visible) case
        (with-repl-test-state
          (with-fixed-terminal-size (rows 80)
            (with-repl-render-state (:buffer "" :cursor-pos 0)
              (let ((nshell.presentation::*interactive-terminal-installed-p* supported)
                    (nshell.presentation::*last-exit-code* 7)
                    (nshell.presentation::*failure-explain-available-p* t)
                    (nshell.presentation::*prompt-left-format* nil)
                    (nshell.presentation::*prompt-right-format* (when (eq format-kind :override) "RIGHT-MARKER")))
                (with-prompt-format-environment
                    (list (cons "NSHELL_PROMPT" "L> ")
                          (cons "NSHELL_RIGHT_PROMPT" (when (eq format-kind :environment) "RIGHT-MARKER"))
                          (cons "NSHELL_STATUS_LINE" setting))
                  (with-temporary-function
                      ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                       (lambda () supported))
                    (let ((output (capture-standard-output (nshell.presentation::render-prompt-cont))))
                      (expect (not (null (search (if (eq format-kind :default) "[7 · ?]" "RIGHT-MARKER") output)))
                              :to-equal (not (eq format-kind :default)))
                      (expect nshell.presentation::*status-line-rendered-p* :to-equal visible)
                      (when visible
                        (expect (search "✗ 7" output) :to-be-truthy)
                        (expect (search "ai why (Alt-W)" output) :to-be-falsy))))))))))))))
(describe "repl status rendering"
  (it "draws the status line only for the interactive terminal"
    (dolist (interactive (list nil t))
      (with-repl-test-state
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-render-state (:buffer "" :cursor-pos 0)
              (let ((nshell.presentation::*interactive-terminal-installed-p* interactive)
                    (nshell.presentation::*prompt-format-environment-reader*
                      (lambda (variable) (and (string= variable "NSHELL_STATUS_LINE") "on"))))
                (with-temporary-function
                    ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                     (lambda () interactive))
                  (let ((output (capture-standard-output
                                  (nshell.presentation::render-prompt-cont))))
                    (expect (not (null (search "jobs 0" output))) :to-equal interactive)))))))))))
(describe "repl status line"
  (it "fits terminal columns while retaining complete graphemes"
    (loop for width from 0 to 80
          for line = (nshell.presentation::%format-repl-status-line
                      :mode "INSERT" :directory "~/日本語" :branch "main"
                      :jobs 2 :provider "cc" :rows 24 :columns 80 :width width)
          do (expect (<= (nshell.infrastructure.terminal:string-display-width line) width)
                     :to-be-truthy))
    (let ((line (nshell.presentation::%format-repl-status-line
                 :mode "INSERT" :directory "~/日本語" :branch "main"
                 :jobs 2 :provider "cc" :rows 24 :columns 80 :width 80)))
      (dolist (part (list "INSERT" "~/日本語" "main" "2" "cc" "80" "24"))
        (expect (search part line) :to-be-truthy)))))

(describe "repl-tests"
  (it "repl-rendered-position-normalizes-long-prompt-width"
    "Prompt width should contribute terminal-wrapped rows before input cursor math starts."
    (let ((position (nshell.presentation::%rendered-buffer-position "" 0 12
                                                                    :terminal-width 10)))
      (expect 1 :to-equal (nshell.presentation::rendered-position-row position))
      (expect 2 :to-equal (nshell.presentation::rendered-position-column position)))
    (let ((position (nshell.presentation::%rendered-buffer-position "abc" 3 12
                                                                    :terminal-width 10)))
      (expect 1 :to-equal (nshell.presentation::rendered-position-row position))
      (expect 5 :to-equal (nshell.presentation::rendered-position-column position)))
    (expect 2 :to-equal (nshell.presentation::%rendered-buffer-line-count
            ""
            :terminal-width 10
            :prompt-width 12))
    (expect 3 :to-equal (nshell.presentation::%rendered-buffer-line-count
            "abcdefghi"
            :terminal-width 10
            :prompt-width 12)))

  (it "repl-rendered-position-accessors-stay-behind-public-projections"
    "Rendered position storage readers and predicates should stay internal to presentation rendering."
    (let ((position (nshell.presentation::%rendered-buffer-position "abc" 3 12
                                                                    :terminal-width 10)))
      (expect (nshell.presentation::%rendered-position-p position) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::rendered-position-p) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%rendered-position-row) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::%rendered-position-column) :to-be-truthy)
      (expect (fboundp 'nshell.presentation::make-rendered-position) :to-be-falsy)
      (expect (fboundp 'nshell.presentation::%make-rendered-position) :to-be-truthy)
      (expect (nshell.presentation::rendered-position-row position) :to-equal (nshell.presentation::%rendered-position-row position))
      (expect (nshell.presentation::rendered-position-column position) :to-equal (nshell.presentation::%rendered-position-column position))))

  (it "repl-rendered-line-count-includes-wrapped-suggestion"
    "Prompt clearing should track terminal rows introduced by autosuggestion wrapping."
    (expect 2 :to-equal (nshell.presentation::%rendered-buffer-line-count
            "abc"
            :suggestion "defgh"
            :terminal-width 10
            :prompt-width 4)))

  (it "repl-render-prompt-tracks-terminal-wrapped-lines"
    "Prompt redraw state should include physical rows from terminal wrapping."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-repl-render-state (:buffer "abcdefg"
                                 :cursor-pos 7
                                 :suggestion "hi")
          (with-fixed-terminal-size (24 10)
            (capture-standard-output
              (nshell.presentation::render-prompt-cont))
            (expect 2 :to-equal nshell.presentation::*prompt-rendered-lines*)
            (expect 1 :to-equal nshell.presentation::*prompt-rendered-cursor-row*))))))

  (it "repl-render-prompt-clears-stale-continuation-lines-before-redraw"
    "A shorter redraw should erase continuation lines left by the previous prompt render."
    (with-repl-test-state
      (setf nshell.presentation::*prompt-rendered-lines* 3
            nshell.presentation::*prompt-rendered-cursor-row* 1)
      (let ((output (capture-standard-output
                      (nshell.presentation::clear-rendered-prompt))))
        (expect (search (esc-sequence "[1B") output) :to-be-truthy)
        (expect 3 :to-equal (loop with needle = (esc-sequence "[2K")
                     for start = 0 then (+ position (length needle))
                     for position = (search needle output :start2 start)
                     while position
                     count position))
        (expect 0 :to-equal nshell.presentation::*prompt-rendered-lines*)
        (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*))))

  (it "repl-render-prompt-tracks-multiline-render-state"
    "Prompt redraw records enough state to clear a later redraw from the logical cursor row."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-repl-render-state (:buffer (format nil "one~%two")
                                 :cursor-pos 2)
          (with-fixed-terminal-size (24 80)
            (capture-standard-output
              (nshell.presentation::render-prompt-cont))
            (expect 2 :to-equal nshell.presentation::*prompt-rendered-lines*)
            (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*))))))

  (it "repl-render-prompt-tracks-search-panel-render-state"
    "Search mode draws the query in a panel below the prompt, leaving the prompt
line's own geometry unchanged."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 10)
          (with-repl-render-state (:buffer "abc"
                                   :cursor-pos 3
                                   :mode :search
                                   :search-query "git"
                                   :search-original-buffer "abc"
                                   :search-original-cursor 3
                                   :search-index 0)
            (let ((output (capture-standard-output
                            (nshell.presentation::render-prompt-cont))))
              (expect (search (nshell.presentation::%truncate-string-to-width
                               (nshell.presentation::%search-header-text "git" 0)
                               10)
                              output)
                      :to-be-truthy)
              (expect 1 :to-equal nshell.presentation::*prompt-rendered-lines*)
              (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*)
              (expect (plusp nshell.presentation::*search-rendered-lines*)
                      :to-be-truthy)))))))

  (it "repl-rendered-position-includes-wrapped-suggestion-and-search-suffix"
    "Cursor restoration should include both wrapped autosuggestion text and the history suffix."
    (expect 3 :to-equal (nshell.presentation::%rendered-buffer-line-count
            "abc"
            :suggestion "defgh"
            :search-suffix " history: git"
            :terminal-width 10
            :prompt-width 0))
    (expect (format nil "~C[2A~C[4G" #\Esc #\Esc) :to-equal (capture-standard-output
           (nshell.presentation::%move-cursor-to-rendered-position
            "abc"
            3
            0
            "defgh"
            " history: git"
            :terminal-width 10)))))

  (it "repl-render-prompt-does-not-query-terminal-origin"
    "Prompt rendering must not query the terminal for its cursor origin."
    (with-repl-test-state
      (let ((queries (progn (nshell.presentation::reset-rendered-prompt-state) 0))
            (cursor-query (esc-sequence "[6n")))
        (let ((nshell.presentation::*interactive-terminal-installed-p* t))
          (with-temporary-function
              ('nshell.infrastructure.terminal:query-cursor-position
               (lambda (&rest args)
                 (declare (ignore args))
                 (incf queries)
                 (write-string cursor-query)
                 (values 5 10)))
            (with-stable-repl-prompt (:text "PROMPT> ")
              (with-fixed-terminal-size (24 80)
                (with-repl-render-state (:buffer "abc" :cursor-pos 3)
                  (let ((output
                          (capture-standard-output
                            (nshell.presentation::render-prompt-cont))))
                    (expect 0 :to-equal queries)
                    (expect nil :to-be (search cursor-query output)))))))))))

  (it "repl-render-edit-buffer-styles-continuation-prompt"
    "A second logical line should style its continuation prompt with the theme's role."
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
        (let ((output
                (capture-standard-output
                  (nshell.presentation::render-edit-buffer
                   (format nil "one~%two")
                   (nshell.domain.configuration:config-theme
                    nshell.presentation::*config*)))))
          (expect (search (esc-sequence "[38;2;98;114;164m") output) :to-be-truthy)
          (expect (search (concatenate 'string
                                        (esc-sequence "[38;2;98;114;164m")
                                        "> "
                                        (esc-sequence "[0m"))
                          output)
                  :to-be-truthy)))))
