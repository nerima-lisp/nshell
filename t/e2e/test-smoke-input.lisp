(in-package #:nshell/test)

(describe "e2e-l04-prompt-scenario-tests"
  (it "executes L04 commands in order in a PTY"
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches real nshell under a PTY"
      (let ((program (%absolute-sbcl-executable)) (pty nil))
        (unless program (skip "requires an absolute SBCL runtime path"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn
                          program (%nshell-main-pty-arguments)
                          :environment (append '("NSHELL_PROMPT=SCENARIO_L04> "
                                                 "SCENARIO_VALUE_A=L04_FIRST"
                                                 "SCENARIO_VALUE_B=L04_SECOND")
                                               (%e2e-child-environment))
                          :rows 24 :cols 80))
               (let ((fd (nshell.infrastructure.acl:pty-process-master-fd pty))
                     (pid (nshell.infrastructure.acl:pty-process-pid pty)))
                 (%e2e-pty-await-ready fd pid)
                 (dolist (entry '(("echo \"$SCENARIO_VALUE_A\"" "L04_FIRST")
                                  ("echo \"$SCENARIO_VALUE_B\"" "L04_SECOND")))
                   (%e2e-pty-write-line fd (first entry))
                   (%e2e-pty-read-until fd (format nil "~a~C~C" (second entry) #\Return #\Newline)
                                        :process-id pid))
                 (%e2e-pty-write-line fd "exit")
                 (%assert-pty-child-exit pty)))
          (%terminate-pty-process pty))))))

