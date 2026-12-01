(in-package #:nshell/test)

(describe "terminal detection"
  ;; Generated descriptors and responses replace the single nonterminal example.
  (it "recognizes-descriptors-from-isatty-result"
    (flet ((classified-p (fd result)
             (let ((seen nil))
               (sb-ext:with-unlocked-packages (:sb-unix)
                 (with-temporary-function
                     ((quote sb-unix:unix-isatty)
                      (lambda (actual-fd) (setf seen actual-fd) result))
                   (let ((actual (nshell.infrastructure.terminal:interactive-terminal-p fd)))
                     (and (eql fd seen)
                          (if (zerop result) (null actual) (eq t actual)))))))))
      ;; Keep the invalid descriptor as a fixed input, with a simulated OS response.
      (expect (classified-p 999999 0) :to-be-truthy)
      (check-property (:trials 100)
          ((fd (gen-in-range 0 10000)) (result (gen-in-range 0 1)))
        (classified-p fd result))))

  ;; Retained: no argument selects fd 0; mock isatty returns 1 instead of the OS result.
  ;; The real isatty check for invalid fd 999999 remains in t/unit/test-builtins-core.lisp.
  (it "uses-standard-input-when-no-descriptor-is-supplied"
    (let ((seen nil))
      (sb-ext:with-unlocked-packages (:sb-unix)
        (with-temporary-function
            ((quote sb-unix:unix-isatty)
             (lambda (fd) (setf seen fd) 1))
          (expect (nshell.infrastructure.terminal:interactive-terminal-p) :to-be-truthy)
          (expect 0 :to-be seen)))))

  ;; Retained for the platform-specific terminal request constants.
  (it "exposes platform terminal request constants"
    (expect (plusp nshell.infrastructure.acl::+tiocswinsz+)
            :to-be-truthy)
    (expect (plusp nshell.infrastructure.acl::+tiocsctty+)
            :to-be-truthy))
  ;; Retained for the exact terminal cleanup byte sequence.
  (it "sgr-mouse-cleanup-disables-modes-in-reverse"
    "Terminal cleanup disables SGR mode before tracking mode."
    (with-temporary-function
        ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
         (lambda () t))
      (let ((disabled
              (with-output-to-string (*standard-output*)
                (nshell.infrastructure.terminal:ansi-disable-sgr-mouse))))
        (expect
         (format nil "~c[?1006l~c[?1000l" (code-char 27) (code-char 27))
         :to-equal disabled)))))
