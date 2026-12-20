(in-package #:nshell.infrastructure.terminal)

;;; Terminal capabilities.  Startup reads the environment only.  A feature whose
;;; support needs a terminal reply (OSC 8, DEC 2026, images) stays :UNKNOWN
;;; until a caller that needs it, or the doctor, asks the terminal, and the
;;; question is allowed only where TERMINAL-QUERY-ALLOWED-P says so.

(defstruct (terminal-capabilities (:constructor %make-terminal-capabilities))
  (dumb-p nil)
  (color-depth :16)
  (hyperlinks :unknown)
  (sync-output :unknown)
  (images :unknown))

(defun %capability-env (getter name)
  (let ((value (funcall getter name)))
    (and value (plusp (length value)) value)))

(defun %capability-env-member-p (getter name values)
  (let ((value (%capability-env getter name)))
    (and value (member value values :test #'string-equal) t)))

(defun %capability-term-p (getter fragment)
  (let ((term (%capability-env getter "TERM")))
    (and term (search fragment term) t)))

(defun %color-depth-from-environment (getter)
  (let ((colorterm (%capability-env getter "COLORTERM"))
        (term (%capability-env getter "TERM")))
    (cond
      ((%capability-env getter "NO_COLOR") :none)
      ((and term (string-equal term "dumb")) :none)
      ((and colorterm
            (member colorterm '("truecolor" "24bit") :test #'string-equal))
       :truecolor)
      ((and term (search "direct" term)) :truecolor)
      ((and term (search "256color" term)) :256)
      (t :16))))

(defun %kitty-protocol-terminal-p (getter)
  (or (%capability-env getter "KITTY_WINDOW_ID")
      (%capability-term-p getter "kitty")))

(defun %hyperlinks-from-environment (getter)
  (if (or (%kitty-protocol-terminal-p getter)
          (%capability-env getter "WT_SESSION")
          (%capability-env getter "VTE_VERSION")
          (%capability-env-member-p
           getter "TERM_PROGRAM" '("iTerm.app" "WezTerm" "vscode" "ghostty")))
      :osc8
      :unknown))

(defun %images-from-environment (getter)
  (cond
    ((or (%capability-env getter "TMUX")
         (%capability-env getter "STY")
         (%capability-term-p getter "tmux")
         (%capability-term-p getter "screen"))
     :unknown)
    ((%kitty-protocol-terminal-p getter) :kitty)
    ((%capability-env-member-p getter "TERM_PROGRAM" (quote ("iTerm.app" "WezTerm")))
     :iterm2)
    (t :unknown)))

(defun %sync-output-from-environment (getter)
  (if (or (%kitty-protocol-terminal-p getter)
          (%capability-env-member-p getter "TERM_PROGRAM" '("WezTerm" "ghostty")))
      :dec-2026
      :unknown))

(defun detect-terminal-capabilities (&optional (getter (function host-kit:getenv)))
  "Capabilities known from the environment variables returned by GETTER alone."
  (let ((dumb-p (%capability-env-member-p getter "TERM" (quote ("dumb")))))
    (%make-terminal-capabilities
     :dumb-p dumb-p
     :color-depth (%color-depth-from-environment getter)
     :hyperlinks (if dumb-p :unknown (%hyperlinks-from-environment getter))
     :sync-output (if dumb-p :unknown (%sync-output-from-environment getter))
     :images (if dumb-p :unknown (%images-from-environment getter)))))

(defun terminal-feature-form (capabilities feature)
  "The single form FEATURE takes on a terminal described by CAPABILITIES.
An :UNKNOWN capability takes the fallback form until the terminal is asked."
  (ecase feature
    (:color (terminal-capabilities-color-depth capabilities))
    (:block-boundary :osc-133)
    (:symbols :unicode)
    (:hyperlink (if (eq (terminal-capabilities-hyperlinks capabilities) :osc8)
                    :osc-8
                    :underline))
    (:sync-output (if (eq (terminal-capabilities-sync-output capabilities)
                          :dec-2026)
                      :dec-2026
                      :diff-only))
    (:image (let ((images (terminal-capabilities-images capabilities)))
              (if (member images '(:kitty :iterm2 :sixel))
                  images
                  :blocks)))))

(defun terminal-query-allowed-p (&key (getter #'host-kit:getenv) (interactive-p t)
                                      json-p)
  "True when the terminal may be asked a question (CPR, DECRQM, OSC replies).
Never for TERM=dumb, in --json mode, or when stdin and stdout are not a TTY."
  (and interactive-p
       (not json-p)
       (not (%capability-env-member-p getter "TERM" '("dumb")))))
