(in-package #:nshell/test)

(defclass diagnostic-interactive-test-stream (sb-gray:fundamental-character-output-stream)
  ((target :initarg :target :reader diagnostic-test-stream-target)
   (interrupt :initarg :interrupt :initform nil :accessor diagnostic-test-interrupt-p)))
(defmethod interactive-stream-p ((stream diagnostic-interactive-test-stream)) t)
(defmethod sb-gray:stream-write-char ((stream diagnostic-interactive-test-stream) character)
  (when (diagnostic-test-interrupt-p stream)
    (setf (diagnostic-test-interrupt-p stream) nil)
    (throw (quote before-link) t))
  (write-char character (diagnostic-test-stream-target stream)))
(defmethod sb-gray:stream-write-string ((stream diagnostic-interactive-test-stream) string &optional (start 0) end)
  (when (diagnostic-test-interrupt-p stream)
    (setf (diagnostic-test-interrupt-p stream) nil)
    (throw (quote before-link) t))
  (write-string string (diagnostic-test-stream-target stream) :start start :end end))
(defmethod sb-gray:stream-finish-output ((stream diagnostic-interactive-test-stream))
  (finish-output (diagnostic-test-stream-target stream)))

(describe "unused supported links"
  (it "does not emit OSC 8 when a supported AI panel has no link"
    (let ((nshell.presentation::*terminal-capabilities* t))
      (let ((output (with-output-to-string (stream)
                      (let ((*standard-output* stream))
                        (with-temporary-functions
                            (((quote nshell.presentation::%rich-ai-display-p) (lambda () t))
                             ((quote nshell.infrastructure.terminal:terminal-feature-form)
                              (lambda (&rest args) (declare (ignore args)) :osc-8)))
                          (nshell.presentation::%render-transient-panel-lines (list "Plain text") 40))))))
        (expect nil :to-be (search (format nil "~c]8" #\Esc) output))
        (expect (search (format nil "~c[0m" #\Esc) output) :to-be-truthy)))))

(describe "rendered terminal link cleanup"
  (it "keeps OSC 8 out of unsupported AI panels and closes supported links"
    (dolist (supported (quote (nil t)))
      (let* ((nshell.presentation::*terminal-capabilities* t)
             (output
               (with-output-to-string (stream)
                 (let ((*standard-output* stream))
                   (with-temporary-functions
                       (((quote nshell.presentation::%rich-ai-display-p) (lambda () t))
                        ((quote nshell.infrastructure.terminal:terminal-feature-form)
                         (lambda (capabilities feature)
                           (declare (ignore capabilities feature))
                           (if supported :osc-8 :underline))))
                     (nshell.presentation::%render-transient-panel-lines
                      (list "[site](https://example.org/)") 40))))))
        (if supported
            (progn
              (let ((open (search (format nil "~c]8;;https://example.org/" #\Esc) output))
                    (close (search (format nil "~c]8;;~c\\" #\Esc #\Esc) output)))
                (expect open :to-be-truthy)
                (expect close :to-be-truthy)
                (expect (< open close) :to-be-truthy)))
            (expect nil :to-be (search (format nil "~c]8" #\Esc) output)))
        (expect (search (format nil "~c[0m" #\Esc) output) :to-be-truthy))))
  (it "keeps OSC 8 out of unsupported diagnostic output and closes supported links"
    (dolist (supported (quote (nil t)))
      (let* ((nshell.presentation::*terminal-capabilities* t)
             (nshell.presentation::*interactive-terminal-installed-p* t)
             (output
               (with-output-to-string (stream)
                 (with-temporary-functions
                     (((quote nshell.presentation::format-condition-diagnostic-lines)
                       (lambda (&rest args) (declare (ignore args)) (values (list "  test.lisp:2:1") 0 1 "/tmp/test.lisp")))
                      ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () t))
                      ((quote nshell.infrastructure.terminal:terminal-feature-form)
                       (lambda (capabilities feature) (declare (ignore capabilities feature))
                         (if supported :osc-8 :underline))))
                   (nshell.presentation::%write-condition-diagnostic
                    (make-instance (quote diagnostic-interactive-test-stream) :target stream) nil "" 80)))))
        (if supported
            (progn
              (let ((open (search (format nil "~c]8;;file:///tmp/test.lisp" #\Esc) output))
                    (close (search (format nil "~c]8;;~c\\" #\Esc #\Esc) output)))
                (expect open :to-be-truthy)
                (expect close :to-be-truthy)
                (expect (< open close) :to-be-truthy)))
            (expect nil :to-be (search (format nil "~c]8" #\Esc) output)))
        (expect (search (format nil "~c[0m" #\Esc) output) :to-be-truthy))))  (it "does not close a link when interrupted before its diagnostic row"
    (let ((nshell.presentation::*terminal-capabilities* t)
          (nshell.presentation::*interactive-terminal-installed-p* t))
      (let ((output (with-output-to-string (stream)
                      (with-temporary-functions
                          (((quote nshell.presentation::format-condition-diagnostic-lines)
                            (lambda (&rest args) (declare (ignore args))
                              (values (list "header" "file:1") 1 1 "/tmp/test.lisp")))
                           ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p) (lambda () t))
                           ((quote nshell.infrastructure.terminal:terminal-feature-form)
                            (lambda (&rest args) (declare (ignore args)) :osc-8)))
                        (catch (quote before-link)
                          (nshell.presentation::%write-condition-diagnostic
                           (make-instance (quote diagnostic-interactive-test-stream)
                                          :target stream :interrupt t) nil "" 80))))))
        (expect nil :to-be (search (format nil "~c]8" #\Esc) output))
        (expect (search (format nil "~c[0m" #\Esc) output) :to-be-truthy)))))

(describe "kitty writer interruption"
  (it "terminates the second chunk and deletes the image on nonlocal exit"
    (let* ((image (list :format :png :valid-p t
                        :bytes (make-array 3073 :element-type (quote (unsigned-byte 8)) :initial-element 0)))
           (calls 0)
           (output (with-output-to-string (stream)
                     (catch (quote interrupted)
                       (nshell.presentation::%write-preview-image
                        stream image :kitty 20 123
                        :writer (lambda (fragment)
                                  (incf calls)
                                  (if (= calls 5)
                                      (progn (write-string (subseq fragment 0 2) stream)
                                             (throw (quote interrupted) t))
                                      (write-string fragment stream))))))))
      (expect (search "m=0;" output) :to-be-truthy)
      (expect (search (format nil "~c\\~c_Ga=d,d=I,i=123~c\\" #\Esc #\Esc #\Esc) output)
              :to-be-truthy))))

(describe "AI diff display"
  (it "colors additions and removals inside a diff fence"
    (multiple-value-bind (opening plain state)
        (nshell.presentation::%format-ai-markdown-line "```diff" t nil nil)
      (declare (ignore opening plain))
      (multiple-value-bind (addition addition-plain)
          (nshell.presentation::%format-ai-markdown-line "+added" t nil state)
        (expect "+added" :to-equal addition-plain)
        (expect (search (format nil "~c[32m" #\Esc) addition) :to-be-truthy))
      (multiple-value-bind (removal removal-plain)
          (nshell.presentation::%format-ai-markdown-line "-removed" t nil state)
        (expect "-removed" :to-equal removal-plain)
        (expect (search (format nil "~c[31m" #\Esc) removal) :to-be-truthy)))))

(describe "kitty interruption cleanup"
  (it "deletes the recorded image after a nonlocal interrupt"
    (let ((nshell.presentation::*preview-image-id* nil)
          (nshell.presentation::*preview-image-visible-p* nil))
      (let ((output (with-output-to-string (stream)
                      (with-temporary-function
                          ((quote nshell.presentation::%write-preview-image)
                           (lambda (&rest args) (declare (ignore args)) (throw (quote interrupted) t)))
                        (catch (quote interrupted)
                          (nshell.presentation::%display-preview-image stream nil :kitty 10 321))))))
        (expect (search "a=d,d=I,i=321" output) :to-be-truthy)
        (expect nil :to-be nshell.presentation::*preview-image-visible-p*)))))

(describe "diagnostic terminal links"
  (it "links file location text while leaving the collected text unchanged"
    (let* ((lines (list "error" "  a b.lisp:3:4" "source"))
           (uri "file:///tmp/a%20b.lisp")
           (output (nshell.presentation::%diagnostic-link-lines lines 1 1 uri t)))
      (expect (search (format nil "~c]8;;~a" #\Esc uri) (second output)) :to-be-truthy)
      (expect (search "a b.lisp:3:4" (second output)) :to-be-truthy)
      (expect "  a b.lisp:3:4" :to-equal (second lines))))
  (it "underlines a location when OSC 8 is unavailable"
    (let ((output (nshell.presentation::%diagnostic-link-lines (list "  a:1") 0 1 nil nil)))
      (expect (search (format nil "~c[4m" #\Esc) (first output)) :to-be-truthy))))

(describe "repl-tests"
  (it "repl-non-completion-output-clears-rendered-completion-list"
    "A stale completion menu should be erased before the next non-completion redraw."
    (with-repl-test-state
      (setf nshell.presentation::*config*
            (nshell.domain.configuration:default-config)
            nshell.presentation::*completion-rendered-lines* 2
            nshell.presentation::*prompt-rendered-lines* 3
            nshell.presentation::*prompt-rendered-cursor-row* 0)
      (with-repl-input-state (:buffer "g"
                              :cursor-pos 1
                              :completion-index 0)
        (let ((output (capture-process-output-event :suggest-update)))
          (expect 0 :to-equal nshell.presentation::*completion-rendered-lines*)
          (expect (search (esc-sequence "[2K") output) :to-be-truthy)
          (expect (search (esc-sequence "[A") output) :to-be-truthy)))))

  (it "repl-complete-with-no-candidates-clears-stale-completion-session"
    "A failed completion attempt should not keep an old candidate list alive."
    (with-repl-test-state
      (with-repl-input-state (:buffer "zz-no-such-command"
                              :cursor-pos 18
                              :completion-index 0
                              :completion-base-buffer "g"
                              :completion-base-cursor 1
                              :last-candidates '("git" "grep"))
        (capture-process-output-event :complete)
        (is-input-state nshell.presentation::*input-state*
                        :buffer "zz-no-such-command"
                        :cursor-pos 18
                        :completion-index -1
                        :completion-base-buffer nil
                        :completion-base-cursor nil
                        :last-candidates nil
                        :suggestion nil))))

  (it "repl-completion-rendering-starts-below-current-prompt-row"
    "Completion rendering should preserve the edit cursor and draw below all prompt rows."
    (with-repl-test-state
      (setf nshell.presentation::*config*
            (nshell.domain.configuration:default-config)
            nshell.presentation::*prompt-rendered-lines* 3
            nshell.presentation::*prompt-rendered-cursor-row* 0)
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb*
                                               "git"
                                               :description "record changes")
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb*
                                               "grep"
                                               :description "search text")
      (with-repl-input-state (:buffer "g"
                              :cursor-pos 1
                              :completion-index 0)
        (let ((output (capture-process-output-event :complete)))
          (expect (search (esc-sequence "7") output) :to-be-truthy)
          (expect (search (format nil "~a" (esc-sequence "[2B")) output) :to-be-truthy)
          (expect (search "git" (%strip-sgr-sequences output)) :to-be-truthy)
          (expect (search (esc-sequence "8") output) :to-be-truthy)))))

  (it "repl-completion-tab-extends-unambiguous-common-prefix"
    "Fresh completion should first advance the current token to the shared candidate prefix."
    (with-repl-test-state
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb*
                                               "checkout"
                                               :description "switch branch")
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb*
                                               "check-ignore"
                                               :description "debug ignores")
      (with-repl-input-state (:buffer "ch"
                              :cursor-pos 2)
        (let ((output (capture-process-output-event :complete)))
          (is-input-state nshell.presentation::*input-state*
                          :buffer "check"
                          :cursor-pos 5
                          :completion-index -1)
          (expect 2 :to-equal (length (nshell.presentation:input-state-last-candidates
                          nshell.presentation::*input-state*)))
          (expect nshell.presentation::*completion-rendered-lines* :to-be-greater-than 0)
          (expect (search "checkout" (%strip-sgr-sequences output)) :to-be-truthy)
          (expect (search "check-ignore" (%strip-sgr-sequences output)) :to-be-truthy)))))

  (it "repl-completion-clear-restores-cursor-after-erasing-below-prompt"
    (:tags '(:ui2-clear))
    "Completion clearing should erase the saved menu below the prompt without moving the edit cursor."
    (with-repl-test-state
      (setf nshell.presentation::*prompt-rendered-lines* 3
            nshell.presentation::*prompt-rendered-cursor-row* 0
            nshell.presentation::*completion-rendered-lines* 2)
      (let ((output
              (capture-standard-output
                (nshell.presentation::clear-rendered-completions))))
        (expect (search (esc-sequence "7") output) :to-be-truthy)
        (expect (search (esc-sequence "[5B") output) :to-be-truthy)
        (expect (search (esc-sequence "[A") output) :to-be-truthy)
        (expect (search (esc-sequence "8") output) :to-be-truthy)
        (expect 0 :to-equal nshell.presentation::*completion-rendered-lines*))))

  (it "repl-clear-screen-clears-terminal-and-keeps-input-state"
    "Ctrl-L should clear the terminal, reset render bookkeeping, and leave the edit session intact."
    (with-repl-test-state
      (setf nshell.presentation::*prompt-rendered-lines* 2
            nshell.presentation::*prompt-rendered-cursor-row* 1
            nshell.presentation::*completion-rendered-lines* 3)
      ;; Pin the prompt width and terminal size so the post-clear re-render
      ;; produces a deterministic single line regardless of the ambient working
      ;; directory (the default prompt renders the cwd, which is a long path in
      ;; the build sandbox and would otherwise wrap "git status" onto a 2nd row).
      (with-displayed-safety-level (:confirm (make-string 80 :initial-element #\x))
       (with-stable-repl-prompt (:width 4 :text "ns> ")
       (with-fixed-terminal-size (24 80)
        (with-repl-input-state (:buffer "git"
                              :cursor-pos 3
                              :completion-index 0
                              :completion-base-buffer "git"
                              :completion-base-cursor 3
                              :last-candidates '("git" "grep")
                              :completion-pager (nshell.presentation::make-completion-pager :tab :index 0)
                              :suggestion " status")
          (let ((output
                (capture-process-output-event :clear-screen)))
          (expect (search (esc-sequence "[2J") output) :to-be-truthy)
          (expect (search (esc-sequence "[1;1H") output) :to-be-truthy)
          (expect 1 :to-equal nshell.presentation::*prompt-rendered-lines*)
          (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*)
          (progn
            (expect 3 :to-equal nshell.presentation::*completion-rendered-lines*)
            (expect (search "● confirm" output) :to-be-truthy)
            (expect (search "grep" (%strip-sgr-sequences output)) :to-be-truthy))
          (is-input-state nshell.presentation::*input-state*
                          :buffer "git"
                          :cursor-pos 3
                          :completion-index 0
                          :completion-base-buffer "git"
                          :completion-base-cursor 3
                          :last-candidates '("git" "grep")
                          :suggestion " status"))))))))

  (it "repl-insert-last-history-argument-updates-input-and-undo-stack"
    "The REPL handler resolves Alt-dot against history and records a local undo point."
    (with-repl-history-lines ("git status --short")
      (with-repl-input-state (:buffer "echo " :cursor-pos 5)
        (capture-process-output-event :insert-last-argument)
        (is-input-state nshell.presentation::*input-state*
                        :buffer "echo --short"
                        :cursor-pos 12
                        :last-argument-start 5
                        :last-argument-end 12
                        :last-argument-index 0)
        (multiple-value-bind (undone output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :ctrl-underscore))
          (expect :suggest-update :to-be output)
          (is-input-state undone :buffer "echo " :cursor-pos 5)))))

  (it "repl-insert-last-history-argument-skips-leading-assignments"
    "Alt-dot should ignore leading shell assignments before inserting the last argument."
    (with-repl-history-lines ("A=1 B=2 git status --short")
      (with-repl-input-state (:buffer "echo " :cursor-pos 5)
        (capture-process-output-event :insert-last-argument)
        (is-input-state nshell.presentation::*input-state*
                        :buffer "echo --short"
                        :cursor-pos 12
                        :last-argument-start 5
                        :last-argument-end 12
                        :last-argument-index 0))))

  (it "repl-insert-last-history-argument-preserves-escaped-space-arguments"
    "Alt-dot should insert a logical shell word with escaped spaces unchanged."
    (with-repl-history-lines ("echo my\\ file.txt")
      (with-repl-input-state (:buffer "cp " :cursor-pos 3)
        (capture-process-output-event :insert-last-argument)
        (is-input-state nshell.presentation::*input-state*
                        :buffer "cp my\\ file.txt"
                        :cursor-pos (+ 3 (length "my\\ file.txt"))
                        :last-argument-start 3
                        :last-argument-end (+ 3 (length "my\\ file.txt"))
                        :last-argument-index 0)
        (multiple-value-bind (undone output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :ctrl-underscore))
          (expect :suggest-update :to-be output)
          (is-input-state undone :buffer "cp " :cursor-pos 3)))))

  (it "repl-insert-last-history-argument-cycles-older-arguments"
    "Repeated Alt-dot replaces the previous insertion with older history arguments."
    (with-repl-history-lines ("echo older" "git status --short")
      (with-repl-input-state (:buffer "echo " :cursor-pos 5)
        (capture-process-output-event :insert-last-argument)
        (capture-process-output-event :insert-last-argument)
        (is-input-state nshell.presentation::*input-state*
                        :buffer "echo older"
                        :cursor-pos 10
                        :last-argument-start 5
                        :last-argument-end 10
                        :last-argument-index 1)
        (multiple-value-bind (undone output)
            (nshell.presentation:reduce-input-state
             nshell.presentation::*input-state*
             (input-key-event :ctrl-underscore))
          (expect :suggest-update :to-be output)
          (is-input-state undone
                          :buffer "echo --short"
                          :cursor-pos 12
                          :last-argument-start nil
                          :last-argument-end nil
                          :last-argument-index nil)))))

  (it "repl-render-prompt-restores-midline-cursor-with-visible-width"
    "Redraw should place the terminal cursor at the logical edit cursor, counting CJK width."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (with-repl-render-state (:buffer "echo あbc"
                                   :cursor-pos 5
                                   :suggestion " --help")
            (let ((output (capture-standard-output
                            (nshell.presentation::render-prompt-cont))))
              (expect (search (esc-sequence "[11D") output) :to-be-truthy)))))))

  (it "repl-render-prompt-keeps-cursor-at-eol"
    "Cursor-left rendering should be silent when the edit cursor is at the visible end."
    (expect "" :to-equal (capture-standard-output
                   (nshell.presentation::%move-cursor-to-rendered-position
                    "echo あ"
                    6
                    0
                    nil
                    nil))))

  (it "repl-render-prompt-restores-cursor-across-continuation-lines"
    "Multiline redraw should move up to the logical edit line and restore its absolute column."
    (let ((text (format nil "echo あ~%second")))
      (let ((position (nshell.presentation::%rendered-buffer-position text 6 7)))
        (expect 0 :to-equal (nshell.presentation::rendered-position-row position))
        (expect 14 :to-equal (nshell.presentation::rendered-position-column position)))
      (let ((output (capture-standard-output
                      (nshell.presentation::%move-cursor-to-rendered-position
                       text
                       6
                       7
                       " --help"
                       nil))))
        (expect (search (esc-sequence "[1A") output) :to-be-truthy)
        (expect (search (esc-sequence "[15G") output) :to-be-truthy))))

  (it "repl-rendered-position-wraps-at-terminal-width"
    "Rendered cursor math should include terminal wrapping, not only logical newlines."
    (let ((position (nshell.presentation::%rendered-buffer-position "abcdefgh" 8 4
                                                                    :terminal-width 10)))
      (expect 1 :to-equal (nshell.presentation::rendered-position-row position))
      (expect 2 :to-equal (nshell.presentation::rendered-position-column position)))
    (let ((position (nshell.presentation::%rendered-buffer-position "あいうえ" 4 4
                                                                    :terminal-width 10)))
      (expect 1 :to-equal (nshell.presentation::rendered-position-row position))
      (expect 2 :to-equal (nshell.presentation::rendered-position-column position))))
  (it "repl-render-plan-preserves-combining-cursor-boundary"
    "Cursor geometry should advance to a complete combining grapheme."
    (let* ((text (format nil "e~cX" (code-char #x301)))
           (inside (nshell.presentation::%rendered-buffer-position text 1 4))
           (boundary (nshell.presentation::%rendered-buffer-position text 2 4)))
      (expect 0 :to-equal (nshell.presentation::rendered-position-row inside))
      (expect 5 :to-equal (nshell.presentation::rendered-position-column inside))
      (expect 0 :to-equal (nshell.presentation::rendered-position-row boundary))
      (expect 5 :to-equal (nshell.presentation::rendered-position-column boundary))))
  (it "repl-render-plan-restores-wrapped-wide-cursor-output"
    "A full redraw should preserve wrapped wide text and cursor escape bytes."
    (with-repl-test-state
      (with-displayed-safety-level (:confirm) (with-stable-repl-prompt (:width 4 :text "ns> ")
        (with-fixed-terminal-size (24 10)
          (with-repl-render-state (:buffer "echo あbc" :cursor-pos 5)
            (let* ((output
                     (capture-standard-output
                       (nshell.presentation::render-prompt-cont)))
                   (restore
                     (concatenate 'string
                                  (esc-sequence "[1A")
                                  (esc-sequence "[10G"))))
              (expect 2 :to-equal nshell.presentation::*prompt-rendered-lines*)
              (expect 0 :to-equal nshell.presentation::*prompt-rendered-cursor-row*)
              (expect (search "ns> " output) :to-be-truthy)
              (expect (search "echo" output) :to-be-truthy)
              (expect (search "あbc" output) :to-be-truthy)
              (progn
                (expect
                 (and (search restore output)
                      (search (concatenate (quote string)
                                           (esc-sequence "[10G")
                                           (esc-sequence "7"))
                              output))
                 :to-be-truthy)
                (expect (search "●" output) :to-be-truthy)
                (expect (esc-sequence "8")
                        :to-equal
                        (subseq output (- (length output) 2)))))))))))

  (it "repl-complete-renders-a-valid-existing-session"
    "Completion redraw should reuse candidates from a valid existing session."
    (with-repl-test-state
      (with-stable-repl-prompt ()
        (with-fixed-terminal-size (24 80)
          (with-repl-input-state (:buffer "git "
                                  :cursor-pos 4
                                  :completion-index 0
                                  :completion-base-buffer "g"
                                  :completion-base-cursor 1
                                  :last-candidates '("git" "grep")
                                  :completion-pager (nshell.presentation::make-completion-pager :tab :index 0))
            (let ((output (capture-process-output-event :complete)))
              (expect (search "git" output) :to-be-truthy)
              (expect nshell.presentation::*completion-rendered-lines*
                      :to-be-greater-than 0)))))))

  (it "repl-render-prompt-colors-autosuggestion-with-theme"
    "Autosuggestion text should carry the theme's autosuggestion role bytes."
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-render-state (:buffer "echo h"
                                     :cursor-pos 6
                                     :suggestion "ello world")
              (let ((output (capture-standard-output
                              (nshell.presentation::render-prompt-cont))))
                (expect (search (concatenate 'string
                                              (esc-sequence "[38;2;98;114;164m")
                                              "ello world"
                                              (esc-sequence "[0m"))
                                output)
                        :to-be-truthy))))))))
  (it "render-prompt-cont-returns-sentinel-when-stopped"
    "A stopped prompt cycle exits without rendering."
    (with-repl-test-state
      (setf nshell.presentation::*running* nil)
      (expect nshell.presentation::+repl-exit+ :to-be
              (nshell.presentation::render-prompt-cont))))
  (it "repl-renders-case-insensitive-history-suggestion"
    (with-repl-test-state
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none))
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-render-state (:buffer "ECHO f" :cursor-pos 6
                                     :suggestion "irst one"
                                     :suggestion-replacement "echo first one")
              (let ((output (capture-standard-output
                              (nshell.presentation::render-prompt-cont))))
                (expect (search (concatenate (quote string)
                                             (esc-sequence "[1m") "ECHO"
                                             (esc-sequence "[0m") " first one")
                                output)
                        :to-be-truthy)
                (expect "ECHO f" :to-equal
                        (nshell.presentation:input-state-buffer
                         nshell.presentation::*input-state*)))))))))
  (it "repl-render-prompt-skips-delimiter-scan-with-no-candidate-at-cursor"
    "Shell redraws should scan only when the cursor can match a delimiter."
    (with-repl-test-state
      (let ((scan-count 0))
        (with-temporary-function
            ('nshell.presentation::%repl-input-scan-result
             (lambda (source cursor reader-context)
               (declare (ignore cursor reader-context))
               (incf scan-count)
               (nshell.domain.parsing:make-scan-result
                :delimiter-pairs
                (when (string= source "(x)")
                  (list
                   (nshell.domain.parsing:make-delimiter-pair
                    :open-span '(0 1)
                    :close-span '(2 3)))))))
          (with-stable-repl-prompt ()
            (with-fixed-terminal-size (24 80)
              (with-repl-render-state
                  (:buffer (make-string 1000 :initial-element #\x)
                   :cursor-pos 1000)
                (capture-standard-output
                  (nshell.presentation::render-prompt-cont))
                (expect 0 :to-equal scan-count))
              (with-repl-render-state (:buffer "abc" :cursor-pos 2)
                (capture-standard-output
                  (nshell.presentation::render-prompt-cont))
                (expect 0 :to-equal scan-count))
              (with-repl-render-state (:buffer "(x)" :cursor-pos 0)
                (capture-standard-output
                  (nshell.presentation::render-prompt-cont))
                (expect 1 :to-equal scan-count))))))))

)

(describe "synchronized redraw"
  (it "ends the synchronized update after a failure"
    (let ((output (with-output-to-string (stream)
                    (handler-case
                        (nshell.presentation::%call-with-synchronized-redraw
                         stream t
                         (lambda () (write-string "body" stream) (error "interrupted")))
                      (error () nil)))))
      (expect (format nil "~c[?2026hbody~c[?2026l" #\Esc #\Esc)
              :to-equal output)))
  (it "leaves unsupported redraw unchanged"
    (let ((output (with-output-to-string (stream)
                    (nshell.presentation::%call-with-synchronized-redraw
                     stream nil (lambda () (write-string "body" stream))))))
      (expect "body" :to-equal output)))
  (it "clears completion output within the redraw transaction"
    (with-repl-test-state
      (let ((inside nil) (cleared-inside nil))
        (setf nshell.presentation::*config* (nshell.domain.configuration:default-config))
        (with-repl-input-state (:buffer "x" :cursor-pos 1)
          (with-temporary-functions
              (((quote nshell.presentation::%call-with-synchronized-redraw)
                (lambda (stream enabled-p thunk)
                  (declare (ignore stream enabled-p))
                  (unwind-protect (progn (setf inside t) (funcall thunk)) (setf inside nil))))
               ((quote nshell.presentation::clear-rendered-completions)
                (lambda () (setf cleared-inside inside))))
            (capture-process-output-event :redraw))
          (expect t :to-be cleared-inside))))))

(describe "safe terminal links"
  (it "encodes file paths into local file URIs"
    (expect "file:///tmp/a%20b%23c" :to-equal
            (nshell.presentation::%file-uri-for-path "/tmp/a b#c")))
  (it "rejects control characters and overlong file URIs"
    (expect nil :to-be (nshell.presentation::%file-uri-for-path
                         (format nil "/tmp/a~cb" #\Esc)))
    (expect nil :to-be (nshell.presentation::%file-uri-for-path
                         (concatenate (quote string) "/tmp/" (make-string 2048 :initial-element #\a)))))
  (it "rejects unsafe web link targets"
    (expect "https://example.org/path%20here" :to-equal
            (nshell.presentation::%safe-web-uri "https://example.org/path here"))
    (expect nil :to-be (nshell.presentation::%safe-web-uri
                         (format nil "https://example.org/~c]8;;x" #\Esc)))
    (expect nil :to-be (nshell.presentation::%safe-web-uri "javascript:alert(1)")))
  (it "closes a partial terminal link after an error"
    (let ((output (with-output-to-string (stream)
                    (handler-case
                        (nshell.presentation::%call-with-terminal-link-cleanup
                         stream (lambda () (setf nshell.presentation::*terminal-link-issued-p* t)
                                  (format stream "~c]8;;https://example.org" #\Esc)
                                  (error "interrupted")) t)
                      (error () nil)))))
      (expect (search (format nil "~c\\~c]8;;~c\\~c[0m" #\Esc #\Esc #\Esc #\Esc)
                      output)
              :to-be-truthy))))

(describe "AI markdown display"
  (it "keeps markdown unchanged without color"
    (multiple-value-bind (styled plain) (nshell.presentation::%format-ai-markdown-line "# Hello **world**" nil nil nil)
      (expect "# Hello **world**" :to-equal styled)
      (expect styled :to-equal plain)))
  (it "formats headings, emphasis and inline code for terminals"
    (multiple-value-bind (styled plain) (nshell.presentation::%format-ai-markdown-line "# Hello **world** and `code`" t nil nil)
      (expect "Hello world and code" :to-equal plain)
      (expect (search (format nil "~c[" #\Esc) styled) :to-be-truthy)))
  (it "uses OSC 8 only for validated URLs on supported terminals"
    (multiple-value-bind (styled plain) (nshell.presentation::%format-ai-markdown-line "[site](https://example.org/a b)" t t nil)
      (expect "site" :to-equal plain)
      (expect (search (format nil "~c]8;;https://example.org/a%20b" #\Esc) styled) :to-be-truthy))
    (multiple-value-bind (styled plain) (nshell.presentation::%format-ai-markdown-line "[site](https://example.org/)" t nil nil)
      (expect "site" :to-equal plain)
      (expect (search (format nil "~c[4m" #\Esc) styled) :to-be-truthy)
      (expect nil :to-be (search (format nil "~c]8;" #\Esc) styled))))
  (it "tracks fenced code blocks"
    (multiple-value-bind (styled plain in-code) (nshell.presentation::%format-ai-markdown-line "```lisp" t nil nil)
      (declare (ignore styled plain))
      (expect t :to-be in-code)
      (multiple-value-bind (code-styled code-plain next) (nshell.presentation::%format-ai-markdown-line "(+ 1 2)" t nil in-code)
        (expect "(+ 1 2)" :to-equal code-plain)
        (expect (search (format nil "~c[" #\Esc) code-styled) :to-be-truthy)
        (expect t :to-be next))))
  (it "never formats executable proposals as markdown"
    (let ((proposal (input-state :mode :ai-panel :panel-proposal "echo **hello**"))
          (explanation (input-state :mode :ai-panel :panel-proposal nil)))
      (expect nil :to-be (nshell.presentation::%ai-explanation-panel-p proposal))
      (expect t :to-be (nshell.presentation::%ai-explanation-panel-p explanation))))
  (it "keeps a long URL intact while wrapping its visible label"
    (let* ((rows (nshell.presentation::%wrap-ai-explanation-line
                  "See [site](https://example.org/a-very-long-resource-name) now" 8))
           (styled (mapcar (lambda (row)
                             (nshell.presentation::%format-ai-markdown-line row t t nil))
                           rows)))
      (expect (some (lambda (row) (search "https://example.org/a-very-long-resource-name" row)) styled)
              :to-be-truthy))))

(describe "image preview terminal protocol"
  (it "sends PNG in bounded kitty chunks"
    (let* ((bytes (make-array 3073 :element-type (quote (unsigned-byte 8)) :initial-element 0))
           (image (list :format :png :valid-p t :bytes bytes))
           (output (with-output-to-string (stream)
                     (nshell.presentation::%write-preview-image stream image :kitty 20 123))))
      (expect (search "a=T,f=100" output) :to-be-truthy)
      (expect (search "m=1;" output) :to-be-truthy)
      (expect (search "m=0;" output) :to-be-truthy)))
  (it "sends iTerm images inline and refuses unsupported cases"
    (let ((image (list :format :gif :valid-p t :bytes (make-array 3 :element-type (quote (unsigned-byte 8)) :initial-contents (quote (1 2 3))))))
      (let ((output (with-output-to-string (stream)
                      (nshell.presentation::%write-preview-image stream image :iterm2 10 123))))
        (expect (search "1337;File=inline=1;size=3" output) :to-be-truthy)
        (expect (search "AQID" output) :to-be-truthy)
        (expect (char= (char output (1- (length output))) #\Bell) :to-be-truthy))
      (expect "" :to-equal (with-output-to-string (stream)
                             (nshell.presentation::%write-preview-image stream image :kitty 10 123)))))
  (it "terminates an interrupted iTerm image"
    (let* ((image (list :format :png :valid-p t :bytes (make-array 3 :element-type (quote (unsigned-byte 8)) :initial-contents (quote (1 2 3)))))
           (output (with-output-to-string (stream)
                     (handler-case
                         (nshell.presentation::%write-preview-image
                          stream image :iterm2 10 123
                          :writer (lambda (fragment)
                                    (if (string= fragment "AQID")
                                        (error "interrupted")
                                        (write-string fragment stream))))
                       (error () nil)))))
      (expect (char= (char output (1- (length output))) #\Bell) :to-be-truthy)))
  (it "shows image metadata when the terminal cannot display it"
    (expect "[画像: pixel.png (PNG 1x1, 1 KiB)]" :to-equal
            (nshell.presentation::%image-preview-fallback
             "/tmp/pixel.png" (list :format :png :size 70 :width 1 :height 1)))
    (expect "[画像: photo.jpg (JPEG, 2 KiB)]" :to-equal
            (nshell.presentation::%image-preview-fallback
             "/tmp/photo.jpg" (list :format :jpeg :size 2048))))
  (it "routes image candidates to the image preview and metadata"
    (let* ((candidate (nshell.domain.completion:make-candidate "/tmp/pixel.png" :kind :file))
           (image (list :format :png :size 70 :width 1 :height 1 :valid-p t))
           (nshell.presentation::*completion-preview-image* nil))
      (with-temporary-function
          ((quote nshell.presentation::%cached-preview-image)
           (lambda (path) (declare (ignore path)) image))
        (expect (quote ("[画像: pixel.png (PNG 1x1, 1 KiB)]")) :to-equal
                (nshell.presentation::%candidate-preview-lines candidate "" 0 80))
        (expect image :to-be nshell.presentation::*completion-preview-image*))))
  (it "records and deletes an interrupted kitty transmission"
    (let ((nshell.presentation::*preview-image-id* nil)
          (nshell.presentation::*preview-image-visible-p* nil)
          (recorded nil))
      (let ((output (with-output-to-string (stream)
                      (with-temporary-function
                          ((quote nshell.presentation::%write-preview-image)
                           (lambda (&rest args)
                             (declare (ignore args))
                             (setf recorded (and nshell.presentation::*preview-image-visible-p*
                                                 nshell.presentation::*preview-image-id*))
                             (error "interrupt after transmission")))
                        (handler-case
                            (nshell.presentation::%display-preview-image stream nil :kitty 10 123)
                          (error () nil))))))
        (expect 123 :to-equal recorded)
        (expect nil :to-be nshell.presentation::*preview-image-visible-p*)
        (expect (search "a=d,d=I,i=123" output) :to-be-truthy)
        (expect (search (format nil "~c\\" #\Esc) output) :to-be-truthy)))))
(it "G01 redraws line after word deletion"
  (let ((state (input-state :buffer "sh checker.sh remove proof" :cursor-pos 26)))
    (with-reduced-input-states state (((back1) :alt-b) ((back2) :alt-b))
      (multiple-value-bind (deleted event) (reduce-once back2 :alt-d)
        (expect event :to-be :suggest-update)
        (is-input-state deleted :buffer "sh checker.sh  proof" :cursor-pos 14)
        (with-repl-test-state
          (with-stable-repl-prompt ()
            (with-fixed-terminal-size (24 80)
              (with-repl-input-state (:buffer (nshell.presentation:input-state-buffer deleted)
                                      :cursor-pos (nshell.presentation:input-state-cursor-pos deleted))
                (let ((output (%strip-sgr-sequences (capture-process-output-event event))))
                  (expect (search "checker.sh  proof" output) :to-be-truthy))))))))))

(it "G11 clear screen does not redraw prior output"
  (with-repl-test-state
    (with-stable-repl-prompt (:width 4 :text "ns> ")
      (with-fixed-terminal-size (24 80)
        (with-repl-input-state ()
          (multiple-value-bind (state event)
              (nshell.presentation:reduce-input-state nshell.presentation::*input-state*
                (first (read-key-events-from-string (string (code-char 12)))))
            (declare (ignore state))
            (expect :clear-screen :to-be event))
          (let* ((output (capture-process-output-event :clear-screen))
                 (clear (search (esc-sequence "[2J") output))
                 (home (search (esc-sequence "[1;1H") output)))
            (expect clear :to-be-truthy)
            (expect home :to-be-truthy)
            (expect (< clear home) :to-be-truthy)))))))

(describe "completion insertion"
  (it "inserts fuzzy completion before executing the function"
    (with-repl-test-state
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb* "scenario-search" :subcommands '("status"))
      (with-repl-input-state (:buffer "(defun scenario-search (&rest argv) (echo J14_SEARCH_LINE $argv))" :cursor-pos 62)
        (capture-process-output-event :execute))
      (with-repl-input-state (:buffer "scenario-search stt" :cursor-pos 19)
        (capture-process-output-event :complete)
        (expect "scenario-search status " :to-equal
                (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
        (let ((output (capture-process-output-event :execute)))
          (expect (search "J14_SEARCH_LINE status" output) :to-be-truthy)))))
  (it "completes a command inside an unfinished host form"
    (with-repl-test-state
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb* "git" :subcommands '("status"))
      (with-test-filesystem ()
        (let ((nshell.presentation::*repl-filesystem* *completion-test-filesystem*))
          (with-repl-input-state (:buffer "(progn (git st" :cursor-pos 14)
            (capture-process-output-event :complete)
            (expect "(progn (git status " :to-equal
                    (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))))))
  (it "renders registered completion and clears it on ctrl-c"
    (with-repl-test-state
      (nshell.domain.completion:kb-add-command nshell.presentation::*kb* "local-tool" :subcommands (list "north" "south"))
      (with-test-filesystem ()
        (let ((nshell.presentation::*repl-filesystem* *completion-test-filesystem*))
          (with-repl-input-state (:buffer "local-tool n" :cursor-pos 12)
            (capture-process-output-event :complete)
            (expect "local-tool north " :to-equal
                    (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
            (setf nshell.presentation::*input-state* (reduce-once-state nshell.presentation::*input-state* :ctrl-c))
            (setf nshell.presentation::*input-state* (reduce-once-state nshell.presentation::*input-state* :ctrl-c))
            (is-input-state nshell.presentation::*input-state* :buffer "" :last-candidates nil))))))
  (it "completes spaced and Unicode filenames in consecutive commands"
    (with-repl-test-state
      (with-test-filesystem (:directory-files (lambda (directory)
                                               (declare (ignore directory))
                                               (list #p"space name.txt" #p"café.txt")))
        (let ((nshell.presentation::*repl-filesystem* *completion-test-filesystem*))
          (with-repl-input-state (:buffer "cat space" :cursor-pos 9)
            (capture-process-output-event :complete)
            (expect "cat space\\ name.txt " :to-equal
                    (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))
          (let ((input "cat space\\ name.txt; cat café"))
            (with-repl-input-state (:buffer input :cursor-pos (length input))
              (capture-process-output-event :complete)
              (expect "cat space\\ name.txt; cat café.txt " :to-equal
                      (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))))))))
  (it "clears unknown command completion without starting the assistant"
  (with-repl-completion-help-fetcher
      (fetch-count "Usage: should-not-run"
       :command-available-p (lambda (command) (declare (ignore command)) nil))
    (let ((nshell.feature.assistant:*assistant-boundaries*
            (nshell.feature.assistant:make-assistant-boundary-context
             (nshell.feature.assistant:make-assistant-sidecar-boundary)))
          (input "scenario-unknown-tool "))
      (with-repl-input-state (:buffer input :cursor-pos (length input))
        (capture-process-output-event :complete)
        (setf nshell.presentation::*input-state*
              (reduce-once-state nshell.presentation::*input-state* :ctrl-c))
        (let ((output (capture-process-output-event :redraw)))
          (expect (search (esc-sequence "[2K") output) :to-be-truthy)
          (expect 0 :to-equal nshell.presentation::*completion-rendered-lines*)
          (expect "" :to-equal (nshell.presentation:input-state-buffer nshell.presentation::*input-state*))
          (expect 0 :to-equal fetch-count)
          (expect :not-started :to-equal (getf (nshell.feature.assistant:assistant-model-status) :state)))))))
  (it "omits registered file preview and clears completion on ctrl-c"
  (host-kit:with-temporary-directory (directory)
    (host-kit:write-file-string "J18_FILE_PREVIEW_CONTENT" (merge-pathnames "preview-file.txt" directory))
    (let ((saved (uiop:getcwd)))
      (unwind-protect
           (progn
             (uiop:chdir directory)
             (with-repl-test-state
               (nshell.domain.completion:kb-add-command nshell.presentation::*kb* "preview-tool" :subcommands (list "preview-file.txt"))
               (with-repl-input-state (:buffer "preview-tool p" :cursor-pos 14)
                 (with-fixed-terminal-size (24 80)
                   (let ((output (capture-process-output-event :complete)))
                     (expect (search "preview-file.txt" output) :to-be-truthy)
                     (expect (search "J18_FILE_PREVIEW_CONTENT" output) :to-be-falsy))
                   (setf nshell.presentation::*input-state* (reduce-once-state nshell.presentation::*input-state* :ctrl-c))
                   (let ((output (capture-process-output-event :redraw)))
                     (expect 0 :to-equal nshell.presentation::*completion-rendered-lines*)
                     (expect (search (esc-sequence "[2K") output) :to-be-truthy))))))
        (uiop:chdir saved))))))

(describe "input line with control characters"
  (flet ((recall (entry left-count)
           "The drawn screen and the line after recalling ENTRY with the up arrow
and moving LEFT-COUNT characters left."
           (with-repl-test-state
             (with-displayed-safety-level (:allow)
               (with-stable-repl-prompt ()
                 (with-fixed-terminal-size (24 80)
                   (with-repl-render-state (:buffer "" :cursor-pos 0)
                     (let ((nshell.presentation::*history* (history-with-lines entry)))
                       (with-temporary-function
                           ('nshell.presentation::%request-current-input-state-suggestion
                            (lambda () nil))
                         (capture-standard-output
                           (dolist (key (cons :up (loop repeat left-count collect :left)))
                             (nshell.presentation::%process-input-event
                              (input-key-event key))))
                         (list (capture-standard-output
                                 (nshell.presentation::render-prompt-cont))
                               (nshell.presentation:input-state-buffer
                                nshell.presentation::*input-state*)))))))))))
    (it "draws a recalled line and its cursor as if it held the visible characters"
      (dolist (left-count '(0 3 12))
        (destructuring-bind (hostile-output hostile-line)
            (recall (%hostile-history-text) left-count)
          (destructuring-bind (visible-output visible-line)
              (recall (%hostile-history-visible-text) left-count)
            (declare (ignore visible-line))
            (expect (%strip-sgr-sequences visible-output)
                    :to-equal (%strip-sgr-sequences hostile-output))
            (expect (search (%hostile-history-visible-text)
                            (%strip-sgr-sequences hostile-output))
                    :to-be-truthy)
            (expect (%hostile-history-text) :to-equal hostile-line)))))
    (it "draws a recalled line and its cursor exactly without color"
      (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
             (visible (%hostile-history-visible-text))
             (bold (format nil "~C[1m" #\Esc))
             (reset (format nil "~C[0m" #\Esc))
             ;; Without color the command and the second word stay bold. A real
             ;; TAB ends that word; its visible stand-in does not.
             (hostile-drawn (concatenate 'string bold (subseq visible 0 4) reset
                                         (subseq visible 4 10) bold
                                         (subseq visible 10 19) reset
                                         (subseq visible 19)))
             (visible-drawn (concatenate 'string bold (subseq visible 0 4) reset
                                         (subseq visible 4 10) bold
                                         (subseq visible 10) reset)))
        (dolist (left-count '(0 3 12))
          (let* ((screen (first (recall visible left-count)))
                 (at (search visible-drawn screen)))
            (expect at :to-be-truthy)
            (expect (concatenate 'string (subseq screen 0 at) hostile-drawn
                                 (subseq screen (+ at (length visible-drawn))))
                    :to-equal
                    (first (recall (%hostile-history-text) left-count)))))))
    (it "draws a recalled line exactly in its colors"
      (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
            (nshell.presentation::*highlight-command-resolver* nil)
            (nshell.presentation::*highlight-path-exists-p* (constantly nil))
            (command (format nil "~C[1;38;2;139;233;253m" #\Esc))
            (argument (format nil "~C[38;2;189;147;249m" #\Esc))
            (operator (format nil "~C[38;2;255;184;108m" #\Esc))
            (reset (format nil "~C[0m" #\Esc)))
        (dolist (entry (list (%hostile-history-text) (%hostile-history-visible-text)))
          (let* ((visible (%hostile-history-visible-text))
                 ;; The stand-in for TAB stays inside the second command word.
                 (command-end (if (find #\Tab entry) 19 25))
                 (drawn (concatenate
                         'string
                         "ns> " command (subseq visible 0 4) reset " "
                         argument (subseq visible 5 9) reset
                         operator ";" reset
                         command (subseq visible 10 command-end) reset
                         (if (= command-end 19)
                             (concatenate 'string (subseq visible 19 20)
                                          argument (subseq visible 20) reset)
                             ""))))
            (dolist (left-count '(0 3 12))
              (expect (search drawn (first (recall entry left-count)))
                      :to-be-truthy))))))
    (it "counts one column for each control character"
      (let ((text (%hostile-history-text)))
        (loop for cursor from 0 to (length text)
              for position = (nshell.presentation::%rendered-buffer-position text cursor 4)
              do (expect (list cursor 0 (+ 4 cursor))
                         :to-equal
                         (list cursor
                               (nshell.presentation::rendered-position-row position)
                               (nshell.presentation::rendered-position-column position)))))))
  (it "draws them as visible characters in selections, matches and plain text"
    (let ((text (%hostile-history-text)))
      (dolist (arguments (list nil
                               (list :selection-start 0 :selection-end (length text))
                               (list :matching-spans (list (list 6 7)))))
        (expect (%hostile-history-visible-text)
                :to-equal
                (%strip-sgr-sequences
                 (capture-standard-output
                   (apply #'nshell.presentation::render-edit-buffer
                          text (nshell.domain.configuration:default-theme) arguments)))))))
  (it "draws selections and matches exactly without color"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :none)
           (text (%hostile-history-text))
           (visible (%hostile-history-visible-text))
           (bold (format nil "~C[1m" #\Esc))
           (reverse (format nil "~C[7m" #\Esc))
           (reset (format nil "~C[0m" #\Esc))
           (command (concatenate 'string bold (subseq visible 0 4) reset))
           (tail (concatenate 'string bold (subseq visible 10 19) reset
                              (subseq visible 19))))
      (flet ((draw (&rest arguments)
               (capture-standard-output
                 (apply #'nshell.presentation::render-edit-buffer
                        text (nshell.domain.configuration:default-theme) arguments))))
        (expect (concatenate 'string command (subseq visible 4 10) tail)
                :to-equal (draw))
        (expect (format nil "~A~A~A" reverse visible reset)
                :to-equal (draw :selection-start 0 :selection-end (length text)))
        (expect (format nil "~A~A~A~A~A~A~A" command (subseq visible 4 6) reverse
                        (subseq visible 6 7) reset (subseq visible 7 10) tail)
                :to-equal (draw :matching-spans (list (list 6 7)))))))
  (it "draws selections and matches exactly in their colors"
    (let* ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
           (nshell.presentation::*highlight-command-resolver* nil)
           (nshell.presentation::*highlight-path-exists-p* (constantly nil))
           (text (%hostile-history-text))
           (visible (%hostile-history-visible-text))
           (command (format nil "~C[1;38;2;139;233;253m" #\Esc))
           (argument (format nil "~C[38;2;189;147;249m" #\Esc))
           (operator (format nil "~C[38;2;255;184;108m" #\Esc))
           (selection (format nil "~C[48;2;68;71;90m" #\Esc))
           (reverse (format nil "~C[7m" #\Esc))
           (reset (format nil "~C[0m" #\Esc))
           (head (concatenate 'string command (subseq visible 0 4) reset " "))
           (tail (concatenate 'string
                              operator ";" reset
                              command (subseq visible 10 19) reset
                              (subseq visible 19 20)
                              argument (subseq visible 20) reset)))
      (flet ((draw (&rest arguments)
               (capture-standard-output
                 (apply #'nshell.presentation::render-edit-buffer
                        text (nshell.domain.configuration:default-theme) arguments))))
        (expect (concatenate 'string head argument (subseq visible 5 9) reset tail)
                :to-equal (draw))
        (expect (concatenate 'string selection visible reset)
                :to-equal (draw :selection-start 0 :selection-end (length text)))
        (expect (concatenate 'string
                             head
                             argument (subseq visible 5 6) reset
                             reverse (subseq visible 6 7) reset
                             argument (subseq visible 7 9) reset
                             tail)
                :to-equal (draw :matching-spans (list (list 6 7)))))))
  (it "marks the selection in reverse video under NO_COLOR and TERM=dumb"
    (loop for (term colorterm no-color)
            in '(("xterm-256color" "truecolor" "1") ("dumb" nil nil))
          do (call-with-color-test-environment
              term colorterm no-color
              (lambda ()
                (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil)
                      (nshell.presentation::*highlight-command-resolver* nil))
                  (expect (search (format nil "~C[7mbc~C[0m" #\Esc #\Esc)
                                  (capture-standard-output
                                    (nshell.presentation::render-edit-buffer
                                     "abcd" (nshell.domain.configuration:default-theme)
                                     :selection-start 1 :selection-end 3)))
                          :to-be-truthy))))))
  (it "marks the vi visual range of the input state without color"
    (call-with-color-test-environment
     "dumb" nil nil
     (lambda ()
       (with-repl-test-state
         (with-stable-repl-prompt ()
           (with-fixed-terminal-size (24 80)
             (with-repl-render-state (:buffer "abcd" :cursor-pos 2
                                      :mode :vi-visual :vi-visual-anchor 1)
               (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil))
                 (with-temporary-function
                     ('nshell.presentation::%request-current-input-state-suggestion
                      (lambda () nil))
                   (expect (search (format nil "~C[7mbc~C[0m" #\Esc #\Esc)
                                   (capture-standard-output
                                     (nshell.presentation::render-prompt-cont)))
                           :to-be-truthy))))))))))
  (it "keeps the user's selection style under NO_COLOR"
    (call-with-color-test-environment
     "xterm-256color" "truecolor" "1"
     (lambda ()
       (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil)
             (nshell.presentation::*highlight-command-resolver* nil))
         (let ((output (capture-standard-output
                         (nshell.presentation::render-edit-buffer
                          "abcd"
                          (nshell.domain.configuration:theme-set-color
                           (nshell.domain.configuration:default-theme)
                           :selection "normal --bold")
                          :selection-start 1 :selection-end 3))))
           (expect (search (format nil "~C[1mbc~C[0m" #\Esc #\Esc) output)
                   :to-be-truthy)
           (expect (search (format nil "~C[7m" #\Esc) output)
                   :to-be-null))))))
  (it "draws the safety row of a recalled line exactly in its color"
    (dolist (code '(#x202e #x2066 #x2028))
      (with-repl-test-state
        (with-stable-repl-prompt ()
          (with-fixed-terminal-size (24 80)
            (with-repl-render-state (:buffer "" :cursor-pos 0)
              (let ((nshell.presentation::*history*
                      (history-with-lines (format nil "ls --x~Cy" (code-char code))))
                    (nshell.infrastructure.terminal:*terminal-color-depth* :truecolor))
                (with-temporary-function
                    ('nshell.presentation::%request-current-input-state-suggestion
                     (lambda () nil))
                  (capture-standard-output
                    (nshell.presentation::%process-input-event (input-key-event :up)))
                  (expect (search (format nil "~%  ~C[38;2;255;184;108m● confirm  ~
                                               arguments outside the command's allowed form: ~
                                               --x~Cy~C[0m"
                                          #\Esc (code-char #xfffd) #\Esc)
                                  (capture-standard-output
                                    (nshell.presentation::render-prompt-cont)))
                          :to-be-truthy)))))))))
  (it "draws the safety row of a recalled line exactly like U+FFFD without color"
    (flet ((draw (line)
             (with-repl-test-state
               (with-stable-repl-prompt ()
                 (with-fixed-terminal-size (24 80)
                   (with-repl-render-state (:buffer "" :cursor-pos 0)
                     (let ((nshell.presentation::*history* (history-with-lines line))
                           (nshell.infrastructure.terminal:*terminal-color-depth* :none))
                       (with-temporary-function
                           ('nshell.presentation::%request-current-input-state-suggestion
                            (lambda () nil))
                         (capture-standard-output
                           (nshell.presentation::%process-input-event (input-key-event :up)))
                         (capture-standard-output
                           (nshell.presentation::render-prompt-cont))))))))))
      (dolist (code '(#x202e #x2066 #x2028))
        (expect (draw (format nil "ls --x~Cy" (code-char #xfffd)))
                :to-equal (draw (format nil "ls --x~Cy" (code-char code)))))))
  (it "draws them as visible characters in the safety row of a recalled line"
    (dolist (code '(#x202e #x2066 #x2028))
      (let ((line (format nil "ls --x~Cy" (code-char code))))
        (with-repl-test-state
          (with-stable-repl-prompt ()
            (with-fixed-terminal-size (24 80)
              (with-repl-render-state (:buffer "" :cursor-pos 0)
                (let ((nshell.presentation::*history* (history-with-lines line)))
                  (with-temporary-function
                      ('nshell.presentation::%request-current-input-state-suggestion
                       (lambda () nil))
                    (capture-standard-output
                      (nshell.presentation::%process-input-event (input-key-event :up)))
                    (let ((output (%strip-sgr-sequences
                                   (capture-standard-output
                                     (nshell.presentation::render-prompt-cont)))))
                      (expect line :to-equal
                              (nshell.presentation:input-state-buffer
                               nshell.presentation::*input-state*))
                      (expect (search "● confirm" output) :to-be-truthy)
                      (expect (search (format nil "allowed form: --x~Cy" (code-char #xfffd))
                                      output)
                              :to-be-truthy)
                      (expect (list code nil) :to-equal
                              (list code (find (code-char code) output)))))))))))))
  (it "draws them as visible characters in the suggestion"
    (flet ((draw (suggestion)
             (with-repl-test-state
               (with-displayed-safety-level (:allow)
                 (with-stable-repl-prompt ()
                   (with-fixed-terminal-size (24 80)
                     (with-repl-render-state (:buffer "e" :cursor-pos 1
                                              :suggestion suggestion)
                       (capture-standard-output
                         (nshell.presentation::render-prompt-cont)))))))))
      (let ((output (draw (subseq (%hostile-history-text) 1))))
        (expect (search (subseq (%hostile-history-visible-text) 1) output) :to-be-truthy)
        (expect (draw (subseq (%hostile-history-visible-text) 1)) :to-equal output))))
  (it "keeps tabs in highlighted text that is not the input line"
    (expect (format nil "a~Cb~C" #\Tab (code-char #x241b))
            :to-equal
            (nshell.presentation:highlight->ansi
             nil (format nil "a~Cb~C" #\Tab #\Esc)
             (nshell.domain.configuration:default-theme)))))
