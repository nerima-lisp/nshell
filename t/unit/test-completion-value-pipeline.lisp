(in-package #:nshell/test)

(defun %stage-names (line)
  (with-empty-completion-knowledge-base (kb)
    (completion-texts (nshell.domain.completion:complete kb line))))

(describe "completion-value-pipeline-types"
  (it "offers every stage that takes a list of job records after (jobs)"
    (expect '("count" "first" "select" "sort-by" "take" "to-json" "where")
            :to-equal (sort (%stage-names "(-> (jobs) ") #'string<))
    (expect '("to-json") :to-equal (%stage-names "(-> (jobs) to-j")))

  (it "completes the head of a parenthesised stage the same way"
    (expect '("where") :to-equal (%stage-names "(-> (jobs) (wh"))
    (expect '("select" "sort-by")
            :to-equal (sort (%stage-names "(-> (jobs) (s") #'string<)))

  (it "offers only stages that fit the type left by the previous stage"
    ;; count leaves a number: only the stages that accept any type follow.
    (expect '("to-json") :to-equal (%stage-names "(-> (jobs) count to-"))
    ;; to-json leaves text: only the parsers and to-json follow.
    (expect '("count" "from-json" "from-lines" "from-tsv" "take" "to-json")
            :to-equal (sort (%stage-names "(-> (jobs) to-json ") #'string<))
    ;; from-tsv leaves rows of strings, which to-tsv writes back.
    (expect '("count" "first" "take" "to-json" "to-tsv")
            :to-equal (sort (%stage-names "(-> (pwd) from-tsv ") #'string<))
    ;; dirs is a list of paths, which has no columns to select or sort.
    (expect '() :to-equal (remove-if-not (lambda (name) (member name '("select" "sort-by" "to-tsv" "where") :test #'string=))
                                         (%stage-names "(-> (dirs) "))))

  (it "offers every stage after a source the line does not type"
    (expect 12 :to-equal (length (%stage-names "(-> (my-source) "))))

  (it "does not touch completion outside a pipeline stage position"
    (expect '() :to-equal (remove-if-not (lambda (name) (string= name "where"))
                                         (%stage-names "(echo wh")))
    ;; The source of the pipeline is not a stage position.
    (expect '() :to-equal (remove-if (lambda (name) (string= name ""))
                                     (%stage-names "(-> "))))

  (it "returns no stage when the value cannot take the stage typed before"
    (expect '() :to-equal (%stage-names "(-> (dirs) select "))))

(defun %pipeline-type (text)
  (let ((*package* (find-package :nshell.domain.completion)))
    (read-from-string text)))

(defun %predicted-stages (type-text)
  (let ((kb (nshell.domain.completion:make-empty-knowledge-base)))
    (mapcar (lambda (solution) (cl-prolog-kit:solution-binding
                                (%pipeline-type "?stage") solution))
            (nshell.domain.completion::prove-all
             kb (list (%pipeline-type "stage-result") (%pipeline-type type-text)
                      (%pipeline-type "?stage") (%pipeline-type "?out"))))))

(defun %stage-runs-p (value-source stage-source)
  (handler-case
      (multiple-value-bind (value status)
          (nshell.application:evaluate-reader-result-in-context
           (make-test-shell-context)
           (first (nshell.domain.parsing:read-submission
                   (format nil "(-> ~a ~a)" value-source stage-source)
                   :reader-context :sexp)))
        (declare (ignore value))
        (or (null status) (eql status 0)))
    (error () nil)))

(defun %repl-completion-texts (buffer cursor)
  (with-repl-test-state
    (nshell.presentation::seed-repl-completion-knowledge-base
     nshell.presentation::*kb*)
    (with-repl-input-state (:buffer buffer :cursor-pos cursor)
      (multiple-value-bind (state candidates)
          (nshell.presentation::%refresh-completion-session-state
           nshell.presentation::*input-state*)
        (declare (ignore state))
        (sort (remove "" (completion-texts candidates) :test #'string=)
              #'string<)))))

(describe "completion-value-pipeline-repl-and-cursor"
  (it "reaches the stage hook from the REPL where the role is a host form"
    (expect '("count" "first" "select" "sort-by" "take" "to-json" "where")
            :to-equal (%repl-completion-texts "(-> (jobs) " (length "(-> (jobs) ")))
    (expect '("to-json")
            :to-equal (%repl-completion-texts "(-> (jobs) to-j"
                                              (length "(-> (jobs) to-j"))))

  (it "reads only the text before the cursor"
    (expect '("echo")
            :to-equal (remove-if-not (lambda (name) (string= name "echo"))
                                     (%repl-completion-texts "(ech) (-> (jobs) " 4)))
    (expect '() :to-equal (remove-if-not
                           (lambda (name) (member name '("count" "where" "select") :test #'string=))
                           (%repl-completion-texts "(ech) (-> (jobs) " 4)))
    (expect '("history")
            :to-equal (remove-if-not (lambda (name) (string= name "history"))
                                     (%repl-completion-texts "(-> (hist) (take 3)" 8)))))

(describe "completion-value-pipeline-lexing"
  (it "ignores parentheses and the arrow inside strings and comments"
    (expect '("to-json") :to-equal (%stage-names "(-> (jobs) (where (= :command \")\")) to-j"))
    (expect '("to-json") :to-equal (%stage-names (format nil "(-> (jobs) ; )~%to-j")))
    (expect '() :to-equal (%stage-names "(echo \"(-> (jobs) \" to-j")))

  (it "offers nothing, not the ordinary candidates, when no stage fits"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command kb "grep")
      (multiple-value-bind (candidates applicable-p)
          (nshell.domain.completion:value-pipeline-complete kb "(-> (jobs) (gr")
        (expect '() :to-equal candidates)
        (expect t :to-be applicable-p))
      (expect '() :to-equal
              (completion-texts
               (nshell.domain.completion:complete kb "(-> (jobs) (gr")))
      (expect '() :to-equal
              (completion-texts
               (nshell.domain.completion:complete kb "(-> (dirs) where ")))))

  (it "does not fall back to command names when the stage list is empty"
    (with-seeded-completion-knowledge-base (kb)
      ;; Without the pipeline, "wh" completes to the command which.
      (expect t :to-be
              (and (member "which"
                           (completion-texts (nshell.domain.completion:complete kb "(wh"))
                           :test #'string=)
                   t))
      (expect '() :to-equal
              (completion-texts
               (nshell.domain.completion:complete kb "(-> (dirs) (wh")))
      (expect '() :to-equal (%repl-completion-texts "(-> (dirs) (wh"
                                                    (length "(-> (dirs) (wh")))))

  (it "stays near the plain completion cost on a long single word"
    (with-empty-completion-knowledge-base (kb)
      (let ((small-word (make-string 10000 :initial-element #\a))
            (large-word (make-string 100000 :initial-element #\a))
            (small-cpu-times '())
            (large-cpu-times '())
            (large-wall-times '()))
        (flet ((elapsed (word)
                 (let ((wall-start (get-internal-real-time))
                       (cpu-start (get-internal-run-time)))
                   (loop repeat 20
                         do (nshell.domain.completion:value-pipeline-complete kb word))
                   (values (- (get-internal-run-time) cpu-start)
                           (- (get-internal-real-time) wall-start)))))
          (loop repeat 5
                do (multiple-value-bind (cpu wall) (elapsed small-word)
                     (declare (ignore wall))
                     (push cpu small-cpu-times))
                   (multiple-value-bind (cpu wall) (elapsed large-word)
                     (push cpu large-cpu-times)
                     (push wall large-wall-times)))
          (let ((small (reduce #'min small-cpu-times))
                (large (reduce #'min large-cpu-times))
                (large-wall (reduce #'min large-wall-times)))
            ;; Ten times the input: linear work stays near 10, quadratic near 100.
            (expect (<= large (* 20 (max 1 small))) :to-be-truthy)
            ;; 20 calls a sample, so this still bounds one call by 0.05 seconds.
            (expect (< large-wall internal-time-units-per-second) :to-be-truthy)))))))

(describe "completion-value-pipeline-conformance"
  (it "offers a stage exactly when the stage runs on a value of that type"
    (let ((stages '(("where" "(where (= :id 1))") ("select" "(select :id)")
                    ("sort-by" "(sort-by :id)") ("take" "(take 1)")
                    ("first" "first") ("count" "count") ("to-json" "to-json")
                    ("to-lines" "to-lines") ("to-tsv" "to-tsv")
                    ("from-json" "from-json") ("from-lines" "from-lines")
                    ("from-tsv" "from-tsv")))
          (samples '(("(list (record r))" "(quote ((:id 1) (:id 2)))")
                     ("(list string)" "(quote (\"a\" \"b\"))")
                     ("(list (list string))" "(quote ((\"a\") (\"b\")))")
                     ("string" "(format nil \"1~%\")")
                     ("number" "3"))))
      (let ((mismatches '()))
        (dolist (sample samples)
          (let ((predicted (%predicted-stages (first sample))))
            (dolist (stage stages)
              (let ((name (first stage))
                    (runs (and (%stage-runs-p (second sample) (second stage)) t)))
                (unless (eq runs (and (member name predicted :test #'string=) t))
                  (push (list (first sample) name :runs runs) mismatches))))))
        (expect '() :to-equal (nreverse mismatches))))))
