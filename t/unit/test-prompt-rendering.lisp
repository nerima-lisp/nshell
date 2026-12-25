(in-package #:nshell/test)

(describe "fish acceptance regressions"
  (it "preserves explicit theme colors independently of Dracula"
    (:tags '(:fish-ab-review))
    (let ((nord (nshell.domain.configuration:find-theme-preset "nord"))
          (dracula (nshell.domain.configuration:default-theme)))
      (expect "81a1c1 --bold" :to-equal (nshell.domain.configuration:theme-color nord :prompt-path))
      (expect "normal" :to-equal (nshell.domain.configuration:theme-color nord :argument))
      (expect "normal --reverse" :to-equal (nshell.domain.configuration:theme-color nord :completion-selected))
      (dolist (case '(("ansi" "blue --bold" "brblack")
                      ("solarized-light" "268bd2 --bold" "93a1a1")
                      ("mono" "normal --bold" "normal --dim")))
        (let ((theme (nshell.domain.configuration:find-theme-preset (first case))))
          (expect (second case) :to-equal (nshell.domain.configuration:theme-color theme :prompt-path))
          (expect (third case) :to-equal (nshell.domain.configuration:theme-color theme :autosuggestion))
          (expect "normal" :to-equal (nshell.domain.configuration:theme-color theme :argument))
          (expect "normal --reverse" :to-equal
                  (nshell.domain.configuration:theme-color theme :completion-selected))))
      (expect "f1fa8c" :to-equal (nshell.domain.configuration:theme-color dracula :prompt-path))
      (expect "50fa7b" :to-equal (nshell.domain.configuration:theme-color dracula :prompt-ok))
      (expect "ff5555" :to-equal (nshell.domain.configuration:theme-color dracula :prompt-error))))
  (it "omits path and mode before using a narrow status"
    (:tags '(:fish-ab-review))
    (with-prompt-format-environment nil
      (let ((nshell.application:*safe-mode-p* nil))
        (loop for width from 8 to 11 do
          (let ((pm (nshell.domain.prompting:make-prompt-model
                     :cwd "/alpha/beta" :vi-mode "[I]" :exit-code 0)))
            (multiple-value-bind (segments header)
                (nshell.presentation::%default-prompt-segments pm width nil)
              (declare (ignore header))
              (expect "> " :to-equal
                      (format nil "~{~a~}" (mapcar #'nshell.domain.prompting:prompt-segment-text segments)))))))))
  (it "treats an empty status-line setting as disabled"
    (:tags '(:fish-ab-review))
    (with-repl-test-state
      (let ((nshell.presentation::*interactive-terminal-installed-p* t)
            (nshell.application:*safe-mode-p* nil))
        (with-temporary-function
            ('nshell.infrastructure.terminal:terminal-control-sequences-supported-p (lambda () t))
          (with-prompt-format-environment '(("NSHELL_STATUS_LINE" . ""))
            (expect (nshell.presentation::%status-line-enabled-p) :to-be-falsy)))))))

(describe "vi mode prompt color"
  (it "colors each mode indicator as fish does"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (theme (nshell.domain.configuration:default-theme)))
      (flet ((render (theme text)
               (nshell.presentation::%colored-segments-string
                theme (list (nshell.domain.prompting:make-prompt-segment text :vi-mode)))))
        (dolist (row '(("[I] " "[1;38;2;80;250;123m") ("[N] " "[1;38;2;255;85;85m")
                       ("[V] " "[1;38;2;255;121;198m") ("[R] " "[1;38;2;139;233;253m")))
          (expect (concatenate 'string (esc-sequence (second row)) (first row)
                               (esc-sequence "[0m"))
                  :to-equal (render theme (first row))))
        (expect "[I] " :to-equal
                (render (nshell.domain.configuration:find-theme-preset "nord") "[I] "))
        (let ((nshell.infrastructure.terminal:*terminal-color-depth* :none))
          (expect (search (esc-sequence "[1;") (render theme "[I] ")) :to-be-null))))))

(describe "fish prompt opt-in"
  (it "reads settings exported by the running shell"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (repl-test-set-env "NSHELL_PROMPT_OK" "ok-face" t)
      (expect (search "ok-face" (capture-render-prompt :left-format "{status}"))
              :to-be-truthy)))
  (it "fish-default-prompt-width"
    (:tags '(:ui2-fish))
    (with-prompt-format-environment nil
      (dolist (case (list (list 0 "(*´ω｀*) < ") (list 1 "ಥ﹏ಥ < ")))
        (let ((output (capture-render-prompt :exit-code (first case) :terminal-width 80)))
          (expect (search (second case) output) :to-be-truthy)))
      (loop for width from 1 to 160 do
        (multiple-value-bind (output results) (call-render-prompt :terminal-width width)
          (declare (ignore output))
          (expect (<= (first results) (1- width)) :to-be-truthy)))))
  (it "fish-default-settings-and-graphemes"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (let ((nshell.presentation::*interactive-terminal-installed-p* t)
            (nshell.application:*safe-mode-p* nil))
        (with-temporary-function
            ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
             (lambda () t))
          (with-prompt-format-environment nil
            (expect (nshell.presentation::%status-line-enabled-p) :to-be-falsy)
            (expect (nshell.presentation::%failure-detail-enabled-p) :to-be-falsy)
            (expect "/a/b/charlie/delta" :to-equal
                    (nshell.presentation::%display-cwd "/alpha/bravo/charlie/delta" 100)))
          (with-prompt-format-environment
              (list (cons "NSHELL_STATUS_LINE" "on") (cons "NSHELL_FAILURE_DETAIL" "on"))
            (expect (nshell.presentation::%status-line-enabled-p) :to-be-truthy)
            (expect (nshell.presentation::%failure-detail-enabled-p) :to-be-truthy)))))
    (let ((cluster (format nil "e~c" (code-char #x301))))
      (expect cluster :to-equal
              (nshell.presentation::%shorten-path-component
               (concatenate 'string cluster "x")))))
  (it "fish-default-prompt-remote-safe-width"
    (:tags '(:ui2-fish))
    (with-prompt-format-environment nil
      (let* ((cluster (format nil "e~c" (code-char #x301)))
             (pm (nshell.domain.prompting:make-prompt-model
                  :hostname "host" :user "user" :remote-session-p t
                  :cwd (concatenate 'string "/" cluster "/deep/path")
                  :vi-mode "[I]"))
             (nshell.application:*safe-mode-p* t))
        (loop for width from 1 to 160 do
          (multiple-value-bind (segments header)
              (nshell.presentation::%default-prompt-segments pm width nil)
            (let* ((line (format nil "~{~a~}" (mapcar #'nshell.domain.prompting:prompt-segment-text segments)))
                   (all (concatenate 'string (or header "") line)))
              (expect (<= (nshell.presentation::%segments-visible-width segments) (1- width))
                      :to-be-truthy)
              (expect (search "[safe]" all) :to-be-truthy)
              (expect (search "user@host" all) :to-be-truthy)
              (when (find (code-char #x301) line)
                (expect (search cluster line) :to-be-truthy))))))))
  (it "fish-default-prompt-separate-header-redraw"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (with-fixed-terminal-size (24 8)
        (with-repl-render-state (:buffer "" :cursor-pos 0)
          (with-prompt-test-boundaries (:remote-session-p t :user "user")
            (with-prompt-format-environment nil
              (let ((nshell.application:*safe-mode-p* t)
                    (nshell.presentation::*prompt-hook-pending-p* nil))
                (capture-standard-output (nshell.presentation::render-prompt-cont))
                (expect (> nshell.presentation::*prompt-rendered-lines* 1) :to-be-truthy)
                (expect (> nshell.presentation::*prompt-rendered-cursor-row* 0) :to-be-truthy))))))))
  (it "fish-default-prompt-narrow-status"
    (:tags '(:ui2-fish))
    (with-prompt-format-environment nil
      (let ((nshell.application:*safe-mode-p* nil))
        (dolist (case '((1 "" "") (2 ">" "!") (3 "> " "! ")))
          (dolist (status (list (list 0 (second case)) (list 1 (third case))))
            (let ((pm (nshell.domain.prompting:make-prompt-model
                       :cwd "/" :exit-code (first status))))
              (multiple-value-bind (segments header)
                  (nshell.presentation::%default-prompt-segments pm (first case) nil)
                (expect header :to-be-null)
                (expect (second status) :to-equal
                        (format nil "~{~a~}"
                                (mapcar #'nshell.domain.prompting:prompt-segment-text segments))))))))))
  (it "keeps the last two components as fish does"
    (:tags '(:ui2-fish))
    (dolist (case '(("/" "/") ("/alpha" "/alpha")
                    ("/alpha/bravo" "/alpha/bravo")
                    ("/alpha/bravo/charlie" "/a/bravo/charlie")
                    ("/alpha/bravo/charlie/delta" "/a/b/charlie/delta")
                    ("/日本語/作業場/名前/最終" "/日/作/名前/最終")
                    ("~/.config/fish/functions" "~/.c/fish/functions")))
      (expect (second case) :to-equal
              (nshell.presentation::%shorten-path-fish-two (first case)))))
  (it "renders each status using its visible width"
    (:tags '(:ui2-fish))
    (with-prompt-format-environment
        '(("NSHELL_PROMPT_OK" . "(*´ω｀*) < ")
          ("NSHELL_PROMPT_ERROR" . "ಥ﹏ಥ < ")
          ("NSHELL_RIGHT_PROMPT" . ""))
      (dolist (case '((0 "(*´ω｀*) < ") (127 "ಥ﹏ಥ < ")))
        (multiple-value-bind (output results)
            (call-render-prompt :exit-code (first case) :left-format "{status}")
          (expect (search (second case) output) :to-be-truthy)
          (expect (nshell.infrastructure.terminal:string-display-width (second case))
                  :to-equal (first results))))))
  (it "removes controls from prompt formats"
    (:tags (quote (:ui2-fish)))
    (with-repl-test-state
      (with-prompt-format-environment nil
        (let* ((text (format nil "a~Cb~Cc~Cd" #\Esc #\Newline (code-char 128)))
               (pm (nshell.presentation::%current-prompt-model 0 nil))
               (segments (nshell.presentation::%format-segments text pm nil))
               (rendered (capture-render-prompt :left-format text))
               (preview (nshell.presentation::preview-prompt-format text)))
          (expect "abcd" :to-equal (nshell.domain.prompting:prompt-segment-text (first segments)))
          (dolist (output (list rendered preview))
            (dolist (control (list #\Esc #\Newline (code-char 128)))
              (expect (find control output) :to-be-null)))))))
  (it "previews the configured status"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (with-prompt-format-environment '(("NSHELL_PROMPT_OK" . "ok-face"))
        (let ((nshell.presentation::*last-exit-code* 0))
          (expect (search "ok-face" (nshell.presentation::preview-prompt-format "{status}"))
                  :to-be-truthy))))))

(describe "prompt-rendering-tests"
  (it "omits the Nix environment from the default prompt"
    (with-repl-test-state
      (dolist (value '("impure" ""))
        (repl-test-set-env "IN_NIX_SHELL" value t)
        (expect (search "[nix]" (capture-render-prompt :terminal-width 200))
                :to-be-falsy))))
  ;; Retained: this checks the concrete rendered output at the terminal alignment boundary.
  (it "render-prompt-truncates-right-prompt-to-current-terminal-width"
    "The presentation prompt uses the supplied terminal width for right prompt alignment."
    (let* ((nshell.domain.prompting:*prompt-time-resolver* (lambda () "abcdef"))
           (terminal-width (+ (current-left-prompt-width) 2 4))
           (output (capture-render-prompt :terminal-width terminal-width :right-format "{time}")))
      (expect (search "abcd" output) :to-be-truthy)
      (expect (search "abcdef" output) :to-be-falsy)))

  ;; Retained: the terminal protocol requires these exact save and restore sequences.
  (it "render-prompt-restores-cursor-after-right-prompt"
    "Right prompt rendering should leave the cursor after the left prompt for input text."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 10) :right-format "X")))
      (expect (search (format nil "~C7" #\Esc) output) :to-be-truthy)
      (expect (search (format nil "~C8" #\Esc) output) :to-be-truthy)))

  ;; Retained: this checks the time text emitted by the presentation layer.
  (it "render-prompt-renders-time-in-right-prompt"
    "The presentation layer should surface the right-prompt time segment."
    (let ((nshell.domain.prompting:*prompt-time-resolver*
            (lambda ()
              "12:34")))
      (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 12) :right-format "{time}")))
        (expect (search "12:34" output) :to-be-truthy))))

  ;; Retained: this checks absence of a concrete duration in rendered output.
  (it "render-prompt-hides-a-sub-second-duration-in-the-right-prompt"
    "A duration under one second is not surfaced in the right prompt."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 20) :duration-ms 123 :right-format "{duration}")))
      (expect (search "123ms" output) :to-be-falsy)))

  ;; Retained: this checks the formatted duration emitted by the presentation layer.
  (it "render-prompt-renders-duration-in-right-prompt"
    "The presentation layer should surface the last-command duration segment from one second up."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 20) :duration-ms 1234 :right-format "{duration}")))
      (expect (search "1.2s" output) :to-be-truthy)))

  ;; Generated literal formats and terminal widths check the returned visible width.
  (it "render-prompt-returns-left-visible-width"
    ;; The default layout at width 80 remains a fixed rendering regression.
    (multiple-value-bind (output results) (call-render-prompt :terminal-width 80)
      (declare (ignore output))
      (expect (current-left-prompt-width) :to-equal (first results)))
    (check-property (:trials 50)
        ((text (gen-string :min-length 1 :characters "abcdefghijklmnopqrstuvwxyz"))
         (terminal-width (gen-in-range 1 200)))
      (multiple-value-bind (output results)
          (call-render-prompt :terminal-width terminal-width :left-format text)
        (declare (ignore output))
        (eql (length text) (first results)))))

  ;; Retained: this checks the dirty marker in concrete rendered output.
  (it "render-prompt-shows-git-only-when-requested"
    (let ((default (capture-render-prompt :terminal-width 80 :branch "main" :dirty t))
          (explicit (capture-render-prompt :terminal-width 80 :branch "main" :dirty t
                                           :left-format "{path} {git} {status}")))
      (expect (search "main*" default) :to-be-falsy)
      (expect (search "main*" explicit) :to-be-truthy)))

  ;; Retained: this checks the user and host text in rendered output.
  (it "render-prompt-shows-a-remote-session-host-segment"
    "A remote session (per *PROMPT-REMOTE-SESSION-P*) shows user@host ahead of the path."
    (let ((output (capture-render-prompt :terminal-width 80
                                         :remote-session-p t :user "alice")))
      (expect (search "alice@test-host " output) :to-be-truthy)))

  ;; Retained: this checks absence of the host text in rendered output.
  (it "render-prompt-omits-the-host-segment-for-a-local-session"
    "A local session (the default in these tests) never shows a host segment."
    (let ((output (capture-render-prompt :terminal-width 80)))
      (expect (search "test-host" output) :to-be-falsy)))

  ;; Retained: this checks absence of the zero-turn usage text in rendered output.
  (it "render-prompt-omits-the-ai-usage-segment-with-zero-turns"
    "The AI segment is absent until the assistant has recorded a turn."
    (nshell.feature.assistant:reset-assistant-usage)
    (let ((output (capture-render-prompt :terminal-width 80)))
      (expect (search "0t" output) :to-be-falsy)))

  ;; Retained: this checks the sidecar status text at the rendering boundary.
  (it "render-prompt-omits-sidecar-status-by-default"
    (let ((nshell.feature.assistant:*assistant-boundaries*
            (nshell.feature.assistant:make-assistant-boundary-context
             (nshell.feature.assistant:make-assistant-model-boundary
              :status-fn (lambda () (list :state :ready :version "1.0"))))))
      (let ((output (capture-render-prompt :terminal-width 200)))
        (expect (search "AI 準備完了" output) :to-be-falsy))))

  ;; Retained: the finite lifecycle table specifies exact text, kind, and theme roles.
  (it "prompt-ai-status-renders-every-model-lifecycle-state-with-its-theme-role"
    (dolist (case '((:not-started "AI 未起動" :assistant-not-started :prompt-time)
                    (:starting "AI 起動中" :assistant-starting :prompt-duration)
                    (:ready "AI 準備完了" :assistant-ready :prompt-ok)
                    (:unavailable "AI 利用不可" :assistant-unavailable :prompt-error)
                    (:dead "AI 停止" :assistant-dead :prompt-error)))
      (destructuring-bind (state expected-text expected-kind expected-role) case
        (let ((nshell.feature.assistant:*assistant-boundaries*
                (nshell.feature.assistant:make-assistant-boundary-context
                 (nshell.feature.assistant:make-assistant-model-boundary
                  :status-fn (lambda ()
                               (list :state state :version "1.0" :reason "test"))))))
          (let ((segment (nshell.presentation::%assistant-status-segment))
                (theme (nshell.domain.configuration:default-theme)))
            (expect expected-text :to-equal
                    (nshell.domain.prompting:prompt-segment-text segment))
            (expect expected-kind :to-equal
                    (nshell.domain.prompting:prompt-segment-kind segment))
            (expect expected-role :to-equal
                    (nshell.presentation::segment-kind->role expected-kind))
            (expect (nshell.domain.configuration:theme-style theme expected-role)
                    :to-be-truthy))))))

  ;; Retained: this checks usage text after changing the assistant state.
  (it "render-prompt-shows-ai-usage-only-when-requested"
    (unwind-protect
        (progn
          (setf (nshell.feature.assistant:assistant-usage-turns nshell.feature.assistant:*assistant-usage*) 1)
          (expect (search "AI " (capture-render-prompt :terminal-width 200)) :to-be-falsy)
          (expect (search "AI " (capture-render-prompt :terminal-width 200 :right-format "{ai}"))
                  :to-be-truthy))
      (nshell.feature.assistant:reset-assistant-usage)))

  ;; Generated directories check the complete OSC title; the fixed capability cases remain.
  (it "render-prompt-emits-the-window-title-only-when-terminal-controls-are-supported"
    "The OSC title is written only when requested and terminal control sequences are supported."
    (with-temporary-function
        ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
         (lambda () t))
      (let ((output (capture-render-prompt :terminal-width 80 :window-title-p t)))
        (expect (search (format nil "~C]0;nshell: /project/~C~C" #\Esc #\Esc #\\) output)
                :to-be-truthy)))
    (with-temporary-function
        ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
         (lambda () nil))
      (let ((output (capture-render-prompt :terminal-width 80 :window-title-p t)))
        (expect (search (format nil "~C]0;" #\Esc) output) :to-be-falsy)))
    (check-property (:trials 50)
        ((directory (gen-string :min-length 1 :characters "abcdefghijklmnopqrstuvwxyz")))
      (with-temporary-function
          ((quote nshell.presentation::%current-prompt-model)
           (lambda (&rest args)
             (declare (ignore args))
             (nshell.domain.prompting:make-prompt-model :directory directory)))
        (with-temporary-function
            ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
             (lambda () t))
          (let ((output (capture-render-prompt :terminal-width 80 :window-title-p t)))
            (not (null (search (format nil "~C]0;nshell: ~a~C~C" #\Esc directory #\Esc #\\)
                               output))))))))
  ;; Retained: this UTF-8 OSC 7 byte sequence is a terminal protocol regression.
  (it "terminal-integration-osc7-percent-encodes-utf8-file-uri-paths"
    "UTF-8 path bytes are percent encoded and OSC uses ST."
    (with-temporary-function
        ('nshell.infrastructure.terminal:terminal-control-sequences-supported-p
         (lambda () t))
      (let ((output
              (with-output-to-string (*standard-output*)
                (nshell.presentation::%emit-terminal-integration-sequence
                 :osc7 "/project/a b/あ" "test-host"))))
        (expect
         (concatenate
          'string
          (string #\Esc)
          "]7;file://test-host/project/a%20b/%E3%81%82"
          (string #\Esc)
          (string #\\))
         :to-equal
         output))))

  ;; Generated path components check equality, descendants, and prefix collisions.
  (it "home-prefix-only-matches-path-boundaries"
    ;; The original example remains a fixed check for the prefix collision.
    (flet ((boundary-p (home suffix)
             (and (nshell.presentation::%home-prefix-p home home)
                  (nshell.presentation::%home-prefix-p home
                    (concatenate (quote string) home "/" suffix))
                  (not (nshell.presentation::%home-prefix-p home
                         (concatenate (quote string) home suffix))))))
      (expect (boundary-p "/Users/example" "foo") :to-be-truthy)
      (check-property (:trials 50)
          ((home-part (gen-string :min-length 1 :characters "abcdefghijklmnopqrstuvwxyz"))
           (suffix (gen-string :min-length 1 :characters "abcdefghijklmnopqrstuvwxyz")))
        (boundary-p (concatenate (quote string) "/" home-part) suffix))))

  ;; Generated path components check removal and preservation of the final slash.
  (it "strip-trailing-slash-keeps-a-lone-separator-or-tilde"
    ;; Fixed root and tilde cases protect the single-character boundary.
    (expect "/" :to-equal (nshell.presentation::%strip-trailing-slash "/"))
    (expect "~" :to-equal (nshell.presentation::%strip-trailing-slash "~"))
    (flet ((preserves-path-p (path)
             (and (string= path (nshell.presentation::%strip-trailing-slash path))
                  (string= path (nshell.presentation::%strip-trailing-slash
                                 (concatenate (quote string) path "/"))))))
      (expect (preserves-path-p "/a/b") :to-be-truthy)
      (check-property (:trials 50) ((component (gen-string :min-length 1 :characters "abcdefghijklmnopqrstuvwxyz")))
        (preserves-path-p (concatenate (quote string) "/" component)))))

  ;; Retained: this fixed case checks the exact shortened path above the width threshold.
  (it "display-cwd-keeps-the-last-two-components"
    (with-prompt-format-environment nil
      (expect "/s/a/b/c/dddddddddd/eeeeeeeeee" :to-equal
              (nshell.presentation::%display-cwd
               "/srv/aaaaaaaaaa/bbbbbbbbbb/cccccccccc/dddddddddd/eeeeeeeeee/" 1000))))

  ;; Retained: these fixed outputs distinguish narrow and wide terminal thresholds.
  (it "display-cwd-honors-the-explicit-legacy-style"
    (with-prompt-format-environment '(("NSHELL_PATH_STYLE" . "legacy"))
      (expect "/s/t/project" :to-equal
              (nshell.presentation::%display-cwd "/srv/take/project/" 40))
      (expect "/srv/take/project" :to-equal
              (nshell.presentation::%display-cwd "/srv/take/project/" 200)))
    (with-prompt-format-environment nil
      (expect "/s/take/project" :to-equal
              (nshell.presentation::%display-cwd "/srv/take/project/" 40))
      (expect "/s/take/project" :to-equal
              (nshell.presentation::%display-cwd "/srv/take/project/" 200))))

  ;; Retained: root and home are fixed single-component boundary cases.
  (it "display-cwd-leaves-a-single-component-path-untouched"
    "There is nothing to cut when the path is only a leader and one component."
    (expect "~" :to-equal (nshell.presentation::%display-cwd "~/" 10))
    (expect "/" :to-equal (nshell.presentation::%display-cwd "/" 10))))

(describe "prompt-custom-format-rendering-tests"
  ;; Retained: this checks concrete colored output from a custom left format.
  (it "renders-a-custom-left-format-in-place-of-the-built-in-layout"
    "{user} and {host} are separate colored segments, so each is checked on
its own rather than as one contiguous substring across the ANSI codes
%WRITE-COLORED-SEGMENTS emits between them."
    (let ((output (capture-render-prompt :terminal-width 80
                                         :left-format "{user}@{host} $ "
                                         :remote-session-p t :user "alice")))
      (expect (search "alice" output) :to-be-truthy)
      (expect (search "test-host" output) :to-be-truthy)
      (expect (search "$" output) :to-be-truthy)))

  ;; Retained: this checks the returned width of a concrete custom layout.
  (it "returns-the-custom-left-formats-visible-width"
    "RENDER-PROMPT's left-width return value still reflects whichever layout
(built-in or a custom format) actually rendered."
    (multiple-value-bind (output results)
        (call-render-prompt :terminal-width 80 :left-format "ab> ")
      (declare (ignore output))
      (expect 4 :to-equal (first results))))

  ;; Retained: this checks concrete output from a custom right format.
  (it "renders-a-custom-right-format-in-place-of-the-built-in-layout"
    (let ((nshell.domain.prompting:*prompt-time-resolver* (lambda () "12:34")))
      (let ((output (capture-render-prompt
                     :terminal-width (+ (current-left-prompt-width) 12)
                     :right-format "{time}")))
        (expect (search "12:34" output) :to-be-truthy))))

  ;; Retained: environment fallback is a process integration contract.
  (it "an-unset-left-format-falls-back-to-nshell-prompt-from-the-environment"
    (with-prompt-format-environment '(("NSHELL_PROMPT" . "ab> "))
      (multiple-value-bind (output results)
          (call-render-prompt :terminal-width 80)
        (declare (ignore output))
        (expect 4 :to-equal (first results)))))

  ;; Retained: this checks precedence between environment and installed configuration.
  (it "an-installed-left-format-override-wins-over-nshell-prompt"
    "The rc file's `prompt left ...` runs after startup env pickup, so an
installed override must take precedence over NSHELL_PROMPT."
    (with-prompt-format-environment '(("NSHELL_PROMPT" . "should-not-render"))
      (multiple-value-bind (output results)
          (call-render-prompt :terminal-width 80 :left-format "ab> ")
        (declare (ignore output))
        (expect 4 :to-equal (first results)))))

  ;; Retained: right prompt environment fallback is a process integration contract.
  (it "an-unset-right-format-falls-back-to-nshell-right-prompt-from-the-environment"
    (with-prompt-format-environment '(("NSHELL_RIGHT_PROMPT" . "{time}"))
      (let ((nshell.domain.prompting:*prompt-time-resolver* (lambda () "12:34")))
        (let ((output (capture-render-prompt
                       :terminal-width (+ (current-left-prompt-width) 12))))
          (expect (search "12:34" output) :to-be-truthy))))))
