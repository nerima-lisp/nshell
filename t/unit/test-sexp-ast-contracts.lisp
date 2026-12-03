(in-package #:nshell/test)

;;; The shared AST types are tested through constructor/getter round trips and
;;; validation invariants over generated values.  Examples that describe a
;;; fixed legacy runtime type or a fixed package/interface contract are kept
;;; and marked per example.

(defparameter *ast-test-quote-styles* '(nil :single :double))

(defun %ast-test-random-span (rng)
  (let ((start (pbt-random-below rng 20)))
    (list start (+ start (pbt-random-below rng 8)))))

(defun gen-ast-string ()
  (gen-string :min-length 0 :max-length 8
              :characters "abcXYZ019 _-./"))

(defun gen-source-span ()
  (make-pbt-generator
   (lambda (rng) (%ast-test-random-span rng))
   :name :source-span))

(defun gen-optional-source-span ()
  (make-pbt-generator
   (lambda (rng)
     (when (plusp (pbt-random-below rng 2))
       (%ast-test-random-span rng)))
   :name :optional-source-span))

(defun gen-quote-style ()
  (make-pbt-generator
   (lambda (rng)
     (nth (pbt-random-below rng (length *ast-test-quote-styles*))
          *ast-test-quote-styles*))
   :name :quote-style))

(defun gen-boolean ()
  (gen-in-range 0 1))

(defun gen-escaped-positions ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 4)
           collect (pbt-random-below rng 22)))
   :name :escaped-positions))

(defun gen-command-fragment ()
  (make-pbt-generator
   (lambda (rng)
     (nshell.domain.parsing:make-command-fragment
      (%pbt-produce-from (gen-ast-string) rng)
      (nth (pbt-random-below rng (length *ast-test-quote-styles*))
           *ast-test-quote-styles*)
      (loop repeat (pbt-random-below rng 3)
            collect (pbt-random-below rng 22))))
   :name :command-fragment))

(defun gen-command-arg ()
  (make-pbt-generator
   (lambda (rng)
     (nshell.domain.parsing:make-command-arg
      (%pbt-produce-from (gen-ast-string) rng)
      (nth (pbt-random-below rng (length *ast-test-quote-styles*))
           *ast-test-quote-styles*)
      (plusp (pbt-random-below rng 2))
      nil
      (%ast-test-random-span rng)
      (plusp (pbt-random-below rng 2))
      (plusp (pbt-random-below rng 2))))
   :name :command-arg))

(defun gen-command-arg-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 4)
           collect (%pbt-produce-from (gen-command-arg) rng)))
   :name :command-arg-list))

(defun gen-command-node ()
  (make-pbt-generator
   (lambda (rng)
     (nshell.domain.parsing:make-command-node
      (%pbt-produce-from (gen-ast-string) rng)
      (loop repeat (pbt-random-below rng 3)
            collect (%pbt-produce-from (gen-command-arg) rng))
      (%ast-test-random-span rng)
      (nth (pbt-random-below rng (length *ast-test-quote-styles*))
           *ast-test-quote-styles*)))
   :name :command-node))

(defun gen-command-node-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 4)
           collect (%pbt-produce-from (gen-command-node) rng)))
   :name :command-node-list))

(defun %ast-test-fragment-spec (fragment)
  (list (nshell.domain.parsing:command-fragment-value fragment)
        (nshell.domain.parsing:command-fragment-quote-style fragment)
        (nshell.domain.parsing:command-fragment-escaped-positions fragment)))

(defun %ast-test-command-fragment-holds-p (value style positions)
  (let ((fragment
          (nshell.domain.parsing:make-command-fragment value style positions)))
    (and (nshell.domain.parsing:command-fragment-p fragment)
         (string= value (nshell.domain.parsing:command-fragment-value fragment))
         (eql style (nshell.domain.parsing:command-fragment-quote-style fragment))
         (equal positions
                (nshell.domain.parsing:command-fragment-escaped-positions fragment)))))

(defun %ast-test-command-arg-holds-p (value style here-doc span glob expand)
  (let ((arg (nshell.domain.parsing:make-command-arg
              value style here-doc nil span glob expand)))
    (and (nshell.domain.parsing:command-arg-p arg)
         (string= value (nshell.domain.parsing:command-arg-value arg))
         (eql style (nshell.domain.parsing:command-arg-quote-style arg))
         (eql (and here-doc t)
              (nshell.domain.parsing:command-arg-here-doc-literal-p arg))
         (equal (list (list value style nil))
                (mapcar #'%ast-test-fragment-spec
                        (nshell.domain.parsing:command-arg-fragments arg)))
         (equal span (nshell.domain.parsing:command-arg-source-span arg))
         (eql (and glob t) (nshell.domain.parsing:command-arg-glob-p arg))
         (eql (and expand t) (nshell.domain.parsing:command-arg-expand-p arg)))))

(defun %ast-test-command-arg-default-glob-p (value style)
  (let ((arg (nshell.domain.parsing:make-command-arg value style)))
    (eql (null style) (nshell.domain.parsing:command-arg-glob-p arg))))

(defun %ast-test-evaluated-arg-holds-p (value span glob expand)
  (let ((arg (nshell.domain.parsing:make-evaluated-command-arg
              value span glob expand)))
    (and (equal value (nshell.domain.parsing:evaluated-command-arg-value arg))
         (equal span
                (nshell.domain.parsing:evaluated-command-arg-source-span arg))
         (eql (and glob t)
              (nshell.domain.parsing:evaluated-command-arg-glob-p arg))
         (eql (and expand t)
              (nshell.domain.parsing:evaluated-command-arg-expand-p arg)))))

(defparameter *ast-test-redirect-kinds*
  '(:input-file :output-file :append-output-file :force-output-file
    :error-file :append-error-file :both-output-files
    :append-both-output-files :duplicate-input-fd :duplicate-output-fd
    :here-document :here-document-strip-tabs :here-string
    :process-substitution-input :process-substitution-output))

