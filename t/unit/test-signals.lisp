(in-package #:nshell/test)

(describe "signal-tests"
  ;; Retained for constructor visibility and invalid-input boundaries.
  (it "signal-raw-constructor-is-internal-boundary"
    "Signals are created through the domain factory rather than raw struct construction."
    (multiple-value-bind (copy-symbol copy-status)
        (find-symbol "COPY-OS-SIGNAL" '#:nshell.domain.signals)
      (expect (fboundp 'nshell.domain.signals:make-signal) :to-be-truthy)
      (expect (fboundp 'nshell.domain.signals::%make-signal) :to-be-truthy)
      (expect (fboundp 'nshell.domain.signals::%allocate-signal) :to-be-truthy)
      (expect (or (null copy-status)
              (not (fboundp copy-symbol))) :to-be-truthy))
    (expect (lambda () (nshell.domain.signals:make-signal "sigint" 2)) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.signals:make-signal :sigint 0)) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.signals:make-signal :sigint 65)) :to-throw 'type-error)
    (expect (lambda () (nshell.domain.signals:make-signal :sigint "2")) :to-throw 'type-error))

  ;; Generated signal fields replace the single constructor example.
  (it "signal-creation-preserves-generated-fields"
    (flet ((preserves-fields-p (name number)
             (let ((sig (nshell.domain.signals:make-signal name number)))
               (and (nshell.domain.signals:signal-p sig)
                    (eq name (nshell.domain.signals:signal-name sig))
                    (= number (nshell.domain.signals:signal-number sig))))))
      ;; Keep the original signal as a fixed input and vary both fields.
      (expect (preserves-fields-p :sigint 2) :to-be-truthy)
      (check-property (:trials 100)
          ((name-index (gen-in-range 0 1)) (number (gen-in-range 1 64)))
        (preserves-fields-p (nth name-index (list :sigint :sigterm)) number))))

  ;; Generated field pairs replace the single equality example.
  (it "signal-equality-for-generated-fields"
    (flet ((equality-p (name number)
             (let ((a (nshell.domain.signals:make-signal name number))
                   (same (nshell.domain.signals:make-signal name number))
                   (other (nshell.domain.signals:make-signal
                           (if (eq name :sigint) :sigterm :sigint)
                           (if (= number 64) 1 (1+ number)))))
               (and (nshell.domain.signals:signal= a same)
                    (not (nshell.domain.signals:signal= a other))))))
      ;; Keep the original pairs as fixed inputs; generated pairs vary both fields.
      (expect (equality-p :sigterm 15) :to-be-truthy)
      (expect (nshell.domain.signals:signal=
               (nshell.domain.signals:make-signal :sigterm 15)
               (nshell.domain.signals:make-signal :sigint 2)) :to-be-falsy)
      (check-property (:trials 100)
          ((name-index (gen-in-range 0 1)) (number (gen-in-range 1 64)))
        (equality-p (nth name-index (list :sigint :sigterm)) number))))

  ;; Retained for non-signal arguments and partial-match regression cases.
  (it "signal-equality-rejects-non-signals-and-partial-matches"
    (let ((sigint (nshell.domain.signals:make-signal :sigint 2))
          (same-name (nshell.domain.signals:make-signal :sigint 15))
          (same-number (nshell.domain.signals:make-signal :sigterm 2)))
      (dolist (other (list nil :sigint same-name same-number))
        (expect (nshell.domain.signals:signal= sigint other) :to-be-falsy))
      (expect (nshell.domain.signals:signal= nil sigint) :to-be-falsy)))

  ;; Retained for the specified names and numbers of signal constants.
  (it "known-signal-constants"
    (dolist (expected '( (:sigint . 2) (:sigterm . 15) (:sigcont . 18) (:sigchld . 17)))
      (let ((signal (symbol-value
                     (find-symbol (format nil "+~A+" (car expected))
                                  '#:nshell.domain.signals))))
        (expect (nshell.domain.signals:signal-p signal) :to-be-truthy)
        (expect (car expected) :to-be (nshell.domain.signals:signal-name signal))
        (expect (cdr expected) :to-be (nshell.domain.signals:signal-number signal))))))
