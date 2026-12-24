(in-package #:nshell/test)

;;; Property-test helpers for parser sequence/pipeline tests.  File-prefixed to
;;; avoid collisions with other agents editing the shared test package.

(defun %seq-pbt-join (strings separator)
  (with-output-to-string (out)
    (loop for string in strings
          for first = t then nil
          do (unless first (write-string separator out))
             (write-string string out))))

(defun %seq-pbt-safe-line (line)
  "Prefix LINE with a non-keyword token so its first word is never a control-flow keyword."
  (concatenate 'string "x-" line))

(defun %seq-pbt-command-lines (min-lines max-lines)
  (%pbt-list-of (pbt-weave-generator (gen-shell-command :max-words 2 :max-word-length 6))
                :min-length min-lines :max-length max-lines))

(defun %seq-pbt-pipeline-text (lines)
  (%seq-pbt-join (mapcar #'%seq-pbt-safe-line lines) " | "))

(defun %seq-pbt-complete-ast (text)
  (let ((result (nshell.domain.parsing:parse-command-line text)))
    (and (nshell.domain.parsing:parse-complete-p result)
         (nshell.domain.parsing:parse-result-ast result))))

(defun %seq-pbt-mixed-p (text left-count)
  (let ((ast (%seq-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 2 (length commands))
                (nshell.domain.parsing:pipeline-node-p (first commands))
                (= left-count
                   (length (nshell.domain.parsing:pipeline-node-commands
                            (first commands))))
                (nshell.domain.parsing:command-node-p (second commands))
                (equal '(:semi)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %seq-pbt-two-pipelines-p (text left-count right-count keyword)
  (let ((ast (%seq-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 2 (length commands))
                (every #'nshell.domain.parsing:pipeline-node-p commands)
                (= left-count
                   (length (nshell.domain.parsing:pipeline-node-commands
                            (first commands))))
                (= right-count
                   (length (nshell.domain.parsing:pipeline-node-commands
                            (second commands))))
                (equal (list keyword)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %seq-pbt-background-pipeline-p (text count)
  (let ((ast (%seq-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 1 (length commands))
                (nshell.domain.parsing:pipeline-node-p (first commands))
                (= count
                   (length (nshell.domain.parsing:pipeline-node-commands
                            (first commands))))
                (equal '(:amp)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %seq-pbt-newline-p (text count)
  (let ((ast (%seq-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= count (length commands))
                (every #'nshell.domain.parsing:command-node-p commands)
                (equal (make-list (1- count) :initial-element :semi)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %seq-pbt-blank-p (text)
  (let ((result (nshell.domain.parsing:parse-command-line text)))
    (and (null (nshell.domain.parsing:parse-result-ast result))
         (null (nshell.domain.parsing:parse-errors result))
         (eq :empty (nshell.domain.parsing:parse-result-state result)))))

(defun %seq-pbt-parse-state-branch (line)
  (nshell.domain.parsing:with-parsed-command-line-case (result ast line)
    (:complete (declare (ignore result ast)) :complete)
    (:incomplete (declare (ignore result ast)) :incomplete)
    (:error (declare (ignore result ast)) :error)
    (:empty (declare (ignore result ast)) :empty)))

(defun %seq-pbt-case-clause-input-generator ()
  "Draw a keyword and a clause alist whose keys come from the same domain."
  (let ((keywords '(:complete :incomplete :error :empty :unknown)))
    (make-pbt-generator
     (lambda (rng)
       (let* ((keyword (nth (pbt-random-below rng (length keywords)) keywords))
              (count (pbt-random-below rng 4))
              (clauses
                (loop repeat count
                      collect
                      (cons (nth (pbt-random-below rng (length keywords)) keywords)
                            (loop repeat (pbt-random-below rng 3)
                                  collect (pbt-random-below rng 100))))))
         (list keyword clauses)))
     :name :seq-case-clause-input)))

(defun %seq-pbt-case-clause-p (keyword clauses)
  (let* ((entry (assoc keyword clauses))
         (expected (and entry (cdr entry) entry))
         (clause (nshell.domain.parsing::%parsed-command-line-case-clause
                  keyword clauses)))
    (if expected
        (and clause
             (nshell.domain.parsing::%parsed-command-line-case-clause-p clause)
             (eq (car expected)
                 (nshell.domain.parsing::%parsed-command-line-case-clause-keyword
                  clause))
             (equal (cdr expected)
                    (nshell.domain.parsing::%parsed-command-line-case-clause-body
                     clause)))
        (null clause))))

(describe "parser-sequence-tests"
  ;; Property: a mixed sequence keeps a pipeline node for the piped group and a
  ;; command node for the semicolon-separated tail.
  (it "pbt-parse-mixed-sequence-and-pipeline"
    (expect t :to-be (%seq-pbt-mixed-p "echo one | cat; echo two" 2))
    (check-property (:trials 50)
        ((left (%seq-pbt-command-lines 2 3))
         (right (gen-shell-command)))
      (let ((text (concatenate 'string
                               (%seq-pbt-pipeline-text left) "; "
                               (%seq-pbt-safe-line right))))
        (%seq-pbt-mixed-p text (length left)))))

  ;; Property: logical separators between two pipelines keep one pipeline node
  ;; per side, for both && and ||.
  (it "pbt-parse-mixed-sequence-keeps-pipeline-groups"
    (expect t :to-be
            (%seq-pbt-two-pipelines-p
             "echo one | cat && echo two | wc" 2 2 :and))
    (check-property (:trials 50)
        ((left (%seq-pbt-command-lines 2 3))
         (right (%seq-pbt-command-lines 2 3))
         (operator-index (gen-in-range 0 1)))
      (let* ((operator (nth operator-index '("&&" "||")))
             (keyword (nth operator-index '(:and :or)))
             (text (concatenate 'string
                                (%seq-pbt-pipeline-text left) " " operator " "
                                (%seq-pbt-pipeline-text right))))
        (%seq-pbt-two-pipelines-p text (length left) (length right) keyword))))

  ;; Property: a trailing & backgrounds the whole pipeline as a one-command
  ;; sequence node, not the final command only.
  (it "pbt-parse-background-pipeline-preserves-sequence-node"
    "A trailing & backgrounds the whole pipeline, not the final command only."
    (expect t :to-be (%seq-pbt-background-pipeline-p "echo one | cat &" 2))
    (check-property (:trials 50)
        ((lines (%seq-pbt-command-lines 2 3)))
      (%seq-pbt-background-pipeline-p
       (concatenate 'string (%seq-pbt-pipeline-text lines) " &")
       (length lines))))

  ;; Property: newline separators parse as one :SEMI sequence of command nodes.
  (it "pbt-parse-newline-sequence"
    (expect t :to-be
            (%seq-pbt-newline-p (format nil "echo one~%echo two") 2))
    (check-property (:trials 50)
        ((lines (%seq-pbt-command-lines 2 3)))
      (%seq-pbt-newline-p
       (%seq-pbt-join (mapcar #'%seq-pbt-safe-line lines)
                      (string #\Newline))
       (length lines))))

  ;; Property: whitespace-only input has no AST, no errors, and the :EMPTY
  ;; parse-result state.  The generator covers spaces, tabs and newlines;
  ;; operator characters are covered by the retained parse-empty-input example.
  (it "pbt-parse-blank-input-is-empty"
    (expect t :to-be (%seq-pbt-blank-p ""))
    (check-property (:trials 50)
        ((blank (gen-string :min-length 0 :max-length 8
                            :characters (format nil " ~c~c" #\Tab #\Newline))))
      (%seq-pbt-blank-p blank)))

  ;; Retained: no isolated mutation comparison was run for parse-result-state
  ;; within the lane's 6-run cap, so deleting this example has no evidence.
  (it "parse-empty-input"
    (with-parsed-command-line (result "")
      (expect (nshell.domain.parsing:parse-result-ast result) :to-be-null)
      (expect :empty :to-be (nshell.domain.parsing:parse-result-state result))))

  ;; Property: whitespace-only input selects the :EMPTY branch of the
  ;; with-parsed-command-line-case macro.
  (it "pbt-parse-empty-input-case-branch-is-empty"
    (expect :empty :to-be (%seq-pbt-parse-state-branch ""))
    (check-property (:trials 50)
        ((blank (gen-string :min-length 0 :max-length 8
                            :characters (format nil " ~c~c" #\Tab #\Newline))))
      (eq :empty (%seq-pbt-parse-state-branch blank))))

  ;; Retained: no isolated mutation comparison was run for this macro branch
  ;; within the lane's 6-run cap, so deleting this example has no evidence.
  (it "parse-empty-input-case-branch-is-explicit"
    (expect :empty :to-be
            (nshell.domain.parsing:with-parsed-command-line-case (result ast "")
              (:complete
               (declare (ignore result ast))
               :complete)
              (:empty
               (declare (ignore result ast))
               :empty))))

  ;; Property: the case-clause projection returns the first matching clause
  ;; when its body is non-empty, and NIL when the key is absent or its body is
  ;; empty.
  (it "pbt-parsed-command-line-case-clause-projections"
    "Case branch expansion should project macro clauses before generating code."
    (expect t :to-be
            (%seq-pbt-case-clause-p
             :empty
             '((:complete :complete-body)
               (:empty :empty-body-1 :empty-body-2))))
    (expect t :to-be
            (%seq-pbt-case-clause-p
             :error
             '((:complete :complete-body))))
    (check-property (:trials 50)
        ((input (%seq-pbt-case-clause-input-generator)))
      (%seq-pbt-case-clause-p (first input) (second input))))

  ;; Retained: %parsed-command-line-case-clause is defined inside eval-when
  ;; (parse-result.lisp:70-79), so mutation-compare.lisp's top-level source-defun
  ;; cannot reach it; no deletion evidence exists for this example.
  (it "parsed-command-line-case-clause-projects-branch-body"
    "Case branch expansion should project macro clauses before generating code."
    (let ((clause (nshell.domain.parsing::%parsed-command-line-case-clause
                   :empty
                   '((:complete :complete-body)
                     (:empty :empty-body-1 :empty-body-2)))))
      (expect (nshell.domain.parsing::%parsed-command-line-case-clause-p clause)
              :to-be-truthy)
      (expect :empty :to-be
              (nshell.domain.parsing::%parsed-command-line-case-clause-keyword
               clause))
      (expect '(:empty-body-1 :empty-body-2) :to-equal
              (nshell.domain.parsing::%parsed-command-line-case-clause-body
               clause))
      (expect (nshell.domain.parsing::%parsed-command-line-case-clause
                 :error
                 '((:complete :complete-body)))
              :to-be-null))))

(describe "parser mixed sequence with a trailing operator"
  (it "reports an incomplete line instead of signalling"
    (dolist (line '("a; b | c &&" "a | b; c ||" "a | b && c | d &&"))
      (expect (list line (nshell.domain.parsing:parse-complete-p
                          (nshell.domain.parsing:parse-command-line line)))
              :to-equal (list line nil)))))
