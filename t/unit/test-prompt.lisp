(in-package #:nshell/test)

(describe "prompt-left-layout-tests"
  ;; Retained: this fixed layout specifies segment order and the exact prompt glyph.
  (it "default-left-prompt-has-no-host-or-git-segment"
    "A local session with a clean, un-versioned directory renders only path and exit-character segments."
    (let ((nshell.domain.prompting:*git-status-resolver*
            (lambda (directory)
              (declare (ignore directory))
              (values nil nil))))
      (let* ((pm (nshell.domain.prompting:make-prompt-model
                  :hostname "host1" :cwd "~/project" :exit-code 0))
             (result (nshell.domain.prompting:render-prompt-model pm)))
        (expect (list :path :literal :exit :literal)
                :to-equal (mapcar #'nshell.domain.prompting:prompt-segment-kind result))
        (expect "~/project" :to-equal (nshell.domain.prompting:prompt-segment-text (first result)))
        (expect "❯" :to-equal (nshell.domain.prompting:prompt-segment-text (third result))))))

  ;; Generated users and hosts check ordering and interpolation across values.
  (it "remote-session-shows-user-at-host-before-the-path"
    ;; alice and host1 retain the original remote-session regression input.
    (flet ((remote-p (user hostname)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values nil nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname hostname :cwd "~/project" :exit-code 0
                         :remote-session-p t :user user))
                    (result (nshell.domain.prompting:render-prompt-model pm)))
               (and (eq :host (nshell.domain.prompting:prompt-segment-kind (first result)))
                    (string= (concatenate (quote string) user "@" hostname " ")
                             (nshell.domain.prompting:prompt-segment-text (first result)))
                    (eq :path (nshell.domain.prompting:prompt-segment-kind (second result)))))))
      (expect (remote-p "alice" "host1") :to-be-truthy)
      (check-property (:trials 50) ((user (gen-shell-word)) (host (gen-shell-word)))
        (remote-p user host))))

  ;; Generated hosts check that missing users never introduce an at sign.
  (it "remote-session-without-a-known-user-omits-the-at-sign"
    ;; host1 is the original no-user regression input.
    (flet ((host-p (hostname)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values nil nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname hostname :cwd "~/project" :exit-code 0 :remote-session-p t))
                    (result (nshell.domain.prompting:render-prompt-model pm))
                    (segment (first result)))
               (and (eq :host (nshell.domain.prompting:prompt-segment-kind segment))
                    (string= (concatenate (quote string) hostname " ")
                             (nshell.domain.prompting:prompt-segment-text segment))))))
      (expect (host-p "host1") :to-be-truthy)
      (check-property (:trials 50) ((hostname (gen-shell-word)))
        (host-p hostname))))

  ;; Generated users check that local sessions omit the host segment.
  (it "local-session-never-shows-a-host-segment-even-with-a-user"
    ;; alice remains the original local-session regression input.
    (flet ((local-p (user)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values nil nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname "host1" :cwd "~/project" :exit-code 0 :user user))
                    (result (nshell.domain.prompting:render-prompt-model pm)))
               (eq :path (nshell.domain.prompting:prompt-segment-kind (first result))))))
      (expect (local-p "alice") :to-be-truthy)
      (check-property (:trials 50) ((user (gen-shell-word)))
        (local-p user))))

  ;; Generated branches check clean segment text and placement.
  (it "clean-repository-renders-a-git-segment-after-the-path"
    ;; main and /repo/ retain the resolver and position regression input.
    (flet ((clean-p (branch)
             (let* ((called nil)
                    (nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory)
                        (setf called directory)
                        (values branch nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname "h" :cwd "/repo" :directory "/repo/" :exit-code 0))
                    (git (third (nshell.domain.prompting:render-prompt-model pm))))
               (and (equal called "/repo/")
                    (eq :git (nshell.domain.prompting:prompt-segment-kind git))
                    (string= branch (nshell.domain.prompting:prompt-segment-text git))))))
      (expect (clean-p "main") :to-be-truthy)
      (check-property (:trials 50) ((branch (gen-shell-word)))
        (clean-p branch))))

  ;; Generated branches check the dirty marker and segment kind.
  (it "dirty-repository-renders-a-git-dirty-segment-with-a-trailing-asterisk"
    ;; main is the original dirty-branch regression input.
    (flet ((dirty-segment (branch)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values branch t)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname "h" :cwd "/repo" :directory "/repo/" :exit-code 0)))
               (third (nshell.domain.prompting:render-prompt-model pm)))))
      (let ((segment (dirty-segment "main")))
        (expect :git-dirty :to-be (nshell.domain.prompting:prompt-segment-kind segment))
        (expect "main*" :to-equal (nshell.domain.prompting:prompt-segment-text segment)))
      (check-property (:trials 50) ((branch (gen-shell-word)))
        (let* ((segment (dirty-segment branch))
               (text (nshell.domain.prompting:prompt-segment-text segment))
               (n (length branch)))
          (and (eq :git-dirty (nshell.domain.prompting:prompt-segment-kind segment))
               (= (length text) (1+ n))
               (string= branch text :end2 n)
               (char= #\* (char text n)))))))

  ;; Generated paths check that a missing branch never renders a Git segment.
  (it "no-branch-omits-the-git-segment-entirely"
    ;; /repo is the original unversioned-directory input.
    (flet ((no-git-p (cwd)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values nil nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname "h" :cwd cwd :directory "/repo/" :exit-code 0))
                    (result (nshell.domain.prompting:render-prompt-model pm)))
               (and (find :path result :key (function nshell.domain.prompting:prompt-segment-kind))
                    (find :exit result :key (function nshell.domain.prompting:prompt-segment-kind))
                    (notany (lambda (segment)
                              (member (nshell.domain.prompting:prompt-segment-kind segment)
                                      (quote (:git :git-dirty))))
                            result)))))
      (expect (no-git-p "/repo") :to-be-truthy)
      (check-property (:trials 50) ((cwd (gen-shell-word)))
        (no-git-p cwd))))

  ;; Retained: zero and nil are the two success representations and share the exact glyph.
  (it "successful-and-unset-exit-codes-render-the-ok-prompt-character"
    (let ((nshell.domain.prompting:*git-status-resolver*
            (lambda (directory) (declare (ignore directory)) (values nil nil))))
      (dolist (exit-code (list 0 nil))
        (let* ((pm (nshell.domain.prompting:make-prompt-model
                    :hostname "h" :cwd "/repo" :exit-code exit-code))
               (result (nshell.domain.prompting:render-prompt-model pm))
               (prompt-char (find-if (lambda (seg)
                                       (member (nshell.domain.prompting:prompt-segment-kind seg)
                                               '(:exit :exit-error)))
                                     result)))
          (expect :exit :to-be (nshell.domain.prompting:prompt-segment-kind prompt-char))
          (expect "❯" :to-equal (nshell.domain.prompting:prompt-segment-text prompt-char))))))

  ;; Generated nonzero exit codes check the error kind and glyph.
  (it "a-failing-exit-code-renders-the-error-prompt-character-with-the-same-glyph"
    ;; Seven remains the original nonzero exit regression input.
    (flet ((error-exit-p (code)
             (let* ((nshell.domain.prompting:*git-status-resolver*
                      (lambda (directory) (declare (ignore directory)) (values nil nil)))
                    (pm (nshell.domain.prompting:make-prompt-model
                         :hostname "h" :cwd "/repo" :exit-code code))
                    (result (nshell.domain.prompting:render-prompt-model pm))
                    (segments (remove-if-not
                               (lambda (segment)
                                 (member (nshell.domain.prompting:prompt-segment-kind segment)
                                         (quote (:exit :exit-error))))
                               result)))
               (and (= 1 (length segments))
                    (eq :exit-error (nshell.domain.prompting:prompt-segment-kind (first segments)))
                    (string= "❯" (nshell.domain.prompting:prompt-segment-text (first segments)))))))
      (expect (error-exit-p 7) :to-be-truthy)
      (check-property (:trials 50) ((code (gen-in-range 1 255)))
        (error-exit-p code))))

  ;; Retained: these invalid constructor inputs check the public validation boundary.
  (it "remote-session-p-must-be-a-generalized-boolean"
    (expect (lambda () (nshell.domain.prompting:make-prompt-model :remote-session-p :not-a-boolean))
            :to-throw 'error)
    (expect (lambda () (nshell.domain.prompting:make-prompt-model :user 42))
            :to-throw 'error)))

(describe "prompt-duration-format-tests"
  ;; Generated durations cover the entire subsecond interval.
  (it "hides-sub-second-durations"
    ;; 999 is the upper boundary of the hidden-duration regression case.
    (flet ((hidden-p (duration)
             (let* ((pm (nshell.domain.prompting:make-prompt-model :duration-ms duration))
                    (result (nshell.domain.prompting:render-right-prompt-model pm)))
               (null (find :duration result :key (function nshell.domain.prompting:prompt-segment-kind))))))
      (expect (hidden-p 999) :to-be-truthy)
      (check-property (:trials 50) ((duration (gen-in-range 0 999)))
        (hidden-p duration))))

  ;; Retained: the exact decimal duration text is a display contract.
  (it "formats-a-multi-second-duration-with-one-decimal"
    (let* ((pm (nshell.domain.prompting:make-prompt-model :duration-ms 1234))
           (result (nshell.domain.prompting:render-right-prompt-model pm))
           (duration (find :duration result :key #'nshell.domain.prompting:prompt-segment-kind)))
      (expect "1.2s" :to-equal (nshell.domain.prompting:prompt-segment-text duration))))

  ;; Retained: the exact minute and second text is a display contract.
  (it "formats-a-minute-scale-duration-as-minutes-and-seconds"
    (let* ((pm (nshell.domain.prompting:make-prompt-model :duration-ms 123000))
           (result (nshell.domain.prompting:render-right-prompt-model pm))
           (duration (find :duration result :key #'nshell.domain.prompting:prompt-segment-kind)))
      (expect "2m 3s" :to-equal (nshell.domain.prompting:prompt-segment-text duration))))

  ;; Retained: the exact hour and minute text is a display contract.
  (it "formats-an-hour-scale-duration-as-hours-and-minutes"
    (let* ((pm (nshell.domain.prompting:make-prompt-model :duration-ms 3720000))
           (result (nshell.domain.prompting:render-right-prompt-model pm))
           (duration (find :duration result :key #'nshell.domain.prompting:prompt-segment-kind)))
      (expect "1h 2m" :to-equal (nshell.domain.prompting:prompt-segment-text duration)))))
