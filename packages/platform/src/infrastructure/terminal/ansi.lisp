(in-package #:nshell.infrastructure.terminal)

;;; Keep terminal control codes in cl-tty-kit while preserving nshell's
;;; stream-writing API. The macro covers the uniform forwarding functions;
;;; TTY-KIT-CALL remains explicit because its arguments are not name-derived.
(defmacro %define-ansi-forwarder (name (&rest args) tty-kit-call &key with-stream)
  (if with-stream
      `(defun ,name (,@args &optional (stream *standard-output*))
         (write-string ,tty-kit-call stream))
      `(defun ,name (,@args)
         (write-string ,tty-kit-call))))

(%define-ansi-forwarder ansi-clear-screen () (cl-tty-kit:ansi-clear-screen 2))
(%define-ansi-forwarder ansi-clear-line () (cl-tty-kit:ansi-clear-line 2))
(%define-ansi-forwarder ansi-move-cursor (row col) (cl-tty-kit:ansi-move-cursor row col))
(%define-ansi-forwarder ansi-save-cursor () (cl-tty-kit:ansi-save-cursor) :with-stream t)
(%define-ansi-forwarder ansi-restore-cursor () (cl-tty-kit:ansi-restore-cursor) :with-stream t)
(%define-ansi-forwarder ansi-hide-cursor () (cl-tty-kit:ansi-hide-cursor) :with-stream t)
(%define-ansi-forwarder ansi-show-cursor () (cl-tty-kit:ansi-show-cursor) :with-stream t)
(defun ansi-enable-bracketed-paste (&optional (stream *standard-output*))
  (when (terminal-control-sequences-supported-p)
    (write-string (cl-tty-kit:ansi-enable-bracketed-paste) stream)))
(defun ansi-disable-bracketed-paste (&optional (stream *standard-output*))
  (when (terminal-control-sequences-supported-p)
    (write-string (cl-tty-kit:ansi-disable-bracketed-paste) stream)))
(defvar *terminal-focus-state* :unknown
  "The last focus report read from the terminal: :focused, :unfocused, or
:unknown when none has arrived or reports were switched off since.")
(defun ansi-enable-focus-reporting (&optional (stream *standard-output*))
  "Ask the terminal to send ESC [ I and ESC [ O when it gains or loses focus.
The state stays :unknown until the first report arrives."
  (setf *terminal-focus-state* :unknown)
  (when (terminal-control-sequences-supported-p)
    (format stream "~c[?1004h" #\Esc)))
(defun ansi-disable-focus-reporting (&optional (stream *standard-output*))
  "Stop focus reports.  Focus changes are no longer seen, so the state is
:unknown from here on."
  (setf *terminal-focus-state* :unknown)
  (when (terminal-control-sequences-supported-p)
    (format stream "~c[?1004l" #\Esc)))
(defun ansi-disable-sgr-mouse (&optional (stream *standard-output*))
  "Reset mouse reporting modes that a child process may have left enabled."
  (when (terminal-control-sequences-supported-p)
    (format stream "~c[?1006l~c[?1000l" #\Esc #\Esc)))
(%define-ansi-forwarder ansi-enable-alternate-screen () (cl-tty-kit:ansi-enter-alternate-screen) :with-stream t)
(%define-ansi-forwarder ansi-disable-alternate-screen () (cl-tty-kit:ansi-exit-alternate-screen) :with-stream t)

(defun ansi-request-cursor-position (&optional (stream *standard-output*))
  (write-string (cl-tty-kit:ansi-request-cursor-position) stream))

(defparameter +base64-alphabet+
  "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/")

(defun %base64-encode-octets (octets)
  (with-output-to-string (output)
    (loop for index from 0 below (length octets) by 3
          for remaining = (- (length octets) index)
          for first = (aref octets index)
          for second = (if (> remaining 1)
                           (aref octets (1+ index))
                           0)
          for third = (if (> remaining 2)
                          (aref octets (+ index 2))
                          0)
          for triple = (logior (ash first 16)
                               (ash second 8)
                               third)
          do (write-char (char +base64-alphabet+ (ldb (byte 6 18) triple))
                         output)
             (write-char (char +base64-alphabet+ (ldb (byte 6 12) triple))
                         output)
             (write-char (if (> remaining 1)
                             (char +base64-alphabet+ (ldb (byte 6 6) triple))
                             #\=)
                        output)
             (write-char (if (> remaining 2)
                             (char +base64-alphabet+ (ldb (byte 6 0) triple))
                             #\=)
                        output))))

(defun ansi-copy-to-clipboard (text &optional (stream *standard-output*))
  (write-char #\Esc stream)
  (write-string "]52;c;" stream)
  (write-string (%base64-encode-octets (nshell.util:utf-8-octets text)) stream)
  (write-char #\Bell stream))

(defparameter +host-clipboard-commands+
  '(("pbcopy")
    ("wl-copy")
    ("xclip" "-selection" "clipboard")
    ("xsel" "--clipboard" "--input")
    ("clip.exe")))

(defun %write-host-clipboard (text)
  (let ((environment (nshell.infrastructure.acl:current-environment-entries)))
    (loop for command in +host-clipboard-commands+
      for program = (ignore-errors
                      (nshell.infrastructure.acl::%resolve-external-command
                       (first command) environment))
      thereis (and program
                   (handler-case
                       (let ((input (make-string-input-stream text))
                             (process nil)
                             (input-transferred-p nil))
                         (unwind-protect
                             (multiple-value-bind (spawned transferred-p)
                                 (nshell.infrastructure.acl::%spawn-external-command
                                  program (rest command) environment
                                  :input input :output nil :error nil
                                  :process-group :new :input-source-owned-p t)
                               (setf process spawned
                                     input-transferred-p transferred-p)
                               (nshell.infrastructure.acl:%wait-process-with-copiers
                                process nil 2d0
                                (lambda ()
                                  (zerop
                                   (nshell.infrastructure.acl:process-exit-status-code
                                    process)))
                                (lambda () nil)))
                           (when process
                             (nshell.infrastructure.acl:process-close process))
                           (unless input-transferred-p
                             (ignore-errors (close input)))))
                     (error () nil))))))

(defparameter +host-paste-commands+
  '(("pbpaste")
    ("wl-paste" "--no-newline")
    ("xclip" "-selection" "clipboard" "-o")
    ("xsel" "--clipboard" "--output")))

(defvar *host-clipboard-timeout* 2
  "Seconds a host paste command may run before the clipboard counts as empty.")

(defun %read-host-clipboard ()
  "Run the first available host paste command and return its output, or NIL.
The clipboard is never read through the terminal (no OSC 52 query).  A command
that runs longer than *HOST-CLIPBOARD-TIMEOUT* is killed and yields NIL."
  (let ((environment (nshell.infrastructure.acl:current-environment-entries))
        (nshell.infrastructure.acl:*external-command-timeout*
          *host-clipboard-timeout*)
        (*error-output* (make-broadcast-stream)))
    (loop for command in +host-paste-commands+
          for program = (ignore-errors
                         (nshell.infrastructure.acl::%resolve-external-command
                          (first command) environment))
          thereis (and program
                       (multiple-value-bind (output status)
                           (nshell.infrastructure.acl:run-external-capture
                            program (rest command) :max-output-chars 65536)
                         (and (eql status 0) (plusp (length output)) output))))))

(defvar *clipboard-host-reader* #'%read-host-clipboard)

(defun read-host-clipboard ()
  (and *clipboard-host-reader* (funcall *clipboard-host-reader*)))

(defvar *clipboard-host-writer* #'%write-host-clipboard)

(defun copy-to-clipboard (text &optional (stream *standard-output*))
  (if (and *clipboard-host-writer*
           (funcall *clipboard-host-writer* text))
      :host
      (progn
        (ansi-copy-to-clipboard text stream)
        :osc52)))

;;; Cursor motion and SGR styling belong to this terminal boundary.
(%define-ansi-forwarder ansi-cursor-up (count) (cl-tty-kit:ansi-cursor-up count) :with-stream t)
(%define-ansi-forwarder ansi-cursor-down (count) (cl-tty-kit:ansi-cursor-down count) :with-stream t)
(%define-ansi-forwarder ansi-cursor-forward (count) (cl-tty-kit:ansi-cursor-forward count) :with-stream t)
(%define-ansi-forwarder ansi-cursor-back (count) (cl-tty-kit:ansi-cursor-back count) :with-stream t)
(%define-ansi-forwarder ansi-cursor-column (column) (cl-tty-kit:ansi-cursor-column column) :with-stream t)
(%define-ansi-forwarder ansi-dim () (cl-tty-kit:ansi-dim) :with-stream t)
(%define-ansi-forwarder ansi-reverse () (cl-tty-kit:ansi-reverse) :with-stream t)
(%define-ansi-forwarder ansi-reset-style () (cl-tty-kit:ansi-reset-style) :with-stream t)

(defun ansi-color-code (color)
  (let ((map '(("00FF00" . 2) ("00AFFF" . 4) ("FF0000" . 1) ("FFFF00" . 3)
               ("FFA500" . 3) ("555555" . 8) ("737373" . 8) ("FFFFFF" . 7))))
    (or (cdr (assoc color map :test #'string=)) 7)))

;;; Color depth. Detected once from the process environment and cached; tests
;;; and session start rebind or reset it.
(defvar *terminal-color-depth* nil
  "NIL until detected, then :TRUECOLOR, :256, :16, or :NONE.")

(defun %environment-string (name)
  (let ((value (host-kit:getenv name)))
    (and value (plusp (length value)) value)))

(defun %detect-terminal-color-depth ()
  (let ((colorterm (%environment-string "COLORTERM"))
        (term (%environment-string "TERM")))
    (cond
      ((%environment-string "NO_COLOR") :none)
      ((and term (string-equal term "dumb")) :none)
      ((and colorterm
            (member colorterm '("truecolor" "24bit") :test #'string-equal))
       :truecolor)
      ((and term (search "direct" term)) :truecolor)
      ((and term (search "256color" term)) :256)
      (t :16))))

(defun reset-terminal-color-depth ()
  (setf *terminal-color-depth* nil))

(defun terminal-color-depth ()
  (or *terminal-color-depth*
      (setf *terminal-color-depth* (%detect-terminal-color-depth))))

(defun %named-color-sgr (index foreground-p)
  ;; 0-7 are the classic 30-37/40-47 codes; 8-15 the bright 90-97/100-107 ones.
  (if (< index 8)
      (+ (if foreground-p 30 40) index)
      (+ (if foreground-p 82 92) index)))

(defun %rgb-to-basic-16 (r g b)
  ;; Nearest-distance mapping sends every pastel to white or gray, so pick the
  ;; palette slot by hue and reserve the grays for low-saturation colors.
  (multiple-value-bind (hue saturation value) (cl-tty-kit:rgb-to-hsv r g b)
    (if (< saturation 30)
        (cond ((< value 25) 0)
              ((< value 60) 8)
              ((< value 90) 7)
              (t 15))
        (let ((base (cond ((or (< hue 30) (>= hue 330)) 1)
                          ((< hue 75) 3)
                          ((< hue 165) 2)
                          ((< hue 195) 6)
                          ((< hue 255) 4)
                          (t 5))))
          (if (>= value 60) (+ base 8) base)))))

(defun %color-sgr-codes (color foreground-p depth)
  (when (and color (not (eq depth :none)))
    (ecase (first color)
      (:named (list (%named-color-sgr (second color) foreground-p)))
      (:rgb
       (destructuring-bind (r g b) (rest color)
         (ecase depth
           (:truecolor (list (if foreground-p 38 48) 2 r g b))
           (:256 (list (if foreground-p 38 48) 5 (cl-tty-kit:rgb-to-256 r g b)))
           (:16 (list (%named-color-sgr (%rgb-to-basic-16 r g b) foreground-p)))))))))

(defun ansi-set-vi-mode-cursor-shape (shape &optional (stream *standard-output*))
  "Emit the DECSCUSR sequence for SHAPE: a steady bar for :INSERT, a steady
underline for :REPLACE and a steady block for anything else. Callers gate this
on vi mode being enabled and the terminal being interactive; this function
always emits."
  (write-string
   (cl-tty-kit:ansi-set-cursor-style
    (case shape
      (:insert :steady-bar)
      (:replace :steady-underline)
      (t :steady-block)))
   stream))

(defun ansi-style-sequence (&key foreground background bold dim italic
                              underline reverse (depth (terminal-color-depth)))
  "Return the SGR sequence for the given attributes, or \"\" when nothing is
set. FOREGROUND and BACKGROUND are NIL, (:RGB R G B), or (:NAMED INDEX); RGB
values are downsampled to DEPTH, and a DEPTH of :NONE drops colors while
keeping the modifiers."
  (let ((codes (append (when bold '(1))
                       (when dim '(2))
                       (when italic '(3))
                       (when underline '(4))
                       (when reverse '(7))
                       (%color-sgr-codes foreground t depth)
                       (%color-sgr-codes background nil depth))))
    (if codes
        (apply #'cl-tty-kit:ansi-sgr codes)
        "")))
