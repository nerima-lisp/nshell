(in-package #:nshell.application)

;;;; Interrupt checks for the Lisp forms the evaluator hands to EVAL.
;;;;
;;;; Compiled code runs none of the evaluator's own checks, so a loop, a
;;;; recursion or a cleanup form of the user would not see a Ctrl-C. SB-WALKER is
;;;; not a public SBCL interface: the tests of this file cover what is used here.

(defun %proper-list-p (value)
  (loop with slow = value
        with fast = value
        do (cond
             ((null fast) (return t))
             ((atom fast) (return nil))
             (t (setf fast (cdr fast))))
           (cond
             ((null fast) (return t))
             ((atom fast) (return nil))
             (t (setf fast (cdr fast) slow (cdr slow))))
           (when (eq fast slow) (return nil))))

(defun %checkpoint-form ()
  (list 'nshell.infrastructure.acl:check-evaluation-interrupt))

(defun %checkpoint-body (body)
  "Return BODY, a list of declarations and forms, with a check before the first
form. A BODY without forms is returned as it is."
  (let ((prefix nil)
        (rest body)
        (documentation-p nil))
    (loop while rest
          do (let ((item (first rest)))
               (cond ((and (consp item) (eq (first item) 'cl:declare)))
                     ((and (stringp item) (rest rest) (not documentation-p))
                      (setf documentation-p t))
                     (t (return)))
               (push item prefix)
               (setf rest (rest rest))))
    (if rest
        (append (reverse prefix) (list (%checkpoint-form)) rest)
        body)))

(defun %checkpoint-function (form prefix-length)
  "Return FORM, whose lambda list follows PREFIX-LENGTH elements, with a check at
the start of the function body. A malformed FORM is returned as it is."
  (if (and (%proper-list-p form)
           (< prefix-length (length form))
           (listp (nth prefix-length form)))
      (let* ((body (nthcdr (1+ prefix-length) form))
             (new-body (%checkpoint-body body)))
        (if (eq body new-body)
            form
            (append (subseq form 0 (1+ prefix-length)) new-body)))
      form))

(defun %checkpoint-local-functions (form)
  (if (and (%proper-list-p form)
           (%proper-list-p (second form)))
      (let ((definitions
              (mapcar (lambda (definition) (%checkpoint-function definition 1))
                      (second form))))
        (if (every #'eq definitions (second form))
            form
            (list* (first form) definitions (cddr form))))
      form))

(defun %checkpoint-tagbody (form)
  (if (and (%proper-list-p form)
           (some #'atom (rest form)))
      (cons (first form)
            (loop for item in (rest form)
                  collect item
                  when (typep item '(or symbol integer))
                    collect (%checkpoint-form)))
      form))

(defun %checkpoint-unwind-protect (form)
  "Return FORM and the UNWIND-PROTECT form made inside it, or NIL. The check is
the last cleanup form, where a RETURN-FROM out of the protected form cannot skip
it."
  (if (and (%proper-list-p form) (cddr form))
      (let* ((outer (gensym "OUTER"))
             (cleanup `(unwind-protect (progn ,@(cddr form))
                         (nshell.infrastructure.acl:leave-evaluation-cleanup
                          ,outer))))
        (values `(unwind-protect ,(second form)
                   (let ((,outer (nshell.infrastructure.acl:enter-evaluation-cleanup)))
                     ,cleanup)
                   ,(%checkpoint-form))
                cleanup))
      (values form nil)))

(defun %checkpoint-walked-form (form)
  (if (symbolp (first form))
      (case (first form)
        (cl:tagbody (%checkpoint-tagbody form))
        (cl:lambda (%checkpoint-function form 1))
        ((cl:defun sb-int:named-lambda) (%checkpoint-function form 2))
        ((cl:flet cl:labels) (%checkpoint-local-functions form))
        (cl:unwind-protect (%checkpoint-unwind-protect form))
        (t form))
      form))

(defun insert-evaluation-checkpoints (form &optional variables)
  "Return FORM with an interrupt check after every label, at the start of every
function and at the end of every cleanup form. VARIABLES are bound around FORM.
A FORM that the walker rejects or warns about is returned as it is, so that EVAL
reports it."
  (if (atom form)
      form
      (let ((made (make-hash-table :test #'eq)))
        (flet ((walk (subform context environment)
                 (declare (ignore environment))
                 (cond
                   ((not (and (eq context :eval)
                              (consp subform)
                              (not (gethash subform made))))
                    subform)
                   ;; The walker would give a last variable without a value NIL.
                   ((and (eq (first subform) 'cl:setq)
                         (oddp (length (rest subform))))
                    (values subform t))
                   (t
                    (multiple-value-bind (new-form inner)
                        (%checkpoint-walked-form subform)
                      ;; The walker walks a form it gets back once more.
                      (setf (gethash new-form made) t)
                      (when inner
                        (setf (gethash inner made) t))
                      new-form)))))
          (let ((checked
                  (handler-case
                      ;; Keep every expansion, so that EVAL does not run the
                      ;; user's macros a second time.
                      (let ((sb-walker::*walk-form-expand-macros-p* t))
                        (third (sb-walker:walk-form `(let ,variables ,form) nil #'walk)))
                    ((or error warning sb-c::compiler-error) ()
                      form))))
            (if (eq checked form)
                form
                ;; The macros in CHECKED are expanded, so the compiler would
                ;; report the unreachable parts of LOOP as the user's code.
                `(locally (declare (sb-ext:muffle-conditions
                                    sb-ext:code-deletion-note))
                   ,checked)))))))
