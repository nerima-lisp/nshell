(in-package #:nshell/test)

;;; Shared generators for the execution/pipeline branch properties.

(defun gen-exec-pbt-integer (&key (max 255))
  (make-pbt-generator
   (lambda (rng) (pbt-random-below rng (1+ max)))
   :shrink (lambda (number)
             (when (and (integerp number) (<= 0 number max))
               (remove number (list 0 (truncate number 2)) :test #'eql)))
   :name :exec-pbt-integer))

(defun gen-exec-pbt-integer-list (&key (min-length 0) (max-length 6))
  (%pbt-list-of (pbt-weave-generator (gen-exec-pbt-integer))
                :min-length min-length :max-length max-length
                :name :exec-pbt-integer-list))

(defun gen-exec-pbt-resource ()
  "A fake process-substitution resource plist tagged :OK or :ERROR."
  (make-pbt-generator
   (lambda (rng)
     (list (if (zerop (pbt-random-below rng 2)) :ok :error)
           (pbt-random-below rng 16)))
   :shrink (lambda (resource)
             (when (and (consp resource) (member (first resource) '(:ok :error)))
               (remove resource (list (list :ok 0) (list (first resource) 0))
                       :test #'equal)))
   :name :exec-pbt-resource))

(defun gen-exec-pbt-resource-list (&key (max-length 5))
  (%pbt-list-of (pbt-weave-generator (gen-exec-pbt-resource))
                :max-length max-length :name :exec-pbt-resource-list))

(defun gen-exec-pbt-status ()
  "A pipeline status: nil (unknown) or 0..255."
  (make-pbt-generator
   (lambda (rng) (if (zerop (pbt-random-below rng 5)) nil (pbt-random-below rng 256)))
   :shrink (lambda (status)
             (when (or (null status) (and (integerp status) (<= 0 status 255)))
               (remove status (list 0 nil) :test #'eql)))
   :name :exec-pbt-status))

(defun gen-exec-pbt-status-list (&key (max-length 6))
  (%pbt-list-of (pbt-weave-generator (gen-exec-pbt-status))
                :max-length max-length :name :exec-pbt-status-list))

(defun gen-exec-pbt-process-substitution-ast ()
  "A nil, command-node or two-stage pipeline-node AST."
  (let ((word (cl-weave::property-generator-produce
               (pbt-weave-generator (gen-shell-word)))))
    (make-pbt-generator
     (lambda (rng)
       (ecase (pbt-random-below rng 3)
         (0 nil)
         (1 (nshell.domain.parsing:make-command-node (funcall word rng) nil))
         (2 (nshell.domain.parsing:make-pipeline-node
             (list (nshell.domain.parsing:make-command-node (funcall word rng) nil)
                   (nshell.domain.parsing:make-command-node (funcall word rng) nil))))))
     :shrink (lambda (ast) (when ast (list nil)))
     :name :exec-pbt-process-substitution-ast)))

;;; Pure or fully mocked check functions shared by fixed rows and properties.

(defun %exec-pbt-process-substitution-spec-model-p (value)
  (and (stringp value)
       (>= (length value) 3)
       (member (char value 0) '(#\< #\>))
       (char= (char value 1) #\()
       (char= (char value (1- (length value))) #\))))

(defun %exec-pbt-substitution-classified-p (value)
  "Spec-p matches the character model and, for a spec, direction matches char 0."
  (and (eq (%exec-pbt-process-substitution-spec-model-p value)
           (nshell.application::%process-substitution-spec-p value))
       (or (not (%exec-pbt-process-substitution-spec-model-p value))
           (eq (if (char= (char value 0) #\<) :input :output)
               (nshell.application::%process-substitution-direction value)))))

(defun %exec-pbt-process-substitution-error-renders-p (message)
  (equal (format nil "nshell: process substitution: ~a~%" message)
         (nshell.application::%process-substitution-error message)))

(defun %exec-pbt-inner-commands-hold-p (ast)
  (let ((commands (nshell.application::%process-substitution-inner-commands ast)))
    (cond ((nshell.domain.parsing:command-node-p ast)
           (and (= 1 (length commands)) (eq ast (first commands))))
          ((nshell.domain.parsing:pipeline-node-p ast)
           (and (equal (nshell.domain.parsing:pipeline-node-commands ast) commands)
                (every #'nshell.domain.parsing:command-node-p commands)))
          (t (null commands)))))

(defun %exec-pbt-release-attempts-p (resources)
  (let ((released nil))
    (with-temporary-function
        ('nshell.infrastructure.acl:release-process-substitution-fd
         (lambda (resource)
           (push resource released)
           (when (eq :error (first resource)) (error "release failure"))))
      (nshell.application::%release-process-substitution-resources resources))
    (equal resources (nreverse released))))

(defun %exec-pbt-finish-and-abort-p (resources)
  (let ((waited nil) (released nil) (closed nil))
    (with-temporary-functions
        (('nshell.infrastructure.acl:wait-process-substitution
          (lambda (resource)
            (push resource waited)
            (when (eq :error (first resource)) (error "wait failure"))))
         ('nshell.infrastructure.acl:release-process-substitution-fd
          (lambda (resource)
            (push resource released)
            (when (eq :error (first resource)) (error "release failure"))))
         ('nshell.infrastructure.acl:close-process-substitution
          (lambda (resource)
            (push resource closed)
            (when (eq :error (first resource)) (error "close failure")))))
      (nshell.application::%finish-process-substitution-resources resources)
      (nshell.application::%abort-process-substitution-resources resources))
    (and (equal resources (nreverse waited))
         (equal resources (nreverse released))
         (equal resources (nreverse closed)))))

(defun %exec-pbt-resource-fds-p (fds)
  (let ((resources
          (mapcar (lambda (fd)
                    (nshell.infrastructure.acl::%make-process-substitution-resource
                     "/dev/fd/test" fd nil))
                  fds)))
    (equal fds (nshell.application::%process-substitution-resource-fds resources))))

(defun %exec-pbt-reaps-after-interruption-p (processes)
  (let* ((resource (nshell.infrastructure.acl::%make-process-substitution-resource
                    "/dev/fd/test" nil processes))
         (terminated nil)
         (caught nil))
    (with-temporary-functions
        (('nshell.infrastructure.acl::%wait-pipeline-processes
          (lambda (children) (declare (ignore children)) (error "interrupted wait")))
         ('nshell.infrastructure.acl::%terminate-pipeline-processes
          (lambda (children) (push children terminated))))
      (handler-case (nshell.infrastructure.acl:wait-process-substitution resource)
        (error (condition) (setf caught condition)))
      (let ((after-error
              (and caught
                   (null (nshell.infrastructure.acl::process-substitution-resource-processes resource))
                   (equal (list processes) terminated))))
        (nshell.infrastructure.acl:close-process-substitution resource)
        (and after-error (equal (list processes) terminated))))))

(defun %exec-pbt-preserves-result-values-p (processes code)
  (let* ((resource (nshell.infrastructure.acl::%make-process-substitution-resource
                    "/dev/fd/test" nil processes))
         (waited nil)
         (terminated nil))
    (with-temporary-functions
        (('nshell.infrastructure.acl::%wait-pipeline-processes
          (lambda (children)
            (push children waited)
            (values code (list code))))
         ('nshell.infrastructure.acl::%terminate-pipeline-processes
          (lambda (children) (push children terminated))))
      (let ((first-values
              (multiple-value-list
               (nshell.infrastructure.acl:wait-process-substitution resource))))
        (and (equal (list code (list code)) first-values)
             (null (nshell.infrastructure.acl::process-substitution-resource-processes resource))
             (equal (list processes) waited)
             (eql 0 (nshell.infrastructure.acl:wait-process-substitution resource))
             (progn
               (nshell.infrastructure.acl:close-process-substitution resource)
               (null terminated)))))))

(defun %exec-pbt-exit-status-matches-p (statuses pipefail-p expected)
  (equal expected
         (nshell.application::%source-pipeline-exit-status statuses pipefail-p)))

(defun %exec-pbt-pipefail-status (statuses)
  "Independent model: first non-zero status from the left, or 0."
  (cond ((endp statuses) 0)
        ((zerop (first statuses)) (%exec-pbt-pipefail-status (rest statuses)))
        (t (first statuses))))

(defun %exec-pbt-last-status (statuses)
  "Independent model: last status, or 0."
  (cond ((endp statuses) 0)
        ((endp (rest statuses)) (first statuses))
        (t (%exec-pbt-last-status (rest statuses)))))

(defun %exec-pbt-records-statuses-p (context statuses)
  (let ((returned (nshell.application::%record-pipeline-statuses context statuses)))
    (and (equal (or statuses (list 0)) returned)
         (equal (mapcar (lambda (status) (princ-to-string (or status 0)))
                        (or statuses (list 0)))
                (nshell.domain.environment:env-get-values
                 (nshell.application:shell-context-environment context)
                 "pipestatus")))))

(describe "execute-pipeline-branch-tests"
  ;; Retained: fixed boundary table for spec-p and direction; the generated
  ;; properties beside it cover arbitrary shapes and valid specs.
  (it "process-substitution-spec-and-direction-are-classified"
    (expect (nshell.application::%process-substitution-spec-p nil) :to-be-falsy)
    (expect (nshell.application::%process-substitution-spec-p "") :to-be-falsy)
    (expect (nshell.application::%process-substitution-spec-p "<(") :to-be-falsy)
    (expect (nshell.application::%process-substitution-spec-p "<(printf") :to-be-falsy)
    (expect (nshell.application::%process-substitution-spec-p "<(printf)") :to-be-truthy)
    (expect (nshell.application::%process-substitution-spec-p ">(printf)") :to-be-truthy)
    (expect (nshell.application::%process-substitution-spec-p "x(printf)") :to-be-falsy)
    (expect :input :to-be (nshell.application::%process-substitution-direction "<(printf)"))
    (expect :output :to-be (nshell.application::%process-substitution-direction ">(printf)")))
  ;; Retained: no mutation comparison was run for the formatter or the
  ;; cond-based inner-commands split under the time cap; the fixed pure inputs
  ;; stay beside the generated properties.
  (it "process-substitution-error-and-inner-commands-are-pure"
    (expect (format nil "nshell: process substitution: ~a~%" "failed") :to-equal (nshell.application::%process-substitution-error "failed"))
    (with-complete-ast (command "echo hi")
      (expect (list command)
              :to-equal
              (nshell.application::%process-substitution-inner-commands command)))
    (with-complete-ast (pipeline "echo hi | cat")
      (expect 2
              :to-equal
              (length (nshell.application::%process-substitution-inner-commands pipeline))))
    (expect (nshell.application::%process-substitution-inner-commands nil) :to-be-null))
  ;; Retained: no mutation comparison was run for the mocked best-effort
  ;; release under the time cap; the fixed ordering row stays beside the
  ;; generated property.
  (it "process-substitution-resource-cleanup-is-best-effort"
    (let ((released nil))
      (with-temporary-functions
          (((quote nshell.infrastructure.acl:release-process-substitution-fd)
            (lambda (resource)
              (push resource released)
              (when (eq resource :bad)
                (error "release failure")))))
        (nshell.application::%release-process-substitution-resources
         (list :first :bad :last)))
      (expect (list :last :bad :first) :to-equal released)))
  ;; Retained: no mutation comparison was run for the mocked finish/abort
  ;; ordering under the time cap; the fixed rows stay beside the generated
  ;; property.
  (it "process-substitution-finish-and-abort-release-all-resources"
    (let ((waited nil)
          (released nil)
          (closed nil))
      (with-temporary-functions
          (((quote nshell.infrastructure.acl:wait-process-substitution)
            (lambda (resource)
              (push resource waited)
              (when (eq resource :bad)
                (error "wait failure"))))
           ((quote nshell.infrastructure.acl:release-process-substitution-fd)
            (lambda (resource)
              (push resource released)))
           ((quote nshell.infrastructure.acl:close-process-substitution)
            (lambda (resource)
              (push resource closed))))
        (nshell.application::%finish-process-substitution-resources (list :ok :bad))
        (nshell.application::%abort-process-substitution-resources (list :left :right)))
      (expect (list :bad :ok) :to-equal waited)
      (expect (list :bad :ok) :to-equal released)
      (expect (list :right :left) :to-equal closed)))
  ;; Retained: no mutation comparison was run for the fd projection under the
  ;; time cap; the fixed (3 4) row stays beside the generated property.
  (it "process-substitution-resource-fds-project-in-order"
    (with-temporary-function
        ((quote nshell.infrastructure.acl:process-substitution-resource-fd)
         (lambda (resource)
           (getf resource :fd)))
      (expect (list 3 4)
              :to-equal
              (nshell.application::%process-substitution-resource-fds
               (list (list :fd 3) (list :fd 4))))))
  ;; Retained: control-ok=NIL for wait-process-substitution on this example
  ;; (the :to-throw assertion catches the injected failure), so deletion has no
  ;; evidence; the property beside it pins the same reaping contract over
  ;; generated process lists.
  (it "wait-process-substitution-reaps-children-after-interruption"
    (let* ((processes (list :child))
           (resource (nshell.infrastructure.acl::%make-process-substitution-resource
                      "/dev/fd/test" nil processes))
           (terminated nil))
      (with-temporary-functions
          (('nshell.infrastructure.acl::%wait-pipeline-processes
            (lambda (children)
              (expect processes :to-be children)
              (error "interrupted wait")))
           ('nshell.infrastructure.acl::%terminate-pipeline-processes
            (lambda (children) (push children terminated))))
        (expect (lambda ()
                  (nshell.infrastructure.acl:wait-process-substitution resource))
                :to-throw 'error)
        (expect (list processes) :to-equal terminated)
        (expect (nshell.infrastructure.acl::process-substitution-resource-processes
                 resource)
                :to-be-null)
        (nshell.infrastructure.acl:close-process-substitution resource)
        (expect (list processes) :to-equal terminated))))

  ;; Property: for a generated positive process group id, SIGCONT is sent to
  ;; the negated group and a delivery error leaves the wait continuing.
  (it "continues-stopped-process-and-ignores-delivery-errors"
    (flet ((continues-p (pgid)
             (let ((calls nil))
               (with-temporary-function
                   ('nshell.infrastructure.acl:kill-process
                    (lambda (pid signal)
                      (push (list pid signal) calls)
                      (error "signal delivery failure")))
                 (and (eq :continue-wait
                          (nshell.application::%continue-stopped-external-process pgid))
                      (equal (list (list (- pgid) :sigcont)) (nreverse calls)))))))
      (expect t :to-be (continues-p 4321))
      (check-property (:trials 50) ((pgid (gen-in-range 1 1000000)))
        (continues-p pgid))))

  ;; Property: spec-p agrees with the character model and direction with the
  ;; opening character; generated messages keep the fixed error template.
  (it "process-substitution-spec-and-direction-match-generated-shapes"
    (dolist (value (list nil "" "<(" "<(printf" "<()" "<(printf)" ">(printf)" "x(printf)"))
      (expect t :to-be (%exec-pbt-substitution-classified-p value)))
    (check-property (:trials 100)
        ((value (gen-string :min-length 0 :max-length 6 :characters "<>()x")))
      (%exec-pbt-substitution-classified-p value))
    (check-property (:trials 50)
        ((opening (gen-in-range 0 1))
         (payload (gen-string :min-length 0 :max-length 6 :characters "x <>()")))
      (%exec-pbt-substitution-classified-p
       (format nil "~c(~a)" (if (zerop opening) #\< #\>) payload))))

  ;; Property: error text is the fixed prefix plus the generated payload, and
  ;; inner-commands decomposes command/pipeline/nil ASTs.
  (it "process-substitution-pure-helpers-accept-generated-inputs"
    (expect t :to-be (%exec-pbt-process-substitution-error-renders-p "failed"))
    (with-complete-ast (command "echo hi")
      (expect t :to-be (%exec-pbt-inner-commands-hold-p command)))
    (with-complete-ast (pipeline "echo hi | cat")
      (expect t :to-be (%exec-pbt-inner-commands-hold-p pipeline)))
    (expect t :to-be (%exec-pbt-inner-commands-hold-p nil))
    (check-property (:trials 50) ((message (gen-string :max-length 16)))
      (%exec-pbt-process-substitution-error-renders-p message))
    (check-property (:trials 50) ((ast (gen-exec-pbt-process-substitution-ast)))
      (%exec-pbt-inner-commands-hold-p ast)))

  ;; Property: release attempts every generated resource exactly once, in order,
  ;; even when one release signals.
  (it "process-substitution-release-attempts-every-generated-resource"
    (expect t :to-be (%exec-pbt-release-attempts-p '((:ok 1) (:error 2) (:ok 3))))
    (check-property (:trials 50) ((resources (gen-exec-pbt-resource-list)))
      (%exec-pbt-release-attempts-p resources)))

  ;; Property: finish waits and releases every generated resource, abort closes
  ;; every one, and an error on one resource does not skip the others.
  (it "process-substitution-finish-and-abort-cover-generated-resources"
    (expect t :to-be (%exec-pbt-finish-and-abort-p '((:ok 1) (:error 2))))
    (check-property (:trials 50) ((resources (gen-exec-pbt-resource-list)))
      (%exec-pbt-finish-and-abort-p resources)))

  ;; Property: the fd projection is the identity on generated descriptor lists.
  (it "process-substitution-fds-project-generated-descriptors"
    (expect t :to-be (%exec-pbt-resource-fds-p '(3 4)))
    (check-property (:trials 50) ((fds (gen-exec-pbt-integer-list)))
      (%exec-pbt-resource-fds-p fds)))

  ;; Property: after an interrupted wait the generated children are terminated
  ;; once, the slot is cleared, and the later close is a no-op.
  (it "wait-process-substitution-reaps-after-interrupted-wait"
    (expect t :to-be (%exec-pbt-reaps-after-interruption-p '(:child)))
    (check-property (:trials 50) ((processes (gen-exec-pbt-integer-list :min-length 1)))
      (%exec-pbt-reaps-after-interruption-p processes)))

  ;; Property: the wait's generated exit code and status list come back
  ;; unchanged, the slot is cleared, and the later close does not terminate.
  (it "wait-process-substitution-preserves-generated-result-values"
    (expect t :to-be (%exec-pbt-preserves-result-values-p '(:child) 7))
    (check-property (:trials 50)
        ((processes (gen-exec-pbt-integer-list :min-length 1))
         (code (gen-in-range 0 255)))
      (%exec-pbt-preserves-result-values-p processes code)))

  ;; Property: with pipefail the result is the first non-zero generated status
  ;; (0 when all are zero); without it the result is the last status.
  (it "source-pipeline-exit-status-follows-pipefail-model"
    (expect t :to-be (%exec-pbt-exit-status-matches-p '(0 2) nil 2))
    (expect t :to-be (%exec-pbt-exit-status-matches-p '(0 2 0) t 2))
    (expect t :to-be (%exec-pbt-exit-status-matches-p '(0 0) t 0))
    (expect t :to-be (%exec-pbt-exit-status-matches-p '(2 0 3) t 2))
    (expect t :to-be (%exec-pbt-exit-status-matches-p '(2 0 3) nil 3))
    (expect t :to-be (%exec-pbt-exit-status-matches-p nil nil 0))
    (check-property (:trials 50)
        ((statuses (gen-exec-pbt-integer-list))
         (pipefail (gen-in-range 0 1)))
      (let ((pipefail-p (plusp pipefail)))
        (%exec-pbt-exit-status-matches-p
         statuses pipefail-p
         (if pipefail-p
             (%exec-pbt-pipefail-status statuses)
             (%exec-pbt-last-status statuses))))))

  ;; Retained: the mutant survives both the old example and the property, so
  ;; the comparison showed no difference; the fixed normalization table is the
  ;; contract and is kept as a regression input.
  (it "records-pipeline-statuses-as-normalized-environment-values"
    (let ((context (make-test-builtins-context)))
      (expect (list 0) :to-equal
              (nshell.application::%record-pipeline-statuses context nil))
      (expect (list "0") :to-equal
              (nshell.domain.environment:env-get-values
               (nshell.application:shell-context-environment context)
               "pipestatus"))
      (expect (list 2 nil 7) :to-equal
              (nshell.application::%record-pipeline-statuses context (list 2 nil 7)))
      (expect (list "2" "0" "7") :to-equal
              (nshell.domain.environment:env-get-values
               (nshell.application:shell-context-environment context)
               "pipestatus"))))

  ;; Property: the returned statuses are unchanged and the pipestatus binding
  ;; normalizes nil to \"0\" for generated status lists.
  (it "records-pipeline-statuses-normalizes-generated-statuses"
    (let ((context (make-test-builtins-context)))
      (expect t :to-be (%exec-pbt-records-statuses-p context nil))
      (expect (list "0") :to-equal
              (nshell.domain.environment:env-get-values
               (nshell.application:shell-context-environment context)
               "pipestatus"))
      (expect t :to-be (%exec-pbt-records-statuses-p context '(2 nil 7)))
      (expect (list "2" "0" "7") :to-equal
              (nshell.domain.environment:env-get-values
               (nshell.application:shell-context-environment context)
               "pipestatus"))
      (check-property (:trials 50) ((statuses (gen-exec-pbt-status-list)))
        (%exec-pbt-records-statuses-p context statuses)))))
