(in-package #:nshell.domain.parsing)

;;; Rejection of the bare-line syntax listed in +UNSUPPORTED-BARE-LINE-SYNTAX+
;;; (language/L5-bare-line.org 5.3). READ-SUBMISSION walks every bare-line AST
;;; it reads, command substitutions included, and signals one
;;; UNSUPPORTED-SYNTAX-ERROR for the first rejected head, so no part of the
;;; input runs.

(define-condition unsupported-syntax-error (sexp-reader-error)
  ((head :initarg :head :initform nil :reader unsupported-syntax-error-head)
   (rewrite :initarg :rewrite :initform nil
            :reader unsupported-syntax-error-rewrite))
  (:default-initargs :error-code "E_UNSUPPORTED_SYNTAX"))

(defun %unsupported-syntax-row (head)
  (find head +unsupported-bare-line-syntax+
        :key (lambda (row) (getf row :head))
        :test #'string=))

(defun %unsupported-syntax-message (row rewrite)
  (format nil "E_UNSUPPORTED_SYNTAX: bare-line `~a` is not supported; ~:[~a~;use ~:*~a~]"
          (getf row :head) rewrite (or (getf row :advice) "no automatic rewrite is available")))

(defun signal-unsupported-syntax (head span &key source-path source-map rewrite)
  "Signal UNSUPPORTED-SYNTAX-ERROR for HEAD, a :HEAD of
+UNSUPPORTED-BARE-LINE-SYNTAX+, at SPAN, a [start,end) list of offsets that
SOURCE-MAP maps to the file SOURCE-PATH names. REWRITE replaces the row's
generic S-expression."
  (let* ((row (or (%unsupported-syntax-row head)
                  (error "~s is not rejected bare-line syntax" head)))
         (rewrite (if (eq rewrite :unavailable) nil (or rewrite (getf row :rewrite)))))
    (error 'unsupported-syntax-error
           :source-span span
           :source-path source-path
           :source-map source-map
           :cause (%unsupported-syntax-message row rewrite)
           :head head
           :rewrite rewrite)))

(defun %syntax-head (node)
  "The head of NODE when NODE is a command node whose head is written unquoted,
or is a control keyword or opens a definition block: a quoted one opens or
closes a block too."
  (and (command-node-p node)
       (or (null (command-node-command-quote-style node))
           (control-flow-keyword-p (command-node-command node))
           (%definition-opening-command-p node))
       (command-node-command node)))

(defun %rejected-head-row (node)
  "The row rejecting NODE's syntax head (%SYNTAX-HEAD) when it is written
without ^."
  (and (%syntax-head node)
       (not (command-node-force-external-p node))
       (command-node-name-span node)
       (%unsupported-syntax-row (command-node-command node))))

(defun %rejected-head-p (node name)
  (let ((row (%rejected-head-row node)))
    (and row (string= (getf row :head) name))))

(defun %without-line-continuations (text)
  "TEXT with each line continuation, a backslash-newline and the blanks around
it, read as one space."
  (let ((out (make-array (length text) :element-type 'character
                                        :fill-pointer 0)))
    (flet ((blank-p (character) (member character '(#\Space #\Tab))))
      (loop with index = 0
            while (< index (length text))
            do (let* ((character (char text index))
                      (continuation-end
                        (and (char= character #\\)
                             (< (1+ index) (length text))
                             (char= (char text (1+ index)) #\Newline)
                             (+ index 2))))
                 (if continuation-end
                     (progn
                       (loop while (and (plusp (fill-pointer out))
                                        (blank-p (aref out (1- (fill-pointer out)))))
                             do (decf (fill-pointer out)))
                       (vector-push #\Space out)
                       (setf index continuation-end)
                       (loop while (and (< index (length text))
                                        (blank-p (char text index)))
                             do (incf index)))
                     (progn
                       (vector-push character out)
                       (incf index))))))
    (coerce out 'simple-string)))

(defun %trimmed-source-text (source start end)
  (let ((text (string-trim '(#\Space #\Tab #\Newline #\Return)
                           (%without-line-continuations (subseq source start end)))))
    (and (plusp (length text)) text)))

(defun %node-source-text (source node)
  (let ((span (ast-node-span node)))
    (and span (%trimmed-source-text source (first span) (second span)))))

(defun %stage-nodes (node)
  (if (pipeline-node-p node) (pipeline-node-commands node) (list node)))

(defun %not-word-p (form)
  (and (command-arg-p form)
       (null (command-arg-quote-style form))
       (string= (command-arg-value form) "not")
       (command-arg-source-span form)))

(defun %after-head-rewrite (source node)
  "Return an S-expression for the command following the first head."
  (let* ((stages (%stage-nodes node))
         (first-command (first stages))
         (arguments (command-node-argument-forms first-command))
         (start (text-span-end (command-node-name-span first-command)))
         (end (second (ast-node-span first-command)))
         (nots 0))
    (loop while (and arguments (%not-word-p (first arguments)))
          do (setf start (second (command-arg-source-span (pop arguments))))
             (incf nots))
    (let ((next (first arguments)))
      (when (and (command-arg-p next) (command-arg-source-span next)
                 (null (%trimmed-source-text source start (first (command-arg-source-span next)))))
        (let ((text (%trimmed-source-text source start end)))
          (when text
            (let* ((first (format nil "(~a)" text))
                   (tail (mapcar (lambda (stage) (%operand-rewrite source stage)) (rest stages)))
                   (expression (and (and (every (function identity) tail)
                                         (or (not (pipeline-node-p node))
                                             (let ((edges (pipeline-node-edges node)))
                                               (or (every (lambda (edge) (eq (pipeline-edge-kind edge) :pipe)) edges)
                                                   (every (lambda (edge) (eq (pipeline-edge-kind edge) :pipe-stderr-to-stdout)) edges)))))
                                    (if tail
                                        (format nil "(~a ~a ~{~a~^ ~})" (if (eq (pipeline-edge-kind (first (pipeline-node-edges node))) :pipe) "|" "|&") first tail)
                                        first))))
              (when expression
                (loop repeat nots do (setf expression (format nil "(not ~a)" expression)))
                expression))))))))

(defun %operand-rewrite (source node)
  "NODE, a command or pipeline node, as an S-expression operand, or NIL when
it holds a rejected head other than a leading not."
  (let ((rejected (remove-if-not #'%rejected-head-row (%stage-nodes node))))
    (cond
      ((null rejected)
       (if (pipeline-node-p node)
           (let ((stages (mapcar (lambda (stage) (%operand-rewrite source stage)) (%stage-nodes node))))
             (let ((edges (pipeline-node-edges node)))
               (and (every (function identity) stages)
                    (or (every (lambda (edge) (eq (pipeline-edge-kind edge) :pipe)) edges)
                        (every (lambda (edge) (eq (pipeline-edge-kind edge) :pipe-stderr-to-stdout)) edges))
                    (format nil "(~a ~{~a~^ ~})" (if (eq (pipeline-edge-kind (first edges)) :pipe) "|" "|&") stages))))
           (let ((text (%node-source-text source node)))
             (and text (format nil "(~a)" text)))))
      ((and (equal rejected (list (first (%stage-nodes node))))
            (%rejected-head-p (first rejected) "not"))
       (let ((operand (%after-head-rewrite source node)))
         (and operand (format nil "(not ~a)" operand)))))))

(defun %connective-p (node)
  (or (%rejected-head-p node "and") (%rejected-head-p node "or")))

(defun %and-or-lists (separators count)
  "The and-or lists (L5.1) of a sequence of COUNT commands joined by
SEPARATORS, each as (START END TERMINATOR): the commands START to END joined
by && and ||, and the :SEMI, :AMP or NIL that follows them."
  (loop with start = 0
        for index from 0 below count
        for separator = (nth index separators)
        unless (member separator '(:and :or))
          collect (list start (1+ index) separator)
          and do (setf start (1+ index))))

(defun %and-or-rewrite (source commands separators list previous)
  "The S-expression for LIST, an and-or list of COMMANDS, with && as (and …)
and || as (or …) folded from the left (L3.5, L5.1). When LIST starts with an
and or or command, PREVIOUS is the S-expression for the lists before it.
NIL when a part cannot be written. A list that starts with and may continue
only with &&, and one that starts with or only with ||: fish applies and/or
to the whole list (a; or b && c is a; or (b && c)), while v0.7.0 ran and/or
as a command inside it ((a; or b) && c), so other lists have no single
meaning."
  (destructuring-bind (start end terminator) list
    (declare (ignore terminator))
    (let* ((head (nth start commands))
           (connective (and (%connective-p head) (command-node-command head)))
           (expression
             (if connective
                 (let ((operand (%after-head-rewrite source head)))
                   (and previous operand
                        (format nil "(~a ~a ~a)" connective previous operand)))
                 (%operand-rewrite source head))))
      (loop for position from (1+ start) below end
            for operator = (if (eq (nth (1- position) separators) :and) "and" "or")
            while expression
            do (setf expression
                     (and (or (null connective) (string= operator connective))
                          (let ((operand (%operand-rewrite source (nth position commands))))
                            (and operand
                                 (format nil "(~a ~a ~a)" operator expression operand))))))
      expression)))

(defun %connective-rewrite (source commands separators index)
  "The S-expression for the and-or list holding COMMANDS[INDEX] and the lists
around it that and or or joins to it after a ; or a newline, or NIL when a
part cannot be written with the same meaning, as for a list run in the
background."
  (let* ((lists (%and-or-lists separators (length commands)))
         (first (position-if (lambda (list) (< index (second list))) lists))
         (last first))
    (flet ((joined-p (before)
             (and (eq (third (nth before lists)) :semi)
                  (%connective-p (nth (first (nth (1+ before) lists)) commands)))))
      (loop while (and (plusp first) (joined-p (1- first)))
            do (decf first))
      (loop while (and (< (1+ last) (length lists)) (joined-p last))
            do (incf last))
      (unless (eq (third (nth last lists)) :amp)
        (let ((expression (%and-or-rewrite source commands separators
                                           (nth first lists) nil)))
          (loop for list in (subseq lists (1+ first) (1+ last))
                while expression
                do (setf expression (%and-or-rewrite source commands separators
                                                     list expression)))
          expression)))))

(defun %short-value-option-p (character)
  (member (format nil "-~c" character) +fish-function-value-options+
          :test #'string=))

(defun %function-name (node)
  "The name the fish function command NODE defines: its first argument that
is neither an option nor an option's value, or NIL when it has none."
  (loop with words = (mapcar #'command-arg-value (command-node-args node))
        while words
        do (let ((word (pop words)))
             (cond
               ((string= word "--")
                (return (first words)))
               ((and (> (length word) 2) (string= word "--" :end1 2))
                (when (and (not (find #\= word))
                           (member word +fish-function-value-options+
                                   :test #'string=))
                  (pop words)))
               ((and (> (length word) 1) (char= (char word 0) #\-))
                ;; -Sd desc and -ddesc: the value is the rest of the word after
                ;; the first short option that takes one, else the next word.
                (let ((value-option (position-if #'%short-value-option-p word
                                                 :start 1)))
                  (when (eql value-option (1- (length word)))
                    (pop words))))
               (t
                (return word))))))

(defun %function-rewrite (source commands index)
  "(defcmd NAME () BODY…) for the function command at COMMANDS[INDEX], with
the commands up to the next end as the body, or NIL when it names no
function."
  (let ((name (%function-name (nth index commands))))
    (when (plusp (length name))
      (let* ((end (position-if (lambda (command)
                                 (and (command-node-p command)
                                      (null (command-node-command-quote-style command))
                                      (string= (command-node-command command) "end")))
                               commands :start (1+ index)))
             (body (and end
                        (loop for position from (1+ index) below end
                              collect (%operand-rewrite source (nth position commands))))))
        (format nil "(defcmd ~a () ~a)"
                name
                (if (and body (every #'identity body))
                    (format nil "~{~a~^ ~}" body)
                    "…"))))))
(defun %control-block-boundaries (commands start)
  (loop with depth = 0 with alternate = nil
        for index from (1+ start) below (length commands)
        for node = (first (%stage-nodes (nth index commands)))
        for head = (%syntax-head node)
        do (cond ((member head (list "if" "for" "while" "switch" "function" "begin") :test (function equal)) (incf depth))
                 ((equal head "end")
                  (if (zerop depth) (return (values index alternate)) (decf depth)))
                 ((and (zerop depth) (equal head "else")) (setf alternate index)))))
(defun %control-body-rewrite (source commands separators start end)
  (loop with result = nil with index = start
        while (< index end)
        for node = (nth index commands)
        for row = (%rejected-head-row (first (%stage-nodes node)))
        ;; An and or or statement's rewrite folds in the statements before it,
        ;; which this loop has already written: no rewrite rather than a doubled
        ;; statement.
        do (when (and row (member (getf row :head) (list "and" "or") :test (function string=)))
             (return-from %control-body-rewrite nil))
           (let ((rewrite (if row (%statement-rewrite source commands separators index row)
                              (%operand-rewrite source node))))
             (unless rewrite (return-from %control-body-rewrite nil))
             (push rewrite result)
             (if (and row (member (getf row :head) (list "if" "for" "while" "switch" "function" "begin") :test (function string=)))
                 (let ((block-end (%control-block-boundaries commands index)))
                   (unless (and block-end (< block-end end)) (return-from %control-body-rewrite nil))
                   (setf index (1+ block-end)))
                 (incf index)))
        finally (return (nreverse result))))

(defun %statement-rewrite (source commands separators index row)
  (let ((head (getf row :head)))
    (cond
      ((string= head "function") (%function-rewrite source commands index))
      ((string= head "!")
       (let ((operand (%after-head-rewrite source (nth index commands))))
         (and operand (format nil "(not ~a)" operand))))
      ((string= head "if")
       (or (multiple-value-bind (end alternate) (%control-block-boundaries commands index)
             (when end
               (let* ((condition (%after-head-rewrite source (nth index commands)))
                      (then-body (%control-body-rewrite source commands separators (1+ index) (or alternate end)))
                      (else-body (and alternate (%control-body-rewrite source commands separators (1+ alternate) end))))
                 (when (and condition then-body (or (null alternate) (and else-body (null (command-node-args (nth alternate commands)))))
                            (every (lambda (separator) (eq separator :semi)) (subseq separators index end)))
                   (flet ((body-form (body) (if (rest body) (format nil "(progn ~{~a~^ ~})" body) (first body))))
                     (if alternate
                         (format nil "(if ~a ~a ~a)" condition (body-form then-body) (body-form else-body))
                         (format nil "(if ~a ~a)" condition (body-form then-body))))))))
           (let* ((then-node (nth (1+ index) commands))
                  (then-command (and then-node (first (%stage-nodes then-node))))
                  (fi-node (nth (+ index 2) commands))
                  (condition (%after-head-rewrite source (nth index commands))))
             (when (and condition then-command fi-node
                        (command-node-p then-command)
                        (null (command-node-command-quote-style then-command))
                        (string= (command-node-command then-command) "then")
                        (command-node-p fi-node)
                        (null (command-node-command-quote-style fi-node))
                        (string= (command-node-command fi-node) "fi")
                        (null (command-node-args fi-node))
                        (eq (nth index separators) :semi)
                        (eq (nth (1+ index) separators) :semi))
               (let ((body (%after-head-rewrite source then-node)))
                 (when body (format nil "(if ~a ~a)" condition body)))))))
      ((member head (list "begin" "while") :test (function string=))
       (let* ((end (%control-block-boundaries commands index))
              (body (and end (%control-body-rewrite source commands separators (1+ index) end)))
              (condition (and (string= head "while") (%after-head-rewrite source (nth index commands)))))
         (when (and end body (every (lambda (separator) (eq separator :semi)) (subseq separators index end)))
           (if (string= head "begin")
               (format nil "(progn ~{~a~^ ~})" body)
               (and condition (format nil "(loop (unless ~a (return)) ~{~a~^ ~})" condition body))))))
      ((string= head "for")
       (let* ((node (nth index commands))
              (args (and (command-node-p node) (command-node-args node)))
              (words (mapcar (function command-arg-value) args))
              (end (%control-block-boundaries commands index))
              (body (and end (%control-body-rewrite source commands separators (1+ index) end)))
              (name (first words))
              (values (cddr words)))
         (when (and name (plusp (length name)) (every (lambda (ch) (or (alphanumericp ch) (char= ch #\_))) name)
                    (and (equal (second words) "in")
                         (or (= (length values) 1)
                             (notany (lambda (word) (some (lambda (ch) (find ch "*?[")) word)) values))) values body
                    (every (lambda (arg) (and (null (command-arg-quote-style arg))
                                              (notany (lambda (ch) (find (char-code ch) (list 36 40 92 96 123))) (command-arg-value arg)))) (cddr args))
                    (every (lambda (separator) (eq separator :semi)) (subseq separators index end)))
           (let ((collection (if (and (= 1 (length values)) (some (lambda (ch) (find ch "*?[")) (first values)))
                                 (format nil "(glob ~s)" (first values))
                                 (format nil "(list ~{~s~^ ~})" values))))
             (format nil "(dolist (~a ~a) ~{~a~^ ~})" name collection body)))))
      ((string= head "switch")
       (let* ((node (nth index commands))
              (args (and (command-node-p node) (command-node-args node)))
              (end (%control-block-boundaries commands index))
              (case-node (and end (nth (1+ index) commands)))
              (patterns (and (command-node-p case-node) (string= (command-node-command case-node) "case")
                             (command-node-args case-node)))
              (body (and end (< (+ index 2) end) (%control-body-rewrite source commands separators (+ index 2) end)))
              (word (and (= (length args) 1) (command-arg-value (first args)))))
         (when (and word patterns end (null (command-arg-quote-style (first args)))
                    (if (and (> (length word) 1) (char= (char word 0) #\$))
                        (every (lambda (ch) (or (alphanumericp ch) (char= ch #\_))) (subseq word 1))
                        (notany (lambda (ch) (find (char-code ch) (list 36 40 42 63 91 92 96))) word))
                    (and (or (= (+ index 2) end) body)
                         (notany (lambda (item) (and (command-node-p item) (string= (command-node-command item) "case")))
                                 (subseq commands (+ index 2) end)))
                    (every (lambda (arg) (and (null (command-arg-quote-style arg))
                                              (notany (lambda (ch) (find (char-code ch) (list 36 40 42 63 91 92 96))) (command-arg-value arg)))) patterns)
                    (every (lambda (separator) (eq separator :semi)) (subseq separators index end)))
           (let* ((value (if (and (> (length word) 1) (char= (char word 0) #\$)) word (format nil "~s" word)))
                  (tests (mapcar (lambda (arg) (format nil "(equal ~a ~s)" value (command-arg-value arg))) patterns))
                  (condition (if (rest tests) (format nil "(or ~{~a~^ ~})" tests) (first tests))))
             (format nil "(cond (~a ~a))" condition
                     (cond ((null body) "nil") ((rest body) (format nil "(progn ~{~a~^ ~})" body)) (t (first body))))))))
      ((member head (list "and" "or" "not") :test (function string=))
       (%connective-rewrite source commands separators index)))))

(defun %finding (node row rewrite offset)
  (let ((name-span (command-node-name-span node)))
    (list :head (getf row :head)
          :span (list (+ offset (text-span-start name-span))
                      (+ offset (text-span-end name-span)))
          :rewrite rewrite)))

(defun %command-substitution-bodies (source start end)
  "The [start,end) spans of the $( ) bodies in SOURCE between START and END,
outside single quotes. $(( )) is arithmetic, not a command."
  (let ((bodies nil)
        (position start)
        (double-quoted nil))
    (loop while (< position end)
          do (let ((character (char source position)))
               (cond
                 ((char= character #\\)
                  (incf position 2))
                 ((and (char= character #\') (not double-quoted))
                  (setf position
                        (1+ (or (position #\' source :start (1+ position) :end end)
                                (1- end)))))
                 ((char= character #\")
                  (setf double-quoted (not double-quoted))
                  (incf position))
                 ((and (char= character #\$)
                       (< (1+ position) end)
                       (char= (char source (1+ position)) #\()
                       (not (and (< (+ position 2) end)
                                 (char= (char source (+ position 2)) #\())))
                  (let ((close (%balanced-substitution-end source (1+ position))))
                    (if (and close (< close end))
                        (progn
                          (push (list (+ position 2) close) bodies)
                          (setf position (1+ close)))
                        (setf position end))))
                 (t (incf position)))))
    (nreverse bodies)))

(defun %command-word-spans (node)
  (let ((words (append (command-node-environment-assignments node)
                       (command-node-argument-forms node)
                       (loop for redirect in (command-node-redirects node)
                             for target = (ast-redirect-entry-target redirect)
                             when (command-arg-p target) collect target))))
    (loop for word in words
          for span = (and (command-arg-p word) (command-arg-source-span word))
          when span collect span)))

(defun %find-in-substitution (source body-span offset)
  "Find rejected syntax in the substitution body, propagating reader errors
located in SOURCE as the enclosing read sees it."
  (destructuring-bind (start end) body-span
    (let* ((body (subseq source start end))
           (outer *sexp-reader-state*)
           (form (handler-case
                     (let ((*sexp-reader-state* (%make-sexp-reader-state :source body))
                           (*sexp-reader-bare-sexp-head-allowed-p*
                             (eq (submission-reader-context body) :sexp)))
                       (%sexp-reader-read-bare-line body))
                   (sexp-reader-error (condition)
                     (let ((span (sexp-reader-error-source-span condition)))
                       (error 'sexp-reader-error
                              :source-span (and (consp span)
                                                (list (+ offset start (first span))
                                                      (+ offset start (second span))))
                              :source-path (and outer (%sexp-reader-state-source-path outer))
                              :source-map (and outer (%sexp-reader-state-source-map outer))
                              :cause (sexp-reader-error-cause condition)))))))
      (and form (%find-unsupported-syntax form body (+ offset start))))))
(defun reject-unsupported-sexp-substitutions (source &key source-path source-map)
  (let ((scan (scan-input source :reader-context :sexp :head-classifier (lambda (&rest args) (declare (ignore args)) :command-island))))
    (dolist (token (scan-result-tokens scan))
      (when (eq (scan-token-kind token) :dollar-unquote)
        (let* ((start (first (scan-token-span token)))
               (end (and (< (1+ start) (length source))
                         (= 40 (char-code (char source (1+ start))))
                         (and (or (>= (+ start 2) (length source)) (/= 40 (char-code (char source (+ start 2))))) (%balanced-substitution-end source (1+ start))))))
          (when end
            (let ((finding (%find-in-substitution source (list (+ start 2) end) 0)))
              (when finding
                (signal-unsupported-syntax (getf finding :head) (getf finding :span)
                                           :source-path source-path :source-map source-map
                                           :rewrite (getf finding :rewrite))))))))))
(defun %find-in-command (source node offset)
  (or (loop for span in (%command-word-spans node)
            thereis (loop for body in (%command-substitution-bodies
                                       source (first span) (second span))
                          thereis (%find-in-substitution source body offset)))
      (loop for redirect in (command-node-redirects node)
            for kind = (ast-redirect-entry-kind redirect)
            for span = (ast-redirect-entry-source-span redirect)
            for target = (ast-redirect-entry-target redirect)
            thereis (cond
                      ((member kind (list :here-document :here-document-strip-tabs))
                       (let* ((head (if (eq kind :here-document) "<<" "<<-"))
                              (start (+ offset (or (search "<<" source :start2 (first span) :end2 (second span))
                                                   (first span))))
                              (body (let ((raw (redirect-heredoc-target-body target)))
                                      (if (eq kind :here-document-strip-tabs)
                                          (with-output-to-string (out)
                                            (loop with leading = t for character across raw
                                                  do (cond ((and leading (char= character #\Tab)))
                                                           (t (write-char character out)
                                                              (setf leading (char= character #\Newline))))))
                                          raw)))
                              (rewrite (let* ((name-span (command-node-name-span node))
                                              (command (and name-span (%trimmed-source-text source (text-span-start name-span) (first span)))))
                                         (and command (member (command-node-command node) (list "cat" "grep" "wc") :test (function string=))
                                              (notany (lambda (ch) (find (char-code ch) (list 34 36 39 40 42 63 91 92 96 123))) command)
                                              (null (command-node-environment-assignments node))
                                              (= 1 (length (command-node-redirects node)))
                                              (plusp (length body))
                                              (char= (char body (1- (length body))) #\Newline)
                                              (notany (lambda (ch) (find ch (list #\$ #\\ #\`))) body)
                                              (format nil "(~a <<< ~s)" command (subseq body 0 (1- (length body))))))))
                         (list :head head :span (list start (+ start (length head))) :rewrite rewrite)))
                      ((redirect-procsub-target-p target)
                       (%find-unsupported-syntax
                        (redirect-procsub-target-form target) source offset))))))

(defun %find-in-statement (source commands separators index offset)
  (let ((statement (nth index commands)))
    (loop for stage in (%stage-nodes statement)
          for row = (%rejected-head-row stage)
          thereis (if row
                      (%finding stage row
                                (let ((rewrite (and (eq stage (first (%stage-nodes statement)))
                                              (%statement-rewrite source commands separators index row))))
                                  (or rewrite
                                      (and (some (lambda (node)
                                                   (and (pipeline-node-p node)
                                                        (some (lambda (edge) (eq (pipeline-edge-kind edge) :pipe-stderr-to-stdout))
                                                              (pipeline-node-edges node))))
                                                 commands)
                                           :unavailable)))
                                offset)
                      (and (command-node-p stage)
                           (%find-in-command source stage offset))))))

(defun %find-unsupported-syntax (form source offset)
  "The first rejected head in FORM, a bare-line AST read from SOURCE, as a
plist of :HEAD, :SPAN (offset by OFFSET) and :REWRITE, or NIL."
  (multiple-value-bind (commands separators)
      (if (sequence-node-p form)
          (values (sequence-node-commands form) (sequence-node-separators form))
          (values (list form) nil))
    (loop for index from 0 below (length commands)
          thereis (%find-in-statement source commands separators index offset))))

(defun reject-unsupported-alias-template (template template-source start fallback-span)
  "Signal UNSUPPORTED-SYNTAX-ERROR when TEMPLATE, the AST of an alias body read
from TEMPLATE-SOURCE, uses rejected syntax, so the alias fails when it is
defined. START is where TEMPLATE-SOURCE begins in the enclosing source, or NIL
when it cannot be located there; the error then covers FALLBACK-SPAN."
  (let ((finding (%find-unsupported-syntax template template-source (or start 0))))
    (when finding
      (let ((outer *sexp-reader-state*))
        (signal-unsupported-syntax (getf finding :head)
                                   (if start (getf finding :span) fallback-span)
                                   :source-path (and outer (%sexp-reader-state-source-path outer))
                                   :source-map (and outer (%sexp-reader-state-source-map outer))
                                   :rewrite (getf finding :rewrite))))))

(defun call-with-nested-alias-location (thunk start fallback-span)
  "Call THUNK, which reads an alias body. A reader error from an alias nested
in that body has a span relative to the body; signal it again at the span START
places in the enclosing source, or at FALLBACK-SPAN when START is NIL."
  (handler-case (funcall thunk)
    (unsupported-syntax-error (condition)
      (let ((span (sexp-reader-error-source-span condition))
            (outer *sexp-reader-state*))
        (signal-unsupported-syntax
         (unsupported-syntax-error-head condition)
         (if (and start span)
             (list (+ start (first span)) (+ start (second span)))
             fallback-span)
         :source-path (and outer (%sexp-reader-state-source-path outer))
         :source-map (and outer (%sexp-reader-state-source-map outer))
         :rewrite (or (unsupported-syntax-error-rewrite condition)
                      :unavailable))))
    (sexp-reader-error (condition)
      (let ((span (sexp-reader-error-source-span condition))
            (outer *sexp-reader-state*))
        (error 'sexp-reader-error
               :source-span (if (and start span)
                                (list (+ start (first span))
                                      (+ start (second span)))
                                fallback-span)
               :source-path (and outer (%sexp-reader-state-source-path outer))
               :source-map (and outer (%sexp-reader-state-source-map outer))
               :cause (sexp-reader-error-cause condition))))))

(defun reject-unsupported-bare-line-syntax (form source &key source-path source-map)
  "Signal UNSUPPORTED-SYNTAX-ERROR when FORM, the bare-line AST READ-SUBMISSION
read from SOURCE, uses syntax +UNSUPPORTED-BARE-LINE-SYNTAX+ rejects."
  (let ((finding (%find-unsupported-syntax form source 0)))
    (when finding
      (signal-unsupported-syntax (getf finding :head) (getf finding :span)
                                 :source-path source-path
                                 :source-map source-map
                                 :rewrite (getf finding :rewrite)))))
