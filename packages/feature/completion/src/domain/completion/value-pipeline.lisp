(in-package #:nshell.domain.completion)

;;; Value pipeline types (proposal/06 D, language/L4 4.7).
;;;
;;; PRODUCES gives the type a builtin returns; TRANSFORMS gives the input and
;;; output type of a pipeline stage, read from the stage implementations in
;;; execute-pipeline.lisp and sexp-value-conversion.lisp.  Types are terms:
;;; (LIST T), (RECORD NAME), and the atoms STRING, NUMBER and ANY (a type the
;;; line does not show).  A record is a plist, a row of TSV a list of strings.  A stage can follow a value when its input type unifies with the
;;; value's type, so the candidates after (-> (jobs) are the stages whose
;;; input unifies with (LIST (RECORD JOB)).

(defparameter +value-pipeline-type-facts+
  '((produces "jobs" (list (record job)))
    (produces "history" (list (record history)))
    (produces "dirs" (list string))
    (produces "type" (list (record type)))
    (produces "pwd" string)
    (transforms "where" (list (record ?r)) (list (record ?r)))
    (transforms "select" (list (record ?r)) (list (record partial)))
    (transforms "sort-by" (list (record ?r)) (list (record ?r)))
    (transforms "take" (list ?t) (list ?t))
    (transforms "take" string string)
    (transforms "first" (list ?t) ?t)
    (transforms "count" (list ?t) number)
    (transforms "count" string number)
    (transforms "to-json" ?t string)
    (transforms "to-lines" (list string) string)
    (transforms "to-tsv" (list (list string)) string)
    (transforms "from-json" string any)
    (transforms "from-lines" string (list string))
    (transforms "from-tsv" string (list (list string)))
    (stage-describes "where" "filter rows by a condition")
    (stage-describes "select" "keep the named columns")
    (stage-describes "sort-by" "sort rows by a column")
    (stage-describes "take" "keep the first N rows")
    (stage-describes "first" "the first row")
    (stage-describes "count" "the number of rows")
    (stage-describes "to-json" "convert to JSON text")
    (stage-describes "to-lines" "convert to lines of text")
    (stage-describes "to-tsv" "convert to TSV text")
    (stage-describes "from-json" "parse JSON text")
    (stage-describes "from-lines" "split text into lines")
    (stage-describes "from-tsv" "parse TSV text"))
  "Facts about the value pipeline, each (PREDICATE . ARGUMENTS).")

(defparameter +value-pipeline-type-rules+
  '(((stage-result ?in ?stage ?out) (transforms ?stage ?in ?out))
    ((stage-result any ?stage ?out) (transforms ?stage ?input ?out)))
  "Rules of the value pipeline, each (HEAD . BODY).  A value of type ANY may be
followed by every stage.")

(defun %assert-value-pipeline-types! (kb)
  (dolist (spec +value-pipeline-type-facts+)
    (assert-fact! kb (%make-fact-from-spec spec)))
  (dolist (spec +value-pipeline-type-rules+ kb)
    (assert-rule! kb (%make-rule-from-spec spec))))

