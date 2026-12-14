(in-package #:nshell/test)

(defun %grammar-filter (kb typed candidates)
  (nshell.domain.completion:kb-grammar-filter-tokens kb "tool" typed candidates))

(describe "completion-argument-grammar"
  (it "hides the exclusive peer of a word typed earlier and nothing else"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--json" "--yaml" "--quiet")
                 :exclusive-options '(("--json" "--yaml")))
      (expect '("--quiet") :to-equal
              (%grammar-filter kb '("--json") '("--yaml" "--quiet")))
      (expect '("--json" "--yaml" "--quiet") :to-equal
              (%grammar-filter kb '() '("--json" "--yaml" "--quiet")))))

  (it "reads an attached option value as its option"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--format" "--raw")
                 :exclusive-options '(("--format" "--raw")))
      (expect '() :to-equal (%grammar-filter kb '("--format=json") '("--raw")))))

  (it "keeps filtering after an operand and after a word the grammar rejects"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--a" "--b" "--c")
                 :exclusive-options '(("--a" "--b")))
      (expect '("--c") :to-equal
              (%grammar-filter kb '("file.txt" "--a" "--b") '("--a" "--b" "--c")))))

  (it "uses flags learned from help text as the grammar's words"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command-from-help
       kb "tool" (format nil "Options:~%  --alpha  first~%  --beta  second~%"))
      (expect '("--alpha" "--beta") :to-equal
              (%grammar-filter kb '() '("--alpha" "--beta")))
      ;; The group is registered apart from the help text; only flags the help
      ;; text added make --alpha a typed flag that excludes --beta.
      (nshell.domain.completion:kb-add-command
       kb "tool" :exclusive-options '(("--alpha" "--beta")))
      (expect '() :to-equal (%grammar-filter kb '("--alpha") '("--beta")))
      (expect '("--beta") :to-equal (%grammar-filter kb '("--gamma") '("--beta")))))

  (it "defines the predicates the grammar reads in a knowledge base with no flag"
    (with-empty-completion-knowledge-base (kb)
      (let ((rulebase (nshell.domain.completion::completion-rulebase kb)))
        (expect '() :to-equal
                (cl-prolog-kit:query-prolog rulebase '(nshell.domain.completion::exclusive-group "none" ?group)))
        (expect '() :to-equal
                (cl-prolog-kit:query-prolog rulebase '(nshell.domain.completion::has-flag "none" ?flag))))))

  (it "keeps every candidate when the inference budget runs out"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--a" "--b" "--c")
                 :exclusive-options '(("--a" "--b")))
      (let ((nshell.domain.completion::*grammar-max-inferences* 1))
        (expect '("--b" "--c") :to-equal
                (%grammar-filter kb '("--a") '("--b" "--c"))))))

  (it "hides a flag excluded by an earlier word however many operands precede it"
    (with-empty-completion-knowledge-base (kb)
      (let ((flags (loop for index below 200 collect (format nil "--f~3,'0d" index))))
        (nshell.domain.completion:kb-add-command
         kb "tool" :flags flags :exclusive-options '(("--f000" "--f001")))
        (expect (cddr flags) :to-equal
                (%grammar-filter
                 kb
                 (append '("--f000") (loop for index below 120 collect (format nil "file~d" index)))
                 flags))))))
