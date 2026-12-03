(in-package #:nshell/test)

;;; Property-test helpers for the control-flow sequence/grouping tests.  Every
;;; helper is file-prefixed so the shared test package stays collision-free.

(defparameter +cfs-pbt-grouper-expected+
  '(("if" . nshell.domain.parsing::%group-control-flow-if)
    ("for" . nshell.domain.parsing::%group-control-flow-for)
    ("while" . nshell.domain.parsing::%group-control-flow-while)
    ("case" . nshell.domain.parsing::%group-control-flow-case)
    ("switch" . nshell.domain.parsing::%group-control-flow-switch)
    ("begin" . nshell.domain.parsing::%group-control-flow-begin))
  "Independent copy of the grouper route table used as the property model.")

(defun %cfs-pbt-grouper-keyword-generator ()
  "Draw a table keyword, an outside keyword, or an arbitrary shell word."
  (let* ((known '("if" "for" "while" "case" "switch" "begin"
                  "else" "end" "in" "echo" "" nil))
         (span (1+ (length known)))
         (word (gen-shell-word :max-length 8))
         (producer (cl-weave::property-generator-produce
                    (pbt-weave-generator word))))
    (make-pbt-generator
     (lambda (rng)
       (let ((index (pbt-random-below rng span)))
         (if (< index (length known))
             (nth index known)
             (funcall producer rng))))
     :name :cfs-grouper-keyword)))

