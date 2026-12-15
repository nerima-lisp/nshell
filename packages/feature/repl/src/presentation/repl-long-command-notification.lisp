;;; Desktop notification when a long command finishes (ux/U8). The terminal
;;; is picked from the environment; unknown terminals get nothing.

(in-package #:nshell.presentation)

(defconstant +long-command-notify-threshold-ms+ 10000)

(defconstant +long-command-notify-text-limit+ 80)

(defconstant +long-command-title-interval-ms+ 5000)

(defun %notify-env-present-p (getenv &rest names)
  (some (lambda (name)
          (let ((value (funcall getenv name)))
            (and (stringp value) (plusp (length value)))))
        names))

(defun %notify-env-in-p (getenv name values)
  (let ((value (funcall getenv name)))
    (and (stringp value) (member value values :test #'string-equal))))

(defun long-command-notification-protocol (getenv)
  "Return :osc99, :osc9, :osc777 or NIL for the terminal GETENV describes.
TERM_PROGRAM is \"tmux\" under tmux, so the other variables come first."
  (cond
    ((%notify-env-present-p getenv "KITTY_WINDOW_ID") :osc99)
    ((or (%notify-env-in-p getenv "TERM_PROGRAM" '("iTerm.app" "WezTerm"))
         (%notify-env-in-p getenv "LC_TERMINAL" '("iTerm2"))
         (%notify-env-present-p getenv "WEZTERM_EXECUTABLE"))
     :osc9)
    ((or (%notify-env-in-p getenv "TERM_PROGRAM" '("ghostty"))
         (%notify-env-present-p getenv "GHOSTTY_RESOURCES_DIR" "VTE_VERSION")
         (let ((term (funcall getenv "TERM")))
           (and (stringp term) (>= (length term) 4)
                (string= "foot" term :end2 4))))
     :osc777)))

(defun %notify-clean-text (text)
  "Replace control characters and the OSC field separator, and shorten TEXT."
  (let ((clean (map 'string
                    (lambda (character)
                      (let ((code (char-code character)))
                        (cond ((or (<= code #x1f) (<= #x7f code #x9f)) #\Space)
                              ((char= character #\;) #\,)
                              (t character))))
                    text)))
    (if (> (length clean) +long-command-notify-text-limit+)
        (concatenate 'string
                     (subseq clean 0 (1- +long-command-notify-text-limit+))
                     "…")
        clean)))

(defun %notify-duration-text (duration-ms)
  (let ((seconds (floor duration-ms 1000)))
    (if (< seconds 60)
        (format nil "~ds" seconds)
        (format nil "~dm~2,'0ds" (floor seconds 60) (mod seconds 60)))))

(defun %notify-wrap-for-tmux (sequence)
  (with-output-to-string (output)
    (write-string (format nil "~CPtmux;" #\Esc) output)
    (loop for character across sequence
          do (when (char= character #\Esc) (write-char #\Esc output))
             (write-char character output))
    (format output "~C\\" #\Esc)))

(defun long-command-notification-sequence
    (getenv command exit-code duration-ms &optional (focus :unknown))
  "Return the terminal escape sequence that announces the end of COMMAND, or
NIL when it ran under the threshold, the terminal has no known protocol, or
FOCUS is :focused.  :unfocused and :unknown both notify, so a terminal that
sends no focus reports is not silenced.
GETENV maps an environment variable name to its value or NIL."
  (let ((protocol (and (integerp duration-ms)
                       (>= duration-ms +long-command-notify-threshold-ms+)
                       (not (eq focus :focused))
                       (long-command-notification-protocol getenv))))
    (when protocol
      (let* ((title (if (eql exit-code 0)
                        "nshell: done"
                        (format nil "nshell: failed (exit ~a)" exit-code)))
             (body (format nil "~a (~a)" (%notify-clean-text command)
                           (%notify-duration-text duration-ms)))
             (bel (code-char 7))
             (sequence
               (ecase protocol
                 (:osc777 (format nil "~C]777;notify;~a;~a~C"
                                  #\Esc title body bel))
                 (:osc9 (format nil "~C]9;~a - ~a~C" #\Esc title body bel))
                 (:osc99 (format nil "~C]99;i=1:d=0:p=title;~a~C\\~C]99;i=1:d=1:p=body;~a~C\\"
                                 #\Esc title #\Esc #\Esc body #\Esc)))))
        (if (%notify-env-present-p getenv "TMUX")
            (%notify-wrap-for-tmux sequence)
            sequence)))))

(defun emit-long-command-notification (command exit-code duration-ms)
  "Write the notification for a finished command to the terminal when due."
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (let ((sequence (long-command-notification-sequence
                     (lambda (name)
                       (nshell.domain.environment:env-get (ensure-environment)
                                                          name))
                     command exit-code duration-ms
                     nshell.infrastructure.terminal:*terminal-focus-state*)))
      (when sequence
        (write-string sequence *standard-output*)
        (finish-output *standard-output*)))))

(defun long-command-title-progress (cwd command elapsed-ms)
  "Return the window title for COMMAND still running after ELAPSED-MS."
  (format nil "nshell: ~a | ~a (~a)" cwd (%notify-clean-text command)
          (%notify-duration-text elapsed-ms)))

(defun %emit-window-title (title)
  (%emit-terminal-integration-sequence :title title))

(defun call-with-long-command-title-progress
    (function cwd command &key (enabled (nshell.infrastructure.terminal:terminal-control-sequences-supported-p))
                            (emit #'%emit-window-title)
                            (threshold-ms +long-command-notify-threshold-ms+)
                            (interval-ms +long-command-title-interval-ms+))
  "Call FUNCTION. While it runs past THRESHOLD-MS, a helper thread rewrites the
window title every INTERVAL-MS with the elapsed time; when FUNCTION returns,
the title goes back to the idle form if progress was shown. EMIT receives each
title."
  (if (not enabled)
      (funcall function)
      (let* ((stream *standard-output*)
             (start (get-internal-real-time))
             (stop nil)
             (shown nil)
             (thread
               (sb-thread:make-thread
                (lambda ()
                  (ignore-errors
                   (let ((*standard-output* stream)
                         (due threshold-ms))
                     (loop until stop
                           do (let ((elapsed (floor (* 1000 (- (get-internal-real-time) start))
                                                    internal-time-units-per-second)))
                                (if (>= elapsed due)
                                    (progn
                                      (funcall emit (long-command-title-progress
                                                     cwd command elapsed))
                                      (setf shown t)
                                      (incf due interval-ms))
                                    (sleep 0.02)))))))
                :name "nshell title progress")))
        (unwind-protect (funcall function)
          (setf stop t)
          (sb-thread:join-thread thread :default nil)
          (when shown
            (ignore-errors
             (funcall emit (format nil "nshell: ~a" cwd))))))))
