(in-package #:nshell/test)

(describe "completion-argument-grammar"
  (it "hides the exclusive peer of a word typed earlier and nothing else"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--json" "--yaml" "--quiet")
                 :exclusive-options '(("--json" "--yaml")))
      (expect '("--quiet")
              :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "tool" '("--json") '("--yaml" "--quiet")))
      (expect '("--json" "--yaml" "--quiet")
              :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "tool" '() '("--json" "--yaml" "--quiet")))))

  (it "reads an attached option value as its option"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--format" "--raw")
                 :exclusive-options '(("--format" "--raw")))
      (expect '()
              :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "tool" '("--format=json") '("--raw")))))

  (it "keeps filtering after an operand and after a word the grammar rejects"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command
       kb "tool" :flags '("--a" "--b" "--c")
                 :exclusive-options '(("--a" "--b")))
      (expect '("--c")
              :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "tool" '("file.txt" "--a" "--b") '("--a" "--b" "--c")))))

  (it "applies to a command whose facts come from parsed help text"
    (with-empty-completion-knowledge-base (kb)
      (nshell.domain.completion:kb-add-command-from-help
       kb "tool" (format nil "Options:~%  --alpha  first~%  --beta  second~%"))
      (expect '("--alpha" "--beta")
              :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "tool" '() '("--alpha" "--beta")))))

  (it "answers for a knowledge base that has no flag or exclusive group"
    (with-empty-completion-knowledge-base (kb)
      (expect '() :to-equal
              (nshell.domain.completion:kb-grammar-filter-tokens
               kb "none" '() '())))))