(defun %cfs-pbt-route-matches-p (keyword)
  (let ((route (nshell.domain.parsing::%control-flow-grouper-route keyword))
        (expected (assoc keyword +cfs-pbt-grouper-expected+ :test #'string=)))
    (if expected
        (and route
             (nshell.domain.parsing::%control-flow-grouper-route-p route)
             (string= (car expected)
                      (nshell.domain.parsing::%control-flow-grouper-route-keyword route))
             (eq (cdr expected)
                 (nshell.domain.parsing::%control-flow-grouper-route-grouper route)))
        (null route))))

(defun %cfs-pbt-grouper-p (keyword)
  (let ((expected (assoc keyword +cfs-pbt-grouper-expected+ :test #'string=)))
    (eq (nshell.domain.parsing::%control-flow-grouper keyword)
        (cdr expected))))

(defun %cfs-pbt-join (strings separator)
  (with-output-to-string (out)
    (loop for string in strings
          for first = t then nil
          do (unless first (write-string separator out))
             (write-string string out))))

(defun %cfs-pbt-safe-line (line)
  "Prefix LINE with a non-keyword token so its first word is never a control-flow keyword."
  (concatenate 'string "x-" line))

(defun %cfs-pbt-block-text (body-lines)
  (if body-lines
      (concatenate 'string "begin; "
                   (%cfs-pbt-join (mapcar #'%cfs-pbt-safe-line body-lines) "; ")
                   "; end")
      "begin; end"))

(defun %cfs-pbt-command-lines (min-lines max-lines)
  (%pbt-list-of (pbt-weave-generator (gen-shell-command :max-words 2 :max-word-length 6))
                :min-length min-lines :max-length max-lines))

(defun %cfs-pbt-word-producer ()
  (cl-weave::property-generator-produce
   (pbt-weave-generator (gen-shell-word :max-length 6))))

(defun %cfs-pbt-command-node (rng producer)
  (nshell.domain.parsing:make-command-node
   (concatenate 'string "c" (funcall producer rng))
   nil))

(defun %cfs-pbt-step-case-generator ()
  "A well-formed begin block with generated body/after commands and separators."
  (let ((producer (%cfs-pbt-word-producer)))
    (make-pbt-generator
     (lambda (rng)
       (flet ((command () (%cfs-pbt-command-node rng producer))
              (separator () (nth (pbt-random-below rng 4)
                                 '(:semi :and :or :amp))))
         (let* ((body-count (pbt-random-below rng 3))
                (after-count (pbt-random-below rng 3))
                (commands
                  (append (list (nshell.domain.parsing:make-command-node "begin" nil))
                          (loop repeat body-count collect (command))
                          (list (nshell.domain.parsing:make-command-node "end" nil))
                          (loop repeat after-count collect (command))))
                (separators (loop repeat (1- (length commands))
                                  collect (separator))))
           (list commands separators))))
     :name :cfs-step-case)))

(defun %cfs-pbt-check-step (commands separators)
  (let* ((grouping (nshell.domain.parsing::%group-control-flow-next commands))
         (rest (nshell.domain.parsing::%control-flow-node-grouping-rest grouping))
         (consumed (- (length commands) (length rest)))
         (consumption
           (nshell.domain.parsing::%control-flow-boundary-consumption-from-consumed-commands
            commands rest separators))
         (step (nshell.domain.parsing::%control-flow-sequence-step-result
                commands separators))
         (grouped (nshell.domain.parsing::%control-flow-sequence-step-grouped-command
                   step))
         (expected-boundary (nth (1- consumed) separators))
         (expected-rest-separators (nthcdr consumed separators)))
    (and (nshell.domain.parsing::%control-flow-boundary-consumption-p consumption)
         (nshell.domain.parsing::%control-flow-sequence-step-p step)
         (nshell.domain.parsing:begin-end-node-p grouped)
         (equal (subseq commands 1 (1- consumed))
                (nshell.domain.parsing:begin-end-node-body grouped))
         (equal expected-boundary
                (nshell.domain.parsing::%control-flow-sequence-step-boundary-separator
                 step))
         (equal expected-boundary
                (nshell.domain.parsing::%control-flow-boundary-consumption-separator
                 consumption))
         (eq rest
             (nshell.domain.parsing::%control-flow-sequence-step-rest-commands step))
         (eq rest (nthcdr consumed commands))
         (equal expected-rest-separators
                (nshell.domain.parsing::%control-flow-sequence-step-rest-separators
                 step))
         (equal expected-rest-separators
                (nshell.domain.parsing::%control-flow-boundary-consumption-rest-separators
                 consumption)))))

(defun %cfs-pbt-sequence-grouping-case-generator ()
  "A begin block with 0..2 body commands and 1..3 after commands."
  (let ((producer (%cfs-pbt-word-producer)))
    (make-pbt-generator
     (lambda (rng)
       (flet ((command () (%cfs-pbt-command-node rng producer))
              (separator () (nth (pbt-random-below rng 4)
                                 '(:semi :and :or :amp))))
         (let* ((body-count (pbt-random-below rng 3))
                (after-count (1+ (pbt-random-below rng 3)))
                (body (loop repeat body-count collect (command)))
                (after (loop repeat after-count collect (command)))
                (commands
                  (append (list (nshell.domain.parsing:make-command-node "begin" nil))
                          body
                          (list (nshell.domain.parsing:make-command-node "end" nil))
                          after))
                (separators (loop repeat (1- (length commands))
                                  collect (separator))))
           (list commands separators body after))))
     :name :cfs-grouping-case)))

(defun %cfs-pbt-check-grouping (commands separators body after)
  (let* ((sequence (nshell.domain.parsing::%group-control-flow-sequence
                    commands separators))
         (grouped (nshell.domain.parsing::%control-flow-sequence-commands sequence))
         (separated (nshell.domain.parsing::%control-flow-sequence-separators sequence))
         (body-count (length body))
         (after-count (length after)))
    (and (nshell.domain.parsing::%control-flow-sequence-p sequence)
         (= (1+ after-count) (length grouped))
         (nshell.domain.parsing:begin-end-node-p (first grouped))
         (equal body
                (nshell.domain.parsing:begin-end-node-body (first grouped)))
         (equal after (rest grouped))
         (equal (subseq separators (1+ body-count)
                        (+ body-count after-count 1))
                separated))))

(defun %cfs-pbt-sequence-node-generator ()
  "A valid sequence node with 1..3 commands and parser-shaped separators."
  (let ((producer (%cfs-pbt-word-producer)))
    (make-pbt-generator
     (lambda (rng)
       (flet ((command () (%cfs-pbt-command-node rng producer))
              (separator () (nth (pbt-random-below rng 4)
                                 '(:semi :and :or :amp))))
         (let* ((count (1+ (pbt-random-below rng 3)))
                (commands (loop repeat count collect (command)))
                (separators (loop repeat (1- count) collect (separator))))
           (when (zerop (pbt-random-below rng 4))
             (setf separators (append separators (list :amp))))
           (nshell.domain.parsing:make-sequence-node commands separators))))
     :name :cfs-sequence-node)))

(defun %cfs-pbt-check-collapse (node)
  (let* ((commands (nshell.domain.parsing:sequence-node-commands node))
         (separators (nshell.domain.parsing:sequence-node-separators node))
         (sequence (nshell.domain.parsing::%control-flow-sequence-from-node node))
         (collapsed (nshell.domain.parsing::%collapse-control-flow-sequence sequence))
         (single-p (= 1 (length commands)))
         (background-p (eq :amp (first separators))))
    (and (nshell.domain.parsing::%control-flow-sequence-p sequence)
         (equal commands
                (nshell.domain.parsing::%control-flow-sequence-commands sequence))
         (equal separators
                (nshell.domain.parsing::%control-flow-sequence-separators sequence))
         (eq single-p
             (not (null (nshell.domain.parsing::%control-flow-sequence-single-command-p
                         sequence))))
         (eq background-p
             (not (null (nshell.domain.parsing::%control-flow-sequence-background-p
                         sequence))))
         (if (and single-p (not background-p))
             (eq collapsed (first commands))
             (and (nshell.domain.parsing:sequence-node-p collapsed)
                  (equal commands
                         (nshell.domain.parsing:sequence-node-commands collapsed))
                  (equal separators
                         (nshell.domain.parsing:sequence-node-separators collapsed)))))))

(defun %cfs-pbt-complete-ast (text)
  (let ((result (nshell.domain.parsing:parse-command-line text)))
    (and (nshell.domain.parsing:parse-complete-p result)
         (nshell.domain.parsing:parse-result-ast result))))

(defun %cfs-pbt-logical-after-block-p (text keyword body-count)
  (let ((ast (%cfs-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 2 (length commands))
                (nshell.domain.parsing:begin-end-node-p (first commands))
                (= body-count
                   (length (nshell.domain.parsing:begin-end-node-body
                            (first commands))))
                (nshell.domain.parsing:command-node-p (second commands))
                (equal (list keyword)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %cfs-pbt-surrounding-p (text keyword1 keyword2 body-count)
  (let ((ast (%cfs-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 3 (length commands))
                (nshell.domain.parsing:command-node-p (first commands))
                (nshell.domain.parsing:begin-end-node-p (second commands))
                (= body-count
                   (length (nshell.domain.parsing:begin-end-node-body
                            (second commands))))
                (nshell.domain.parsing:command-node-p (third commands))
                (equal (list keyword1 keyword2)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %cfs-pbt-internal-p (text body-count)
  (let ((ast (%cfs-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 3 (length commands))
                (nshell.domain.parsing:begin-end-node-p (second commands))
                (= body-count
                   (length (nshell.domain.parsing:begin-end-node-body
                            (second commands))))
                (equal '(:semi :semi)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(defun %cfs-pbt-single-background-p (text)
  (let ((ast (%cfs-pbt-complete-ast text)))
    (and ast
         (nshell.domain.parsing:sequence-node-p ast)
         (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
           (and (= 1 (length commands))
                (nshell.domain.parsing:command-node-p (first commands))
                (equal '(:amp)
                       (nshell.domain.parsing:sequence-node-separators ast)))))))

(describe "parser-tests"
  ;; Property: the grouper route projects the raw spec table for every keyword,
  ;; and returns NIL outside it.
  (it "pbt-control-flow-grouper-route-projects-spec-table"
    (dolist (keyword '("if" "for" "while" "case" "switch" "begin"
                       "else" "end" "echo" "" nil))
      (expect t :to-be (%cfs-pbt-route-matches-p keyword)))
    (check-property (:trials 50)
        ((keyword (%cfs-pbt-grouper-keyword-generator)))
      (%cfs-pbt-route-matches-p keyword)))

  ;; Retained: run-mutations produced 0 mutants for %control-flow-grouper-route
  ;; (RESULT mutants=0), so deleting this example has no mutation evidence.
  (it "control-flow-grouper-route-projects-spec-table"
    "Control-flow grouper routes should own raw spec table lookup."
    (let ((route (nshell.domain.parsing::%control-flow-grouper-route "if")))
      (expect (nshell.domain.parsing::%control-flow-grouper-route-p route) :to-be-truthy)
      (expect "if" :to-equal (nshell.domain.parsing::%control-flow-grouper-route-keyword
                    route))
      (expect 'nshell.domain.parsing::%group-control-flow-if :to-be
              (nshell.domain.parsing::%control-flow-grouper-route-grouper route))))

  ;; Property: the grouper helper selects exactly the table's grouper, and NIL
  ;; for every keyword the table does not route.
  (it "pbt-control-flow-grouper-keyword-policy"
    (flet ((route-grouper (keyword)
             (nshell.domain.parsing::%control-flow-grouper keyword)))
      (expect 'nshell.domain.parsing::%group-control-flow-if :to-be
              (route-grouper "if"))
      (expect 'nshell.domain.parsing::%group-control-flow-for :to-be
              (route-grouper "for"))
      (expect 'nshell.domain.parsing::%group-control-flow-switch :to-be
              (route-grouper "switch"))
      (expect (route-grouper "else") :to-be-null)
      (expect (route-grouper "end") :to-be-null)
      (expect (route-grouper "echo") :to-be-null)
      (expect (route-grouper nil) :to-be-null))
    (check-property (:trials 50)
        ((keyword (%cfs-pbt-grouper-keyword-generator)))
      (%cfs-pbt-grouper-p keyword)))

  ;; Retained: the mutation harness positive control was not detectable for
  ;; %control-flow-grouper (old PASS, new FAIL) because this example reaches the
  ;; route projection instead, so deletion has no evidence.
  (it "control-flow-grouping-route-projects-block-grouper-policy"
    "Control-flow grouping should classify block routes before invoking groupers."
    (flet ((route-grouper (keyword)
             (let ((route (nshell.domain.parsing::%control-flow-grouper-route keyword)))
               (and route
                    (nshell.domain.parsing::%control-flow-grouper-route-grouper route)))))
      (expect 'nshell.domain.parsing::%group-control-flow-if :to-be (route-grouper "if"))
      (expect 'nshell.domain.parsing::%group-control-flow-for :to-be (route-grouper "for"))
      (expect 'nshell.domain.parsing::%group-control-flow-switch :to-be (route-grouper "switch"))
      (expect (route-grouper "else") :to-be-null)
      (expect (route-grouper "end") :to-be-null)
      (expect (route-grouper "echo") :to-be-null)
      (expect (route-grouper nil) :to-be-null)))

  ;; Retained: raw struct slots and the tail identity (REST is (nthcdr 3
  ;; COMMANDS)) are the fixed regression for the typed step result.
  ;; Property: the boundary is the separator after the last consumed command;
  ;; REST and REST-SEPARATORS are the input tails at that index.
  (it "control-flow-sequence-step-result-projects-consumed-block-boundary"
    "Control-flow sequence grouping should project one typed result for a consumed block."
    (let* ((header (nshell.domain.parsing:make-command-node "begin" nil))
           (body-command (nshell.domain.parsing:make-command-node "echo" '("inside")))
           (end-command (nshell.domain.parsing:make-command-node "end" nil))
           (after-command (nshell.domain.parsing:make-command-node "echo" '("after")))
           (commands (list header body-command end-command after-command))
           (separators '(:semi :semi :and)))
      (expect t :to-be (%cfs-pbt-check-step commands separators))))

  ;; Property: the boundary is the separator after the last consumed command;
  ;; REST and REST-SEPARATORS are the input tails at that index.
  (property "pbt-control-flow-sequence-step-result-boundary-law"
      "A step result exposes the post-block boundary and the unconsumed tails."
      ((step-case (%cfs-pbt-step-case-generator)))
    (%cfs-pbt-check-step (first step-case) (second step-case)))

  ;; Property: grouping keeps one begin-end node per block, the generated body,
  ;; the after commands, and the separators from the block boundary onward.
  (it "pbt-control-flow-sequence-grouping-projects-sequence-value"
    "Control-flow sequence grouping should return a typed sequence projection."
    (let* ((header (nshell.domain.parsing:make-command-node "begin" nil))
           (body-command (nshell.domain.parsing:make-command-node "echo" '("inside")))
           (end-command (nshell.domain.parsing:make-command-node "end" nil))
           (after-command (nshell.domain.parsing:make-command-node "echo" '("after")))
           (commands (list header body-command end-command after-command))
           (separators '(:semi :semi :and)))
      (expect t :to-be
              (%cfs-pbt-check-grouping commands separators
                                       (list body-command)
                                       (list after-command))))
    (check-property (:trials 50)
        ((grouping-case (%cfs-pbt-sequence-grouping-case-generator)))
      (destructuring-bind (commands separators body after) grouping-case
        (%cfs-pbt-check-grouping commands separators body after))))

  ;; Retained: run-mutations produced 0 mutants for %group-control-flow-sequence
  ;; (RESULT mutants=0), so deleting this example has no mutation evidence.
  (it "control-flow-sequence-grouping-projects-sequence-value"
    "Control-flow sequence grouping should return a typed sequence projection."
    (let* ((header (nshell.domain.parsing:make-command-node "begin" nil))
           (body-command (nshell.domain.parsing:make-command-node "echo" '("inside")))
           (end-command (nshell.domain.parsing:make-command-node "end" nil))
           (after-command (nshell.domain.parsing:make-command-node "echo" '("after")))
           (commands (list header body-command end-command after-command))
           (sequence (nshell.domain.parsing::%group-control-flow-sequence
                      commands
                      '(:semi :semi :and))))
      (expect (nshell.domain.parsing::%control-flow-sequence-p sequence) :to-be-truthy)
      (expect 2 :to-equal (length (nshell.domain.parsing::%control-flow-sequence-commands
                      sequence)))
      (expect (nshell.domain.parsing:begin-end-node-p
           (first (nshell.domain.parsing::%control-flow-sequence-commands
                   sequence))) :to-be-truthy)
      (expect after-command :to-be
              (second (nshell.domain.parsing::%control-flow-sequence-commands
                       sequence)))
      (expect '(:and) :to-equal
              (nshell.domain.parsing::%control-flow-sequence-separators
               sequence))))

  ;; Property: a single foreground command collapses to the command, while a
  ;; background or multi-command sequence stays a sequence node.
  (it "pbt-control-flow-sequence-collapse-boundary"
    "Control-flow sequence collapse should consume a projected sequence value."
    (let* ((command (nshell.domain.parsing:make-command-node "echo" '("hello")))
           (foreground-node
             (nshell.domain.parsing:make-sequence-node (list command) nil))
           (background-node
             (nshell.domain.parsing:make-sequence-node (list command) '(:amp))))
      (expect t :to-be (%cfs-pbt-check-collapse foreground-node))
      (expect t :to-be (%cfs-pbt-check-collapse background-node)))
    (check-property (:trials 50)
        ((node (%cfs-pbt-sequence-node-generator)))
      (%cfs-pbt-check-collapse node)))

  ;; Property: a logical separator after a complete begin block is remapped to
  ;; one top-level separator, for both && and ||.
  (it "pbt-parse-control-flow-logical-separator-after-block"
    (expect t :to-be
            (%cfs-pbt-logical-after-block-p
             "begin; false; end && echo no" :and 1))
    (expect t :to-be
            (%cfs-pbt-logical-after-block-p
             "begin; false; end || echo no" :or 1))
    (check-property (:trials 50)
        ((body (%cfs-pbt-command-lines 0 2))
         (after (gen-shell-command))
         (operator-index (gen-in-range 0 1)))
      (let* ((operator (nth operator-index '("&&" "||")))
             (keyword (nth operator-index '(:and :or)))
             (text (concatenate 'string
                                (%cfs-pbt-block-text body) " " operator " "
                                (%cfs-pbt-safe-line after))))
        (%cfs-pbt-logical-after-block-p text keyword (length body)))))

  ;; Retained: run-mutations produced 0 mutants for %group-control-flow-sequence
  ;; (RESULT mutants=0), so these two block-boundary examples have no deletion
  ;; evidence.
  (it "parse-control-flow-sequence-remaps-and-separator-after-block"
    (with-complete-ast (ast "begin; false; end && echo no")
      (expect (nshell.domain.parsing:sequence-node-p ast) :to-be-truthy)
      (expect 2 :to-equal (length (nshell.domain.parsing:sequence-node-commands ast)))
      (expect '(:and) :to-equal (nshell.domain.parsing:sequence-node-separators ast))))

  ;; Retained: separate fixed-input regression for the || remap path; the merged &&/|| property cannot supply mutation evidence because %group-control-flow-sequence has 0 mutants.
  (it "parse-control-flow-sequence-remaps-or-separator-after-block"
    (with-complete-ast (ast "begin; true; end || echo no")
      (expect (nshell.domain.parsing:sequence-node-p ast) :to-be-truthy)
      (expect 2 :to-equal (length (nshell.domain.parsing:sequence-node-commands ast)))
      (expect '(:or) :to-equal (nshell.domain.parsing:sequence-node-separators ast))))

  ;; Property: surrounding logical separators stay on the outer sequence while
  ;; the block's own separators stay inside the begin-end node.
  (it "pbt-parse-control-flow-sequence-preserves-surrounding-separators"
    (expect t :to-be
            (%cfs-pbt-surrounding-p
             "echo before && begin; false; end || echo fallback" :and :or 1))
    (check-property (:trials 50)
        ((prefix (gen-shell-command))
         (suffix (gen-shell-command))
         (body (%cfs-pbt-command-lines 0 2))
         (operator1-index (gen-in-range 0 1))
         (operator2-index (gen-in-range 0 1)))
      (let* ((operator1 (nth operator1-index '("&&" "||")))
             (operator2 (nth operator2-index '("&&" "||")))
             (keyword1 (nth operator1-index '(:and :or)))
             (keyword2 (nth operator2-index '(:and :or)))
             (text (concatenate 'string
                                (%cfs-pbt-safe-line prefix) " " operator1 " "
                                (%cfs-pbt-block-text body) " " operator2 " "
                                (%cfs-pbt-safe-line suffix))))
        (%cfs-pbt-surrounding-p text keyword1 keyword2 (length body)))))

  ;; Retained: run-mutations produced 0 mutants for %group-control-flow-sequence
  ;; (RESULT mutants=0), so deleting this example has no mutation evidence.
  (it "parse-control-flow-sequence-preserves-surrounding-separators"
    (with-complete-ast (ast "echo before && begin; false; end || echo fallback")
      (expect (nshell.domain.parsing:sequence-node-p ast) :to-be-truthy)
      (expect 3 :to-equal (length (nshell.domain.parsing:sequence-node-commands ast)))
      (expect '(:and :or) :to-equal
              (nshell.domain.parsing:sequence-node-separators ast))))

  ;; Property: block-internal semicolons stay inside the begin-end node; the
  ;; outer sequence keeps only the separators between top-level units.
  (it "pbt-parse-control-flow-sequence-keeps-internal-separators"
    (expect t :to-be
            (%cfs-pbt-internal-p
             "echo before; begin; echo one; echo two; end; echo after" 2))
    (check-property (:trials 50)
        ((prefix (gen-shell-command))
         (suffix (gen-shell-command))
         (body (%cfs-pbt-command-lines 1 3)))
      (let ((text (concatenate 'string
                               (%cfs-pbt-safe-line prefix) "; "
                               (%cfs-pbt-block-text body) "; "
                               (%cfs-pbt-safe-line suffix))))
        (%cfs-pbt-internal-p text (length body)))))

  ;; Retained: run-mutations produced 0 mutants for %group-control-flow-sequence
  ;; (RESULT mutants=0), so deleting this example has no mutation evidence.
  (it "parse-control-flow-sequence-keeps-block-internal-separators-inside-block"
    (with-complete-ast (ast "echo before; begin; echo one; echo two; end; echo after")
      (let ((commands (nshell.domain.parsing:sequence-node-commands ast)))
        (expect (nshell.domain.parsing:sequence-node-p ast) :to-be-truthy)
        (expect 3 :to-equal (length commands))
        (expect (nshell.domain.parsing:begin-end-node-p (second commands))
                :to-be-truthy)
        (expect 2 :to-equal
                (length (nshell.domain.parsing:begin-end-node-body
                         (second commands))))
        (expect '(:semi :semi) :to-equal
                (nshell.domain.parsing:sequence-node-separators ast)))))

  ;; Property: a trailing & on a single command keeps a one-command sequence
  ;; node with the :AMP separator.
  (it "pbt-parse-single-command-background-preserves-sequence-node"
    "A trailing & on a single command should stay as a sequence node."
    (expect t :to-be (%cfs-pbt-single-background-p "echo hello &"))
    (check-property (:trials 50)
        ((line (gen-shell-command)))
      (%cfs-pbt-single-background-p
       (concatenate 'string (%cfs-pbt-safe-line line) " &")))))
