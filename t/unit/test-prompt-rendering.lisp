(in-package #:nshell/test)

(describe "fish prompt opt-in"
  (it "reads settings exported by the running shell"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (repl-test-set-env "NSHELL_PROMPT_OK" "ok-face" t)
      (expect (search "ok-face" (capture-render-prompt :left-format "{status}"))
              :to-be-truthy)))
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
  (it "removes controls from status"
    (:tags '(:ui2-fish))
    (let ((text (format nil "a~Cb~Cc~Cd" #\Esc #\Newline (code-char 128))))
      (expect "abcd" :to-equal (nshell.presentation::%safe-prompt-status text))))
  (it "previews the configured status"
    (:tags '(:ui2-fish))
    (with-repl-test-state
      (with-prompt-format-environment '(("NSHELL_PROMPT_OK" . "ok-face"))
        (let ((nshell.presentation::*last-exit-code* 0))
          (expect (search "ok-face" (nshell.presentation::preview-prompt-format "{status}"))
                  :to-be-truthy))))))

(describe "prompt-rendering-tests"
  (it "s5 review marks an active Nix environment"
    (with-repl-test-state
      (repl-test-set-env "IN_NIX_SHELL" "impure" t)
      (expect (search "[nix]" (capture-render-prompt :terminal-width 200))
              :to-be-truthy)
      (repl-test-set-env "IN_NIX_SHELL" "" t)
      (expect (search "[nix]" (capture-render-prompt :terminal-width 200))
              :to-be-falsy)))
  ;; Retained: this checks the concrete rendered output at the terminal alignment boundary.
  (it "render-prompt-truncates-right-prompt-to-current-terminal-width"
    "The presentation prompt uses the supplied terminal width for right prompt alignment."
    (let* ((nshell.domain.prompting:*prompt-time-resolver* (lambda () "abcdef"))
           (terminal-width (+ (current-left-prompt-width) 2 4))
           (output (capture-render-prompt :terminal-width terminal-width)))
      (expect (search "abcd" output) :to-be-truthy)
      (expect (search "abcdef" output) :to-be-falsy)))

  ;; Retained: the terminal protocol requires these exact save and restore sequences.
  (it "render-prompt-restores-cursor-after-right-prompt"
    "Right prompt rendering should leave the cursor after the left prompt for input text."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 10))))
      (expect (search (format nil "~C7" #\Esc) output) :to-be-truthy)
      (expect (search (format nil "~C8" #\Esc) output) :to-be-truthy)))

  ;; Retained: this checks the time text emitted by the presentation layer.
  (it "render-prompt-renders-time-in-right-prompt"
    "The presentation layer should surface the right-prompt time segment."
    (let ((nshell.domain.prompting:*prompt-time-resolver*
            (lambda ()
              "12:34")))
      (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 12))))
        (expect (search "12:34" output) :to-be-truthy))))

  ;; Retained: this checks absence of a concrete duration in rendered output.
  (it "render-prompt-hides-a-sub-second-duration-in-the-right-prompt"
    "A duration under one second is not surfaced in the right prompt."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 20)
                                         :duration-ms 123)))
      (expect (search "123ms" output) :to-be-falsy)))

  ;; Retained: this checks the formatted duration emitted by the presentation layer.
  (it "render-prompt-renders-duration-in-right-prompt"
    "The presentation layer should surface the last-command duration segment from one second up."
    (let ((output (capture-render-prompt :terminal-width (+ (current-left-prompt-width) 20)
                                         :duration-ms 1234)))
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
  (it "render-prompt-shows-a-git-dirty-branch-on-the-left-prompt"
    "A dirty branch renders on the left prompt with a trailing asterisk, not on the right."
    (let ((output (capture-render-prompt :terminal-width 80 :branch "main" :dirty t)))
      (expect (search "main*" output) :to-be-truthy)))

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
  (it "render-prompt-shows-the-current-ai-sidecar-status"
    (let ((nshell.feature.assistant:*assistant-boundaries*
            (nshell.feature.assistant:make-assistant-boundary-context
             (nshell.feature.assistant:make-assistant-model-boundary
              :status-fn (lambda () (list :state :ready :version "1.0"))))))
      (let ((output (capture-render-prompt :terminal-width 200)))
        (expect (search "AI 準備完了" output) :to-be-truthy))))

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
  (it "render-prompt-shows-the-ai-usage-segment-after-a-turn"
    "The AI segment appears in the right prompt once ASSISTANT-USAGE-TURNS is positive."
    (unwind-protect
        (progn
          (setf (nshell.feature.assistant:assistant-usage-turns nshell.feature.assistant:*assistant-usage*) 1)
          (let ((output (capture-render-prompt :terminal-width 200)))
            (expect (search "AI " output) :to-be-truthy)))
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
  (it "display-cwd-shortens-fish-style-past-the-absolute-width-threshold"
    "A cwd wider than 40 columns is shortened even at a very wide terminal."
    (let ((wide (nshell.presentation::%display-cwd
                 "/srv/aaaaaaaaaa/bbbbbbbbbb/cccccccccc/dddddddddd/eeeeeeeeee/"
                 1000)))
      (expect "/s/a/b/c/d/eeeeeeeeee" :to-equal wide)))

  ;; Retained: these fixed outputs distinguish narrow and wide terminal thresholds.
  (it "display-cwd-shortens-fish-style-when-the-terminal-is-narrow"
    "A short cwd is still shortened when the terminal leaves fewer than 30 columns for input."
    (expect "/s/t/project"
            :to-equal (nshell.presentation::%display-cwd "/srv/take/project/" 40))
    (expect "/srv/take/project"
            :to-equal (nshell.presentation::%display-cwd "/srv/take/project/" 200)))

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
