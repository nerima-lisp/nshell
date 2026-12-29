;;; nshell infrastructure package definitions -- see package.lisp for the split's rationale.

(eval-when (:compile-toplevel :load-toplevel :execute)
;; -- Infrastructure packages --------------------------------
(defpackage #:nshell.infrastructure.acl
  (:documentation
   "Infrastructure: the anti-corruption layer over the operating system. Every
sb-posix call the shell makes -- fork and exec, pipes, redirection, process
groups, waitpid, PTYs, signal handlers -- is behind this one package, plus the
git subprocess the prompt needs. Application code calls this boundary directly;
tests rebind these boundary functions when they need deterministic behavior.")
  (:use #:cl)
  (:import-from #:nshell.util #:define-value-struct)
  (:export #:*exported-environment*
           #:*detach-child-standard-input*
           #:+default-external-command-timeout+
           #:+default-command-substitution-timeout+
           #:timeout-seconds-p
           #:ensure-timeout-seconds
           ;; Cross-layer integration seams used by application and domain code.
           #:%foreground-external-command-timeout
           #:%spawn-terminal-command
           #:%start-stream-copier
           #:*process-output-watch*
           #:%wait-process-with-copiers
           #:%wait-process-with-copiers-or-stop
           #:%assign-process-group
           #:%call-with-foreground-process-group
           #:%abort-pipeline
           #:%external-command-not-found-message
           #:write-string-with-raw-bytes
           #:%run-git
           #:run-sidecar-version-cancellable
           #:external-command-environment
           #:current-environment-entries #:current-environment-value
           #:current-working-directory
           #:change-working-directory #:follow-working-directory
           #:*lisp-files-follow-working-directory-p*
           #:map-path-command-directories #:make-host-filesystem #:read-regular-file-bytes
           #:clear-directory-listing-cache
           #:path-stat-stamp #:missing-path-p
           #:spawn-pipeline #:spawn-pipeline-async #:wait-job
           #:spawn-process-substitution
           #:process-substitution-resource-p
           #:process-substitution-resource-path
           #:process-substitution-resource-fd
           #:release-process-substitution-fd
           #:wait-process-substitution
           #:close-process-substitution
            #:spawn-async
            #:kill-process #:os-signal->domain
            #:redirect-output #:redirect-error #:redirect-output-and-error
            #:redirect-output-to-error
            #:redirect-error-to-output
            #:redirect-input #:redirect-input-document #:redirect-input-string
           #:restore-redirects #:domain-signal->os
            #:install-signal-handlers #:consume-children-changed-p #:consume-sigint-received-p
            #:*evaluation-scope* #:check-evaluation-interrupt
            #:call-with-evaluation-scope #:note-child-interrupt #:note-child-interrupt-death #:forward-pending-interrupt
   #:evaluation-unwinding-p #:make-stage-evaluation-scope-caller
   #:make-interrupt-forwarder #:check-evaluation-termination
   #:defer-evaluation-interrupt #:begin-evaluation-step #:evaluation-interrupt-held-p
   #:enter-evaluation-cleanup #:leave-evaluation-cleanup
   #:evaluation-scope-finishing-cleanup-p
   #:*termination-monitor* #:make-termination-monitor
   #:termination-monitor-record #:record-termination #:hangup-recorded-p
   #:send-hangup-to-children #:request-shell-termination
   #:termination-exit-status #:termination-monitor-terminal-lost-p #:mark-process-disowned
            #:request-evaluation-interrupt #:interrupt-request-count
            #:consume-terminal-resize-p
            #:consume-shell-termination-status
            #:open-pty #:with-pty #:pty-read #:pty-write #:pty-close #:make-pty-stream
            #:pty-spawn #:pty-process #:pty-process-p #:pty-process-pid
            #:pty-process-pgid #:pty-process-master-fd #:pty-process-stream
            #:pty-process-status #:pty-process-wait #:pty-process-continue
            #:process-pid #:process-status #:process-wait #:process-continue #:process-continue-group
            #:process-alive-p
            #:set-process-group #:set-foreground-pgroup #:get-foreground-pgroup
            #:current-process-id #:process-stop-signal-p #:process-continue-signal-p
            #:executable-file-p
            #:child-status #:child-status-p #:child-status-pid #:child-status-status
            #:reap-children #:get-terminal-size
            #:terminal-size-unavailable #:terminal-size-unavailable-fd
            #:*external-command-timeout* #:*command-not-found-hook*
            #:*external-command-span*
            #:run-shell-command
            #:current-executable-path #:current-process-arguments #:exec-program
            #:run-external #:run-external-capture #:run-external-exec
            #:process-exit-status-code
            #:sidecar-handle #:sidecar-handle-p #:sidecar-handle-process
            #:sidecar-handle-pgid #:sidecar-handle-input
            #:sidecar-handle-output #:sidecar-handle-error
            #:sidecar-handle-cleanup-state #:spawn-sidecar
            #:run-sidecar-version #:stop-sidecar #:terminate-sidecar #:sidecar-alive-p
            #:sidecar-exit-status
            #:with-git-runner #:clear-git-status-cache
            #:get-git-status #:consume-git-status-update-p #:pipeline-stage-processes #:pipeline-stage-status #:directory-file-records)
  (:export #:make-reader-pipeline-pipe #:close-reader-descriptor
           #:reader-process-substitution-resource-p
           #:reader-process-substitution-resource-direction
           #:reader-process-substitution-resource-parent-fd
           #:reader-process-substitution-resource-inner-fd
           #:reader-process-substitution-fd-path
           #:make-reader-process-substitution-resource
           #:close-reader-process-substitution-resource
           #:open-reader-redirect-file #:open-reader-redirect-data)
  (:export #:process-input #:process-output #:process-error #:process-close)
  (:export #:registered-processes #:stop-process-groups)
  (:export #:*process-group-log*))

(defpackage #:nshell.infrastructure.terminal
  (:documentation
   "Infrastructure: the terminal device. Puts the tty into raw mode and restores
it, emits ANSI sequences for cursor, colour, alternate screen, and bracketed paste,
and decodes incoming bytes -- including escape
sequences -- into the key events defined by nshell.domain.input, which it
re-exports so the line editor has a single place to import them from.")
  (:use #:cl)
  (:import-from #:nshell.domain.input
                #:key-event #:key-event-p #:make-key-event
                #:key-event-type #:key-event-char #:key-event-number
                #:key-event-data)
  (:export
   #:capture-terminal-watch #:start-terminal-watchdog #:interactive-terminal-p #:terminal-control-sequences-supported-p
            #:enable-raw-mode #:reassert-raw-mode #:restore-terminal-mode
            #:terminal-mode-operation-failed
            #:terminal-mode-operation-failed-operation
            #:terminal-mode-operation-failed-fd
            #:terminal-mode-operation-failed-reason
            #:ansi-clear-screen #:ansi-clear-line #:ansi-move-cursor
            #:ansi-color-code
            #:ansi-style-sequence #:terminal-color-depth
            #:reset-terminal-color-depth #:*terminal-color-depth*
            #:ansi-cursor-up #:ansi-cursor-down
            #:ansi-cursor-forward #:ansi-cursor-back #:ansi-cursor-column
            #:ansi-dim #:ansi-reverse #:ansi-reset-style
            #:ansi-save-cursor #:ansi-restore-cursor
            #:ansi-hide-cursor #:ansi-show-cursor
            #:ansi-enable-bracketed-paste #:ansi-disable-bracketed-paste
            #:ansi-disable-sgr-mouse
            #:ansi-enable-focus-reporting #:ansi-disable-focus-reporting
            #:*terminal-focus-state*
            #:ansi-enable-alternate-screen #:ansi-disable-alternate-screen
            #:ansi-set-vi-mode-cursor-shape
            #:ansi-request-cursor-position
            #:ansi-copy-to-clipboard
            #:copy-to-clipboard
            #:read-host-clipboard
            #:read-key-event
            #:query-cursor-position
            #:read-input-line
            #:detect-east-asian-ambiguous-wide-p
            #:terminal-capabilities #:terminal-capabilities-p
            #:terminal-capabilities-dumb-p #:terminal-capabilities-color-depth
            #:terminal-capabilities-hyperlinks #:terminal-capabilities-sync-output
            #:terminal-capabilities-images
            #:detect-terminal-capabilities #:terminal-feature-form
            #:terminal-query-allowed-p
            #:char-display-width #:grapheme-display-width #:string-display-width
            #:terminal-control-char-p #:terminal-visible-text
            #:c0-c1-control-char-p #:directional-control-char-p
            #:terminal-c0-c1-visible-text
            #:key-event #:key-event-p #:make-key-event
            #:key-event-type #:key-event-char #:key-event-number
            #:key-event-data #:controlling-terminal-p))

(defpackage #:nshell.infrastructure.persistence
  (:documentation
   "Stores state that outlives a session. It reads and updates length-framed
history records and loads and saves configuration values.")
  (:use #:cl)
  (:export #:*history-file-path-override*
           #:load-history-file #:append-history-entry
           #:delete-history-entry #:clear-history-file
           #:*history-file-mutations-enabled-p*
           #:history-file-path #:history-file-stamp
           #:history-record #:history-record-p
           #:history-record-text #:history-record-timestamp
           #:history-record-cwd #:history-record-exit-code
           #:history-record-duration-ms #:history-record-origin
           #:history-record-host
           #:history-record-add #:history-record-for-entry
           #:history-record-matches-p #:history-record-filter-token
           #:*history-record-to-append*
           #:load-config-sources
           #:load-config #:save-config #:config-file-path #:history-record-add-batch
           ;; Crash logs (P0-4)
           #:crash-record #:crash-record-p #:crash-record-condition
           #:crash-record-frame-names #:crash-record-frame-arguments
           #:capture-crash #:crash-log-directory-path #:write-crash-report
           ;; nshell bug-report (P0-6)
           #:bug-report-text))
)
