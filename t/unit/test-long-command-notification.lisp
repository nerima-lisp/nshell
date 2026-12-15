(in-package #:nshell/test)

(defun notify-env (&rest bindings)
  (lambda (name) (getf bindings (intern name :keyword))))

(defun notify-sequence (env &key (command "make all") (exit-code 0)
                              (duration-ms 12000) (focus :unknown))
  (nshell.presentation::long-command-notification-sequence
   env command exit-code duration-ms focus))

(defun esc (&rest parts)
  (apply #'concatenate 'string
         (mapcar (lambda (part)
                   (if (characterp part) (string part) part))
                 parts)))

(describe "long-command-notification"
  (it "stays quiet below the 10 second threshold"
    (expect (notify-sequence (notify-env :TERM_PROGRAM "ghostty")
                             :duration-ms 9999)
            :to-equal nil)
    (expect (notify-sequence (notify-env :TERM_PROGRAM "ghostty")
                             :duration-ms 10000)
            :not :to-equal nil))

  (it "notifies only when the terminal is not known to be in front"
    (let ((env (notify-env :TERM_PROGRAM "ghostty")))
      (expect (notify-sequence env :focus :focused) :to-equal nil)
      (expect (notify-sequence env :focus :unfocused) :not :to-equal nil)
      (expect (notify-sequence env :focus :unknown) :not :to-equal nil)))

  (it "uses OSC 777 for ghostty, VTE and foot"
    (let ((expected (esc #\Esc "]777;notify;nshell: done;make all (12s)"
                         (code-char 7))))
      (expect (notify-sequence (notify-env :TERM_PROGRAM "ghostty"))
              :to-equal expected)
      (expect (notify-sequence (notify-env :VTE_VERSION "7600"))
              :to-equal expected)
      (expect (notify-sequence (notify-env :TERM "foot"))
              :to-equal expected)))

  (it "uses OSC 9 for iTerm2 and WezTerm"
    (let ((expected (esc #\Esc "]9;nshell: done - make all (12s)"
                         (code-char 7))))
      (expect (notify-sequence (notify-env :TERM_PROGRAM "iTerm.app"))
              :to-equal expected)
      (expect (notify-sequence (notify-env :TERM_PROGRAM "WezTerm"))
              :to-equal expected)
      (expect (notify-sequence (notify-env :LC_TERMINAL "iTerm2"))
              :to-equal expected)))

  (it "uses OSC 99 for kitty"
    (expect (notify-sequence (notify-env :KITTY_WINDOW_ID "1"))
            :to-equal
            (esc #\Esc "]99;i=1:d=0:p=title;nshell: done" #\Esc "\\"
                 #\Esc "]99;i=1:d=1:p=body;make all (12s)" #\Esc "\\")))

  (it "stays quiet for terminals without a known protocol"
    (expect (notify-sequence (notify-env :TERM_PROGRAM "Apple_Terminal"))
            :to-equal nil)
    (expect (notify-sequence (notify-env)) :to-equal nil))

  (it "reports the exit status of a failed command"
    (expect (notify-sequence (notify-env :TERM_PROGRAM "ghostty")
                             :exit-code 2)
            :to-equal
            (esc #\Esc "]777;notify;nshell: failed (exit 2);make all (12s)"
                 (code-char 7))))

  (it "wraps the sequence for tmux passthrough, doubling each ESC"
    (expect (notify-sequence (notify-env :TERM_PROGRAM "ghostty" :TMUX "/s,1,0"))
            :to-equal
            (esc #\Esc "Ptmux;" #\Esc #\Esc
                 "]777;notify;nshell: done;make all (12s)" (code-char 7)
                 #\Esc "\\")))

  (it "finds the real terminal under tmux through the other variables"
    (expect (notify-sequence (notify-env :TERM_PROGRAM "tmux" :TMUX "x"
                                         :KITTY_WINDOW_ID "3"))
            :not :to-equal nil))

  (it "removes control characters and separators from the text"
    (let ((sequence (notify-sequence (notify-env :TERM_PROGRAM "ghostty")
                                     :command (format nil "echo a;b~Cc"
                                                      (code-char 27)))))
      (expect (count #\Esc sequence) :to-equal 1)
      (expect (count #\; sequence) :to-equal 3)))

  (it "shortens a long command"
    (let ((sequence (notify-sequence (notify-env :TERM_PROGRAM "ghostty")
                                     :command (make-string 300
                                                           :initial-element #\x))))
      (expect (< (length sequence) 200) :to-be-truthy))))

(defun title-progress-run (seconds &key (enabled t))
  "Run a function that sleeps SECONDS under a 60 ms threshold and a 40 ms
interval. Return (RESULT TITLES) where TITLES are the emitted titles in order."
  (let* ((titles '())
         (lock (sb-thread:make-mutex))
         (result (nshell.presentation::call-with-long-command-title-progress
                  (lambda () (sleep seconds) :done)
                  "/work" "make all"
                  :enabled enabled
                  :threshold-ms 60
                  :interval-ms 40
                  :emit (lambda (title)
                          (sb-thread:with-mutex (lock) (push title titles))))))
    (list result (reverse titles))))

(describe "long-command title progress"
  (it "formats the elapsed time into the running title"
    (expect (nshell.presentation::long-command-title-progress
             "/work" "make all" 12000)
            :to-equal "nshell: /work | make all (12s)")
    (expect (nshell.presentation::long-command-title-progress
             "/work" "make all" 75000)
            :to-equal "nshell: /work | make all (1m15s)"))

  (it "shows no progress for a command that finishes before the threshold"
    (destructuring-bind (result titles) (title-progress-run 0.01)
      (expect result :to-equal :done)
      (expect titles :to-equal nil)))

  (it "updates the title while running and restores it afterwards"
    (destructuring-bind (result titles) (title-progress-run 0.4)
      (expect result :to-equal :done)
      (expect (>= (length titles) 3) :to-be-truthy)
      (expect (search "nshell: /work | make all (" (first titles))
              :to-equal 0)
      (expect (car (last titles)) :to-equal "nshell: /work")))

  (it "does nothing when disabled"
    (destructuring-bind (result titles) (title-progress-run 0.2 :enabled nil)
      (expect result :to-equal :done)
      (expect titles :to-equal nil))))
