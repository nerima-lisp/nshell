(in-package #:nshell/test)

(defun %exec-pbt-pipeline-commands (words)
  "Turn generated WORDS into COMMAND values for a pipeline."
  (mapcar (lambda (word) (nshell.domain.execution:make-command word)) words))

(defun %exec-pbt-pipeline-shape-p (words)
  "Empty-p, single-command-p and length are exact functions of the command count."
  (let* ((commands (%exec-pbt-pipeline-commands words))
         (pipe (apply #'nshell.domain.execution:make-pipeline commands)))
    (and (eq (null words) (nshell.domain.execution:pipeline-empty-p pipe))
         (eq (= (length words) 1)
             (nshell.domain.execution:pipeline-single-command-p pipe))
         (= (length words) (nshell.domain.execution:pipeline-length pipe)))))

(defun %exec-pbt-pipeline-commands-copy-p (commands)
  "Mutating the accessor result never reaches the pipeline's command list."
  (let* ((pipe (apply #'nshell.domain.execution:make-pipeline commands))
         (copy (nshell.domain.execution:pipeline-commands pipe)))
    (setf (car copy) :mutated)
    (and (equal commands (nshell.domain.execution:pipeline-commands pipe))
         (= (length commands) (nshell.domain.execution:pipeline-length pipe)))))

(defun %exec-pbt-pipeline-plan-topology-p (commands)
  "Stage order and both pipe flags are determined by the stage index."
  (let* ((pipe (apply #'nshell.domain.execution:make-pipeline commands))
         (plan (nshell.domain.execution:make-pipeline-plan pipe))
         (count (length commands)))
    (and (= count (nshell.domain.execution:pipeline-plan-stage-count plan))
         (equal commands (nshell.domain.execution:pipeline-plan-commands plan))
         (loop for index below count
               always (eq (plusp index)
                          (nshell.domain.execution:pipeline-plan-stage-piped-input-p plan index)))
         (loop for index below count
               always (eq (< index (1- count))
                          (nshell.domain.execution:pipeline-plan-stage-piped-output-p plan index))))))

(defun %exec-pbt-pipeline-plan-commands-copy-p (commands)
  "Mutating the plan accessor result never reaches the plan's stage commands."
  (let* ((plan (nshell.domain.execution:make-pipeline-plan
                (apply #'nshell.domain.execution:make-pipeline commands)))
         (copy (nshell.domain.execution:pipeline-plan-commands plan)))
    (setf (car copy) :mutated)
    (equal commands (nshell.domain.execution:pipeline-plan-commands plan))))

(defun %exec-pbt-pipeline-plan-index-rejected-p (commands index)
  "Both stage predicates refuse INDEX outside the plan's stage range."
  (let ((plan (nshell.domain.execution:make-pipeline-plan
               (apply #'nshell.domain.execution:make-pipeline commands))))
    (and (handler-case
             (progn (nshell.domain.execution:pipeline-plan-stage-piped-input-p plan index) nil)
           (error () t))
         (handler-case
             (progn (nshell.domain.execution:pipeline-plan-stage-piped-output-p plan index) nil)
           (error () t)))))

(describe "pipeline-plan-tests"
  ;; Retained: the pipeline-empty-p comparison reported 0 mutants, so deletion
  ;; has no evidence; the shape property covers the same predicate over
  ;; generated command counts.
  (it "empty-pipeline-detected"
    (let ((pipe (nshell.domain.execution:make-pipeline)))
      (expect (nshell.domain.execution:pipeline-empty-p pipe) :to-be-truthy)))

  ;; Retained: the pipeline-commands comparison reported 0 mutants, so deletion
  ;; has no evidence; the accessor-copy property beside it generalizes the
  ;; concrete mutation check.
  (it "pipeline-command-list-is-domain-owned"
    (let* ((cmd1 (nshell.domain.execution:make-command "printf" '("foo")))
           (cmd2 (nshell.domain.execution:make-command "grep" '("f")))
           (pipe (nshell.domain.execution:make-pipeline cmd1 cmd2))
           (commands (nshell.domain.execution:pipeline-commands pipe)))
      (setf (car commands) :mutated)
      (expect (list cmd1 cmd2) :to-equal (nshell.domain.execution:pipeline-commands pipe))
      (expect 2 :to-equal (nshell.domain.execution:pipeline-length pipe))))

  ;; Retained: no mutation evidence for pipeline-plan-commands (comparison not
  ;; run under the time cap); the plan accessor-copy property generalizes the
  ;; concrete mutation check.
  (it "pipeline-plan-command-list-is-domain-owned"
    (let* ((cmd1 (nshell.domain.execution:make-command "printf" '("foo")))
           (cmd2 (nshell.domain.execution:make-command "grep" '("f")))
           (plan (nshell.domain.execution:make-pipeline-plan
                  (nshell.domain.execution:make-pipeline cmd1 cmd2)))
           (commands (nshell.domain.execution:pipeline-plan-commands plan)))
      (setf (car commands) :mutated)
      (expect (list cmd1 cmd2) :to-equal (nshell.domain.execution:pipeline-plan-commands plan))))

  ;; Retained: control-ok=NIL for %pipeline-plan-stage-at (the :to-throw
  ;; assertions catch the injected failure), so deletion has no evidence; the
  ;; property beside it checks the boundary indexes -1, count, count+1 and
  ;; the non-integer :first.
  (it "pipeline-plan-rejects-invalid-stage-indexes"
    (let* ((cmd (nshell.domain.execution:make-command "printf" '("foo")))
           (plan (nshell.domain.execution:make-pipeline-plan
                  (nshell.domain.execution:make-pipeline cmd))))
      (dolist (index '(-1 1 :first))
        (expect (lambda () (nshell.domain.execution:pipeline-plan-stage-piped-input-p plan index)) :to-throw 'error)
        (expect (lambda () (nshell.domain.execution:pipeline-plan-stage-piped-output-p plan index)) :to-throw 'error))))

  ;; Property: empty-p, single-command-p and length are exact functions of the
  ;; generated command count; fixed rows keep the empty and one-command cases.
  (it "pipeline-shape-predicates-follow-command-count"
    (expect t :to-be (%exec-pbt-pipeline-shape-p nil))
    (expect t :to-be (%exec-pbt-pipeline-shape-p '("ls")))
    (check-property (:trials 50)
        ((words (gen-shell-word-list :min-words 0 :max-words 6 :quoted-probability 0)))
      (%exec-pbt-pipeline-shape-p words)))

  ;; Property: mutating the accessor's copy leaves the pipeline's own command
  ;; list unchanged, for generated command lists.
  (it "pipeline-commands-accessor-returns-a-copy"
    (let ((cmd1 (nshell.domain.execution:make-command "printf" '("foo")))
          (cmd2 (nshell.domain.execution:make-command "grep" '("f"))))
      (expect t :to-be (%exec-pbt-pipeline-commands-copy-p (list cmd1 cmd2))))
    (check-property (:trials 50)
        ((words (gen-shell-word-list :min-words 1 :max-words 6 :quoted-probability 0)))
      (%exec-pbt-pipeline-commands-copy-p (%exec-pbt-pipeline-commands words))))

  ;; Property: for any stage count, stage order is preserved and stdin/stdout
  ;; pipes are :pipe exactly for non-first / non-last stages.
  (it "pipeline-plan-topology-follows-stage-index"
    (let ((cmd1 (nshell.domain.execution:make-command "printf" '("foo")))
          (cmd2 (nshell.domain.execution:make-command "grep" '("f"))))
      (expect t :to-be (%exec-pbt-pipeline-plan-topology-p (list cmd1 cmd2))))
    (check-property (:trials 50)
        ((words (gen-shell-word-list :min-words 0 :max-words 6 :quoted-probability 0)))
      (%exec-pbt-pipeline-plan-topology-p (%exec-pbt-pipeline-commands words))))

  ;; Property: mutating the plan accessor's copy leaves the planned stage
  ;; commands unchanged, for generated command lists.
  (it "pipeline-plan-commands-accessor-returns-a-copy"
    (let ((cmd1 (nshell.domain.execution:make-command "printf" '("foo")))
          (cmd2 (nshell.domain.execution:make-command "grep" '("f"))))
      (expect t :to-be (%exec-pbt-pipeline-plan-commands-copy-p (list cmd1 cmd2))))
    (check-property (:trials 50)
        ((words (gen-shell-word-list :min-words 1 :max-words 6 :quoted-probability 0)))
      (%exec-pbt-pipeline-plan-commands-copy-p (%exec-pbt-pipeline-commands words))))

  ;; Property: the boundary indexes -1, count, count+1 and the non-integer
  ;; :first are refused by both stage predicates.
  (it "pipeline-plan-rejects-every-invalid-stage-index"
    (check-property (:trials 50)
        ((words (gen-shell-word-list :min-words 0 :max-words 6 :quoted-probability 0))
         (kind (gen-in-range 0 3)))
      (let* ((commands (%exec-pbt-pipeline-commands words))
             (count (length commands))
             (index (case kind
                      (0 -1)
                      (1 count)
                      (2 (1+ count))
                      (t :first))))
        (%exec-pbt-pipeline-plan-index-rejected-p commands index)))))