(defun %ast-test-command (name) 
  (nshell.domain.parsing:make-command-node name nil '(0 1)))

(defun %ast-test-procsub-target (direction fd-index)
  (nshell.domain.parsing:make-redirect-procsub-target
   direction
   (if (zerop (mod fd-index 2))
       (%ast-test-command "cat")
       (nshell.domain.parsing:make-pipeline-node
        (list (%ast-test-command "cat") (%ast-test-command "wc")) '(0 6)))))

(defun %ast-test-valid-redirect-parts (kind-index fd-index)
  "Return (values KIND FILE-DESCRIPTOR TARGET) for a valid redirect entry."
  (let* ((kind (nth kind-index *ast-test-redirect-kinds*))
         (descriptor (mod fd-index 5)))
    (values
     kind
     (case kind
       ((:both-output-files :append-both-output-files
         :process-substitution-input :process-substitution-output)
        nil)
       (t descriptor))
     (case kind
       ((:both-output-files :append-both-output-files
         :append-output-file :force-output-file :error-file
         :append-error-file :here-string)
        (nshell.domain.parsing:make-command-arg "path" nil))
       ((:duplicate-input-fd :duplicate-output-fd)
        (if (zerop (mod fd-index 2))
            (nshell.domain.parsing:make-redirect-fd-target descriptor)
            (nshell.domain.parsing:make-redirect-fd-close-target)))
       ((:here-document :here-document-strip-tabs)
        (nshell.domain.parsing:make-redirect-heredoc-target
         (nshell.domain.parsing:make-command-arg "EOF" nil)
         "body"
         t
         (eq kind :here-document-strip-tabs)
         '(10 14)))
       (:process-substitution-input
        (%ast-test-procsub-target :input fd-index))
       (:process-substitution-output
        (%ast-test-procsub-target :output fd-index))
       ((:input-file :output-file)
        (if (zerop (mod fd-index 3))
            (nshell.domain.parsing:make-command-arg "path" nil)
            (%ast-test-procsub-target
             (if (eq kind :input-file) :input :output)
             fd-index)))))))

(defun %ast-test-redirect-entry-holds-p (kind-index fd-index span order)
  (multiple-value-bind (kind descriptor target)
      (%ast-test-valid-redirect-parts kind-index fd-index)
    (let ((entry (nshell.domain.parsing:make-ast-redirect-entry
                  kind descriptor target span order)))
      (and (nshell.domain.parsing:ast-redirect-entry-p entry)
           (eql kind (nshell.domain.parsing:ast-redirect-entry-kind entry))
           (eql descriptor
                (nshell.domain.parsing:ast-redirect-entry-file-descriptor entry))
           (eq target (nshell.domain.parsing:ast-redirect-entry-target entry))
           (equal span
                  (nshell.domain.parsing:ast-redirect-entry-source-span entry))
           (eql order
                (nshell.domain.parsing:ast-redirect-entry-source-order entry))))))

(defun %ast-test-command-node-holds-p (command args span style force-p)
  (let ((node (nshell.domain.parsing:make-command-node
               command args span style nil nil force-p)))
    (and (nshell.domain.parsing:command-node-p node)
         (string= command
                  (nshell.domain.parsing:command-node-command node))
         (eql style
              (nshell.domain.parsing:command-node-command-quote-style node))
         (equal args (nshell.domain.parsing:command-node-args node))
         (equal args (nshell.domain.parsing:command-node-argument-forms node))
         (equal (list (list command style nil))
                (mapcar #'%ast-test-fragment-spec
                        (nshell.domain.parsing:command-node-command-fragments node)))
         (null (nshell.domain.parsing:command-node-redirects node))
         (eql (and force-p t)
              (nshell.domain.parsing:command-node-force-external-p node))
         (equal span (nshell.domain.parsing:ast-node-span node))
         (keywordp (nshell.domain.parsing:ast-node-type node))
         (equal (mapcar #'nshell.domain.parsing:command-arg-value args)
                (nshell.domain.parsing:command-node-arg-values node)))))

(defun %ast-test-command-node-forms-holds-p (command args value-form)
  (let* ((forms (append args (list value-form)))
         (node (nshell.domain.parsing:make-command-node
                command args '(0 10) nil nil nil nil forms)))
    (and (equal args (nshell.domain.parsing:command-node-args node))
         (equal forms
                (nshell.domain.parsing:command-node-argument-forms node))
         (equal (mapcar #'nshell.domain.parsing:command-arg-value args)
                (nshell.domain.parsing:command-node-arg-values node)))))

(defun %ast-test-pipeline-holds-p (commands span)
  (let* ((edges (loop repeat (max 0 (1- (length commands)))
                      collect (nshell.domain.parsing:make-pipeline-edge
                               :pipe '(0 2))))
         (node (nshell.domain.parsing:make-pipeline-node
                commands span edges)))
    (and (nshell.domain.parsing:pipeline-node-p node)
         (equal commands (nshell.domain.parsing:pipeline-node-commands node))
         (equal edges (nshell.domain.parsing:pipeline-node-edges node))
         (equal span (nshell.domain.parsing:ast-node-span node))
         (keywordp (nshell.domain.parsing:ast-node-type node)))))

(defun %ast-test-sequence-holds-p (commands separators span)
  (let ((node (nshell.domain.parsing:make-sequence-node
               commands separators span)))
    (and (nshell.domain.parsing:sequence-node-p node)
         (equal commands (nshell.domain.parsing:sequence-node-commands node))
         (equal separators
                (nshell.domain.parsing:sequence-node-separators node))
         (equal span (nshell.domain.parsing:ast-node-span node))
         (keywordp (nshell.domain.parsing:ast-node-type node))
         (equal (mapcar #'list commands (append separators '(nil)))
                (mapcar
                 (lambda (pair)
                   (list
                    (nshell.domain.parsing:sequence-node-command-separator-command pair)
                    (nshell.domain.parsing:sequence-node-command-separator-separator pair)))
                 (nshell.domain.parsing:sequence-node-command-separators node))))))

(defun %ast-test-terminal-sequence-holds-p (inner terminal)
  (let* ((separators (append inner (list terminal)))
         (commands (loop repeat (1+ (length inner))
                         collect (%ast-test-command "echo")))
         (expected (if (eq terminal :semi) (butlast separators) separators))
         (node (nshell.domain.parsing:make-sequence-node
                commands separators '(0 8))))
    (and (equal commands (nshell.domain.parsing:sequence-node-commands node))
         (equal expected (nshell.domain.parsing:sequence-node-separators node))
         (equal (mapcar #'list commands (append expected '(nil)))
                (mapcar
                 (lambda (pair)
                   (list
                    (nshell.domain.parsing:sequence-node-command-separator-command pair)
                    (nshell.domain.parsing:sequence-node-command-separator-separator pair)))
                 (nshell.domain.parsing:sequence-node-command-separators node))))))

(defun gen-command-value-form ()
  (make-pbt-generator
   (lambda (rng)
     (nshell.domain.parsing:make-command-value-form
      (nth (pbt-random-below rng 3) '(:value :splice :quoted))
      (%pbt-produce-from (gen-ast-string) rng)
      (%ast-test-random-span rng)))
   :name :command-value-form))

(defun gen-separator-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 3)
           collect (nth (pbt-random-below rng 4)
                        '(:semi :and :or :amp))))
   :name :separator-list))

(defun %ast-test-if-node-holds-p (condition then-body else-body span)
  (let ((node (nshell.domain.parsing::make-if-node
               condition then-body else-body span)))
    (and (nshell.domain.parsing:if-node-p node)
         (eq condition (nshell.domain.parsing:if-node-condition node))
         (equal then-body (nshell.domain.parsing:if-node-then-branch node))
         (equal else-body (nshell.domain.parsing:if-node-else-branch node))
         (equal span (nshell.domain.parsing:ast-node-span node)))))

(defun %ast-test-for-node-holds-p (var-name in-values body span)
  (let ((node (nshell.domain.parsing::make-for-node
               var-name in-values body span)))
    (and (nshell.domain.parsing:for-node-p node)
         (string= var-name (nshell.domain.parsing:for-node-var-name node))
         (equal in-values (nshell.domain.parsing:for-node-in-values node))
         (equal body (nshell.domain.parsing:for-node-body node))
         (equal span (nshell.domain.parsing:ast-node-span node)))))

(defun %ast-test-while-node-holds-p (condition body span)
  (let ((node (nshell.domain.parsing::make-while-node condition body span)))
    (and (nshell.domain.parsing:while-node-p node)
         (eq condition (nshell.domain.parsing:while-node-condition node))
         (equal body (nshell.domain.parsing:while-node-body node))
         (equal span (nshell.domain.parsing:ast-node-span node)))))

(defun %ast-test-case-node-holds-p (value clauses span)
  (let ((node (nshell.domain.parsing::make-case-node value clauses span)))
    (and (nshell.domain.parsing:case-node-p node)
         (string= value (nshell.domain.parsing:case-node-value node))
         (equal clauses (nshell.domain.parsing:case-node-clauses node))
         (equal span (nshell.domain.parsing:ast-node-span node)))))

(defun %ast-test-begin-node-holds-p (body span)
  (let ((node (nshell.domain.parsing::make-begin-end-node body span)))
    (and (nshell.domain.parsing:begin-end-node-p node)
         (equal body (nshell.domain.parsing:begin-end-node-body node))
         (equal span (nshell.domain.parsing:ast-node-span node)))))

(defun %ast-test-case-clause-holds-p (pattern body)
  (let ((clause (nshell.domain.parsing:make-case-clause pattern body)))
    (and (nshell.domain.parsing:case-clause-p clause)
         (string= pattern (nshell.domain.parsing:case-clause-pattern clause))
         (equal body (nshell.domain.parsing:case-clause-body clause)))))

(defun %ast-test-command-value-form-holds-p (kind form span)
  (let ((value-form (nshell.domain.parsing:make-command-value-form
                     kind form span)))
    (and (nshell.domain.parsing:command-value-form-p value-form)
         (eql kind (nshell.domain.parsing:command-value-form-kind value-form))
         (equal form (nshell.domain.parsing:command-value-form-form value-form))
         (equal span
                (nshell.domain.parsing:command-value-form-source-span value-form)))))

(defparameter *ast-test-invalid-spans*
  '((3 2) (-1 2) (1) (1 2 3) ("a" 2) (1.5 2))
  "Source spans the constructors must reject.")

(defparameter *ast-test-span-constructors*
  (list (lambda (span)
          (nshell.domain.parsing:make-command-node "x" nil span))
        (lambda (span)
          (nshell.domain.parsing:make-pipeline-node nil span))
        (lambda (span)
          (nshell.domain.parsing:make-sequence-node nil nil span))
        (lambda (span)
          (nshell.domain.parsing::make-if-node nil nil nil span))
        (lambda (span)
          (nshell.domain.parsing::make-for-node "x" nil nil span))
        (lambda (span)
          (nshell.domain.parsing::make-while-node nil nil span))
        (lambda (span)
          (nshell.domain.parsing::make-case-node "x" nil span))
        (lambda (span)
          (nshell.domain.parsing::make-begin-end-node nil span))
        (lambda (span)
          (nshell.domain.parsing:make-pipeline-edge :pipe span))
        (lambda (span)
          (nshell.domain.parsing:make-command-arg "x" nil nil nil span))
        (lambda (span)
          (nshell.domain.parsing:make-evaluated-command-arg 1 span))
        (lambda (span)
          (nshell.domain.parsing:make-command-value-form :value 'x span))
        (lambda (span)
          (nshell.domain.parsing:make-redirect-heredoc-target
           (nshell.domain.parsing:make-command-arg "EOF" nil)
           "body" t nil span))
        (lambda (span)
          (nshell.domain.parsing:make-ast-redirect-entry
           :input-file 0
           (nshell.domain.parsing:make-command-arg "path" nil)
           span 0))))

(defun gen-invalid-span-index ()
  (gen-in-range 0 (1- (length *ast-test-invalid-spans*))))

(defun gen-span-constructor-index ()
  (gen-in-range 0 (1- (length *ast-test-span-constructors*))))

(describe "shared-sexp-ast-contracts"
  ;; Regression example: the fixed constructor/accessor matrix is retained
  ;; as the fixed-input check for every shared AST type.
  (it "constructs-and-reads-every-shared-ast-value"
    (let* ((fragment
             (nshell.domain.parsing:make-command-fragment
              "wild*" :double '(0 4)))
           (argument
             (nshell.domain.parsing:make-command-arg
              "out.txt" :single t (list fragment) '(2 9) nil))
           (evaluated-argument
             (nshell.domain.parsing:make-evaluated-command-arg
              17 '(3 5) t))
           (fd-target
             (nshell.domain.parsing:make-redirect-fd-target 2))
           (close-target
             (nshell.domain.parsing:make-redirect-fd-close-target))
           (heredoc-target
             (nshell.domain.parsing:make-redirect-heredoc-target
              argument "body
" t nil '(10 15)))
           (procsub-command
             (nshell.domain.parsing:make-command-node "cat" nil '(15 18)))
           (procsub-target
             (nshell.domain.parsing:make-redirect-procsub-target
              :output procsub-command))
           (ast-redirect
             (nshell.domain.parsing:make-ast-redirect-entry
              :output-file 1 argument '(2 9) 0))
           (command
             (nshell.domain.parsing:make-command-node
              "echo" (list argument) '(0 20) :double (list fragment)
              (list ast-redirect) t))
           (edge
             (nshell.domain.parsing:make-pipeline-edge
              :pipe-stderr-to-stdout '(20 23)))
           (pipeline
             (nshell.domain.parsing:make-pipeline-node
              (list command procsub-command) '(0 28) (list edge)))
           (sequence
             (nshell.domain.parsing:make-sequence-node
              (list command pipeline) '(:semi) '(0 28)))
           (pair
             (first (nshell.domain.parsing:sequence-node-command-separators
                     sequence))))
      (expect (nshell.domain.parsing:command-fragment-p fragment) :to-be-truthy)
      (expect "wild*" :to-equal
              (nshell.domain.parsing:command-fragment-value fragment))
      (expect :double :to-equal
              (nshell.domain.parsing:command-fragment-quote-style fragment))
      (expect '(0 4) :to-equal
              (nshell.domain.parsing:command-fragment-escaped-positions fragment))
      (expect (nshell.domain.parsing:command-arg-p argument) :to-be-truthy)
      (expect "out.txt" :to-equal
              (nshell.domain.parsing:command-arg-value argument))
      (expect :single :to-equal
              (nshell.domain.parsing:command-arg-quote-style argument))
      (expect (nshell.domain.parsing:command-arg-here-doc-literal-p argument) :to-be-truthy)
      (expect (list fragment) :to-equal
              (nshell.domain.parsing:command-arg-fragments argument))
      (expect '(2 9) :to-equal
              (nshell.domain.parsing:command-arg-source-span argument))
      (expect nil :to-equal
              (nshell.domain.parsing:command-arg-glob-p argument))
      (expect 17 :to-equal
              (nshell.domain.parsing:evaluated-command-arg-value
               evaluated-argument))
      (expect '(3 5) :to-equal
              (nshell.domain.parsing:evaluated-command-arg-source-span
               evaluated-argument))
      (expect (nshell.domain.parsing:evaluated-command-arg-glob-p
               evaluated-argument) :to-be-truthy)
      (expect 2 :to-equal
              (nshell.domain.parsing:redirect-fd-target-file-descriptor
               fd-target))
      (expect (nshell.domain.parsing:redirect-fd-close-target-p close-target) :to-be-truthy)
      (expect argument :to-equal
              (nshell.domain.parsing:redirect-heredoc-target-delimiter
               heredoc-target))
      (expect "body
" :to-equal
              (nshell.domain.parsing:redirect-heredoc-target-body
               heredoc-target))
      (expect (nshell.domain.parsing:redirect-heredoc-target-expand-p
               heredoc-target) :to-be-truthy)
      (expect nil :to-equal
              (nshell.domain.parsing:redirect-heredoc-target-strip-tabs-p
               heredoc-target))
      (expect '(10 15) :to-equal
              (nshell.domain.parsing:redirect-heredoc-target-body-span
               heredoc-target))
      (expect :output :to-equal
              (nshell.domain.parsing:redirect-procsub-target-direction
               procsub-target))
      (expect procsub-command :to-equal
              (nshell.domain.parsing:redirect-procsub-target-form
               procsub-target))
      (expect (nshell.domain.parsing:ast-redirect-entry-p ast-redirect) :to-be-truthy)
      (expect :output-file :to-equal
              (nshell.domain.parsing:ast-redirect-entry-kind ast-redirect))
      (expect 1 :to-equal
              (nshell.domain.parsing:ast-redirect-entry-file-descriptor
               ast-redirect))
      (expect argument :to-equal
              (nshell.domain.parsing:ast-redirect-entry-target ast-redirect))
      (expect '(2 9) :to-equal
              (nshell.domain.parsing:ast-redirect-entry-source-span ast-redirect))
      (expect 0 :to-equal
              (nshell.domain.parsing:ast-redirect-entry-source-order ast-redirect))
      (expect "echo" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect :double :to-equal
              (nshell.domain.parsing:command-node-command-quote-style command))
      (expect (list fragment) :to-equal
              (nshell.domain.parsing:command-node-command-fragments command))
      (expect (list argument) :to-equal
              (nshell.domain.parsing:command-node-args command))
      (expect (list ast-redirect) :to-equal
              (nshell.domain.parsing:command-node-redirects command))
      (expect (nshell.domain.parsing:command-node-force-external-p command) :to-be-truthy)
      (expect (keywordp (nshell.domain.parsing:ast-node-type command)) :to-be-truthy)
      (expect '(0 20) :to-equal
              (nshell.domain.parsing:ast-node-span command))
      (expect '("out.txt") :to-equal
              (nshell.domain.parsing:command-node-arg-values command))
      (expect :pipe-stderr-to-stdout :to-equal
              (nshell.domain.parsing:pipeline-edge-kind edge))
      (expect '(20 23) :to-equal
              (nshell.domain.parsing:pipeline-edge-source-span edge))
      (expect (list command procsub-command) :to-equal
              (nshell.domain.parsing:pipeline-node-commands pipeline))
      (expect (list edge) :to-equal
              (nshell.domain.parsing:pipeline-node-edges pipeline))
      (expect (keywordp (nshell.domain.parsing:ast-node-type pipeline)) :to-be-truthy)
      (expect '(0 28) :to-equal
              (nshell.domain.parsing:ast-node-span pipeline))
      (expect (list command pipeline) :to-equal
              (nshell.domain.parsing:sequence-node-commands sequence))
      (expect '(:semi) :to-equal
              (nshell.domain.parsing:sequence-node-separators sequence))
      (expect (keywordp (nshell.domain.parsing:ast-node-type sequence)) :to-be-truthy)
      (expect '(0 28) :to-equal
              (nshell.domain.parsing:ast-node-span sequence))
      (expect (nshell.domain.parsing:sequence-node-command-separator-p pair) :to-be-truthy)
      (expect command :to-equal
              (nshell.domain.parsing:sequence-node-command-separator-command pair))
      (expect :semi :to-equal
              (nshell.domain.parsing:sequence-node-command-separator-separator
               pair))))
  (it "command-fragments-round-trip-generated-fields"
    (check-property (:trials 80)
        ((value (gen-ast-string))
         (style (gen-quote-style))
         (positions (gen-escaped-positions)))
      (%ast-test-command-fragment-holds-p value style positions)))
  (it "command-arguments-round-trip-generated-fields"
    (check-property (:trials 80)
        ((value (gen-ast-string))
         (style (gen-quote-style))
         (here-doc (gen-boolean))
         (span (gen-optional-source-span))
         (glob (gen-boolean))
         (expand (gen-boolean)))
      (%ast-test-command-arg-holds-p value style (plusp here-doc) span
                                     (plusp glob) (plusp expand))))
  (it "command-argument-glob-default-follows-quote-style"
    (check-property (:trials 80)
        ((value (gen-ast-string))
         (style (gen-quote-style)))
      (%ast-test-command-arg-default-glob-p value style)))
  (it "evaluated-command-arguments-round-trip-generated-fields"
    (check-property (:trials 80)
        ((value (gen-ast-string))
         (span (gen-optional-source-span))
         (glob (gen-boolean))
         (expand (gen-boolean)))
      (%ast-test-evaluated-arg-holds-p value span (plusp glob) (plusp expand))))
  (it "redirect-entries-round-trip-valid-generated-combinations"
    (check-property (:trials 100)
        ((kind-index (gen-in-range 0 (1- (length *ast-test-redirect-kinds*))))
         (fd-index (gen-in-range 0 4))
         (span (gen-optional-source-span))
         (order (gen-in-range 0 20)))
      (%ast-test-redirect-entry-holds-p kind-index fd-index span order)))
  (it "command-nodes-round-trip-generated-fields"
    (check-property (:trials 80)
        ((command (gen-ast-string))
         (args (gen-command-arg-list))
         (span (gen-optional-source-span))
         (style (gen-quote-style))
         (force-p (gen-boolean)))
      (%ast-test-command-node-holds-p command args span style (plusp force-p))))
  (it "command-node-value-forms-stay-consistent-with-args"
    (check-property (:trials 80)
        ((command (gen-ast-string))
         (args (gen-command-arg-list))
         (value-form (gen-command-value-form)))
      (%ast-test-command-node-forms-holds-p command args value-form)))
  (it "pipeline-nodes-round-trip-generated-fields"
    (check-property (:trials 80)
        ((commands (gen-command-node-list))
         (span (gen-optional-source-span)))
      (%ast-test-pipeline-holds-p commands span)))
  (it "sequence-nodes-store-generated-separators"
    (check-property (:trials 80)
        ((commands (gen-command-node-list))
         (separator-index (gen-in-range 0 3))
         (span (gen-optional-source-span)))
      (let* ((count (length commands))
             (separators
               (when (plusp count)
                 (loop for index below (1- count)
                       collect (nth (mod (+ index separator-index) 4)
                                    '(:semi :and :or :amp))))))
        (%ast-test-sequence-holds-p commands separators span))))
  (it "terminal-sequence-separators-follow-the-semi-and-amp-rules"
    (check-property (:trials 80)
        ((inner (gen-separator-list))
         (terminal-index (gen-in-range 0 1)))
      (%ast-test-terminal-sequence-holds-p
       inner (nth terminal-index '(:semi :amp)))))
  (it "control-flow-nodes-round-trip-generated-fields"
    (check-property (:trials 80)
        ((condition (gen-command-node))
         (then-body (gen-command-node-list))
         (else-body (gen-command-node-list))
         (span (gen-optional-source-span))
         (var-name (gen-ast-string))
         (in-values (gen-command-arg-list))
         (pattern (gen-ast-string))
         (value (gen-ast-string)))
      (and (%ast-test-if-node-holds-p condition then-body else-body span)
           (%ast-test-for-node-holds-p
            var-name
            (mapcar #'nshell.domain.parsing:command-arg-value in-values)
            then-body span)
           (%ast-test-while-node-holds-p condition then-body span)
           (%ast-test-case-clause-holds-p pattern then-body)
           (%ast-test-case-node-holds-p
            value
            (list (nshell.domain.parsing:make-case-clause pattern then-body))
            span)
           (%ast-test-begin-node-holds-p then-body span))))
  (it "command-value-forms-round-trip-generated-fields"
    (check-property (:trials 80)
        ((kind-index (gen-in-range 0 2))
         (form (gen-ast-string))
         (span (gen-optional-source-span)))
      (%ast-test-command-value-form-holds-p
       (nth kind-index '(:value :splice :quoted)) form span)))
  (it "argument-helpers-read-generated-strings-and-arguments"
    (check-property (:trials 80)
        ((value (gen-ast-string))
         (style (gen-quote-style))
         (here-doc (gen-boolean)))
      (let ((arg (nshell.domain.parsing:make-command-arg
                  value style (plusp here-doc))))
        (and (string= value (nshell.domain.parsing:arg-value value))
             (string= value (nshell.domain.parsing:arg-value arg))
             (eql style (nshell.domain.parsing:arg-quote-style arg))
             (eql (plusp here-doc)
                  (if (nshell.domain.parsing:arg-here-doc-literal-p arg) t nil))
             (null (nshell.domain.parsing:arg-quote-style value))
             (null (nshell.domain.parsing:arg-here-doc-literal-p value))))))
  (it "every-constructor-rejects-invalid-source-spans"
    (dolist (span *ast-test-invalid-spans*)
      (dolist (constructor *ast-test-span-constructors*)
        (let ((span span) (constructor constructor))
          (expect (lambda () (funcall constructor span)) :to-throw 'error))))
    (check-property (:trials 60)
        ((index (gen-invalid-span-index))
         (constructor-index (gen-span-constructor-index)))
      (handler-case
          (progn
            (funcall (nth constructor-index *ast-test-span-constructors*)
                     (nth index *ast-test-invalid-spans*))
            nil)
        (simple-error () t))))
  (it "rejects-generated-invalid-sequence-shapes"
    (check-property (:trials 60)
        ((commands (gen-command-node-list))
         (separator-count (gen-in-range 0 3)))
      (let ((separators
              (when (plusp (length commands))
                (loop repeat separator-count collect :semi))))
        (handler-case
            (let ((node (nshell.domain.parsing:make-sequence-node
                         commands separators)))
              ;; A successful construction must satisfy the documented shape.
              (equal (if (= (length separators) (length commands))
                         (butlast separators)
                         separators)
                     (nshell.domain.parsing:sequence-node-separators node)))
          (simple-error () t)))))
  (it "rejects-generated-invalid-redirect-combinations"
    (check-property (:trials 60)
        ((kind-index (gen-in-range 0 (1- (length *ast-test-redirect-kinds*))))
         (fd (gen-in-range 0 4)))
      (let* ((kind (nth kind-index *ast-test-redirect-kinds*))
             (target
               (cond
                 ((member kind '(:both-output-files
                                 :append-both-output-files))
                  ;; Both-output kinds take no descriptor.
                  (nshell.domain.parsing:make-command-arg "path" nil))
                 ((member kind '(:here-document :here-document-strip-tabs
                                 :duplicate-input-fd :duplicate-output-fd
                                 :process-substitution-input
                                 :process-substitution-output))
                  ;; These need a heredoc/fd/procsub target, not a plain word.
                  (nshell.domain.parsing:make-command-arg "path" nil))
                 (t
                  ;; File-target kinds reject an fd close target.
                  (nshell.domain.parsing:make-redirect-fd-close-target)))))
        (handler-case
            (progn
              (nshell.domain.parsing:make-ast-redirect-entry
               kind
               fd target nil 0)
              nil)
          (simple-error () t)))))
  ;; Retained: the fixed command-argument/value-form order is the unevaluated-value regression.
  (it "stores-unevaluated-command-values-in-order"
      (let* ((static-arg
              (nshell.domain.parsing:make-command-arg
               "release" nil nil nil '(0 7)))
             (numeric-token
              (nshell.domain.parsing:make-command-arg
               "42" nil nil nil '(22 24) nil))
             (comma-form
              (nshell.domain.parsing:make-command-value-form
               :value '(unquote branch) '(8 16)))
             (dollar-form
              (nshell.domain.parsing:make-command-value-form
               :value '(unquote branch) '(17 21)))
             (splice-form
              (nshell.domain.parsing:make-command-value-form
               :splice '(unquote-splicing branches) '(22 31)))
             (quoted-form
              (nshell.domain.parsing:make-command-value-form
               :quoted '(list 1 2) '(32 42)))
             (forms (list static-arg comma-form dollar-form
                          splice-form quoted-form numeric-token))
             (command
              (nshell.domain.parsing:make-command-node
               "deploy" (list static-arg numeric-token) '(0 43)
               nil nil nil nil forms))
             (legacy-command
              (nshell.domain.parsing:make-command-node "legacy" (list static-arg))))
        (expect (nshell.domain.parsing:command-value-form-p comma-form) :to-be-truthy)
        (expect :value :to-equal
                (nshell.domain.parsing:command-value-form-kind comma-form))
        (expect '(unquote branch) :to-equal
                (nshell.domain.parsing:command-value-form-form comma-form))
        (expect '(8 16) :to-equal
                (nshell.domain.parsing:command-value-form-source-span comma-form))
        (expect :value :to-equal
                (nshell.domain.parsing:command-value-form-kind dollar-form))
        (expect :splice :to-equal
                (nshell.domain.parsing:command-value-form-kind splice-form))
        (expect :quoted :to-equal
                (nshell.domain.parsing:command-value-form-kind quoted-form))
        (expect forms :to-equal
                (nshell.domain.parsing:command-node-argument-forms command))
        (expect (list static-arg numeric-token) :to-equal
                (nshell.domain.parsing:command-node-args command))
        (expect '("release" "42") :to-equal
                (nshell.domain.parsing:command-node-arg-values command))
        (expect (list static-arg) :to-equal
                (nshell.domain.parsing:command-node-argument-forms legacy-command))
        (expect (lambda ()
                  (nshell.domain.parsing:make-command-value-form :literal 42))
                :to-throw 'error)
        (expect (lambda ()
                  (nshell.domain.parsing:make-command-node
                   "bad" nil nil nil nil nil nil (list "untyped")))
                :to-throw 'error)
        (expect (lambda ()
                  (nshell.domain.parsing:make-command-node
                   "bad" (list numeric-token) nil nil nil nil nil
                   (list static-arg)))
                :to-throw 'error)))
  ;; Retained: the fixed redirect/procsub matrix covers every target type and its rejection cases.
  (it "validates-process-substitution-and-redirect-contracts"
      (let* ((command
              (nshell.domain.parsing:make-command-node "cat" nil '(0 3)))
             (pipeline
              (nshell.domain.parsing:make-pipeline-node
               (list command (nshell.domain.parsing:make-command-node "wc" nil))))
             (sequence
              (nshell.domain.parsing:make-sequence-node (list command)))
             (argument (nshell.domain.parsing:make-command-arg "path" nil))
             (fd-target (nshell.domain.parsing:make-redirect-fd-target 1))
             (close-target (nshell.domain.parsing:make-redirect-fd-close-target))
             (heredoc-target
              (nshell.domain.parsing:make-redirect-heredoc-target
               argument "body" t nil '(10 15)))
             (strip-heredoc-target
              (nshell.domain.parsing:make-redirect-heredoc-target
               argument "body" nil t '(10 15)))
             (procsub-input
              (nshell.domain.parsing:make-redirect-procsub-target :input command))
             (procsub-output
              (nshell.domain.parsing:make-redirect-procsub-target :output pipeline))
             (entries
              (list
               (nshell.domain.parsing:make-ast-redirect-entry
                :input-file 0 argument nil 0)
               (nshell.domain.parsing:make-ast-redirect-entry
                :output-file 1 argument nil 1)
               (nshell.domain.parsing:make-ast-redirect-entry
                :append-output-file 1 argument nil 2)
               (nshell.domain.parsing:make-ast-redirect-entry
                :force-output-file 1 argument nil 3)
               (nshell.domain.parsing:make-ast-redirect-entry
                :error-file 2 argument nil 4)
               (nshell.domain.parsing:make-ast-redirect-entry
                :append-error-file 2 argument nil 5)
               (nshell.domain.parsing:make-ast-redirect-entry
                :both-output-files nil argument nil 6)
               (nshell.domain.parsing:make-ast-redirect-entry
                :append-both-output-files nil argument nil 7)
               (nshell.domain.parsing:make-ast-redirect-entry
                :duplicate-input-fd 0 fd-target nil 8)
               (nshell.domain.parsing:make-ast-redirect-entry
                :duplicate-output-fd 1 close-target nil 9)
               (nshell.domain.parsing:make-ast-redirect-entry
                :here-document 0 heredoc-target nil 10)
               (nshell.domain.parsing:make-ast-redirect-entry
                :here-document-strip-tabs 0 strip-heredoc-target nil 11)
               (nshell.domain.parsing:make-ast-redirect-entry
                :here-string 0 argument nil 12)
               (nshell.domain.parsing:make-ast-redirect-entry
                :process-substitution-input nil procsub-input nil 13)
               (nshell.domain.parsing:make-ast-redirect-entry
                :process-substitution-output nil procsub-output nil 14)
               (nshell.domain.parsing:make-ast-redirect-entry
                :input-file 0 procsub-input nil 15)
               (nshell.domain.parsing:make-ast-redirect-entry
                :output-file 1 procsub-output nil 16))))
        (expect command :to-equal
                (nshell.domain.parsing:redirect-procsub-target-form procsub-input))
        (expect :input :to-equal
                (nshell.domain.parsing:redirect-procsub-target-direction procsub-input))
        (expect pipeline :to-equal
                (nshell.domain.parsing:redirect-procsub-target-form procsub-output))
        (expect
         '(:input-file :output-file :append-output-file :force-output-file
                       :error-file :append-error-file :both-output-files
                       :append-both-output-files :duplicate-input-fd :duplicate-output-fd
                       :here-document :here-document-strip-tabs :here-string
                       :process-substitution-input :process-substitution-output
                       :input-file :output-file)
         :to-equal
         (mapcar #'nshell.domain.parsing:ast-redirect-entry-kind entries))
        (expect
         '(0 1 1 1 2 2 nil nil 0 1 0 0 0 nil nil 0 1)
         :to-equal
         (mapcar
          #'nshell.domain.parsing:ast-redirect-entry-file-descriptor entries))
        (expect 16 :to-equal
                (nshell.domain.parsing:ast-redirect-entry-source-order (car (last entries))))
        (expect argument :to-equal
                (nshell.domain.parsing:ast-redirect-entry-target (first entries)))
        (expect
         (lambda ()
           (nshell.domain.parsing:make-redirect-procsub-target :input sequence))
         :to-throw 'error)
        (dolist (bad-redirect
                 (list
                  (list :output-file nil argument nil 0)
                  (list :input-file -1 argument nil 0)
                  (list :both-output-files 1 argument nil 0)
                  (list :duplicate-input-fd 0 argument nil 0)
                  (list :here-document 0 argument nil 0)
                  (list :here-document-strip-tabs 0 heredoc-target nil 0)
                  (list :here-document 0 strip-heredoc-target nil 0)
                  (list :here-string 0 fd-target nil 0)
                  (list :process-substitution-input nil procsub-output nil 0)
                  (list :process-substitution-output nil procsub-input nil 0)
                  (list :input-file 0 procsub-output nil 0)
                  (list :output-file 1 procsub-input nil 0)
                  (list :input-file 0 close-target nil 0)
                  (list :input-file 0 argument nil -1)
                  (list :not-a-kind 0 argument nil 0)))
          (expect (lambda ()
                    (apply #'nshell.domain.parsing:make-ast-redirect-entry
                           bad-redirect))
                  :to-throw 'error))))
  ;; Retained: the fixed span/sequence-rule table covers the constructor rejection boundaries.
  (it "validates-ast-source-spans-and-sequence-rules"
      (let* ((command
              (nshell.domain.parsing:make-command-node "echo" nil '(0 4)))
             (pipeline
              (nshell.domain.parsing:make-pipeline-node (list command) '(0 4)))
             (empty
              (nshell.domain.parsing:make-sequence-node nil nil '(0 0)))
             (terminal-semi
              (nshell.domain.parsing:make-sequence-node
               (list command) '(:semi)))
             (between-items
              (nshell.domain.parsing:make-sequence-node
               (list command pipeline) '(:semi)))
             (terminal-background
              (nshell.domain.parsing:make-sequence-node
               (list command pipeline) '(:semi :amp))))
        (expect nil :to-equal
                (nshell.domain.parsing:sequence-node-separators empty))
        (expect nil :to-equal
                (nshell.domain.parsing:sequence-node-separators terminal-semi))
        (expect '(:semi) :to-equal
                (nshell.domain.parsing:sequence-node-separators between-items))
        (expect '(:semi :amp) :to-equal
                (nshell.domain.parsing:sequence-node-separators terminal-background))
        (expect '((:semi) (:amp)) :to-equal
                (mapcar
                 (lambda (pair)
                   (list
                    (nshell.domain.parsing:sequence-node-command-separator-separator
                     pair)))
                 (nshell.domain.parsing:sequence-node-command-separators
                  terminal-background)))
        (dolist (constructor
                 (list
                  (lambda () (nshell.domain.parsing:make-command-node "x" nil '(3 2)))
                  (lambda () (nshell.domain.parsing:make-pipeline-node (list command) '(3 2)))
                  (lambda () (nshell.domain.parsing:make-sequence-node (list command) nil '(3 2)))
                  (lambda () (nshell.domain.parsing::make-if-node nil nil nil '(3 2)))
                  (lambda () (nshell.domain.parsing::make-for-node "x" nil nil '(3 2)))
                  (lambda () (nshell.domain.parsing::make-while-node nil nil '(3 2)))
                  (lambda () (nshell.domain.parsing::make-case-node "x" nil '(3 2)))
                  (lambda () (nshell.domain.parsing::make-begin-end-node nil '(3 2)))
                  (lambda () (nshell.domain.parsing:make-pipeline-edge :pipe '(3 2)))
                  (lambda () (nshell.domain.parsing:make-command-arg "x" nil nil nil '(3 2)))
                  (lambda () (nshell.domain.parsing:make-evaluated-command-arg 1 '(3 2)))
                  (lambda ()
                    (nshell.domain.parsing:make-command-value-form :value 'x '(3 2)))
                  (lambda ()
                    (nshell.domain.parsing:make-redirect-heredoc-target
                     (nshell.domain.parsing:make-command-arg "EOF" nil)
                     "body" t nil '(3 2)))
                  (lambda ()
                    (nshell.domain.parsing:make-ast-redirect-entry
                     :input-file 0
                     (nshell.domain.parsing:make-command-arg "path" nil)
                     nil '(3 2) 0))))
          (expect constructor :to-throw 'error))
        (dolist (bad-sequence
                 (list
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node (list "not-an-ast-node")))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node (list command) '(:pipe)))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node
                     (list command pipeline command) '(:and)))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node
                     (list command pipeline) '(:semi :and)))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node
                     (list command pipeline) '(:and :or)))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node
                     (list command pipeline) '(:semi :and :amp)))
                  (lambda ()
                    (nshell.domain.parsing:make-sequence-node nil '(:amp)))))
          (expect bad-sequence :to-throw 'error))))
  ;; Retained: the fixed control-flow constructor/accessor matrix is the control-flow shape regression.
  (it "constructs-and-reads-control-flow-ast-values"
    (let* ((condition
            (nshell.domain.parsing:make-command-node "test" nil '(0 4)))
           (then-command
            (nshell.domain.parsing:make-command-node "yes" nil '(5 8)))
           (else-command
            (nshell.domain.parsing:make-command-node "no" nil '(9 11)))
           (if-node
            (nshell.domain.parsing::make-if-node
             condition (list then-command) (list else-command) '(0 11)))
           (for-node
            (nshell.domain.parsing::make-for-node
             "item" '("a" "b") (list then-command) '(0 11)))
           (while-node
            (nshell.domain.parsing::make-while-node
             condition (list then-command) '(0 8)))
           (clause
            (nshell.domain.parsing:make-case-clause
             "pattern" (list then-command)))
           (case-node
            (nshell.domain.parsing::make-case-node
             "value" (list clause) '(0 11)))
           (begin-node
            (nshell.domain.parsing::make-begin-end-node
             (list then-command) '(0 8)))
           (argument
            (nshell.domain.parsing:make-command-arg "literal" :single t))
           (plain-string "legacy"))
      (expect (nshell.domain.parsing:if-node-p if-node) :to-be-truthy)
      (expect condition :to-equal (nshell.domain.parsing:if-node-condition if-node))
      (expect (list then-command) :to-equal
              (nshell.domain.parsing:if-node-then-branch if-node))
      (expect (list else-command) :to-equal
              (nshell.domain.parsing:if-node-else-branch if-node))
      (expect '(0 11) :to-equal (nshell.domain.parsing:ast-node-span if-node))
      (expect (nshell.domain.parsing:for-node-p for-node) :to-be-truthy)
      (expect "item" :to-equal (nshell.domain.parsing:for-node-var-name for-node))
      (expect '("a" "b") :to-equal (nshell.domain.parsing:for-node-in-values for-node))
      (expect (list then-command) :to-equal (nshell.domain.parsing:for-node-body for-node))
      (expect '(0 11) :to-equal (nshell.domain.parsing:ast-node-span for-node))
      (expect (nshell.domain.parsing:while-node-p while-node) :to-be-truthy)
      (expect condition :to-equal (nshell.domain.parsing:while-node-condition while-node))
      (expect (list then-command) :to-equal (nshell.domain.parsing:while-node-body while-node))
      (expect '(0 8) :to-equal (nshell.domain.parsing:ast-node-span while-node))
      (expect (nshell.domain.parsing:case-clause-p clause) :to-be-truthy)
      (expect "pattern" :to-equal (nshell.domain.parsing:case-clause-pattern clause))
      (expect (list then-command) :to-equal (nshell.domain.parsing:case-clause-body clause))
      (expect (nshell.domain.parsing:case-node-p case-node) :to-be-truthy)
      (expect "value" :to-equal (nshell.domain.parsing:case-node-value case-node))
      (expect (list clause) :to-equal (nshell.domain.parsing:case-node-clauses case-node))
      (expect '(0 11) :to-equal (nshell.domain.parsing:ast-node-span case-node))
      (expect (nshell.domain.parsing:begin-end-node-p begin-node) :to-be-truthy)
      (expect (list then-command) :to-equal
              (nshell.domain.parsing:begin-end-node-body begin-node))
      (expect '(0 8) :to-equal (nshell.domain.parsing:ast-node-span begin-node))
      (expect "literal" :to-equal (nshell.domain.parsing:arg-value argument))
      (expect :single :to-equal (nshell.domain.parsing:arg-quote-style argument))
      (expect (nshell.domain.parsing:arg-here-doc-literal-p argument) :to-be-truthy)
      (expect "legacy" :to-equal (nshell.domain.parsing:arg-value plain-string))
      (expect nil :to-equal (nshell.domain.parsing:arg-quote-style plain-string))
      (expect nil :to-equal (nshell.domain.parsing:arg-here-doc-literal-p plain-string))))

  ;; Retained: the legacy %REDIRECT-ENTRY runtime type is a fixed private
  ;; compatibility contract with its own struct, not a generated AST value.
  (it "keeps-the-legacy-redirect-runtime-type-distinct"
    (let ((legacy-entry
            (nshell.domain.parsing::%redirect-entry-from-raw
             (cons :> "legacy.txt"))))
      (expect (nshell.domain.parsing::%redirect-entry-p legacy-entry) :to-be-truthy)
      (expect :> :to-be
              (nshell.domain.parsing::%redirect-entry-kind legacy-entry))
      (expect "legacy.txt" :to-equal
              (nshell.domain.parsing::%redirect-entry-target legacy-entry))))
  (it "environment-assignments-round-trip-generated-commands"
    (check-property (:trials 60)
        ((command (gen-ast-string))
         (args (gen-command-arg-list))
         (assignments (gen-command-arg-list)))
      (let ((node (nshell.domain.parsing:make-command-node
                   command args '(0 9) nil nil nil nil args assignments)))
        (and (equal assignments
                    (nshell.domain.parsing:command-node-environment-assignments node))
             (equal args (nshell.domain.parsing:command-node-args node))))))
  (it "rejects-generated-non-argument-environment-assignments"
    (check-property (:trials 60)
        ((command (gen-ast-string))
         (assignment (gen-ast-string)))
      (handler-case
          (progn
            (nshell.domain.parsing:make-command-node
             command nil nil nil nil nil nil nil (list assignment))
            nil)
        (simple-error () t))))
  ;; Retained: the exact rendered command line with a fixed assignment prefix
  ;; is the output-format example for ast-node->command-line.
  (it "renders-environment-assignments-before-the-command"
    (let* ((assignment
             (nshell.domain.parsing:make-command-arg
              "FOO=1" nil nil nil '(0 5) nil nil))
           (command
             (nshell.domain.parsing:make-command-node
              "cmd" nil '(0 9) nil nil nil nil nil (list assignment))))
      (expect (list assignment) :to-equal
              (nshell.domain.parsing:command-node-environment-assignments
               command))
      (expect "FOO=1 cmd" :to-equal
              (nshell.domain.parsing:ast-node->command-line command)))))

(describe "owner-interface-contracts"
  (it "expansion-eligibility-follows-generated-expand-flags"
    (check-property (:trials 60)
        ((value (gen-ast-string))
         (style (gen-quote-style))
         (expand (gen-boolean)))
      (let ((arg (nshell.domain.parsing:make-command-arg
                  value style nil nil nil nil (plusp expand)))
            (evaluated (nshell.domain.parsing:make-evaluated-command-arg
                        value nil nil (plusp expand))))
        (and (eql (plusp expand)
                  (nshell.domain.parsing:command-arg-expand-p arg))
             (eql (plusp expand)
                  (nshell.domain.parsing:evaluated-command-arg-expand-p
                   evaluated))))))
  ;; Retained: the fixed quoted and source arguments are the documented pair
  ;; that separates expansion eligibility from quote style.
  (it "keeps-expansion-eligibility-separate-from-quote-style"
    (let* ((quoted
             (nshell.domain.parsing:make-command-arg "literal" :double))
           (source
             (nshell.domain.parsing:make-command-arg
              "~/src" nil nil nil nil nil t))
           (source-arg
             (nshell.domain.parsing:make-evaluated-command-arg
              "~/src" nil nil t))
           (evaluated-value
             (nshell.domain.parsing:make-evaluated-command-arg "~/src")))
      (expect nil :to-equal
              (nshell.domain.parsing:command-arg-expand-p quoted))
      (expect t :to-equal
              (nshell.domain.parsing:command-arg-expand-p source))
      (expect t :to-equal
              (nshell.domain.parsing:evaluated-command-arg-expand-p source-arg))
      (expect nil :to-equal
              (nshell.domain.parsing:evaluated-command-arg-expand-p
               evaluated-value))))
  ;; Retained: the empty argv projection of NIL is a fixed boundary value.
  (it "returns-no-argv-for-empty-evaluated-command-arguments"
    (expect nil :to-equal
            (nshell.application:command-argv-strings
             (nshell.application:make-shell-context)
             nil))))

(describe "p2-owner-interface-contracts"
  ;; Retained: symbol resolution and the empty-input scanner path are fixed
  ;; owner-interface contracts, not generated values.
  (it "uses concrete behavior for implemented owner interfaces"
    (expect 'nshell.application:command-failed :to-be
            (find-symbol "COMMAND-FAILED" "NSHELL.USER"))
    (expect t :to-be
            (listp
             (nshell.presentation::highlight-line-from-scanner
              "" (nshell.domain.parsing:scan-input "") 0 0)))
    (expect t :to-be
            (handler-case
                (progn
                  (nshell.application:execute-reader-ast-in-context
                   (nshell.application:make-shell-context)
                   (nshell.domain.parsing:scan-input "")
                   (function identity))
                  nil)
              (nshell.application:command-execution-plan-error () t)))))

(describe "p2-owner-contract-types"
  ;; Retained: the existence of the L06 condition class is a fixed type contract.
  (it "loads the L06 conversion condition"
    (expect t :to-equal
            (not (null
                  (find-class 'nshell.application:value-conversion-error nil))))))

(describe "shared-sexp-environment-assignment-contracts"
  (it "preserves-generated-command-scoped-environment-assignments"
    (check-property (:trials 60)
        ((name (gen-shell-variable-name))
         (value (gen-ast-string))
         (command (gen-ast-string)))
      (let* ((assignment
               (nshell.domain.parsing:make-command-arg
                (format nil "~a=~a" name value) nil nil nil '(0 5) nil nil))
             (node
               (nshell.domain.parsing:make-command-node
                command nil '(0 9) nil nil nil nil nil (list assignment))))
        (and (equal (list assignment)
                    (nshell.domain.parsing:command-node-environment-assignments
                     node))
             (null (nshell.domain.parsing:command-node-args node))
             (null (nshell.domain.parsing:command-arg-expand-p assignment))
             (string= (format nil "~a ~a" (format nil "~a=~a" name value) command)
                      (nshell.domain.parsing:ast-node->command-line node))))))
  (it "rejects-generated-non-command-arg-environment-assignments"
    (check-property (:trials 60)
        ((command (gen-ast-string))
         (assignment (gen-ast-string)))
      (handler-case
          (progn
            (nshell.domain.parsing:make-command-node
             command nil nil nil nil nil nil nil (list assignment))
            nil)
        (simple-error () t)))))
