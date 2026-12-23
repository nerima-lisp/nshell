(in-package #:nshell/test)

(describe "e03-input-continuation"
  ;; Retained: e03: cursor 12 inside "echo $(echo tail" plus the 8-space indent are the regression.
  (it "e03-enter-inserts-scanner-indentation-at-the-current-cursor"
      (let* ((source "echo $(echo tail")
             (cursor 12)
             (scan-result
              (nshell.domain.parsing:scan-input
               source
               :cursor cursor
               :reader-context :bare-line
               :indent-width nshell.presentation::+editor-indent-width+))
             (indent
              (nshell.domain.parsing:scan-result-next-indent scan-result))
             (expected-buffer
              (concatenate 'string
                           (subseq source 0 cursor)
                           (string #\Newline)
                           (make-string indent :initial-element #\Space)
                           (subseq source cursor))))
        (expect 8 :to-equal indent)
        (expect :incomplete :to-be
                (nshell.domain.parsing:scan-result-status scan-result))
        (multiple-value-bind (continued-state output)
            (reduce-once (input-state :buffer source :cursor-pos cursor) :enter)
          (expect :suggest-update :to-be output)
          (expect expected-buffer :to-equal
                  (nshell.presentation:input-state-buffer continued-state))
          (expect (+ cursor 1 indent) :to-equal
                  (nshell.presentation:input-state-cursor-pos continued-state)))))
  ;; Retained: K04 fixes the incomplete-command then cancellation sequence.
  (it "K04-incomplete-parenthesis-enters-continuation-before-cancel"
    (cl-weave:expect-assertions 7)
    (let* ((source "(touch K04_SHOULD_NOT_EXIST")
             (cursor (length source))
             (scan-result
               (nshell.presentation::%repl-input-scan-result
                source cursor :sexp))
             (indent
               (nshell.domain.parsing:scan-result-next-indent scan-result))
             (expected-buffer
               (concatenate 'string
                            source
                            (string #\Newline)
                            (make-string indent :initial-element #\Space))))
        (expect :incomplete :to-be
                (nshell.domain.parsing:scan-result-status scan-result))
        (multiple-value-bind (continued-state enter-output)
            (reduce-once (input-state :buffer source :cursor-pos cursor) :enter)
          (expect :suggest-update :to-be enter-output)
          (expect expected-buffer :to-equal
                  (nshell.presentation:input-state-buffer continued-state))
          (expect (+ cursor 1 indent) :to-equal
                  (nshell.presentation:input-state-cursor-pos continued-state))
          (multiple-value-bind (cancelled-state cancel-output)
              (reduce-once continued-state :ctrl-c)
            (expect :redraw :to-be cancel-output)
            (expect "" :to-equal
                    (nshell.presentation:input-state-buffer cancelled-state))
            (expect 0 :to-equal
                    (nshell.presentation:input-state-cursor-pos cancelled-state))))))

  ;; Retained: needs '>' in the buffer; gen-shell-word's alphabet has no operator characters.
  (it "e03-complete-and-invalid-enter-leave-buffer-for-execute-handler"
    (dolist (case '(("echo > out" :complete)
                    ("echo >" :invalid)))
      (destructuring-bind (source expected-status) case
        (let* ((cursor (length source))
               (scan-result
                 (nshell.domain.parsing:scan-input
                  source
                  :cursor cursor
                  :reader-context :bare-line
                  :indent-width nshell.presentation::+editor-indent-width+))
               (state (input-state :buffer source :cursor-pos cursor)))
          (expect expected-status :to-be
                  (nshell.domain.parsing:scan-result-status scan-result))
          (multiple-value-bind (next-state output)
              (reduce-once state :enter)
            (expect :execute :to-be output)
            (expect source :to-equal
                    (nshell.presentation:input-state-buffer next-state))
            (expect cursor :to-equal
                    (nshell.presentation:input-state-cursor-pos next-state)))))))

  ;; Retained: preferred column 4 drives the second up onto "abcdef"; down returns to 9/14.
  (it "e03-vertical-motion-keeps-a-preferred-visual-column-across-short-lines"
    (let ((state (input-state :buffer (format nil "abcdef~%xy~%abcdef") :cursor-pos 14)))
      (multiple-value-bind (short-line up-output)
          (reduce-once state :up)
        (expect :redraw :to-be up-output)
        (expect 9 :to-equal
                (nshell.presentation:input-state-cursor-pos short-line))
        (expect 4 :to-equal
                (nshell.presentation::input-state-preferred-visual-column short-line))
        (multiple-value-bind (first-line first-up-output)
            (reduce-once short-line :up)
          (expect :redraw :to-be first-up-output)
          (expect 4 :to-equal
                  (nshell.presentation:input-state-cursor-pos first-line))
          (expect 4 :to-equal
                  (nshell.presentation::input-state-preferred-visual-column first-line))
          (multiple-value-bind (short-line-again down-output)
              (reduce-once first-line :down)
            (expect :redraw :to-be down-output)
            (expect 9 :to-equal
                    (nshell.presentation:input-state-cursor-pos short-line-again))
            (multiple-value-bind (last-line last-down-output)
                (reduce-once short-line-again :down)
              (expect :redraw :to-be last-down-output)
              (expect 14 :to-equal
                      (nshell.presentation:input-state-cursor-pos last-line))))))))

  ;; Retained: Tab is absent from gen-prompt-text's alphabet; only CJK wide chars are generated.
  (it "e03-vertical-motion-uses-terminal-cells-for-wide-graphemes-and-control-characters"
    (multiple-value-bind (wide-target wide-output)
        (reduce-once (input-state :buffer (format nil "あx~%1") :cursor-pos 4) :up)
      (expect :redraw :to-be wide-output)
      (expect 0 :to-equal
              (nshell.presentation:input-state-cursor-pos wide-target)))
    (multiple-value-bind (tab-target tab-output)
        (reduce-once (input-state :buffer (format nil "abc~Az~%1234" (string #\Tab)) :cursor-pos 10) :up)
      (expect :redraw :to-be tab-output)
      (expect 4 :to-equal
              (nshell.presentation:input-state-cursor-pos tab-target)))
    (dolist (code '(#x09 #x1b #x9b #x202e))
      (let ((control (code-char code)))
        (expect (list code 2) :to-equal
                (list code (nshell.presentation:input-state-cursor-pos
                            (nth-value 0 (reduce-once
                                          (input-state :buffer (format nil "a~Cbc~%12" control)
                                                       :cursor-pos 7)
                                          :up)))))
        (expect (list code 7) :to-equal
                (list code (nshell.presentation:input-state-cursor-pos
                            (nth-value 0 (reduce-once
                                          (input-state :buffer (format nil "a~Cbc~%123" control)
                                                       :cursor-pos 2)
                                          :down))))))))

  ;; Retained: :preferred-visual-column clears at both endpoints; gen-input-state resets it.
  (it "e03-vertical-motion-passes-history-at-multiline-endpoints"
    (let ((first-line (input-state :buffer (format nil "one~%two")
                                   :cursor-pos 1
                                   :preferred-visual-column 3))
          (last-line (input-state :buffer (format nil "one~%two")
                                  :cursor-pos 7
                                  :preferred-visual-column 4))
          (single-line (input-state :buffer "echo" :cursor-pos 2)))
      (multiple-value-bind (same-state output)
          (reduce-once first-line :up)
        (expect :history-prev :to-be output)
        (expect 1 :to-equal
                (nshell.presentation:input-state-cursor-pos same-state))
        (expect nil :to-equal
                (nshell.presentation::input-state-preferred-visual-column same-state)))
      (multiple-value-bind (same-state output)
          (reduce-once last-line :down)
        (expect :history-next :to-be output)
        (expect 7 :to-equal
                (nshell.presentation:input-state-cursor-pos same-state))
        (expect nil :to-equal
                (nshell.presentation::input-state-preferred-visual-column same-state)))
      (multiple-value-bind (same-state output)
          (reduce-once single-line :up)
        (expect :history-prev :to-be output)
        (expect 2 :to-equal
                (nshell.presentation:input-state-cursor-pos same-state)))))

  ;; Retained: :preferred-visual-column 5 clears after an edit and after :left; gen resets it.
  (it "e03-editing-resets-the-preferred-visual-column"
    (let ((state (input-state :buffer (format nil "one~%two") :cursor-pos 2 :preferred-visual-column 5)))
      (multiple-value-bind (edited-state output)
          (reduce-once state :char #\!)
        (expect :suggest-update :to-be output)
        (expect nil :to-equal
                (nshell.presentation::input-state-preferred-visual-column edited-state)))
      (multiple-value-bind (moved-state output)
          (reduce-once state :left)
        (expect :redraw :to-be output)
        (expect nil :to-equal
                (nshell.presentation::input-state-preferred-visual-column moved-state)))))

  ;; Retained: the ctrl-e property starts mid-line only; these pin single-line and last-line ends.
  (it "e03-ctrl-e-moves-to-the-physical-line-end-and-keeps-single-line-behavior"
    (multiple-value-bind (multiline-state multiline-output)
        (reduce-once (input-state :buffer (format nil "one~%two tail") :cursor-pos 5) :ctrl-e)
      (expect :redraw :to-be multiline-output)
      (expect (length (format nil "one~%two tail")) :to-equal
              (nshell.presentation:input-state-cursor-pos multiline-state)))
    (multiple-value-bind (single-line-state single-line-output)
        (reduce-once (input-state :buffer "abc" :cursor-pos 0) :ctrl-e)
      (expect :redraw :to-be single-line-output)
      (expect 3 :to-equal
              (nshell.presentation:input-state-cursor-pos single-line-state))))

  ;; Retained: the exact spans ((8 9) (15 16)) and ((6 7) (17 18)) are a rendering literal.
  (it "e03-matching-delimiter-spans-follow-the-nested-shell-group-at-point"
    (let ((source "echo $( (echo X) )"))
      (let ((nshell.presentation::*input-state*
              (input-state :buffer source :cursor-pos 8)))
        (expect (list (list 8 9) (list 15 16))
                :to-equal
                (nshell.presentation::%active-matching-delimiter-spans)))
      (let ((nshell.presentation::*input-state*
              (input-state :buffer source :cursor-pos 17)))
        (expect (list (list 6 7) (list 17 18))
                :to-equal
                (nshell.presentation::%active-matching-delimiter-spans)))))
  ;; Retained: the "ESC[7m(...ESC[0m" reverse-video markers are exact rendering literals.
  (it "e03-matching-delimiters-use-the-stable-reverse-video-marker"
    (with-repl-test-state
      (let* ((source "echo $( (echo X) )")
             (nshell.presentation::*input-state*
               (input-state :buffer source :cursor-pos 8))
             (spans (nshell.presentation::%active-matching-delimiter-spans))
             (output
               (capture-standard-output
                 (nshell.presentation::render-edit-buffer
                  source
                  (nshell.domain.configuration:config-theme
                   nshell.presentation::*config*)
                  :matching-spans spans)))
             (open-marker (format nil "~c[7m(~c[0m" #\Esc #\Esc))
             (close-marker (format nil "~c[7m)~c[0m" #\Esc #\Esc)))
        (expect output :to-contain open-marker)
        (expect output :to-contain close-marker))))
)

(describe "input-continuation-properties"
  ;; Property: Ctrl-E moves to the end of the current physical line for varied lines.
  (it "pbt-ctrl-e-stops-at-current-physical-line-end"
    (check-property (:trials 50)
        ((before (gen-shell-word :min-length 1 :max-length 12))
         (current (gen-shell-word :min-length 1 :max-length 12))
         (after (gen-shell-word :min-length 1 :max-length 12)))
      (let* ((buffer (format nil "~a~%~a~%~a" before current after))
             (state (input-state :buffer buffer :cursor-pos (1+ (length before)))))
        (multiple-value-bind (result output) (reduce-once state :ctrl-e)
          (and (eq output :redraw)
               (string= buffer (nshell.presentation:input-state-buffer result))
               (= (+ (length before) 1 (length current))
                  (nshell.presentation:input-state-cursor-pos result))))))))

(it "E03 blank continuation remains incomplete"
  (let* ((source "echo $(echo X")
         (indent (nshell.domain.parsing:scan-result-next-indent
                  (nshell.domain.parsing:scan-input source :cursor 13 :reader-context :bare-line
                                                   :indent-width nshell.presentation::+editor-indent-width+)))
         (expected (concatenate 'string source (string #\Newline) (make-string indent :initial-element #\Space))))
    (multiple-value-bind (first-state first-output) (reduce-once (input-state :buffer source :cursor-pos 13) :enter)
      (expect first-output :to-be :suggest-update)
      (is-input-state first-state :buffer expected :cursor-pos (length expected))
      (multiple-value-bind (second-state second-output) (reduce-once first-state :enter)
        (expect second-output :to-be :suggest-update)
        (let ((buffer (nshell.presentation:input-state-buffer second-state)))
          (expect (uiop:string-prefix-p expected buffer) :to-be-truthy)
          (expect (count #\Newline buffer) :to-equal 2)
          (expect (nshell.presentation:input-state-cursor-pos second-state) :to-equal (length buffer)))
        (with-reduced-input-state (closed) (reduce-once second-state :char #\))
          (multiple-value-bind (state output) (reduce-once closed :enter)
            (declare (ignore state))
            (expect output :to-be :execute)))))))

(it "G06 redraw highlights nested matching delimiters"
  (with-repl-test-state
    (with-stable-repl-prompt ()
      (with-fixed-terminal-size (24 80)
        (dolist (case '((8 ((8 9) (15 16)) 0)
                        (17 ((6 7) (17 18)) 1)))
          (with-repl-render-state (:buffer "echo $( (echo X) )" :cursor-pos (first case))
            (expect (nshell.presentation::%active-matching-delimiter-spans)
                    :to-equal (second case))
            (let* ((output (capture-process-output-event :unrecognized))
                   (open (format nil "~c[7m(" #\Esc))
                   (close (format nil "~c[7m)" #\Esc)))
              (expect (search open output) :to-be-truthy)
              (let* ((marker (search close output))
                     (after-x (position #\X output))
                     (inner (and after-x (position #\) output :start after-x)))
                     (outer (and inner (position #\) output :start (1+ inner)))))
                (expect marker :to-be-truthy)
                (expect (+ marker (1- (length close)))
                        :to-equal (if (zerop (third case)) inner outer))))))))))
