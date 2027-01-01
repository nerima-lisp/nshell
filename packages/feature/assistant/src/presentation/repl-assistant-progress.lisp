;;; Assistant waiting-state presentation
(in-package #:nshell.presentation)

;; The measured structured-output median is about 31 seconds. Five seconds is
;; too early to ask users to abandon a request that is still within its normal
;; waiting window, so the choice appears at roughly half that observed median.
(defconstant +assistant-progress-choice-threshold-ms+ 15000)

(defun %assistant-progress-elapsed-ms (started-at current-time)
  (max 0
       (round (* 1000
                 (/ (- current-time started-at)
                    internal-time-units-per-second)))))

(defun assistant-progress-lines (started-at &key current-time)
  (let* ((now (if (null current-time)
                  (boundary-monotonic)
                  current-time))
         (elapsed-ms (%assistant-progress-elapsed-ms started-at now))
         (elapsed-seconds (floor elapsed-ms 1000)))
    (list
     (if (eq *assistant-request-kind* :why)
         "原因を確認中… · Ctrl-C 中断"
         (format nil "~a · AI usage: ~a"
                 (if (>= elapsed-ms +assistant-progress-choice-threshold-ms+)
                     (format nil
                             "thinking… ~Ds · ⌃C cancel · まだ待つ / 諦める"
                             elapsed-seconds)
                     (format nil "thinking… ~Ds · ⌃C cancel" elapsed-seconds))
                 (nshell.feature.assistant:assistant-usage-short-text))))))

(defun render-assistant-progress-panel
    (started-at &key current-time (terminal-width (terminal-width))
                  (notice (nshell.feature.assistant:assistant-provider-notice)))
  "Render the waiting panel.  NOTICE, the provider's destination line, shows
until the provider has finished one turn in this session."
  (render-transient-panel
   (append (when notice (list notice))
           (assistant-progress-lines started-at :current-time current-time))
   :terminal-width terminal-width))
