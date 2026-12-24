(in-package #:nshell/test)

;;; The scanner is tested by structural invariants over generated source text:
;;; result status, token/span bounds, delimiter nesting, and cursor
;;; independence.  Examples whose expectation is a fixed escape-decoding,
;;; heredoc or large-buffer boundary are kept and marked per example.

(defparameter *scanner-test-characters*
  (concatenate 'string
               "abcXYZ019 _-./()[]{}'\"`;|&<>!#,"
               (string #\\)
               (string #\Tab) (string #\Newline) (string #\Return))
  "Characters in generated scanner input: shell words, every delimiter,
quoting, reader prefixes and line breaks.")

(defun gen-scanner-source ()
  (gen-string :min-length 0 :max-length 24
              :characters *scanner-test-characters*))

(defun gen-scanner-word ()
  (gen-string :min-length 1 :max-length 8
              :characters "abcXYZ019_-."))

(defun gen-scanner-word-list (&key (min-length 1) (max-length 3))
  (%pbt-list-of (pbt-weave-generator (gen-scanner-word))
                :min-length min-length :max-length max-length
                :name :scanner-word-list))

(defun %sexp-scanner-test-head-classifier (head)
  (if (string= head "echo") :command-island :host-form))

(defun gen-scanner-byte-string ()
  "A random byte string (0-255, including controls and non-ASCII) of length
0-255, for scanner fuzz properties."
  (make-pbt-generator
   (lambda (rng)
     (let* ((length (pbt-random-below rng 256))
            (source (make-string length)))
       (dotimes (position length source)
         (setf (char source position)
               (code-char (pbt-random-below rng 256))))))
   :shrink (lambda (value)
             (when (and (stringp value) (plusp (length value)))
               (list (subseq value 0 (1- (length value)))
                     (make-string (length value)
                                  :initial-element (code-char 0)))))
   :name :scanner-byte-string))

(defun %sexp-scanner-fixed-byte-string (size)
  (let ((state #x6d2b79f5)
        (source (make-string size)))
    (dotimes (position size source)
      (setf state (logand #xffffffff (logxor state (ash state 13))))
      (setf state (logand #xffffffff (logxor state (ash state -17))))
      (setf state (logand #xffffffff (logxor state (ash state 5))))
      (setf (char source position) (code-char (logand state #xff))))))

(defun %scanner-test-span-p (span size)
  (and (consp span)
       (consp (cdr span))
       (null (cddr span))
       (every (lambda (position)
                (and (integerp position) (<= 0 position size)))
              span)
       (<= (first span) (second span))))

(defun %scanner-test-token-invariants-p (source token)
  (let* ((size (length source))
         (span (nshell.domain.parsing:scan-token-span token))
         (text (nshell.domain.parsing:scan-token-text token)))
    (and (keywordp (nshell.domain.parsing:scan-token-kind token))
         (stringp text)
         (%scanner-test-span-p span size)
         (= (- (second span) (first span)) (length text))
         (string= text (subseq source (first span) (second span)))
         (let ((kind (nshell.domain.parsing:scan-token-kind token))
               (context (nshell.domain.parsing:scan-token-reader-context token)))
           (if (eq kind :here-doc-body)
               (eq context :here-doc-body)
               (member context '(:bare-line :sexp :host-form
                                 :command-island)))))))

(defun %scanner-test-pairs-proper-p (pairs size)
  (and (every (lambda (pair)
                (let ((open (nshell.domain.parsing:delimiter-pair-open-span pair))
                      (close (nshell.domain.parsing:delimiter-pair-close-span pair)))
                  (and (%scanner-test-span-p open size)
                       (%scanner-test-span-p close size)
                       (< (first open) (first close))
                       (<= (second close) size))))
              pairs)
       (loop for (left right) on pairs
             while right
             always (let ((left-open (first
                                      (nshell.domain.parsing:delimiter-pair-open-span left)))
                          (left-close (second
                                       (nshell.domain.parsing:delimiter-pair-close-span left)))
                          (right-open (first
                                       (nshell.domain.parsing:delimiter-pair-open-span right)))
                          (right-close (second
                                        (nshell.domain.parsing:delimiter-pair-close-span right))))
                      (or (<= left-close right-open)
                          (and (< left-open right-open)
                               (< right-close left-close)))))))

(defun %scanner-test-result-invariants-p (source result)
  (let ((size (length source))
        (status (nshell.domain.parsing:scan-result-status result)))
    (and (nshell.domain.parsing:scan-result-p result)
         (member status '(:complete :incomplete :invalid))
         (if (eq status :invalid)
             (%scanner-test-span-p
              (nshell.domain.parsing:scan-result-invalid-span result) size)
             (null (nshell.domain.parsing:scan-result-invalid-span result)))
         (if (eq status :incomplete)
             (%scanner-test-span-p
              (nshell.domain.parsing:scan-result-incomplete-span result) size)
             (null (nshell.domain.parsing:scan-result-incomplete-span result)))
         (if (eq status :complete)
             (null (nshell.domain.parsing:scan-result-open-delimiters result))
             (if (eq status :incomplete)
                 (or (nshell.domain.parsing:scan-result-incomplete-span result)
                     (nshell.domain.parsing:scan-result-open-delimiters result))
                 t))
         (every (lambda (token)
                  (%scanner-test-token-invariants-p source token))
                (nshell.domain.parsing:scan-result-tokens result))
         (%scanner-test-pairs-proper-p
          (nshell.domain.parsing:scan-result-delimiter-pairs result) size)
         (let ((indent (nshell.domain.parsing:scan-result-next-indent result)))
           (and (integerp indent) (<= 0 indent)))
         (let ((role (nshell.domain.parsing:scan-result-cursor-role result)))
           (or (null role) (keywordp role))))))

(defun %scanner-test-bare-line-invariants-p (source)
  (%scanner-test-result-invariants-p
   source
   (nshell.domain.parsing:scan-input source :reader-context :bare-line)))

(defun %scanner-test-sexp-invariants-p (source)
  (%scanner-test-result-invariants-p
   source
   (nshell.domain.parsing:scan-input
    source :reader-context :sexp
    :head-classifier #'%sexp-scanner-test-head-classifier)))

(defun %scanner-test-signature (source cursor)
  (let ((result
          (nshell.domain.parsing:scan-input
           source :cursor cursor :reader-context :sexp
           :head-classifier #'%sexp-scanner-test-head-classifier)))
    (list (nshell.domain.parsing:scan-result-status result)
          (mapcar (lambda (token)
                    (list (nshell.domain.parsing:scan-token-kind token)
                          (nshell.domain.parsing:scan-token-text token)
                          (nshell.domain.parsing:scan-token-span token)
                          (nshell.domain.parsing:scan-token-reader-context token)))
                  (nshell.domain.parsing:scan-result-tokens result))
          (mapcar (lambda (pair)
                    (list (nshell.domain.parsing:delimiter-pair-open-span pair)
                          (nshell.domain.parsing:delimiter-pair-close-span pair)))
                  (nshell.domain.parsing:scan-result-delimiter-pairs result))
          (nshell.domain.parsing:scan-result-invalid-span result)
          (nshell.domain.parsing:scan-result-incomplete-span result))))

(defun %scanner-test-count-parens (source)
  (let ((depth 0) (in-string nil) (escaped nil))
    (loop for character across source
          do (cond (escaped (setf escaped nil))
                   (in-string (case character
                                (#\\ (setf escaped t))
                                (#\" (setf in-string nil))))
                   ((char= character #\") (setf in-string t))
                   ((char= character #\() (incf depth))))
    depth))

(describe "sexp-scanner-malformed-bare-line-and-fuzz-contracts"
  (it "scan-bare-line-returns-well-formed-results-for-generated-text"
    (check-property (:trials 100)
        ((source (gen-scanner-source)))
      (%scanner-test-bare-line-invariants-p source)))
  (it "scan-sexp-returns-well-formed-results-for-generated-text"
    (check-property (:trials 100)
        ((source (gen-scanner-source)))
      (%scanner-test-sexp-invariants-p source)))
  (it "scan-data-is-independent-of-the-generated-cursor"
    (check-property (:trials 60)
        ((source (gen-scanner-source))
         (offset (gen-in-range 0 100)))
      (let ((cursor (floor (* (length source) offset) 100)))
        (equal (%scanner-test-signature source cursor)
               (%scanner-test-signature source (length source))))))
  ;; Retained: the exact &; ordering rule and the misordered-separator spans
  ;; are the fixed grammar boundaries.
  (it "accepts-one-semicolon-after-background-and-rejects-misordered-separators"
    (progn
      (let* ((source "sleep 0.1 &; wait")
             (result
               (nshell.domain.parsing:scan-input
                source :reader-context :bare-line))
             (tokens (nshell.domain.parsing:scan-result-tokens result)))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status result))
        (expect 1 :to-equal
                (count :background tokens
                       :key (function nshell.domain.parsing:scan-token-kind)))
        (expect 1 :to-equal
                (count :sequence-separator tokens
                       :key (function nshell.domain.parsing:scan-token-kind)))
        (expect (nshell.domain.parsing:scan-result-invalid-span result)
                :to-be-null)
        (expect (nshell.domain.parsing:scan-result-incomplete-span result)
                :to-be-null))
      (dolist (case (list (list "; echo" 0 1)
                          (list "echo && ; next" 8 9)
                          (list "echo && && next" 8 10)
                          (list "sleep &;; wait" 8 9)))
        (let* ((source (first case))
               (start (second case))
               (end (third case))
               (result
                 (nshell.domain.parsing:scan-input
                  source :reader-context :bare-line)))
          (expect :invalid :to-be
                  (nshell.domain.parsing:scan-result-status result))
          (expect (list start end) :to-equal
                  (nshell.domain.parsing:scan-result-invalid-span result))
          (expect (nshell.domain.parsing:scan-result-incomplete-span result)
                  :to-be-null)))))

  (it "generated-trailing-pipeline-and-sequence-operators-are-incomplete"
    (check-property (:trials 60)
        ((command (gen-scanner-word))
         (operator-index (gen-in-range 0 3)))
      (let* ((operator (nth operator-index '("&&" "||" "|" "|&")))
             (source (format nil "~a ~a" command operator)))
        (let ((result
                (nshell.domain.parsing:scan-input
                 source :reader-context :bare-line)))
          (and (eq :incomplete
                   (nshell.domain.parsing:scan-result-status result))
               (equal (list (length source) (length source))
                      (nshell.domain.parsing:scan-result-incomplete-span result))
               (null (nshell.domain.parsing:scan-result-invalid-span result)))))))

  (it "generated-missing-redirect-targets-are-invalid-at-eof"
    (check-property (:trials 60)
        ((command (gen-scanner-word))
         (operator-index (gen-in-range 0 2)))
      (let* ((operator (nth operator-index '(">" ">>" "<")))
             (source (format nil "~a ~a" command operator)))
        (let ((result
                (nshell.domain.parsing:scan-input
                 source :reader-context :bare-line)))
          (and (eq :invalid
                   (nshell.domain.parsing:scan-result-status result))
               (equal (list (length source) (length source))
                      (nshell.domain.parsing:scan-result-invalid-span result))
               (null (nshell.domain.parsing:scan-result-incomplete-span result)))))))

  (it "scan-input-fuzzes-generated-byte-strings"
    ;; Retained fixed input: case 252 of the old fixed-seed fuzz sequence.  It
    ;; is the input that distinguishes the :bare-line branch swap mutation.
    (let* ((fixed
             (map 'string #'code-char
                  '(40 5 6 244 252 137 8 133 63 39 8 211 73 232 137)))
           (result
             (nshell.domain.parsing:scan-input
              fixed :reader-context :bare-line))
           (status
             (and (nshell.domain.parsing:scan-result-p result)
                  (nshell.domain.parsing:scan-result-status result))))
      (expect (member status '(:complete :incomplete :invalid))
              :to-be-truthy)
      (expect (%scanner-test-result-invariants-p fixed result)
              :to-be-truthy))
    (check-property (:trials 1000)
        ((source (gen-scanner-byte-string))
         (mode (gen-in-range 0 1)))
      (let* ((result (nshell.domain.parsing:scan-input
                      source :reader-context
                      (if (zerop mode) :bare-line :sexp)
                      :head-classifier
                      #'%sexp-scanner-test-head-classifier))
             (status (and (nshell.domain.parsing:scan-result-p result)
                          (nshell.domain.parsing:scan-result-status result))))
        (and (member status '(:complete :incomplete :invalid))
             (%scanner-test-result-invariants-p source result))))))

(describe "sexp-depth-scanner-tests"
  (it "pairs-structural-delimiters-for-generated-balanced-lists"
    (check-property (:trials 60)
        ((source (gen-sexp-source :max-depth 3 :max-list-length 4)))
      (let* ((result
               (nshell.domain.parsing:scan-input
                source
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier))
             (pairs (nshell.domain.parsing:scan-result-delimiter-pairs result)))
        (and (eq :complete (nshell.domain.parsing:scan-result-status result))
             (= (length pairs) (%scanner-test-count-parens source))))))
  ;; Retained: the fixed head/argument/gap cursor roles and the classifier
  ;; call sequence are the documented cursor contract, not a value law.
  (it "assigns-cursor-roles-by-half-open-token-boundaries"
    (let ((head-result
            (nshell.domain.parsing:scan-input
             "(echo arg)"
             :cursor 1
             :reader-context :sexp
             :head-classifier #'%sexp-scanner-test-head-classifier))
          (gap-result
            (nshell.domain.parsing:scan-input
             "(echo arg)"
             :cursor 5
             :reader-context :sexp
             :head-classifier #'%sexp-scanner-test-head-classifier))
          (argument-result
            (nshell.domain.parsing:scan-input
             "(echo arg)"
             :cursor 6
             :reader-context :sexp
             :head-classifier #'%sexp-scanner-test-head-classifier)))
      (expect :command-head :to-be
              (nshell.domain.parsing:scan-result-cursor-role head-result))
      (expect :argument :to-be
              (nshell.domain.parsing:scan-result-cursor-role gap-result))
      (expect :argument :to-be
              (nshell.domain.parsing:scan-result-cursor-role argument-result)))
    (expect :command-head :to-be
            (nshell.domain.parsing:scan-result-cursor-role
             (nshell.domain.parsing:scan-input "echo arg" :cursor 0)))
    (expect :argument :to-be
            (nshell.domain.parsing:scan-result-cursor-role
             (nshell.domain.parsing:scan-input "echo arg" :cursor 4))))

  (it "gives a cursor at the start of an operator the role of the text before it"
    (dolist (row '(("echo x;y" 6 :argument)
                   ("echo x|y" 6 :argument)
                   ("echo x&y" 6 :argument)
                   ("echo x>y" 6 :argument)
                   ("echo x<y" 6 :argument)
                   ("echo x&&y" 6 :argument)
                   ("echo x||y" 6 :argument)
                   ("echo ;y" 5 :argument)
                   ("cat |y" 4 :argument)
                   ("echo >;y" 6 :redirect-target)
                   (";y" 0 :command-head)
                   ("echo x|;y" 7 :command-head)))
      (destructuring-bind (source cursor role) row
        (expect (list source (nshell.domain.parsing:scan-result-cursor-role
                              (nshell.domain.parsing:scan-input source :cursor cursor)))
                :to-equal (list source role)))))

  ;; Retained: the fixed complete/partial head classifier call sequence is a
  ;; reader boundary.
  (it "calls-the-head-classifier-for-complete-and-partial-heads"
    (let ((calls nil)
          (result nil))
      (setf result
            (nshell.domain.parsing:scan-input
             "(echo arg)"
             :cursor 3
             :reader-context :sexp
             :head-classifier
             (lambda (head)
               (push head calls)
               (if (string= head "echo") :command-island :host-form))))
      (expect '("echo" "ec") :to-equal (nreverse calls))
      (expect :host-form :to-be
              (nshell.domain.parsing:scan-result-cursor-role result)))
    (let ((calls nil))
      (nshell.domain.parsing:scan-input
       "(|)"
       :reader-context :sexp
       :head-classifier
       (lambda (head)
         (push head calls)
         :command-island))
      (expect calls :to-be-null)))

  ;; Retained: the fixed empty/unclosed/invalid list shapes and the empty-head
  ;; classifier contract are documented scanner boundaries.
  (it "reports-empty-unclosed-and-invalid-lists-without-classifying-an-empty-head"
    (let ((calls nil))
      (let ((empty-result
              (nshell.domain.parsing:scan-input
               "()"
               :cursor 1
               :reader-context :sexp
               :head-classifier
               (lambda (head)
                 (push head calls)
                 :command-island)))
            (open-result
              (nshell.domain.parsing:scan-input
               "("
               :reader-context :sexp
               :head-classifier
               (lambda (head)
                 (push head calls)
                 :command-island)))
            (invalid-result
              (nshell.domain.parsing:scan-input
               ")"
               :reader-context :sexp
               :head-classifier
               (lambda (head)
                 (push head calls)
                 :command-island))))
        (expect calls :to-be-null)
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status empty-result))
        (expect :host-form :to-be
                (nshell.domain.parsing:scan-result-cursor-role empty-result))
        (expect :incomplete :to-be
                (nshell.domain.parsing:scan-result-status open-result))
        (expect (list 0 1) :to-equal
                (nshell.domain.parsing:scan-result-incomplete-span open-result))
        (expect :command-head :to-be
                (nshell.domain.parsing:scan-result-cursor-role open-result))
        (expect :invalid :to-be
                (nshell.domain.parsing:scan-result-status invalid-result))
        (expect (list 0 1) :to-equal
                (nshell.domain.parsing:scan-result-invalid-span invalid-result))
        (expect (nshell.domain.parsing:scan-result-incomplete-span invalid-result)
                :to-be-null))))

  (it "reader-prefixed-generated-lists-scan-complete"
    (check-property (:trials 60)
        ((source (gen-sexp-source :max-depth 2 :max-list-length 3)))
      (let ((result
              (nshell.domain.parsing:scan-input
               (concatenate 'string "'" source)
               :reader-context :sexp
               :head-classifier #'%sexp-scanner-test-head-classifier)))
        (and (eq :complete (nshell.domain.parsing:scan-result-status result))
             (null (nshell.domain.parsing:scan-result-incomplete-span result))))))

  (it "character-literals-with-generated-delimiters-scan-as-one-token"
    (check-property (:trials 20)
        ((index (gen-in-range 0 5)))
      (let* ((character (char "()[]{}" index))
             (source (format nil "#\\~c" character))
             (result
               (nshell.domain.parsing:scan-input
                source :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier))
             (token (first (nshell.domain.parsing:scan-result-tokens result))))
        (and (eq :complete (nshell.domain.parsing:scan-result-status result))
             (eq :character-literal
                 (nshell.domain.parsing:scan-token-kind token))
             (string= source (nshell.domain.parsing:scan-token-text token))
             (equal (list 0 (length source))
                    (nshell.domain.parsing:scan-token-span token))))))
  ;; Retained: shell-quoted process substitution has a fixed expected token
  ;; layout (the inner command head and the quoted argument).
  (it "scans-shell-quoted-bare-line-process-substitution"
    (let* ((source "cat <(/usr/bin/printf 'C16_PROCESS_VALUE')")
           (result
             (nshell.domain.parsing:scan-input
              source :reader-context :bare-line))
           (tokens (nshell.domain.parsing:scan-result-tokens result))
           (process-substitution
             (find :process-substitution tokens
                   :key #'nshell.domain.parsing:scan-token-kind))
           (inner-command
             (find-if
              (lambda (token)
                (and (eq (nshell.domain.parsing:scan-token-kind token)
                         :command-head)
                     (string= (nshell.domain.parsing:scan-token-text token)
                              "/usr/bin/printf")))
              tokens))
           (quoted-argument
             (find :string tokens
                   :key #'nshell.domain.parsing:scan-token-kind))
           (pair
             (first
              (nshell.domain.parsing:scan-result-delimiter-pairs result))))
      (expect :complete :to-be
              (nshell.domain.parsing:scan-result-status result))
      (expect "<" :to-equal
              (nshell.domain.parsing:scan-token-text process-substitution))
      (expect '(4 5) :to-equal
              (nshell.domain.parsing:scan-token-span process-substitution))
      (expect "/usr/bin/printf" :to-equal
              (nshell.domain.parsing:scan-token-text inner-command))
      (expect :command-island :to-be
              (nshell.domain.parsing:scan-token-reader-context inner-command))
      (expect "'C16_PROCESS_VALUE'" :to-equal
              (nshell.domain.parsing:scan-token-text quoted-argument))
      (expect :bare-line :to-be
              (nshell.domain.parsing:scan-token-reader-context quoted-argument))
      (expect 1 :to-equal
              (length
               (nshell.domain.parsing:scan-result-delimiter-pairs result)))
      (expect '(5 6) :to-equal
              (nshell.domain.parsing:delimiter-pair-open-span pair))
      (expect (list (1- (length source)) (length source)) :to-equal
              (nshell.domain.parsing:delimiter-pair-close-span pair))))
  (it "tokenizes-generated-pipelines-into-pipeline-tokens"
    (check-property (:trials 60)
        ((words (gen-scanner-word-list)))
      (let* ((source (format nil "~{~a~^ | ~}" words))
             (result
               (nshell.domain.parsing:scan-input
                source :reader-context :bare-line))
             (tokens (nshell.domain.parsing:scan-result-tokens result)))
        (and (eq :complete (nshell.domain.parsing:scan-result-status result))
             (= (length words)
                (count :command-head tokens
                       :key #'nshell.domain.parsing:scan-token-kind))
             (= (1- (length words))
                (count :pipeline tokens
                       :key #'nshell.domain.parsing:scan-token-kind))))))
  ;; Retained: the common-lisp string-escape decoding of a heredoc delimiter
  ;; is a fixed reader rule, not a generated value.
  (it "decodes-common-lisp-string-escapes-in-here-doc-delimiters"
    (let* ((source (format nil "(echo <<\"E\\OF\"~%body~%EOF~%)"))
           (result
             (nshell.domain.parsing:scan-input
              source
              :reader-context :sexp
              :head-classifier #'%sexp-scanner-test-head-classifier))
           (tokens (nshell.domain.parsing:scan-result-tokens result))
           (delimiters
             (remove-if-not
              (lambda (token)
                (eq (nshell.domain.parsing:scan-token-kind token)
                    :here-doc-delimiter))
              tokens))
           (body
             (find :here-doc-body
                   tokens
                   :key #'nshell.domain.parsing:scan-token-kind)))
      (expect :complete :to-be
              (nshell.domain.parsing:scan-result-status result))
      (expect '("\"E\\OF\"" "EOF") :to-equal
              (mapcar #'nshell.domain.parsing:scan-token-text delimiters))
      (expect (format nil "body~%") :to-equal
              (nshell.domain.parsing:scan-token-text body))))
  (it "scans-generated-long-numeric-bare-tokens-with-full-spans"
    (check-property (:trials 20)
        ((size (gen-in-range 1 2000)))
      (let* ((source (make-string size :initial-element (char "7" 0)))
             (result
               (nshell.domain.parsing:scan-input
                source :reader-context :bare-line))
             (token (first (nshell.domain.parsing:scan-result-tokens result))))
        (and (eq :complete (nshell.domain.parsing:scan-result-status result))
             (eq :command-head
                 (nshell.domain.parsing:scan-token-kind token))
             (string= source (nshell.domain.parsing:scan-token-text token))
             (equal (list 0 (length source))
                    (nshell.domain.parsing:scan-token-span token))))))
  ;; Retained: definite invalidity winning over a later incomplete list is a
  ;; fixed precedence rule with fixed spans.
  (it "reports-definite-invalidity-before-later-incompleteness"
    (let ((result
            (nshell.domain.parsing:scan-input
             "(echo ) ) ("
             :reader-context :sexp
             :head-classifier (function %sexp-scanner-test-head-classifier))))
      (expect :invalid :to-be
              (nshell.domain.parsing:scan-result-status result))
      (expect (list 8 9) :to-equal
              (nshell.domain.parsing:scan-result-invalid-span result))
      (expect (nshell.domain.parsing:scan-result-incomplete-span result)
              :to-be-null)))
  (it "keeps-generated-payloads-opaque-in-host-strings-and-comments"
    (check-property (:trials 60)
        ((index (gen-in-range 0 3))
         (payload (gen-string :min-length 0 :max-length 8
                              :characters "abcXYZ019 _-.()[]")))
      (let* ((source
               (case index
                 (0 (format nil "(host ~s)" payload))
                 (1 (format nil "(host x ; ~a~%y)" payload))
                 (2 (format nil "(host #| ~a |# x)" payload))
                 (3 (format nil "(host |~a| x)" payload))))
             (expected (nth index '(:string :line-comment :block-comment
                                    :escaped-symbol)))
             (result
               (nshell.domain.parsing:scan-input
                source
                :reader-context :sexp
                :head-classifier (constantly :host-form)))
             (opaque-token
               (find expected (nshell.domain.parsing:scan-result-tokens result)
                     :key #'nshell.domain.parsing:scan-token-kind)))
        (and (eq :complete
                 (nshell.domain.parsing:scan-result-status result))
             (eq expected
                 (nshell.domain.parsing:scan-token-kind opaque-token))
             (= 1 (length
                   (nshell.domain.parsing:scan-result-delimiter-pairs
                    result)))))))
  ;; Property: an unclosed bar-escaped head is generated from arbitrary words.
  (it "keeps-unclosed-bar-escaped-list-heads-unclassified"
    (check-property (:trials 60)
        ((word (gen-scanner-word)))
      (let ((calls nil))
        (let* ((result
                 (nshell.domain.parsing:scan-input
                  (format nil "(|~a" word)
                  :reader-context :sexp
                  :head-classifier
                  (lambda (head)
                    (push head calls)
                    :command-island)))
               (token
                 (find :escaped-symbol
                       (nshell.domain.parsing:scan-result-tokens result)
                       :key #'nshell.domain.parsing:scan-token-kind)))
          (and (eq :incomplete
                   (nshell.domain.parsing:scan-result-status result))
               (null calls)
               (eq :escaped-symbol
                   (nshell.domain.parsing:scan-token-kind token)))))))
  ;; Property: escaped delimiters inside a host atom are generated token spans.
  (it "keeps-escaped-host-atom-delimiters-inside-generated-atoms"
    (check-property (:trials 60)
        ((prefix (gen-scanner-word))
         (suffix (gen-scanner-word)))
      (let* ((atom (format nil "~a\\)~a" prefix suffix))
             (source (format nil "(~a)" atom))
             (result
               (nshell.domain.parsing:scan-input
                source
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier))
             (host-tokens
               (remove-if-not
                (lambda (token)
                  (eq :host-form
                      (nshell.domain.parsing:scan-token-kind token)))
                (nshell.domain.parsing:scan-result-tokens result)))
             (pair (first
                    (nshell.domain.parsing:scan-result-delimiter-pairs result))))
        (and (eq :complete
                 (nshell.domain.parsing:scan-result-status result))
             (equal (list atom)
                    (mapcar #'nshell.domain.parsing:scan-token-text host-tokens))
             (equal (list (list 1 (1- (length source))))
                    (mapcar #'nshell.domain.parsing:scan-token-span host-tokens))
             (equal (list (1- (length source))
                          (length source))
                    (nshell.domain.parsing:delimiter-pair-close-span pair))))))
  (it "aligns-generated-unfinished-constructs-using-the-cursor-prefix"
    (check-property (:trials 40)
        ((spaces (gen-in-range 0 4))
         (opener-index (gen-in-range 0 2)))
      (let* ((source
               (concatenate 'string
                            (make-string spaces :initial-element #\Space)
                            (nth opener-index '("\"open" "|open" "#|open"))))
             (before-opener
               (nshell.domain.parsing:scan-input
                source
                :cursor spaces
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier))
             (at-eof
               (nshell.domain.parsing:scan-input
                source
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier)))
        (and (eq 0 (nshell.domain.parsing:scan-result-next-indent before-opener))
             (eq :incomplete
                 (nshell.domain.parsing:scan-result-status at-eof))
             (= spaces
                (nshell.domain.parsing:scan-result-next-indent at-eof))))))
  ;; Retained: quoted here-document delimiter matching is a fixed escape and
  ;; quote-removal rule.
  (it "matches-quoted-bare-line-here-doc-delimiter-values"
    (dolist (case
             (list
              (list (format nil "cat <<'E\\OF'~%body~%E\\OF")
                    (list "'E\\OF'" "E\\OF"))
              (list (format nil "cat <<\"E\\\"OF\"~%body~%E\"OF")
                    (list "\"E\\\"OF\"" "E\"OF"))))
      (let* ((source (first case))
             (expected-delimiters (second case))
             (result
               (nshell.domain.parsing:scan-input
                source
                :reader-context :bare-line))
             (tokens (nshell.domain.parsing:scan-result-tokens result))
             (delimiters
               (remove-if-not
                (lambda (token)
                  (eq (nshell.domain.parsing:scan-token-kind token)
                      :here-doc-delimiter))
                tokens))
             (body
               (find :here-doc-body
                     tokens
                     :key #'nshell.domain.parsing:scan-token-kind)))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status result))
        (expect expected-delimiters :to-equal
                (mapcar #'nshell.domain.parsing:scan-token-text delimiters))
        (expect (format nil "body~%") :to-equal
                (nshell.domain.parsing:scan-token-text body)))))
  ;; Retained: the indentation of a close delimiter is a fixed multi-line
  ;; layout example.
  (it "indents-at-a-close-delimiter-using-the-frame-open-in-the-cursor-prefix"
    (let* ((source "(echo
    (x
    )")
           (cursor (position #\) source :from-end t))
           (result
             (nshell.domain.parsing:scan-input
              source
              :cursor cursor
              :reader-context :sexp
              :head-classifier #'%sexp-scanner-test-head-classifier)))
      (expect 4 :to-equal
              (nshell.domain.parsing:scan-result-next-indent result))))
  ;; Retained: the original 100,000-case fixed-seed fuzz is the full-strength oracle; the fast property above is the generated replacement.
  (it "scan-input-fuzzes-one-hundred-thousand-fixed-seed-byte-strings"
    (:tags '(:slow))
    (let ((state #x6d2b79f5)
          (case-count 0))
      (labels ((next-byte ()
                 (setf state (logand #xffffffff (logxor state (ash state 13))))
                 (setf state (logand #xffffffff (logxor state (ash state -17))))
                 (setf state (logand #xffffffff (logxor state (ash state 5))))
                 (logand state #xff))
               (next-source ()
                 (let* ((length (mod (next-byte) 17))
                        (source (make-string length)))
                   (dotimes (position length source)
                     (setf (char source position) (code-char (next-byte)))))))
        (dotimes (case-index 100000)
          (let* ((source (next-source))
                 (result
                   (nshell.domain.parsing:scan-input
                    source :reader-context :bare-line))
                 (status (and (nshell.domain.parsing:scan-result-p result)
                              (nshell.domain.parsing:scan-result-status result))))
            (unless (member status '(:complete :incomplete :invalid))
              (error "Scanner fuzz case ~D returned status ~S for ~S"
                     case-index status source))
            (incf case-count)))
        (expect 100000 :to-equal case-count))))
  ;; Retained: the fixed (echo (x)) token kinds, reader contexts and pair spans are the documented multi-context example.
  (it "pairs-structural-delimiters-and-preserves-reader-contexts"
    (let* ((result
             (nshell.domain.parsing:scan-input
              "(echo (x))"
              :reader-context :sexp
              :head-classifier #'%sexp-scanner-test-head-classifier))
           (tokens (nshell.domain.parsing:scan-result-tokens result))
           (pairs (nshell.domain.parsing:scan-result-delimiter-pairs result)))
      (expect :complete :to-be
              (nshell.domain.parsing:scan-result-status result))
      (expect '((0 1) (6 7)) :to-equal
              (mapcar #'nshell.domain.parsing:delimiter-pair-open-span pairs))
      (expect '((9 10) (8 9)) :to-equal
              (mapcar #'nshell.domain.parsing:delimiter-pair-close-span pairs))
      (expect '(:delimiter-open :command-head :whitespace :delimiter-open
                :host-form :delimiter-close :delimiter-close)
              :to-equal
              (mapcar #'nshell.domain.parsing:scan-token-kind tokens))
      (expect '(:host-form :command-island :command-island :command-island
                :host-form :host-form :command-island)
              :to-equal
              (mapcar #'nshell.domain.parsing:scan-token-reader-context tokens))))
  ;; Retained: #'f, ", (echo status)" and a lone ' are the fixed top-level reader-prefix forms.
  (it "carries-top-level-reader-prefixes-through-their-operands"
    (dolist (source '("'x" "#'f" "'(x)" ", (echo status)"))
      (let ((result
              (nshell.domain.parsing:scan-input
               source
               :reader-context :sexp
               :head-classifier #'%sexp-scanner-test-head-classifier)))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status result))
        (expect (nshell.domain.parsing:scan-result-incomplete-span result) :to-be-null)))
    (let ((incomplete-prefix
            (nshell.domain.parsing:scan-input
             "'"
             :reader-context :sexp
             :head-classifier #'%sexp-scanner-test-head-classifier)))
      (expect :incomplete :to-be
              (nshell.domain.parsing:scan-result-status incomplete-prefix))))
  ;; Retained: the fixed bare-line pipeline/sequence/redirect tokens and redirect-target cursor role are documented boundaries.
  (it "tokenizes-bare-line-pipelines-separators-and-redirects"
    (let* ((pipeline-result
             (nshell.domain.parsing:scan-input
              "echo arg | cat; done"
              :reader-context :bare-line))
           (pipeline-kinds
             (mapcar #'nshell.domain.parsing:scan-token-kind
                     (nshell.domain.parsing:scan-result-tokens pipeline-result)))
           (redirect-result
             (nshell.domain.parsing:scan-input
              "echo > out"
              :reader-context :bare-line
              :cursor 6))
           (redirect-token
             (find :redirect
                   (nshell.domain.parsing:scan-result-tokens redirect-result)
                   :key #'nshell.domain.parsing:scan-token-kind)))
      (expect :complete :to-be
              (nshell.domain.parsing:scan-result-status pipeline-result))
      (expect '(:command-head :whitespace :argument :whitespace :pipeline
                :whitespace :command-head :sequence-separator :whitespace
                :command-head)
              :to-equal pipeline-kinds)
      (expect :complete :to-be
              (nshell.domain.parsing:scan-result-status redirect-result))
      (expect ">" :to-equal
              (nshell.domain.parsing:scan-token-text redirect-token))
      (expect :redirect-target :to-be
              (nshell.domain.parsing:scan-result-cursor-role redirect-result))))
  ;; Retained: a 65536-character numeric bare token is the fixed large-token boundary.
  (it "scans-a-long-numeric-bare-token-with-its-full-span"
      (let* ((source (make-string 65536 :initial-element (char "7" 0)))
             (result
              (nshell.domain.parsing:scan-input
               source
               :reader-context :bare-line))
             (token (first (nshell.domain.parsing:scan-result-tokens result))))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status result))
        (expect :command-head :to-be
                (nshell.domain.parsing:scan-token-kind token))
        (expect source :to-equal
                (nshell.domain.parsing:scan-token-text token))
        (expect (list 0 (length source)) :to-equal
                (nshell.domain.parsing:scan-token-span token))))
  ;; Retained: the nested block comment #| ) ( #| ) |# ( |# is a fixed opacity example.
  (it "keeps-delimiters-opaque-in-host-strings-and-comments"
      (dolist (case
                  (list
                   (list "(host \")\")" :string)
                   (list (format nil "(host x ; )~%y)") :line-comment)
                   (list "(host #| ) ( #| ) |# ( |# x)" :block-comment)
                   (list "(host |)| x)" :escaped-symbol)))
        (let* ((result
                (nshell.domain.parsing:scan-input
                 (first case)
                 :reader-context :sexp
                 :head-classifier
                 (lambda (head)
                   (declare (ignore head))
                   :host-form)))
               (tokens (nshell.domain.parsing:scan-result-tokens result))
               (opaque-token
                (find (second case) tokens
                      :key (function nshell.domain.parsing:scan-token-kind))))
          (expect :complete :to-be
                  (nshell.domain.parsing:scan-result-status result))
          (expect (second case) :to-be
                  (nshell.domain.parsing:scan-token-kind opaque-token))
          (expect 1 :to-equal
                  (length (nshell.domain.parsing:scan-result-delimiter-pairs
                           result))))))
  ;; Retained: the fixed escaped-space host atom (foo\ bar baz) is a token-span example.
  (it "keeps-single-escaped-host-atom-delimiters-inside-the-atom"
      (let* ((close-source "(foo\\)bar)")
             (close-result
              (nshell.domain.parsing:scan-input
               close-source
               :reader-context :sexp
               :head-classifier (function %sexp-scanner-test-head-classifier)))
             (close-atoms
              (remove-if-not
               (lambda (token)
                 (eq (nshell.domain.parsing:scan-token-kind token) :host-form))
               (nshell.domain.parsing:scan-result-tokens close-result)))
             (space-source "(foo\\ bar baz)")
             (space-result
              (nshell.domain.parsing:scan-input
               space-source
               :reader-context :sexp
               :head-classifier (function %sexp-scanner-test-head-classifier)))
             (space-atoms
              (remove-if-not
               (lambda (token)
                 (eq (nshell.domain.parsing:scan-token-kind token) :host-form))
               (nshell.domain.parsing:scan-result-tokens space-result))))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status close-result))
        (expect (list "foo\\)bar")
                :to-equal
                (mapcar (function nshell.domain.parsing:scan-token-text)
                        close-atoms))
        (expect (list (list 1 9))
                :to-equal
                (mapcar (function nshell.domain.parsing:scan-token-span)
                        close-atoms))
        (expect (list (list 9 10))
                :to-equal
                (mapcar (function nshell.domain.parsing:delimiter-pair-close-span)
                        (nshell.domain.parsing:scan-result-delimiter-pairs
                         close-result)))
        (expect :complete :to-be
                (nshell.domain.parsing:scan-result-status space-result))
        (expect (list "foo\\ bar" "baz")
                :to-equal
                (mapcar (function nshell.domain.parsing:scan-token-text)
                        space-atoms))
        (expect (list (list 1 9) (list 10 13))
                :to-equal
                (mapcar (function nshell.domain.parsing:scan-token-span)
                        space-atoms))))
  ;; Retained: the cursor-9 next-indent 2 and EOF next-indent 0 are fixed alignment values.
  (it "aligns-unfinished-constructs-at-EOF-using-the-cursor-prefix"
    (dolist (source '("  \"open" "  |open" "  #|open"))
      (let* ((before-opener
               (nshell.domain.parsing:scan-input
                source
                :cursor 2
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier))
             (at-eof
               (nshell.domain.parsing:scan-input
                source
                :reader-context :sexp
                :head-classifier #'%sexp-scanner-test-head-classifier)))
        (expect 0 :to-equal
                (nshell.domain.parsing:scan-result-next-indent before-opener))
        (expect :incomplete :to-be
                (nshell.domain.parsing:scan-result-status at-eof))
        (expect 2 :to-equal
                (nshell.domain.parsing:scan-result-next-indent at-eof))))
    (let* ((source "  \"closed\"")
           (before-close
             (nshell.domain.parsing:scan-input
              source
              :cursor 9
              :reader-context :sexp
              :head-classifier #'%sexp-scanner-test-head-classifier))
           (after-close
             (nshell.domain.parsing:scan-input
              source
              :reader-context :sexp
              :head-classifier #'%sexp-scanner-test-head-classifier)))
      (expect 2 :to-equal
              (nshell.domain.parsing:scan-result-next-indent before-close))
      (expect 0 :to-equal
              (nshell.domain.parsing:scan-result-next-indent after-close))))
  ;; Retained: the 131072-byte fixed-seed stress input is a fixed large-buffer
  ;; boundary; the generated fuzz property above covers smaller sizes.
  (it "scans-a-fixed-seed-131072-byte-input-to-an-explicit-status"
    (let* ((source (%sexp-scanner-fixed-byte-string 131072))
           (result
             (nshell.domain.parsing:scan-input
              source
              :reader-context :bare-line)))
      (expect 131072 :to-equal (length source))
      (expect (member (nshell.domain.parsing:scan-result-status result)
                      '(:complete :incomplete :invalid)) :to-be-truthy))))
