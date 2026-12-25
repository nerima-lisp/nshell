; Input state copy-with-overrides: the public COPY-INPUT-STATE-WITH API.
;
; COPY-INPUT-STATE-WITH resolves each overridable field against STATE (see
; input-state-copy-plist) and rebuilds a fresh input-state.  The per-group
; builders return MAKE-INPUT-STATE initarg plists, which are appended to the
; buffer/cursor initargs and applied in one call.
(in-package #:nshell.presentation)

(defun copy-input-state-with (state &key buffer cursor-pos
                                      (preferred-visual-column nil
                                                               preferred-visual-column-supplied-p)
                                      (completion-index nil
                                                        completion-index-supplied-p)
                                      (completion-base-buffer nil
                                                              completion-base-buffer-supplied-p)
                                      (completion-base-cursor nil
                                                              completion-base-cursor-supplied-p)
                                      (last-candidates nil
                                                       last-candidates-supplied-p)
                                      (completion-pager nil
                                                        completion-pager-supplied-p)
                                      (suggestion nil suggestion-supplied-p)
                                      mode
                                      (vi-count nil vi-count-supplied-p)
                                      (vi-session nil vi-session-supplied-p)
                                      (vi-visual-anchor nil
                                                        vi-visual-anchor-supplied-p)
                                      abbreviation-expander kill-ring
                                      (last-yank-start nil
                                                       last-yank-start-supplied-p)
                                      (last-yank-end nil
                                                     last-yank-end-supplied-p)
                                      (last-yank-index nil
                                                       last-yank-index-supplied-p)
                                      (last-argument-start nil
                                                           last-argument-start-supplied-p)
                                      (last-argument-end nil
                                                         last-argument-end-supplied-p)
                                      (last-argument-index nil
                                                           last-argument-index-supplied-p)
                                      search-query
                                      (search-literal-length nil
                                                             search-literal-length-supplied-p)
                                      search-original-buffer
                                      search-original-cursor search-original-mode
                                      (search-index nil search-index-supplied-p)
                                      (search-match-count nil
                                                          search-match-count-supplied-p)
                                      ask-original-buffer ask-original-cursor ask-original-mode
                                      (undo-stack nil undo-stack-supplied-p)
                                      (redo-stack nil redo-stack-supplied-p)
                                      (proposal-origin nil
                                                       proposal-origin-supplied-p)
                                      (proposal-kills nil proposal-kills-supplied-p) (panel-proposal nil panel-proposal-supplied-p) (pending-fix nil pending-fix-supplied-p)) (let* ((old-buffer (input-state-buffer state))
         (old-cursor (input-state-cursor-pos state))
         (new-buffer (or buffer old-buffer))
         (new-cursor (clamp-cursor (or cursor-pos old-cursor) new-buffer))
         (preferred-column
           (if preferred-visual-column-supplied-p
               preferred-visual-column
               (unless (or (not (string= new-buffer old-buffer))
                           (/= new-cursor old-cursor))
                 (input-state-preferred-visual-column state)))))
    (apply #'make-input-state
           (append
            (list :buffer new-buffer :cursor-pos new-cursor :preferred-visual-column preferred-column :panel-proposal (if panel-proposal-supplied-p panel-proposal (input-state-panel-proposal state)) :pending-fix (if pending-fix-supplied-p pending-fix (and (string= new-buffer old-buffer) (input-state-pending-fix state))))
            ;; Not last: APPEND copies every list but the last one.
            (%copy-input-state-origin-initargs
             state
             proposal-origin-supplied-p proposal-origin
             proposal-kills-supplied-p proposal-kills)
            (%copy-input-state-completion-initargs
             state
             completion-index-supplied-p completion-index
             completion-base-buffer-supplied-p completion-base-buffer
             completion-base-cursor-supplied-p completion-base-cursor
             last-candidates-supplied-p last-candidates
             completion-pager-supplied-p completion-pager
             suggestion-supplied-p suggestion)
            (%copy-input-state-transient-initargs
             state new-buffer mode
             vi-count-supplied-p vi-count
             vi-session-supplied-p vi-session
             vi-visual-anchor-supplied-p vi-visual-anchor
             abbreviation-expander kill-ring
             last-yank-start-supplied-p last-yank-start
             last-yank-end-supplied-p last-yank-end
             last-yank-index-supplied-p last-yank-index
             last-argument-start-supplied-p last-argument-start
             last-argument-end-supplied-p last-argument-end
             last-argument-index-supplied-p last-argument-index)
            (%copy-input-state-session-initargs
             state
             search-query search-literal-length-supplied-p search-literal-length
             search-original-buffer search-original-cursor search-original-mode
             search-index-supplied-p search-index
             search-match-count-supplied-p search-match-count
             ask-original-buffer ask-original-cursor ask-original-mode
             undo-stack-supplied-p undo-stack
             redo-stack-supplied-p redo-stack)))))

(defun normalize-input-state (state)
  (copy-input-state-with
   state
   :buffer (input-state-buffer state)
   :cursor-pos (clamp-cursor (input-state-cursor-pos state)
                             (input-state-buffer state))))