(describe "e2e-tests"
  (it "e2e-seeded-completion-applies-hierarchical-subcommand-flag" (with-explicit-completion-cycle-bindings (with-seeded-completion-knowledge-base (kb)
      (let* ((candidates
               (nshell.domain.completion:complete kb "git status --p"))
             (texts (completion-texts candidates))
             (state (input-state
                     :buffer "git status --p"
                     :cursor-pos (length "git status --p")
                     :last-candidates texts)))
        (expect '("--porcelain") :to-equal texts)
        (multiple-value-bind (next-state output)
            (reduce-once state :tab)
          (is-input-state next-state
                          :buffer "git status --porcelain "
                          :cursor-pos (length "git status --porcelain "))
          (expect :complete :to-be output))))))

  (it "e2e-seeded-completion-applies-nested-subcommand-flag" (with-explicit-completion-cycle-bindings (with-seeded-completion-knowledge-base (kb)
      (let* ((candidates
               (nshell.domain.completion:complete kb "docker compose up --d"))
             (texts (completion-texts candidates))
             (state (input-state
                     :buffer "docker compose up --d"
                     :cursor-pos (length "docker compose up --d")
                     :last-candidates texts)))
        (expect '("--detach") :to-equal texts)
        (multiple-value-bind (next-state output)
            (reduce-once state :tab)
          (is-input-state next-state
                          :buffer "docker compose up --detach "
                          :cursor-pos (length "docker compose up --detach "))
          (expect :complete :to-be output))))))

  (it "e2e-abbreviation-expands-on-enter-before-execution"
    (with-repl-test-state
      (setf (gethash "say" nshell.presentation::*abbreviations*) "echo hello")
      (setf nshell.presentation::*input-state*
            (nshell.presentation::make-repl-input-state :buffer "say"))
      (multiple-value-bind (state output)
          (reduce-once nshell.presentation::*input-state* :enter)
        (setf nshell.presentation::*input-state* state)
        (is-input-state state :buffer "echo hello" :cursor-pos 10)
        (expect :execute :to-be output)
        (let ((rendered (capture-process-output-event output)))
          (expect (search "hello" rendered) :to-be-truthy)
          (expect 0 :to-equal nshell.presentation::*last-exit-code*)
          (expect "" :to-equal (nshell.presentation:input-state-buffer
                        nshell.presentation::*input-state*))))))

  (it "e2e-command-position-abbreviation-expands-only-at-command-position"
    (with-repl-test-state
      (setf (gethash "gco" nshell.presentation::*abbreviations*)
            (nshell.domain.abbreviation:make-abbreviation
             :expansion "echo command"
             :position :command))
      (setf nshell.presentation::*input-state*
            (nshell.presentation::make-repl-input-state :buffer "echo gco"))
      (multiple-value-bind (state output)
          (reduce-once nshell.presentation::*input-state* :enter)
        (is-input-state state :buffer "echo gco" :cursor-pos 8)
        (expect :execute :to-be output))
      (setf nshell.presentation::*input-state*
            (nshell.presentation::make-repl-input-state :buffer "gco"))
      (multiple-value-bind (state output)
          (reduce-once nshell.presentation::*input-state* :enter)
        (is-input-state state :buffer "echo command" :cursor-pos 12)
        (expect :execute :to-be output))))

  (it "e2e-meta-s-input-cycle"
    (let* ((events (read-key-events-from-string
                    (concatenate 'string "apt update" (esc-sequence "s"))))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "sudo apt update" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "sudo" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("apt" "update") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-ctrl-t-input-cycle"
    (let* ((events (read-key-events-from-string
                    (coerce (append (coerce "gti status" 'list)
                                    (make-list 8 :initial-element (code-char 2))
                                    (list (code-char 20)))
                            'string)))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "git status" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "git" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("status") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-alt-t-input-cycle"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be
              (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words"))
      (let* ((events (read-key-events-from-string
                      (concatenate 'string "echo world hello" (esc-sequence "t"))))
             (state (apply-key-events-to-input-state
                     (input-state)
                     events))
             (line (nshell.presentation:input-state-buffer state)))
        (expect "echo hello world" :to-equal line)
        (with-complete-command-line (result ast line)
          (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
          (expect '("hello" "world") :to-equal (nshell.domain.parsing:command-node-arg-values ast))))))

  (it "e2e-alt-u-input-cycle"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be
              (nshell.presentation::input-dispatch-set-binding "alt-u" "upcase-word"))
      (let* ((events (read-key-events-from-string
                      (concatenate 'string "echo hello" (esc-sequence "u"))))
             (state (apply-key-events-to-input-state
                     (input-state)
                     events))
             (line (nshell.presentation:input-state-buffer state)))
        (expect "echo HELLO" :to-equal line)
        (with-complete-command-line (result ast line)
          (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
          (expect '("HELLO") :to-equal (nshell.domain.parsing:command-node-arg-values ast))))))

  (it "e2e-bracketed-paste-normalizes-newlines-and-undos-once"
    (let* ((raw-paste (format nil "echo one~C~Cecho two~C"
                              #\Return #\Newline #\Return))
           (expected (format nil "echo one~%echo two~%"))
           (events (read-key-events-from-string
                    (concatenate 'string
                                 (esc-sequence "[200~")
                                 raw-paste
                                 (esc-sequence "[201~"))))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events)))
      (is-input-state state
                      :buffer expected
                      :cursor-pos (length expected))
      (multiple-value-bind (undone output)
          (reduce-once state :ctrl-underscore)
        (is-input-state undone :buffer "" :cursor-pos 0)
        (expect :suggest-update :to-be output))))

  (it "e2e-alt-t-preserves-quoted-word-cycle"
    (with-fresh-input-dispatch-bindings
      (expect :ok :to-be
              (nshell.presentation::input-dispatch-set-binding "alt-t" "transpose-words"))
      (let* ((events (read-key-events-from-string
                      (concatenate 'string
                                   "echo tail \"hello world\""
                                   (esc-sequence "t"))))
             (state (apply-key-events-to-input-state
                     (input-state)
                     events))
             (line (nshell.presentation:input-state-buffer state)))
        (expect "echo \"hello world\" tail" :to-equal line)
        (with-complete-command-line (result ast line)
          (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
          (expect '("hello world" "tail") :to-equal (nshell.domain.parsing:command-node-arg-values ast))))))

  (it "e2e-alt-d-preserves-quoted-word-cycle"
    (let* ((events (read-key-events-from-string (esc-sequence "d")))
           (state (apply-key-events-to-input-state
                   (input-state
                    :buffer "echo \"hello world\" tail"
                    :cursor-pos 4)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "echo tail" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("tail") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-ctrl-k-replaces-line-suffix"
    (let* ((events (read-key-events-from-string
                    (coerce (append (coerce "echo hello world" 'list)
                                    (make-list 5 :initial-element (code-char 2))
                                    (list (code-char 11))
                                    (coerce "shell" 'list))
                            'string)))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "echo hello shell" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("hello" "shell") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-ctrl-u-yank-restores-killed-line"
    (let* ((events (read-key-events-from-string
                    (coerce (append (coerce "echo hello world" 'list)
                                    (list (code-char 21)
                                          (code-char 25)))
                            'string)))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "echo hello world" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("hello" "world") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-ctrl-w-yank-restores-escaped-word"
    (let* ((events (read-key-events-from-string
                    (coerce (append (coerce "echo hello\\ world" 'list)
                                    (list (code-char 23)
                                          (code-char 25)))
                            'string)))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events))
           (line (nshell.presentation:input-state-buffer state)))
      (expect "echo hello\\ world" :to-equal line)
      (with-complete-command-line (result ast line)
        (expect "echo" :to-equal (nshell.domain.parsing:command-node-command ast))
        (expect '("hello world") :to-equal (nshell.domain.parsing:command-node-arg-values ast)))))

  (it "e2e-ctrl-g-cancels-completion-session"
    (let* ((events (read-key-events-from-string (string (code-char 7))))
           (state (apply-key-events-to-input-state
                   (input-state
                    :buffer "g"
                    :cursor-pos 1
                    :completion-index 0
                    :completion-base-buffer "g"
                    :completion-base-cursor 1
                    :last-candidates '("git" "grep")
                    :suggestion "it")
                   events)))
      (is-input-state state
                      :buffer "g"
                      :cursor-pos 1
                      :completion-index -1
                      :completion-base-buffer nil
                      :completion-base-cursor nil
                      :last-candidates nil
                      :suggestion nil))))

(it "G04 inserts killed text after later typing"
  (let* ((input (concatenate 'string "discarded" (string (code-char 1))
                             (string (code-char 11)) "touch " (string (code-char 25))
                             "; echo G04_$((1+1))"))
         (state (apply-key-events-to-input-state (input-state) (read-key-events-from-string input)))
         (line (nshell.presentation:input-state-buffer state)))
    (expect line :to-equal "touch discarded; echo G04_$((1+1))")
    (expect (first (nshell.presentation:input-state-kill-ring state)) :to-equal "discarded")
    (host-kit:with-temporary-directory (directory)
      (multiple-value-bind (stdout stderr code)
          (%run-nshell-main (list "--command" (format nil "cd ~S; ~A" (namestring directory) line)))
        (declare (ignore stderr))
        (expect (probe-file (merge-pathnames "discarded" directory)) :to-be-truthy)
        (expect (search "G04_2" stdout) :to-be-truthy)
        (expect code :to-equal 0)))))
(describe "p04-abbreviation-scenario-tests"
  (it "P04 registers and executes the expanded abbreviation"
    (with-repl-test-state
      (repl-test-set-env "SCENARIO_MARKER" "P04_ABBR_OK" t)
      (multiple-value-bind (output builtin-p code)
          (call-repl-builtin "abbr" '("-a" "-p" "command" "p04" "echo $SCENARIO_MARKER"))
        (declare (ignore output))
        (expect builtin-p :to-be-truthy)
        (expect 0 :to-equal code))
      (setf nshell.presentation::*input-state* (nshell.presentation::make-repl-input-state :buffer "p04"))
      (multiple-value-bind (state event) (reduce-once nshell.presentation::*input-state* :enter)
        (setf nshell.presentation::*input-state* state)
        (expect "echo $SCENARIO_MARKER" :to-equal (nshell.presentation:input-state-buffer state))
        (expect :execute :to-be event)
        (expect (search "P04_ABBR_OK" (capture-process-output-event event)) :to-be-truthy)
        (expect 0 :to-equal nshell.presentation::*last-exit-code*)))))
(describe "q04-completion-scenario-tests"
  (it "Q04 completes ec and clears the completion on Ctrl-C" (with-explicit-completion-cycle-bindings (with-seeded-completion-knowledge-base (kb)
      (let* ((candidates (nshell.domain.completion:complete kb "ec"))
             (texts (completion-texts candidates))
             (state (input-state :buffer "ec" :cursor-pos 2 :last-candidates texts)))
        (expect (member "echo" texts :test #'string=) :to-be-truthy)
        (multiple-value-bind (completed event) (reduce-once state :tab)
          (expect :complete :to-be event)
          (expect (format nil "~a " (first texts))
                  :to-equal (nshell.presentation:input-state-buffer completed))
          (multiple-value-bind (cleared event) (reduce-once completed :ctrl-c)
            (declare (ignore event))
            (expect "" :to-equal (nshell.presentation:input-state-buffer cleared))
            (expect nil :to-equal (nshell.presentation:input-state-last-candidates cleared)))))))))