(defstruct (%pipeline-frame (:constructor %make-pipeline-frame ()))
  (elements '())
  (token nil))

(defun %pipeline-token-text (frame)
  (let ((token (%pipeline-frame-token frame)))
    (if token (coerce token 'simple-string) "")))

(defun %pipeline-finish-token (frame)
  (when (%pipeline-frame-token frame)
    (push (cons :atom (%pipeline-token-text frame))
          (%pipeline-frame-elements frame))
    (setf (%pipeline-frame-token frame) nil)))

(defun %pipeline-add-token-char (frame character)
  (unless (%pipeline-frame-token frame)
    (setf (%pipeline-frame-token frame)
          (make-array 16 :element-type 'character :adjustable t :fill-pointer 0)))
  (vector-push-extend character (%pipeline-frame-token frame)))

(defun %pipeline-open-forms (text)
  "The forms still open at the end of TEXT, innermost first, each a
%PIPELINE-FRAME; the last is the top level.  NIL when TEXT ends inside a string."
  (let ((stack (list (%make-pipeline-frame)))
        (in-string nil)
        (index 0)
        (length (length text)))
    (loop while (< index length)
          do (let ((character (char text index))
                   (frame (first stack)))
               (cond
                 (in-string
                  (%pipeline-add-token-char frame character)
                  (cond ((and (char= character #\\) (< (1+ index) length))
                         (incf index)
                         (%pipeline-add-token-char frame (char text index)))
                        ((char= character #\")
                         (setf in-string nil)
                         (%pipeline-finish-token frame))))
                 ((char= character #\")
                  (%pipeline-finish-token frame)
                  (setf in-string t)
                  (%pipeline-add-token-char frame character))
                 ((char= character #\;)
                  (%pipeline-finish-token frame)
                  (setf index (or (position #\Newline text :start index) length)))
                 ((member character '(#\Space #\Tab #\Newline #\Return))
                  (%pipeline-finish-token frame))
                 ((char= character #\()
                  (%pipeline-finish-token frame)
                  (push (%make-pipeline-frame) stack))
                 ((char= character #\))
                  (%pipeline-finish-token frame)
                  (when (rest stack)
                    (let* ((closed (pop stack))
                           (head (first (last (%pipeline-frame-elements closed)))))
                      (push (cons :list (and head (eq (car head) :atom) (cdr head)))
                            (%pipeline-frame-elements (first stack))))))
                 ((and (char= character #\#) (< (+ index 2) length)
                       (char= (char text (1+ index)) #\\))
                  (loop repeat 3
                        do (%pipeline-add-token-char frame (char text index))
                           (incf index))
                  (decf index))
                 (t (%pipeline-add-token-char frame character))))
             (incf index))
    (unless in-string
      stack)))

(defun %pipeline-arrow-element-p (element)
  (and (eq (car element) :atom) (string-equal (cdr element) "->")))

(defun %pipeline-stage-position (text)
  "When TEXT ends where a stage of a (-> ...) form starts or continues, return
the elements after -> (the source, then the completed stages) and the typed
prefix; otherwise NIL."
  (let* ((stack (and (search "->" text) (%pipeline-open-forms text)))
         (frame (first stack))
         (parent (second stack)))
    (when frame
      (let ((elements (reverse (%pipeline-frame-elements frame)))
            (prefix (%pipeline-token-text frame)))
        (cond
          ((and elements (%pipeline-arrow-element-p (first elements))
                (>= (length elements) 2))
           (values (rest elements) prefix t))
          ((and (null elements) parent)
           (let ((parent-elements (reverse (%pipeline-frame-elements parent))))
             (when (and parent-elements
                        (%pipeline-arrow-element-p (first parent-elements))
                        (>= (length parent-elements) 2))
               (values (rest parent-elements) prefix t)))))))))

(defun %pipeline-element-name (element)
  (and element (cdr element)))

(defun %pipeline-source-type (kb element)
  (let ((name (%pipeline-element-name element)))
    (or (and (stringp name)
             (eq (car element) :list)
             (cl-prolog-kit:solution-binding
              '?type
              (first (prove-all kb (list 'produces name '?type)))))
        'any)))

(defun %pipeline-next-type (kb type element)
  "The type after the stage ELEMENT applied to a value of TYPE: :MISMATCH when
the stage cannot take TYPE, and ANY when the stage is not a known one."
  (let ((name (%pipeline-element-name element)))
    (cond
      ((not (stringp name)) 'any)
      ((null (prove-all kb (list 'transforms name '?input '?output))) 'any)
      (t (let ((solution (first (prove-all kb (list 'stage-result type name '?out)))))
           (if solution
               (cl-prolog-kit:solution-binding '?out solution)
               :mismatch))))))

(defun %pipeline-chain-type (kb chain)
  (let ((type (%pipeline-source-type kb (first chain))))
    (dolist (element (rest chain) type)
      (setf type (%pipeline-next-type kb type element))
      (when (eq type :mismatch)
        (return :mismatch)))))

(defun value-pipeline-complete (kb partial-input)
  "Complete the stage at the end of PARTIAL-INPUT inside a (-> ...) form with
the stages whose input type fits the value so far.  Returns two values: the
ranked candidates, and true when PARTIAL-INPUT ends at a stage position (so
that an empty list means no stage fits, not that nothing was asked)."
  (multiple-value-bind (chain prefix applicable-p)
      (%pipeline-stage-position partial-input)
    (if (not (and applicable-p (typep kb 'rule-knowledge-base)))
        (values nil nil)
        (let ((type (%pipeline-chain-type kb chain)))
          (values
           (unless (eq type :mismatch)
             (%rank-candidates
              prefix
              (loop for name in (%unique-string-values
                                 (mapcar (lambda (solution)
                                           (cl-prolog-kit:solution-binding '?stage solution))
                                         (prove-all kb (list 'stage-result type '?stage '?out))))
                    when (%candidate-match-stage prefix name)
                      collect (make-candidate
                               name :kind :command
                                    :description
                                    (or (first (%kb-solution-values
                                                kb (list 'stage-describes name '?text) '?text))
                                        "")))))
           t)))))
