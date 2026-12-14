(in-package #:nshell/test)

(defun %stage-names (line)
  (with-empty-completion-knowledge-base (kb)
    (completion-texts (nshell.domain.completion:complete kb line))))

(describe "completion-value-pipeline-types"
  (it "offers every stage that takes a list of job records after (jobs)"
    (expect '("count" "first" "select" "sort-by" "take" "to-json" "to-lines" "to-tsv" "where")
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
    (expect '("from-json" "from-lines" "from-tsv" "to-json")
            :to-equal (sort (%stage-names "(-> (jobs) to-json ") #'string<))
    ;; dirs is a list of paths, which has no columns to select or sort.
    (expect '() :to-equal (remove-if-not (lambda (name) (member name '("select" "sort-by" "to-tsv") :test #'string=))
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
