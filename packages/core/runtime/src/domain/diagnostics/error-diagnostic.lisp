(eval-when (:compile-toplevel :load-toplevel :execute)
  (defpackage #:nshell.domain.diagnostics
    (:use #:cl)
    (:export #:make-diagnostic-fix #:diagnostic-fix-input #:diagnostic-fix-why
             #:diagnostic-fix-rule #:make-error-diagnostic #:error-diagnostic-code
             #:error-diagnostic-message #:error-diagnostic-span
             #:error-diagnostic-example #:error-diagnostic-fixes)))

(in-package #:nshell.domain.diagnostics)

(defstruct (diagnostic-fix (:constructor make-diagnostic-fix (&key input why rule)))
  input why rule)

(defstruct (error-diagnostic (:constructor make-error-diagnostic (&key code message span example fixes)))
  code message span example fixes)
