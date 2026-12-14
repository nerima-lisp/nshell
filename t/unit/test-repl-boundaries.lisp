(in-package #:nshell/test)

;;; Tests for the REPL boundaries (packages/feature/repl/src/presentation/repl-boundaries).
;;; Binding NSHELL.PRESENTATION::*BOUNDARIES* to a REPL-BOUNDARIES of fixed
;;; functions makes the prompt and command-timing deterministic without
;;; touching the real host.

(describe "repl-boundaries-tests"
  (it "prompt-model-reads-hostname-and-cwd-from-boundaries"
    "With fixed hostname and directory boundaries, the prompt model
reflects the injected values instead of the real machine."
    (let ((nshell.presentation::*boundaries*
            (nshell.presentation::make-repl-boundaries
             :hostname-fn (constantly "ci-box")
             :directory-fn (constantly #P"/home/tester/proj/"))))
      (let ((pm (nshell.presentation::%current-prompt-model 0 nil)))
        (expect "ci-box" :to-equal (nshell.domain.prompting:prompt-model-hostname pm))
        (expect "/home/tester/proj" :to-equal
                (nshell.domain.prompting:prompt-model-cwd pm)))))

  (it "prompt-hostname-falls-back-to-localhost"
    "A boundary whose hostname resolves to NIL yields the localhost default."
    (let ((nshell.presentation::*boundaries*
            (nshell.presentation::make-repl-boundaries
             :hostname-fn (constantly nil))))
      (expect "localhost" :to-equal (nshell.presentation::boundary-hostname))))

  (it "boundary-accessors-default-to-real-when-unset"
    "With no boundaries bound, the accessors still return usable real values."
    (let ((nshell.presentation::*boundaries* nil))
      (expect (stringp (nshell.presentation::boundary-hostname)) :to-be-truthy)
      (expect (integerp (nshell.presentation::boundary-monotonic)) :to-be-truthy)
      (expect (stringp (nshell.presentation::boundary-current-directory))
              :to-be-truthy)))

  (it "current-directory-boundary-returns-the-injected-directory"
    "The current-directory accessor returns the namestring of the configured directory."
    (let ((nshell.presentation::*boundaries*
            (nshell.presentation::make-repl-boundaries
             :directory-fn (constantly #P"/tmp/nshell-boundary/"))))
      (expect "/tmp/nshell-boundary/"
              :to-equal
              (nshell.presentation::boundary-current-directory))))

  (it "command-timing-reads-a-fake-clock-deterministically"
    "A fake clock drives boundary-monotonic, so elapsed duration is exact."
    (let* ((tick 0)
           (nshell.presentation::*boundaries*
             (nshell.presentation::make-repl-boundaries
              :monotonic-fn (lambda () tick))))
      (let ((start (nshell.presentation::boundary-monotonic)))
        (incf tick 500)
        (let ((elapsed (- (nshell.presentation::boundary-monotonic) start)))
          (expect 500 :to-equal elapsed)))))

  (it "cwd-lookup-failure-falls-back-to-PWD-and-warns"
    "When getcwd fails, the current directory falls back to the shell PWD and emits an actionable warning."
    (let* ((nshell.presentation::*environment*
             (nshell.domain.environment:env-set
              (nshell.domain.environment:make-default-environment)
              "PWD" "/tmp/nshell-removed" t))
           (nshell.presentation::*boundaries*
             (nshell.presentation::make-repl-boundaries
              :directory-fn (lambda () (error "getcwd failed"))))
           (warning-output (make-string-output-stream)))
      (let ((cwd nil)
            (warning nil))
        (let ((*error-output* warning-output))
          (setf cwd (nshell.presentation::boundary-current-directory))
          (setf warning (get-output-stream-string warning-output)))
        (expect "/tmp/nshell-removed" :to-equal cwd)
        (expect (and (search "current directory" warning)
                     (search "PWD" warning))
                :to-be-truthy))))

  (it "real-boundary-context-exposes-repl-boundaries"
    "make-real-boundary-context wires real functions for every REPL boundary."
    (let ((boundaries (nshell.presentation::make-real-boundary-context)))
      (dolist (accessor '(nshell.presentation::repl-boundaries-hostname-fn
                          nshell.presentation::repl-boundaries-directory-fn
                          nshell.presentation::repl-boundaries-monotonic-fn))
        (expect (functionp (funcall accessor boundaries)) :to-be-truthy)))))
