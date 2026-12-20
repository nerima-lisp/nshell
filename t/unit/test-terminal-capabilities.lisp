(in-package #:nshell/test)

(defun capabilities-for (&rest pairs)
  "Capabilities of a terminal whose only environment variables are PAIRS."
  (nshell.infrastructure.terminal:detect-terminal-capabilities
   (lambda (name) (getf pairs (intern name :keyword) nil))))

(defun query-allowed-for (&rest args &key env &allow-other-keys)
  (apply #'nshell.infrastructure.terminal:terminal-query-allowed-p
         :getter (lambda (name) (getf env (intern name :keyword) nil))
         (loop for (key value) on args by #'cddr
               unless (eq key :env) append (list key value))))

(describe "terminal capabilities"
  (it "reads the color depth from COLORTERM, TERM and NO_COLOR"
    (flet ((depth (&rest pairs)
             (nshell.infrastructure.terminal:terminal-capabilities-color-depth
              (apply #'capabilities-for pairs))))
      (expect :truecolor :to-be (depth :colorterm "truecolor" :term "xterm"))
      (expect :truecolor :to-be (depth :colorterm "24bit"))
      (expect :256 :to-be (depth :term "xterm-256color"))
      (expect :16 :to-be (depth :term "xterm"))
      (expect :none :to-be (depth :term "dumb"))
      (expect :none :to-be (depth :colorterm "truecolor" :no_color "1"))))

  (it "leaves features that need a terminal reply unknown on a plain terminal"
    (let ((capabilities (capabilities-for :term "xterm-256color")))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:terminal-capabilities-hyperlinks
               capabilities))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:terminal-capabilities-sync-output
               capabilities))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:terminal-capabilities-images
               capabilities))))

  (it "takes the fallback form for every unknown feature"
    (let ((capabilities (capabilities-for :term "xterm-256color")))
      (flet ((form (feature)
               (nshell.infrastructure.terminal:terminal-feature-form
                capabilities feature)))
        (expect :256 :to-be (form :color))
        (expect :underline :to-be (form :hyperlink))
        (expect :diff-only :to-be (form :sync-output))
        (expect :blocks :to-be (form :image))
        (expect :osc-133 :to-be (form :block-boundary))
        (expect :unicode :to-be (form :symbols)))))

  (it "picks the richer form when the environment names the terminal"
    (let ((capabilities (capabilities-for :term "xterm-kitty" :kitty_window_id "1")))
      (flet ((form (feature)
               (nshell.infrastructure.terminal:terminal-feature-form
                capabilities feature)))
        (expect :osc-8 :to-be (form :hyperlink))
        (expect :dec-2026 :to-be (form :sync-output))
        (expect :kitty :to-be (form :image))))
    (expect :iterm2 :to-be
            (nshell.infrastructure.terminal:terminal-feature-form
             (capabilities-for :term_program "iTerm.app") :image)))

  (it "marks TERM=dumb"
    (expect t :to-be (nshell.infrastructure.terminal:terminal-capabilities-dumb-p
                      (capabilities-for :term "dumb")))
    (expect nil :to-be (nshell.infrastructure.terminal:terminal-capabilities-dumb-p
                        (capabilities-for :term "xterm"))))

  (it "asks the terminal a question only on an interactive non-dumb non-json session"
    (expect t :to-be (query-allowed-for :env '(:term "xterm-256color")))
    (expect nil :to-be (query-allowed-for :env '(:term "dumb")))
    (expect nil :to-be (query-allowed-for :env '(:term "xterm") :json-p t))
    (expect nil :to-be (query-allowed-for :env '(:term "xterm") :interactive-p nil))))

(describe "terminal capability boundaries"
  (it "does not enable terminal protocols for dumb terminals"
    (let ((capabilities (capabilities-for :term "dumb" :kitty_window_id "1")))
      (dolist (case (list (list :hyperlink :underline)
                          (list :sync-output :diff-only)
                          (list :image :blocks)))
        (expect (second case) :to-be
                (nshell.infrastructure.terminal:terminal-feature-form
                 capabilities (first case))))))
  (it "does not send images through a terminal multiplexer"
    (let ((capabilities (capabilities-for :term "xterm-kitty"
                                          :kitty_window_id "1" :tmux "present")))
      (expect :blocks :to-be
              (nshell.infrastructure.terminal:terminal-feature-form
               capabilities :image)))))
