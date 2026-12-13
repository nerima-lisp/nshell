(in-package #:nshell/test)

(describe "sexp-reader-case-and-submission"
  (it "uppercases-lisp-keywords"
    (let ((result (first (nshell.domain.parsing:read-submission
                          "(position 2 (list 1 2) :test (function =))"))))
      (expect 1 :to-equal
              (nshell.application:evaluate-reader-result-in-context
               (make-test-shell-context) result))))
  (it "uppercases-loop-symbols"
    (let ((result (first (nshell.domain.parsing:read-submission
                          "(loop for i from 1 to 2 collect i)"))))
      (expect '(1 2) :to-equal
              (nshell.application:evaluate-reader-result-in-context
               (make-test-shell-context) result))))
  (it "preserves-escaped-keyword-characters"
    (let ((result (first (nshell.domain.parsing:read-submission "(identity :a\\b)"))))
      (expect (intern "Ab" :keyword) :to-be
              (nshell.application:evaluate-reader-result-in-context
               (make-test-shell-context) result))))
  (it "rejects-bare-line-after-sexp"
    (let ((condition (handler-case
                         (progn
                           (nshell.domain.parsing:read-submission "(echo hi) | tr a-z A-Z")
                           nil)
                       (nshell.domain.parsing:sexp-reader-error (error) error))))
      (expect condition :to-be-truthy)
      (expect (search "(| (echo hi) (tr a-z A-Z))" (princ-to-string condition))
              :to-be-truthy)))
  (it "accepts-escaped-symbol-after-sexp"
    (expect 2 :to-equal
            (length (nshell.domain.parsing:read-submission "(echo hi) | Foo Bar|")))
    (expect :complete :to-be
            (nshell.domain.parsing:scan-result-status
             (nshell.domain.parsing:scan-input
              "(echo hi) | Foo Bar|" :reader-context :sexp
              :head-classifier (lambda (head) (declare (ignore head)) :command-island)))))
  (it "rejects-trailing-pipe"
    (expect (handler-case
                (progn (nshell.domain.parsing:read-submission "(echo hi) |") nil)
              (nshell.domain.parsing:sexp-reader-error (error) error))
            :to-be-truthy))
  (it "marks-bare-line-after-sexp-invalid"
    (expect :invalid :to-be
            (nshell.domain.parsing:scan-result-status
             (nshell.domain.parsing:scan-input
              "(echo hi) | tr a-z A-Z" :reader-context :sexp
              :head-classifier (lambda (head) (declare (ignore head)) :command-island)))))
  (it "scans-midword-hash-independent-of-head-classification"
    (dolist (kind (list :host-form :command-island))
      (let* ((scan (nshell.domain.parsing:scan-input
                    "(name a#b)" :reader-context :sexp
                    :head-classifier (lambda (head) (declare (ignore head)) kind)))
             (texts (mapcar (function nshell.domain.parsing:scan-token-text)
                            (nshell.domain.parsing:scan-result-tokens scan))))
        (expect :complete :to-be (nshell.domain.parsing:scan-result-status scan))
        (expect (member "a#b" texts :test (function string=)) :to-be-truthy))))
  (it "reads mid-word punctuation in Lisp symbols"
    (dolist (source (list "(let ((a,b 3)) a,b)" "(let ((a|b 3)) a|b)" "(let ((a#b 3)) a#b)"))
      (let ((result (first (nshell.domain.parsing:read-submission source))))
        (expect 3 :to-equal
                (nshell.application:evaluate-reader-result-in-context
                 (make-test-shell-context) result)))))
  (it "scans mid-word punctuation independent of head classification"
    (dolist (kind (list :host-form :command-island))
      (dolist (word (list "a,b" "a|b" "a#b"))
        (let* ((source (format nil "(name ~a)" word))
               (scan (nshell.domain.parsing:scan-input
                      source :reader-context :sexp
                      :head-classifier (lambda (head) (declare (ignore head)) kind)))
               (texts (mapcar #'nshell.domain.parsing:scan-token-text
                              (nshell.domain.parsing:scan-result-tokens scan))))
          (expect :complete :to-be (nshell.domain.parsing:scan-result-status scan))
          (expect (member word texts :test #'string=) :to-be-truthy)))))
  (it "rejects read-time dispatch in the middle of a word"
    (expect (handler-case
                (progn (nshell.domain.parsing:read-submission "(identity a#.b)") nil)
              (nshell.domain.parsing:sexp-reader-error (condition) condition))
            :to-be-truthy)
    (expect (nshell.domain.parsing:read-submission "(identity \"a#.b\")") :to-be-truthy)))

(defvar *sexp-reader-test-side-effect*
  nil)

(defstruct sexp-reader-test-structure
  (value nil)
  (observed
   (setf *sexp-reader-test-side-effect* t)))

(defun %sexp-reader-test-capture-error (thunk)
  (handler-case (progn
                  (funcall thunk)
                  nil)
    (nshell.domain.parsing:sexp-reader-error (condition)
      condition)))

(defun %sexp-reader-test-origin-at-span (reader-result span)
  (loop for marker being the hash-keys of (nshell.domain.parsing:reader-result-symbol-origins
                                           reader-result) using (hash-value
                                                                 origin)
        when (equal span (getf origin :source-span))
          return (cons marker origin)))
(describe "sexp-reader-bare-line-contracts"
  (it "converts-bare-line-dollar-and-whole-double-quoted-values"
    (let* ((source "echo $x \"$HOME\"")
           (result (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form result))
           (forms (nshell.domain.parsing:command-node-argument-forms command))
           (dollar-start (search "$x" source))
           (quoted-start (search "\"$HOME\"" source)))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "echo" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect nil :to-equal (nshell.domain.parsing:command-node-args command))
      (expect 2 :to-equal (length forms))
      (expect '(t t) :to-equal
              (mapcar #'nshell.domain.parsing:command-value-form-p forms))
      (expect '(:value :value) :to-equal
              (mapcar #'nshell.domain.parsing:command-value-form-kind forms))
      (expect "x" :to-equal
              (symbol-name
               (nshell.domain.parsing:command-value-form-form (first forms))))
      (expect "HOME" :to-equal
              (symbol-name
               (nshell.domain.parsing:command-value-form-form (second forms))))
      (expect (list dollar-start (+ dollar-start (length "$x")))
              :to-equal
              (nshell.domain.parsing:command-value-form-source-span
               (first forms)))
      (expect (list quoted-start (+ quoted-start (length "\"$HOME\"")))
              :to-equal
              (nshell.domain.parsing:command-value-form-source-span
               (second forms)))))
  (it "keeps-shell-command-substitution-out-of-bare-line-reader-prefixes"
    (let* ((substitution (format nil "$(echo X~%~%)"))
           (source (concatenate 'string "echo " substitution))
           (reader-result
             (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form reader-result))
           (arguments (nshell.domain.parsing:command-node-args command))
           (argument-form
             (first
              (nshell.domain.parsing:command-node-argument-forms command))))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "echo" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect 1 :to-equal (length arguments))
      (expect substitution :to-equal
              (nshell.domain.parsing:command-arg-value (first arguments)))
      (expect (nshell.domain.parsing:command-arg-p argument-form) :to-be-truthy)
      (expect nil :to-equal
              (nshell.domain.parsing:command-value-form-p argument-form))))

  (it "builds-bare-line-sequence-and-pipeline-ast-including-background-semicolon"
    (let* ((source "one |& two && three || four; five &; six")
           (result (first (nshell.domain.parsing:read-submission source)))
           (sequence (nshell.domain.parsing:reader-result-form result))
           (items (nshell.domain.parsing:sequence-node-commands sequence))
           (pipeline (first items)))
      (expect (nshell.domain.parsing:sequence-node-p sequence) :to-be-truthy)
      (expect '(:and :or :semi :amp) :to-equal
              (nshell.domain.parsing:sequence-node-separators sequence))
      (expect 5 :to-equal (length items))
      (expect (nshell.domain.parsing:pipeline-node-p pipeline) :to-be-truthy)
      (expect '("one" "two") :to-equal
              (mapcar #'nshell.domain.parsing:command-node-command
                      (nshell.domain.parsing:pipeline-node-commands pipeline)))
      (expect '(:pipe-stderr-to-stdout) :to-equal
              (mapcar #'nshell.domain.parsing:pipeline-edge-kind
                      (nshell.domain.parsing:pipeline-node-edges pipeline)))
      (expect '("three" "four" "five" "six") :to-equal
              (mapcar #'nshell.domain.parsing:command-node-command
                      (rest items)))
      (expect (list 0 (length source)) :to-equal
              (nshell.domain.parsing:ast-node-span sequence))))

  (it "builds-bare-line-typed-file-redirects-in-source-order"
    (let* ((source "cat < input >> log 3>dup.txt")
           (result (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form result))
           (redirects (nshell.domain.parsing:command-node-redirects command))
           (island-command
             (let* ((island-source "(cat 3> dup.txt)")
                    (island-result
                      (first
                       (nshell.domain.parsing:read-submission
                        island-source :reader-context :sexp))))
               (nshell.domain.parsing:command-form->ast
                island-source
                (nshell.domain.parsing:reader-result-form island-result)
                (nshell.domain.parsing:reader-result-form-span-map island-result)
                (lambda (head)
                  (declare (ignore head))
                  :command-island)))))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "cat" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect nil :to-equal (nshell.domain.parsing:command-node-args command))
      (expect '(:input-file :append-output-file :output-file) :to-equal
              (mapcar #'nshell.domain.parsing:ast-redirect-entry-kind redirects))
      (expect '(0 1 3) :to-equal
              (mapcar #'nshell.domain.parsing:ast-redirect-entry-file-descriptor redirects))
      (expect '("input" "log" "dup.txt") :to-equal
              (mapcar
               (lambda (redirect)
                 (nshell.domain.parsing:command-arg-value
                  (nshell.domain.parsing:ast-redirect-entry-target redirect)))
               redirects))
      (expect (list (list (search "<" source)
                          (+ (search "input" source) (length "input")))
                    (list (search ">>" source)
                          (+ (search "log" source) (length "log")))
                    (list (search "3>" source)
                          (+ (search "dup.txt" source) (length "dup.txt"))))
              :to-equal
              (mapcar #'nshell.domain.parsing:ast-redirect-entry-source-span
                      redirects))
      (expect '("3>" "dup.txt") :to-equal
              (mapcar #'nshell.domain.parsing:command-arg-value
                      (nshell.domain.parsing:command-node-args island-command)))))
  (it "builds-bare-line-inline-fd-duplication-redirect"
    (let* ((source "cat 1>&3")
           (result (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form result))
           (redirect (first (nshell.domain.parsing:command-node-redirects command)))
           (target (nshell.domain.parsing:ast-redirect-entry-target redirect)))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "cat" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect nil :to-equal (nshell.domain.parsing:command-node-args command))
      (expect :duplicate-output-fd :to-equal
              (nshell.domain.parsing:ast-redirect-entry-kind redirect))
      (expect 1 :to-equal
              (nshell.domain.parsing:ast-redirect-entry-file-descriptor redirect))
      (expect (nshell.domain.parsing:redirect-fd-target-p target) :to-be-truthy)
      (expect 3 :to-equal
              (nshell.domain.parsing:redirect-fd-target-file-descriptor target))
      (expect (list (search "1>&3" source)
                    (+ (search "1>&3" source) (length "1>&3")))
              :to-equal
              (nshell.domain.parsing:ast-redirect-entry-source-span redirect))))
  (it "builds-bare-line-default-fd-duplication-redirect"
    (let* ((source "cat >&2")
           (result (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form result))
           (redirect
            (first (nshell.domain.parsing:command-node-redirects command)))
           (target (nshell.domain.parsing:ast-redirect-entry-target redirect)))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "cat"
              :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect nil :to-equal (nshell.domain.parsing:command-node-args command))
      (expect :duplicate-output-fd
              :to-equal
              (nshell.domain.parsing:ast-redirect-entry-kind redirect))
      (expect 1
              :to-equal
              (nshell.domain.parsing:ast-redirect-entry-file-descriptor
               redirect))
      (expect (nshell.domain.parsing:redirect-fd-target-p target) :to-be-truthy)
      (expect 2
              :to-equal
              (nshell.domain.parsing:redirect-fd-target-file-descriptor target))
      (expect
       (list (search ">&2" source) (+ (search ">&2" source) (length ">&2")))
       :to-equal
       (nshell.domain.parsing:ast-redirect-entry-source-span redirect))))
  (it "builds-bare-line-force-output-file-redirect"
    (let* ((source "cat >| force.txt")
           (result (first (nshell.domain.parsing:read-submission source)))
           (command (nshell.domain.parsing:reader-result-form result))
           (redirect (first (nshell.domain.parsing:command-node-redirects command)))
           (target (nshell.domain.parsing:ast-redirect-entry-target redirect))
           (separated-operator-error
             (%sexp-reader-test-capture-error
              (lambda ()
                (nshell.domain.parsing:read-submission "cat > | force.txt")))))
      (expect (nshell.domain.parsing:command-node-p command) :to-be-truthy)
      (expect "cat" :to-equal
              (nshell.domain.parsing:command-node-command command))
      (expect nil :to-equal (nshell.domain.parsing:command-node-args command))
      (expect :force-output-file :to-equal
              (nshell.domain.parsing:ast-redirect-entry-kind redirect))
      (expect 1 :to-equal
              (nshell.domain.parsing:ast-redirect-entry-file-descriptor redirect))
      (expect "force.txt" :to-equal
              (nshell.domain.parsing:command-arg-value target))
      (expect (list (search ">|" source)
                    (+ (search "force.txt" source) (length "force.txt")))
              :to-equal
              (nshell.domain.parsing:ast-redirect-entry-source-span redirect))
      (expect (typep separated-operator-error
                     'nshell.domain.parsing:sexp-reader-error)
              :to-be-truthy)))

  (it "rejects-bare-line-trailing-operators-and-redirects-with-reader-errors"
    (dolist (source '("echo &&" "echo ||" "echo |" "echo |&" "echo >" "sleep &;; wait" "echo && ; next"))
      (let ((condition
              (%sexp-reader-test-capture-error
               (lambda () (nshell.domain.parsing:read-submission source)))))
        (expect (typep condition 'nshell.domain.parsing:sexp-reader-error)
                :to-be-truthy))))

  (it "preserves-force-external-and-mixed-case-command-heads"
    (let* ((bare-source "^MiXeD arg")
           (bare-result
             (first (nshell.domain.parsing:read-submission bare-source)))
           (bare-command (nshell.domain.parsing:reader-result-form bare-result))
           (sexp-source "(^MiXeD arg)")
           (sexp-result
             (first
              (nshell.domain.parsing:read-submission
               sexp-source :reader-context :sexp)))
           (classifier-calls nil)
           (sexp-command
             (nshell.domain.parsing:command-form->ast
              sexp-source
              (nshell.domain.parsing:reader-result-form sexp-result)
              (nshell.domain.parsing:reader-result-form-span-map sexp-result)
              (lambda (head)
                (push head classifier-calls)
                :command-island))))
      (expect "MiXeD" :to-equal
              (nshell.domain.parsing:command-node-command bare-command))
      (expect t :to-equal
              (nshell.domain.parsing:command-node-force-external-p bare-command))
      (expect '("arg") :to-equal
              (nshell.domain.parsing:command-node-arg-values bare-command))
      (expect "MiXeD" :to-equal
              (nshell.domain.parsing:command-node-command sexp-command))
      (expect t :to-equal
              (nshell.domain.parsing:command-node-force-external-p sexp-command))
      (expect nil :to-equal classifier-calls))
    (let* ((source "(echo MiXeD* |Wild*|)")
           (result
             (first
              (nshell.domain.parsing:read-submission
               source :reader-context :sexp)))
           (command
             (nshell.domain.parsing:command-form->ast
              source
              (nshell.domain.parsing:reader-result-form result)
              (nshell.domain.parsing:reader-result-form-span-map result)
              (lambda (head)
                (declare (ignore head))
                :command-island)))
           (arguments (nshell.domain.parsing:command-node-args command)))
      (expect '("MiXeD*" "Wild*") :to-equal
              (nshell.domain.parsing:command-node-arg-values command))
      (expect '(t nil) :to-equal
              (mapcar
               #'nshell.domain.parsing:command-arg-expand-p
               arguments))))

  (it "read-submission-fuzzes-one-hundred-thousand-fixed-seed-byte-strings"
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
          (let ((source (next-source)))
            (handler-case
                (let ((results (nshell.domain.parsing:read-submission source)))
                  (unless (and (listp results)
                               (every (function nshell.domain.parsing:reader-result-p) results))
                    (error "Reader fuzz case ~D returned a non-result: ~S for ~S"
                           case-index results source)))
              (nshell.domain.parsing:sexp-reader-error () nil))
            (progn
              (incf case-count)
              #+sbcl
              (when (zerop (mod (1+ case-index) 1000))
                (format *error-output* "reader-fuzz-case=~D~%" (1+ case-index))
                (finish-output *error-output*))
              #+sbcl
              (when (zerop (mod (1+ case-index) 10000))
                (sb-ext:gc :full t)))))
        (expect 100000 :to-equal case-count))))
  (it "drops-a-terminal-bare-line-semicolon-from-result-span"
    (let* ((source "done;")
           (results (nshell.domain.parsing:read-submission source))
           (result (first results)))
      (expect 1 :to-equal (length results))
      (expect (list 0 (length "done")) :to-equal
              (nshell.domain.parsing:reader-result-source-span result))
      (expect (list 0 (length "done")) :to-equal
              (nshell.domain.parsing:ast-node-span
               (nshell.domain.parsing:reader-result-form result))))))

(describe "sexp-reader-contracts"
          (it "retains-reader-forms-spans-source-and-symbol-origins"
              (let* ((source "  '(call |MiXeD*| nil)  #(item)")
                     (results
                      (nshell.domain.parsing:read-submission source
                                                             :reader-context
                                                             :sexp
                                                             :source-path
                                                             "input.lisp"))
                     (first-result (first results))
                     (second-result (second results))
                     (form
                      (nshell.domain.parsing:reader-result-form first-result))
                     (operand (second form))
                     (quote-start (search "'(" source))
                     (list-start (search "(call" source))
                     (list-end (1+ (position #\) source :start list-start)))
                     (vector-start (search "#(" source))
                     (escaped-span
                      (let ((start (search "|MiXeD*|" source)))
                        (list start (+ start (length "|MiXeD*|")))))
                     (escaped-origin
                      (%sexp-reader-test-origin-at-span first-result
                                                        escaped-span))
                     (nil-marker (third operand))
                     (first-map
                      (nshell.domain.parsing:reader-result-form-span-map
                       first-result))
                     (second-map
                      (nshell.domain.parsing:reader-result-form-span-map
                       second-result)))
                (expect 2 :to-equal (length results))
                (expect source
                        :to-equal
                        (nshell.domain.parsing:reader-result-source
                         first-result))
                (expect "input.lisp"
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-path
                         first-result))
                (expect (not (nshell.domain.parsing:command-node-p form))
                        :to-be-truthy)
                (expect (list quote-start list-end)
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-span
                         first-result))
                (expect (list quote-start list-end)
                        :to-equal
                        (gethash form first-map))
                (expect (list list-start list-end)
                        :to-equal
                        (gethash operand first-map))
                (expect (eq (hash-table-test first-map) 'eq) :to-be-truthy)
                (expect
                 (vectorp
                  (nshell.domain.parsing:reader-result-form second-result))
                 :to-be-truthy)
                (expect (list vector-start (length source))
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-span
                         second-result))
                (expect (list vector-start (length source))
                        :to-equal
                        (gethash
                         (nshell.domain.parsing:reader-result-form
                          second-result)
                         second-map))
                (expect escaped-origin :to-be-truthy)
                (expect "MiXeD*"
                        :to-equal
                        (getf (cdr escaped-origin) :source-name))
                (expect t :to-equal (getf (cdr escaped-origin) :escaped-p))
                (expect nil
                        :to-equal
                        (getf (cdr escaped-origin) :package-qualifier))
                (expect escaped-span
                        :to-equal
                        (getf (cdr escaped-origin) :source-span))
                (expect nil :to-equal (symbol-package (car escaped-origin)))
                (expect (symbolp nil-marker) :to-be-truthy)
                (expect (not (eq cl:nil nil-marker)) :to-be-truthy)
                (expect nil :to-equal (symbol-package nil-marker))))
          (it "reads-without-evaluating-forms-and-ignores-empty-input"
              (let* ((*sexp-reader-test-side-effect* nil)
                     (source "(setq *sexp-reader-test-side-effect* t)")
                     (results (nshell.domain.parsing:read-submission source)))
                (expect 1 :to-equal (length results))
                (expect
                 (consp
                  (nshell.domain.parsing:reader-result-form (first results)))
                 :to-be-truthy)
                (expect nil :to-equal *sexp-reader-test-side-effect*)
                (expect nil
                        :to-equal
                        (nshell.domain.parsing:read-submission "   "))))
          (it
           "uses-active-features-for-conditionals-without-evaluating-payloads"
           (let* ((*sexp-reader-test-side-effect* nil)
                  (source
                   (format nil
                           "#+reader-test-feature (setq *sexp-reader-test-side-effect* t)~%#-reader-test-feature (setq *sexp-reader-test-side-effect* t)"))
                  (newline (position #\Newline source))
                  (excluded-start (search "#-" source)))
             (let ((cl:*features* '(:reader-test-feature)))
               (let* ((results
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp))
                      (result (first results)))
                 (expect 1 :to-equal (length results))
                 (expect (list 0 newline)
                         :to-equal
                         (nshell.domain.parsing:reader-result-source-span
                          result))))
             (let ((cl:*features* nil))
               (let* ((results
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp))
                      (result (first results)))
                 (expect 1 :to-equal (length results))
                 (expect (list excluded-start (length source))
                         :to-equal
                         (nshell.domain.parsing:reader-result-source-span
                          result))))
             (expect nil :to-equal *sexp-reader-test-side-effect*)))
          (it "rejects-reader-evaluation-and-shared-label-dispatch"
              (let ((*sexp-reader-test-side-effect* nil))
                (dolist
                    (case (list
                           (list "#.(setq *sexp-reader-test-side-effect* t)"
                                 '(0 2))
                           (list "#1=(payload)" '(0 3))
                           (list "#1#" '(0 3))))
                  (let* ((source (first case))
                         (expected-span (second case))
                         (condition
                          (%sexp-reader-test-capture-error
                           (lambda ()
                             (let ((*read-eval* t))
                               (nshell.domain.parsing:read-submission source
                                                                      :reader-context
                                                                      :sexp
                                                                      :source-path
                                                                      "unsafe.lisp"))))))
                    (expect condition :to-be-truthy)
                    (expect expected-span
                            :to-equal
                            (nshell.domain.parsing:sexp-reader-error-source-span
                             condition))
                    (expect "unsafe.lisp"
                            :to-equal
                            (nshell.domain.parsing:sexp-reader-error-source-path
                             condition))))
                (expect nil :to-equal *sexp-reader-test-side-effect*)))
          (it "allows-character-dispatch-in-host-forms"
              (let* ((source "#\\A")
                     (result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp))))
                (expect #\A
                        :to-equal
                        (nshell.domain.parsing:reader-result-form result))
                (expect (list 0 (length source))
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-span result))))
          (it "keeps-structure-dispatch-as-an-opaque-source-backed-marker"
              (let* ((*sexp-reader-test-side-effect* nil)
                     (source "#S(sexp-reader-test-structure :value 1)")
                     (span (list 0 (length source)))
                     (results
                      (nshell.domain.parsing:read-submission source
                                                             :reader-context
                                                             :sexp))
                     (reader-result (first results))
                     (marker
                      (nshell.domain.parsing:reader-result-form reader-result))
                     (origin
                      (%sexp-reader-test-origin-at-span reader-result span)))
                (expect 1 :to-equal (length results))
                (expect (symbolp marker) :to-be-truthy)
                (expect nil :to-equal (symbol-package marker))
                (expect origin :to-be-truthy)
                (expect source :to-equal (getf (cdr origin) :source-name))
                (expect t :to-equal (getf (cdr origin) :opaque-dispatch-p))
                (expect span :to-equal (getf (cdr origin) :source-span))
                (expect span
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-span
                         reader-result))
                (expect nil :to-equal *sexp-reader-test-side-effect*)))
          (it "rejects-reader-evaluation-dispatch-inside-structure-payload"
              (let* ((*sexp-reader-test-side-effect* nil)
                     (source
                      "#S(sexp-reader-test-structure :value #.(setq *sexp-reader-test-side-effect* t))")
                     (dispatch-start (search "#." source))
                     (condition
                      (%sexp-reader-test-capture-error
                       (lambda ()
                         (let ((*read-eval* t))
                           (nshell.domain.parsing:read-submission source
                                                                  :reader-context
                                                                  :sexp))))))
                (expect condition :to-be-truthy)
                (expect (list dispatch-start (+ dispatch-start 2))
                        :to-equal
                        (nshell.domain.parsing:sexp-reader-error-source-span
                         condition))
                (expect nil :to-equal *sexp-reader-test-side-effect*)))
          (it "preserves-opaque-command-island-markers-as-direct-arguments"
              (let* ((source "(echo #qvendor .)")
                     (reader-result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp)))
                     (unknown-start (search "#qvendor" source))
                     (unknown-span
                      (list unknown-start (+ unknown-start (length "#qvendor"))))
                     (dot-start (search ".)" source))
                     (dot-span (list dot-start (1+ dot-start)))
                     (unknown-origin
                      (%sexp-reader-test-origin-at-span reader-result
                                                        unknown-span))
                     (dot-origin
                      (%sexp-reader-test-origin-at-span reader-result dot-span))
                     (classifier-calls nil)
                     (node
                      (nshell.domain.parsing:command-form->ast source
                                                               (nshell.domain.parsing:reader-result-form
                                                                reader-result)
                                                               (nshell.domain.parsing:reader-result-form-span-map
                                                                reader-result)
                                                               (lambda (head)
                                                                 (push head
                                                                       classifier-calls)
                                                                 :command-island))))
                (expect '("#qvendor" ".")
                        :to-equal
                        (nshell.domain.parsing:command-node-arg-values node))
                (expect nil :to-equal classifier-calls)
                (expect unknown-origin :to-be-truthy)
                (expect t
                        :to-equal
                        (getf (cdr unknown-origin) :opaque-dispatch-p))
                (expect unknown-span
                        :to-equal
                        (getf (cdr unknown-origin) :source-span))
                (expect dot-origin :to-be-truthy)
                (expect t :to-equal (getf (cdr dot-origin) :opaque-dot-p))
                (expect dot-span :to-equal (getf (cdr dot-origin) :source-span))))
          (it "converts-command-island-pathname-and-value-argument-contracts"
              (let* ((source
                      "(echo plain file*.txt \"literal*\" |Wild*| 0755 $value ,@values)")
                     (reader-result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp)))
                     (classifier-calls nil)
                     (node
                      (nshell.domain.parsing:command-form->ast source
                                                               (nshell.domain.parsing:reader-result-form
                                                                reader-result)
                                                               (nshell.domain.parsing:reader-result-form-span-map
                                                                reader-result)
                                                               (lambda (head)
                                                                 (push head
                                                                       classifier-calls)
                                                                 :command-island)))
                     (arguments (nshell.domain.parsing:command-node-args node))
                     (argument-forms
                      (nshell.domain.parsing:command-node-argument-forms node))
                     (value-form (sixth argument-forms))
                     (splice-form (seventh argument-forms)))
                (expect '("plain" "file*.txt" "literal*" "Wild*" "0755")
                        :to-equal
                        (nshell.domain.parsing:command-node-arg-values node))
                (expect '(t t nil nil nil)
                        :to-equal
                        (mapcar
                         #'nshell.domain.parsing:command-arg-expand-p
                         arguments))
                (expect '(t t nil nil nil)
                        :to-equal
                        (mapcar #'nshell.domain.parsing:command-arg-glob-p
                                arguments))
                (expect :double
                        :to-equal
                        (nshell.domain.parsing:command-arg-quote-style
                         (third arguments)))
                (expect '(nil nil nil nil nil :value :splice)
                        :to-equal
                        (mapcar
                         (lambda (form)
                           (when
                               (nshell.domain.parsing:command-value-form-p form)
                             (nshell.domain.parsing:command-value-form-kind
                              form)))
                         argument-forms))
                (expect
                 (list (search "$value" source)
                       (+ (search "$value" source) (length "$value")))
                 :to-equal
                 (nshell.domain.parsing:command-value-form-source-span
                  value-form))
                (expect
                 (list (search ",@values" source)
                       (+ (search ",@values" source) (length ",@values")))
                 :to-equal
                 (nshell.domain.parsing:command-value-form-source-span
                  splice-form))
                (expect "value"
                        :to-equal
                        (symbol-name
                         (nshell.domain.parsing:command-value-form-form
                          value-form)))
                (expect "values"
                        :to-equal
                        (symbol-name
                         (nshell.domain.parsing:command-value-form-form
                          splice-form)))
                (expect nil :to-equal classifier-calls)))
          (it "classifies-package-qualified-unquote-and-quote-as-lisp-values"
              (let* ((source "(echo (nshell.user::unquote argv) (nshell.user::quote argv))")
                     (reader-result
                       (first (nshell.domain.parsing:read-submission
                               source :reader-context :sexp)))
                     (form
                       (nshell.domain.parsing:reader-result-form reader-result))
                     (node
                       (nshell.domain.parsing:command-form->ast
                        source
                        form
                        (nshell.domain.parsing:reader-result-form-span-map
                         reader-result)
                        (lambda (head)
                          (declare (ignore head))
                          :command-island)))
                     (argument-forms
                       (nshell.domain.parsing:command-node-argument-forms node)))
                (expect 2 :to-equal (length argument-forms))
                (expect (list :value :value)
                        :to-equal
                        (mapcar (lambda (argument-form)
                                  (nshell.domain.parsing:command-value-form-kind
                                   argument-form))
                                argument-forms))
                (expect "unquote"
                        :to-equal
                        (symbol-name
                         (first
                          (nshell.domain.parsing:command-value-form-form
                           (first argument-forms)))))
                (expect "quote"
                        :to-equal
                        (symbol-name
                         (first
                          (nshell.domain.parsing:command-value-form-form
                           (second argument-forms)))))))
          (it "builds-bare-line-pipelines-with-leading-environment-assignments"
              (let* ((source "  FOO=1 echo file*.txt | cat # trailing note")
                     (results (nshell.domain.parsing:read-submission source))
                     (reader-result (first results))
                     (pipeline
                      (nshell.domain.parsing:reader-result-form reader-result))
                     (commands
                      (nshell.domain.parsing:pipeline-node-commands pipeline))
                     (first-command (first commands))
                     (second-command (second commands))
                     (assignment-start (search "FOO=1" source))
                     (last-command-start (search "cat" source))
                     (pipeline-span
                      (list assignment-start (+ last-command-start 3))))
                (expect 1 :to-equal (length results))
                (expect (nshell.domain.parsing:pipeline-node-p pipeline)
                        :to-be-truthy)
                (expect '("echo" "cat")
                        :to-equal
                        (mapcar #'nshell.domain.parsing:command-node-command
                                commands))
                (expect '("FOO=1")
                        :to-equal
                        (mapcar #'nshell.domain.parsing:command-arg-value
                                (nshell.domain.parsing:command-node-environment-assignments
                                 first-command)))
                (expect nil
                        :to-equal
                        (nshell.domain.parsing:command-node-environment-assignments
                         second-command))
                (expect '("file*.txt")
                        :to-equal
                        (nshell.domain.parsing:command-node-arg-values
                         first-command))
                (expect nil
                        :to-equal
                        (nshell.domain.parsing:command-node-args second-command))
                (expect pipeline-span
                        :to-equal
                        (nshell.domain.parsing:reader-result-source-span
                         reader-result))
                (expect pipeline-span
                        :to-equal
                        (nshell.domain.parsing:ast-node-span pipeline))
                (expect
                 (list assignment-start (+ assignment-start (length "FOO=1")))
                 :to-equal
                 (nshell.domain.parsing:command-arg-source-span
                  (first
                   (nshell.domain.parsing:command-node-environment-assignments
                    first-command))))))
          (it "classifies-only-simple-pipeline-stage-heads"
              (let* ((source "(| (cat) (grep term))")
                     (reader-result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp)))
                     (calls nil)
                     (node
                      (nshell.domain.parsing:command-form->ast source
                                                               (nshell.domain.parsing:reader-result-form
                                                                reader-result)
                                                               (nshell.domain.parsing:reader-result-form-span-map
                                                                reader-result)
                                                               (lambda (head)
                                                                 (push head
                                                                       calls)
                                                                 :command-island))))
                (expect (nshell.domain.parsing:pipeline-node-p node)
                        :to-be-truthy)
                (expect '("cat" "grep") :to-equal (nreverse calls))
                (expect '("cat" "grep")
                        :to-equal
                        (mapcar #'nshell.domain.parsing:command-node-command
                                (nshell.domain.parsing:pipeline-node-commands
                                 node)))))
          (it "rejects-host-and-computed-pipeline-stage-heads-at-their-spans"
              (let* ((source "(| (cat) (format nil \"value\"))")
                     (reader-result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp)))
                     (calls nil)
                     (stage-start (search "(format" source))
                     (stage-end (1+ (position #\) source :start stage-start)))
                     (condition
                      (%sexp-reader-test-capture-error
                       (lambda ()
                         (nshell.domain.parsing:command-form->ast source
                                                                  (nshell.domain.parsing:reader-result-form
                                                                   reader-result)
                                                                  (nshell.domain.parsing:reader-result-form-span-map
                                                                   reader-result)
                                                                  (lambda (head)
                                                                    (push head
                                                                          calls)
                                                                    (if (string=
                                                                         head
                                                                         "format")
                                                                        :host-form
                                                                        :command-island)))))))
                (expect condition :to-be-truthy)
                (expect '("cat" "format") :to-equal (nreverse calls))
                (expect (list stage-start stage-end)
                        :to-equal
                        (nshell.domain.parsing:sexp-reader-error-source-span
                         condition)))
              (let* ((source "(| (cat) ((computed) arg))")
                     (reader-result
                      (first
                       (nshell.domain.parsing:read-submission source
                                                              :reader-context
                                                              :sexp)))
                     (calls nil)
                     (stage-start (search "((computed)" source))
                     (stage-end
                      (1+ (position #\) source :start (search " arg" source))))
                     (condition
                      (%sexp-reader-test-capture-error
                       (lambda ()
                         (nshell.domain.parsing:command-form->ast source
                                                                  (nshell.domain.parsing:reader-result-form
                                                                   reader-result)
                                                                  (nshell.domain.parsing:reader-result-form-span-map
                                                                   reader-result)
                                                                  (lambda (head)
                                                                    (push head
                                                                          calls)
                                                                    :command-island))))))
                (expect condition :to-be-truthy)
                (expect '("cat") :to-equal (nreverse calls))
                (expect (list stage-start stage-end)
                        :to-equal
                        (nshell.domain.parsing:sexp-reader-error-source-span
                         condition))))
          (it
           "classifies-process-substitution-stage-heads-without-rechecking-the-outer-command"
           (let* ((source "(cat <(producer))")
                  (reader-result
                   (first
                    (nshell.domain.parsing:read-submission source
                                                           :reader-context
                                                           :sexp)))
                  (calls nil)
                  (node
                   (nshell.domain.parsing:command-form->ast source
                                                            (nshell.domain.parsing:reader-result-form
                                                             reader-result)
                                                            (nshell.domain.parsing:reader-result-form-span-map
                                                             reader-result)
                                                            (lambda (head)
                                                              (push head calls)
                                                              :command-island))))
             (expect (nshell.domain.parsing:command-node-p node) :to-be-truthy)
             (expect '("producer") :to-equal (nreverse calls))))
          (it
           "rejects-reader-input-over-the-nesting-budget-at-the-first-excess-opener"
           (let* ((depth nshell.domain.parsing::+sexp-reader-max-nesting-depth+)
                  (source
                   (concatenate 'string
                                (make-string (1+ depth) :initial-element #\()
                                "leaf"
                                (make-string (1+ depth) :initial-element #\))))
                  (result :not-returned)
                  (condition
                   (%sexp-reader-test-capture-error
                    (lambda ()
                      (setf result (nshell.domain.parsing:read-submission source
                                                                          :reader-context
                                                                          :sexp))))))
             (expect (typep condition 'nshell.domain.parsing:sexp-reader-error)
                     :to-be-truthy)
             (expect :not-returned :to-equal result)
             (expect (list 256 257)
                     :to-equal
                     (nshell.domain.parsing:sexp-reader-error-source-span
                      condition)))))

(defun %name-span-of (node)
  (let ((span (nshell.domain.parsing:command-node-name-span node)))
    (list (nshell.domain.parsing:text-span-start span)
          (nshell.domain.parsing:text-span-end span))))

(describe "sexp-reader-command-name-span"
  (it "records the command name token of a bare-line command in the text it read"
    (loop for (source command span name-span)
            in '(("less x" "less" (0 6) (0 4))
                 ("X=1 ^less less" "less" (0 14) (4 9))
                 ("l\"ess\" less" "less" (0 11) (0 6))
                 ("echo a; gti status" "gti" (8 18) (8 11)))
          do (let* ((form (nshell.domain.parsing:reader-result-form
                           (first (nshell.domain.parsing:read-submission source))))
                    (node (if (nshell.domain.parsing:sequence-node-p form)
                              (car (last (nshell.domain.parsing:sequence-node-commands form)))
                              form)))
               (expect (nshell.domain.parsing:command-node-command node) :to-equal command)
               (expect (nshell.domain.parsing:ast-node-span node) :to-equal span)
               (expect (%name-span-of node) :to-equal name-span)
               (expect (nshell.domain.parsing:text-span-text
                        (nshell.domain.parsing:command-node-name-span node))
                       :to-be source))))

  (it "records the head of a command form in the text it read"
    (loop for (source command span name-span)
            in '(("(less \"x\")" "less" (0 10) (1 5))
                 ("(^less \"less\")" "less" (0 14) (1 6)))
          do (let* ((result (first (nshell.domain.parsing:read-submission source)))
                    (node (nshell.domain.parsing:command-form->ast
                           source
                           (nshell.domain.parsing:reader-result-form result)
                           (nshell.domain.parsing:reader-result-form-span-map result)
                           (constantly :command-island)
                           :symbol-origins
                           (nshell.domain.parsing:reader-result-symbol-origins result))))
               (expect (nshell.domain.parsing:command-node-command node) :to-equal command)
               (expect (nshell.domain.parsing:ast-node-span node) :to-equal span)
               (expect (%name-span-of node) :to-equal name-span)
               (expect (nshell.domain.parsing:text-span-text
                        (nshell.domain.parsing:command-node-name-span node))
                       :to-be source)))))

(describe "S-expression lexical rules"
  (it "decodes string escapes"
    (let* ((source "(echo \"a\\nb\\tc\\rd\\ee\\0f\\\\g\\\"h\\u{1F600}\")")
           (form (nshell.domain.parsing:reader-result-form
                  (first (nshell.domain.parsing:read-submission source)))))
      (expect (coerce (list #\a #\Newline #\b #\Tab #\c #\Return #\d
                            (code-char 27) #\e (code-char 0) #\f #\\
                            #\g #\" #\h (code-char #x1f600)) 'string)
              :to-equal (second form))))
  (it "decodes an escaped command word"
    (let* ((source "(echo |Foo Bar| a\\ b)")
           (result (first (nshell.domain.parsing:read-submission source)))
           (node (nshell.domain.parsing:command-form->ast
                  source (nshell.domain.parsing:reader-result-form result)
                  (nshell.domain.parsing:reader-result-form-span-map result)
                  (constantly :command-island))))
      (expect '("Foo Bar" "a b") :to-equal
              (mapcar (function nshell.domain.parsing:command-arg-value)
                      (nshell.domain.parsing:command-node-args node)))))
  (it "keeps a dollar before a digit literal"
    (let* ((source "(echo $5)")
           (result (first (nshell.domain.parsing:read-submission source)))
           (node (nshell.domain.parsing:command-form->ast
                  source (nshell.domain.parsing:reader-result-form result)
                  (nshell.domain.parsing:reader-result-form-span-map result)
                  (constantly :command-island))))
      (expect "$5" :to-equal
              (nshell.domain.parsing:command-arg-value
               (first (nshell.domain.parsing:command-node-args node)))))))

(defun %expect-reader-submission-output (source expected)
  "Evaluate SOURCE in a REPL context and expect EXPECTED in its standard output."
  (with-repl-test-state
    (let ((output
            (with-output-to-string (*standard-output*)
              (multiple-value-bind (ignored status)
                  (nshell.application::%source-evaluate-reader-submission
                   (nshell.presentation::%make-repl-shell-context)
                   source nil nil)
                (declare (ignore ignored))
                (expect 0 :to-equal status)))))
      (expect (search expected output) :to-be-truthy))))
(describe "S-expression lexical rules in evaluation"
  (it "expands a braced variable in a command"
    (let ((output
            (with-output-to-string (*standard-output*)
              (multiple-value-bind (ignored status)
                  (nshell.application::%source-evaluate-reader-submission
                   (nshell.presentation::%make-repl-shell-context)
                   "(echo ${HOME})" nil nil)
                (declare (ignore ignored))
                (expect 0 :to-equal status)))))
      (expect (format nil "~A~%" (uiop:getenv "HOME")) :to-equal output)))
  (it "expands a braced variable with a suffix"
    (let ((output
            (with-output-to-string (*standard-output*)
              (multiple-value-bind (ignored status)
                  (nshell.application::%source-evaluate-reader-submission
                   (nshell.presentation::%make-repl-shell-context)
                   "(echo ${HOME}.txt)" nil nil)
                (declare (ignore ignored))
                (expect 0 :to-equal status)))))
      (expect (format nil "~A.txt~%" (uiop:getenv "HOME")) :to-equal output)))
  (it "reads less than as a function"
    (%expect-reader-submission-output "(format t \"~s\" (function <))" "FUNCTION <"))
  (it "reads greater than as a function"
    (%expect-reader-submission-output "(format t \"~s\" (function >))" "FUNCTION >"))
  (it "reads a function dispatch in Lisp"
    (%expect-reader-submission-output
     "(format t \"~s\" (mapcar #'identity (list #'<)))" "FUNCTION <")))
(describe "Unicode escapes in strings"
  (it "rejects an empty escape, a surrogate, and a value above Unicode"
    (dolist (source '("(echo \"\\u{}\")"
                      "(echo \"\\u{D800}\")"
                      "(echo \"\\u{110000}\")"))
      (expect (%sexp-reader-test-capture-error
               (lambda () (nshell.domain.parsing:read-submission source)))
              :to-be-truthy)))
  (it "treats an unbraced u escape as the character u"
    (let* ((result (first (nshell.domain.parsing:read-submission
                           "(echo \"\\ux\")")))
           (form (nshell.domain.parsing:reader-result-form result)))
      (expect "ux" :to-equal (second form)))))

(describe "command redirect forms"
  (it "reads inline descriptor duplication and value targets"
    (dolist (source '("(^echo 2>&1)" "(^echo > ,(identity \"out\"))"))
      (let* ((result (first (nshell.domain.parsing:read-submission source)))
             (node (nshell.domain.parsing:command-form->ast
                    source (nshell.domain.parsing:reader-result-form result)
                    (nshell.domain.parsing:reader-result-form-span-map result)
                    (constantly :command-island)
                    :symbol-origins
                    (nshell.domain.parsing:reader-result-symbol-origins result)))
             (redirects (nshell.domain.parsing:command-node-redirects node)))
        (expect 1 :to-equal (length redirects))
        (expect nil :to-equal (nshell.domain.parsing:command-node-args node))
        (if (search "2>&1" source)
            (let ((entry (first redirects)))
              (expect :duplicate-output-fd :to-be
                      (nshell.domain.parsing:ast-redirect-entry-kind entry))
              (expect 2 :to-equal
                      (nshell.domain.parsing:ast-redirect-entry-file-descriptor entry))
              (expect 1 :to-equal
                      (nshell.domain.parsing:redirect-fd-target-file-descriptor
                       (nshell.domain.parsing:ast-redirect-entry-target entry))))
            (expect (nshell.domain.parsing:command-value-form-p
                     (nshell.domain.parsing:ast-redirect-entry-target (first redirects)))
                    :to-be-truthy))))))

(describe "command redirect operators"
  (it "retains file and descriptor operators"
    (dolist (case '(("(^echo >| out)" :force-output-file 1)
                    ("(^echo 1> out)" :output-file 1)
                    ("(^cat 0< in)" :input-file 0)
                    ("(^cat <& 0)" :duplicate-input-fd 0)
                    ("(^echo 1>&2)" :duplicate-output-fd 1)
                    ("(^echo >&2)" :duplicate-output-fd 1)))
      (destructuring-bind (source kind descriptor) case
        (let* ((result (first (nshell.domain.parsing:read-submission source)))
               (node (nshell.domain.parsing:command-form->ast
                      source (nshell.domain.parsing:reader-result-form result)
                      (nshell.domain.parsing:reader-result-form-span-map result)
                      (constantly :command-island)
                      :symbol-origins
                      (nshell.domain.parsing:reader-result-symbol-origins result)))
               (redirect (first (nshell.domain.parsing:command-node-redirects node))))
          (expect 1 :to-equal (length (nshell.domain.parsing:command-node-redirects node)))
          (expect kind :to-be (nshell.domain.parsing:ast-redirect-entry-kind redirect))
          (expect descriptor :to-equal
                  (nshell.domain.parsing:ast-redirect-entry-file-descriptor redirect)))))))

(defun %sexp-head-test-error (source)
  (%sexp-reader-test-capture-error
   (lambda ()
     (nshell.domain.parsing:read-submission source :reader-context :bare-line))))

(describe "sexp-reader-bare-line-sexp-command-head"
  (it "rejects-a-parenthesised-word-at-every-command-head-position"
    (dolist (case '(("echo a; (echo b)" 8 16)
                    ("echo a;(echo b)" 7 15)
                    ("echo a && (echo b)" 10 18)
                    ("echo a || (echo b)" 10 18)
                    ("echo a & (echo b)" 9 17)
                    ("echo a | (cat)" 9 14)
                    ("echo a |& (cat)" 10 15)
                    ("FOO=1 (echo b)" 6 14)
                    ("FOO=1 BAR=2 (echo b)" 12 20)))
      (destructuring-bind (source start end) case
        (let ((condition (%sexp-head-test-error source)))
          (expect (typep condition 'nshell.domain.parsing:sexp-reader-error)
                  :to-be-truthy)
          (expect "E_PARSE" :to-equal
                  (nshell.domain.error-codes:condition-error-code condition))
          (expect (list start end) :to-equal
                  (nshell.domain.parsing:sexp-reader-error-source-span
                   condition))))))
  (it "rejects-a-parenthesised-head-on-a-later-line-and-in-an-explicit-bare-line"
    (let ((later (%sexp-head-test-error (format nil "echo a~%(echo b)")))
          (explicit (%sexp-head-test-error "(echo b)")))
      (expect (list 7 15) :to-equal
              (nshell.domain.parsing:sexp-reader-error-source-span later))
      (expect (list 0 8) :to-equal
              (nshell.domain.parsing:sexp-reader-error-source-span explicit))))
  (it "reports-the-first-parenthesised-head-and-runs-nothing-before-it"
    (let ((condition (%sexp-head-test-error "echo a; (echo b); (echo c)")))
      (expect (list 8 16) :to-equal
              (nshell.domain.parsing:sexp-reader-error-source-span condition))))
  (it "keeps-quoted-and-escaped-heads-as-command-names"
    (dolist (source '("echo a; '(x)'" "echo a; \"(x)\"" "echo a; \\(x\\)"
                      "'(x)'" "\"(x)\"" "echo a | '(cat)'" "FOO=1 '(x)'"))
      (let ((results (nshell.domain.parsing:read-submission
                      source :reader-context :bare-line)))
        (expect 1 :to-equal (length results)))))
  (it "keeps-parenthesised-words-in-argument-position"
    (dolist (source '("echo (date)" "echo (+ 1 2)" "echo a; echo (date)"
                      "echo a | cat (date)" "FOO=1 echo (date)"
                      "echo a (b) && echo c"))
      (expect 1 :to-equal
              (length (nshell.domain.parsing:read-submission source)))))
  (it "keeps-assignment-only-lines-and-sexp-then-sexp-inputs"
    (expect 1 :to-equal (length (nshell.domain.parsing:read-submission "FOO=1")))
    (expect 2 :to-equal
            (length (nshell.domain.parsing:read-submission "(echo a) (echo b)"))))
  (it "proposes-the-commands-as-s-expressions-when-the-rewrite-is-faithful"
    (dolist (case '(("cat X; (cat $NOTE)"
                     "use (cat X) (cat $NOTE).")
                    ("cat ~/target/home-note.txt; (cat $NOTE)"
                     "use (cat ~/target/home-note.txt) (cat $NOTE).")
                    ("echo a; (echo b)"
                     "use (echo a) (echo b).")
                    ("echo a;(echo b)"
                     "use (echo a) (echo b).")
                    (("echo a" "(echo b)" "echo c")
                     "use (echo a) (echo b) (echo c).")
                    ("echo a | (cat)"
                     "use (| (echo a) (cat)).")
                    ("echo a | tr a-z A-Z; (echo b)"
                     "use (| (echo a) (tr a-z A-Z)) (echo b).")))
      (destructuring-bind (source hint) case
        (let* ((source (if (listp source) (format nil "~{~a~^~%~}" source) source))
               (message (princ-to-string (%sexp-head-test-error source))))
          (expect (search "A bare-line command name cannot be an S-expression"
                          message)
                  :to-be-truthy)
          (expect (search hint message) :to-be-truthy)))))
  (it "gives-a-generic-hint-when-no-faithful-rewrite-exists"
    (dolist (source '("echo a,b; (echo c)" "echo 'x y'; (echo c)" "ls *.txt; (echo c)"
                      "echo \"$x\"; (echo c)" "echo {a,b}; (echo c)" "echo a\\ b; (echo c)"
                      "echo a#b; (echo c)" "echo :k; (echo c)" "echo $x[1]; (echo c)"
                      "echo a && (echo b)" "echo a || (echo b)" "echo a & (echo b)"
                      "echo a |& (cat)" "FOO=1 (echo b)" "echo a > f; (echo b)"
                      "(echo a) b; (echo b)" "echo a; (echo b)x"))
      (let ((message (princ-to-string (%sexp-head-test-error source))))
        (expect (search "A bare-line command name cannot be an S-expression; write the whole input as S-expressions."
                        message)
                :to-be-truthy)
        (expect (search "use (" message) :to-be nil)))))
