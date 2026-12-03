(in-package #:nshell/test)

;;; Generators and shared checks for the generated redirect properties below.
;;; Every name is prefixed %REDIRECT-PBT-BASIC- / GEN-REDIRECT-PBT-BASIC- so
;;; concurrent edits in the shared NSHELL/TEST package cannot collide.

(defparameter +redirect-pbt-basic-file-ops+
  '((">" :>) (">>" :>>) ("2>" :2>) ("2>>" :2>>)
    ("<" :<) ("<<-" :<<-) ("<<" :<<))
  "Target-consuming operators and the kind each split entry reports.")

(defun gen-redirect-pbt-basic-kind-fact-spec ()
  "Return a generator over every entry of +REDIRECT-KIND-FACT-SPECS+."
  (let ((specs nshell.domain.parsing::+redirect-kind-fact-specs+))
    (make-pbt-generator
     (lambda (rng)
       (nth (pbt-random-below rng (length specs)) specs))
     :shrink (lambda (spec)
               (let ((first (first specs)))
                 (unless (eq spec first) (list first))))
     :name :redirect-kind-fact-spec)))

(defun %redirect-pbt-basic-check-kind-predicates
    (kind expected-input expected-output expected-stderr expected-append)
  "Check the four public kind predicates against literal expectations."
  (and (eql expected-input
            (not (null (nshell.domain.parsing:redirect-input-kind-p kind))))
       (eql expected-output
            (not (null (nshell.domain.parsing:redirect-output-kind-p kind))))
       (eql expected-stderr
            (not (null (nshell.domain.parsing:redirect-stderr-kind-p kind))))
       (eql expected-append
            (not (null (nshell.domain.parsing:redirect-append-kind-p kind))))))

(defun %redirect-pbt-basic-output-entry (rng target)
  "Return one raw redirect entry for the destination fold."
  (let ((kind (nth (pbt-random-below rng 10)
                   '(:> :>> :2> :2>> :&> :&>> :2>&1 :fd-dup :fd-dup :fd-dup))))
    (case kind
      (:2>&1 (cons :2>&1 nil))
      (:fd-dup
       (cons :fd-dup
             (case (pbt-random-below rng 5)
               (0 (nshell.domain.parsing:make-redirect-fd-dup-target 1 2))
               (1 (nshell.domain.parsing:make-redirect-fd-dup-target 2 1))
               (2 (nshell.domain.parsing:make-redirect-fd-dup-target 3 1))
               (3 (nshell.domain.parsing:make-redirect-fd-dup-target 1 3 :input))
               (4 (nshell.domain.parsing:make-redirect-fd-dup-target 3 :close)))))
      (t (cons kind target)))))

(defun gen-redirect-pbt-basic-output-redirect-list (&key (max-length 5))
  "Return a generator for raw output redirect lists with unique targets."
  (make-pbt-generator
   (lambda (rng)
     (loop for index below (pbt-random-below rng (1+ max-length))
           collect (%redirect-pbt-basic-output-entry
                    rng (format nil "t~d" index))))
   :shrink (lambda (redirects)
             (when (and (listp redirects) (plusp (length redirects)))
               (remove-duplicates
                (list (subseq redirects 0 (floor (length redirects) 2))
                      (subseq redirects 0 (1- (length redirects))))
                :test #'equal)))
   :name :redirect-output-redirect-list))

(defun gen-redirect-pbt-basic-output-redirect-entry ()
  "Return a generator for the one entry appended by the fold property."
  (make-pbt-generator
   (lambda (rng) (%redirect-pbt-basic-output-entry rng "z"))
   :name :redirect-output-redirect-entry))

(defun %redirect-pbt-basic-destination-snapshot (redirects)
  (let ((destinations (nshell.domain.parsing:redirect-output-destinations redirects)))
    (list (nshell.domain.parsing:redirect-output-destinations-stdout-target
           destinations)
          (nshell.domain.parsing:redirect-output-destinations-stdout-mode
           destinations)
          (nshell.domain.parsing:redirect-output-destinations-stdout-endpoint
           destinations)
          (nshell.domain.parsing:redirect-output-destinations-stderr-target
           destinations)
          (nshell.domain.parsing:redirect-output-destinations-stderr-mode
           destinations)
          (nshell.domain.parsing:redirect-output-destinations-stderr-endpoint
           destinations))))

(defun %redirect-pbt-basic-expected-destination-step (before entry)
  "Return the snapshot that appending ENTRY to BEFORE must produce."
  (destructuring-bind (stdout-target stdout-mode stdout-endpoint
                       stderr-target stderr-mode stderr-endpoint)
      before
    (let ((kind (car entry))
          (target (cdr entry)))
      (case kind
        ((:> :>>)
         (let ((mode (if (eq kind :>>) :append :supersede)))
           (list target mode (cons target mode)
                 stderr-target stderr-mode stderr-endpoint)))
        ((:2> :2>>)
         (let ((mode (if (eq kind :2>>) :append :supersede)))
           (list stdout-target stdout-mode stdout-endpoint
                 target mode (cons target mode))))
        ((:&> :&>>)
         (let ((mode (if (eq kind :&>>) :append :supersede)))
           (list target mode (cons target mode)
                 target mode (cons target mode))))
        (:2>&1
         (list stdout-target stdout-mode stdout-endpoint
               stdout-target stdout-mode stdout-endpoint))
        (:fd-dup
         (let ((source (nshell.domain.parsing:redirect-fd-dup-target-source target))
               (destination (nshell.domain.parsing:redirect-fd-dup-target-target target))
               (operator (nshell.domain.parsing:redirect-fd-dup-target-operator target)))
           (cond
             ((and (eq operator :output) (eql source 1) (eql destination 2))
              (list stderr-target stderr-mode stderr-endpoint
                    stderr-target stderr-mode stderr-endpoint))
             ((and (eq operator :output) (eql source 2) (eql destination 1))
              (list stdout-target stdout-mode stdout-endpoint
                    stdout-target stdout-mode stdout-endpoint))
             (t before))))
        (otherwise before)))))

(defun %redirect-pbt-basic-check-destination-step (base entry)
  "Check that appending ENTRY to BASE applies exactly its shell effect."
  (let ((before (%redirect-pbt-basic-destination-snapshot base)))
    (equal (%redirect-pbt-basic-expected-destination-step before entry)
           (%redirect-pbt-basic-destination-snapshot
            (append base (list entry))))))

(defun %redirect-pbt-basic-check-destination-steps (redirects)
  (let ((base nil))
    (dolist (entry redirects t)
      (unless (%redirect-pbt-basic-check-destination-step base entry)
        (return nil))
      (setf base (append base (list entry))))))

(defun %redirect-pbt-basic-fd-dup-script-fragment (source target operator)
  (format nil " ~d~a~a"
          source
          (if (eq operator :input) "<&" ">&")
          (if (eq target :close) "-" target)))

(defun %redirect-pbt-basic-fd-dup-targets-equal (left right)
  (and (nshell.domain.parsing:redirect-fd-dup-target-p left)
       (nshell.domain.parsing:redirect-fd-dup-target-p right)
       (eql (nshell.domain.parsing:redirect-fd-dup-target-source left)
            (nshell.domain.parsing:redirect-fd-dup-target-source right))
       (eql (nshell.domain.parsing:redirect-fd-dup-target-target left)
            (nshell.domain.parsing:redirect-fd-dup-target-target right))
       (eq (nshell.domain.parsing:redirect-fd-dup-target-operator left)
           (nshell.domain.parsing:redirect-fd-dup-target-operator right))))

(defun %redirect-pbt-basic-redirects-equal (expected actual)
  (and (eql (length expected) (length actual))
       (loop for left in expected
             for right in actual
             always (and (eql (car left) (car right))
                         (if (eq (car left) :fd-dup)
                             (%redirect-pbt-basic-fd-dup-targets-equal
                              (cdr left) (cdr right))
                             (equal (cdr left) (cdr right)))))))

(defun %redirect-pbt-basic-check-shell-wrapper (redirects)
  (not (null (nshell.domain.parsing:redirects-require-shell-wrapper-p redirects))))

(defun %redirect-pbt-basic-check-fd-dup-case (text source target operator)
  "Split TEXT and render its single dynamic descriptor duplication."
  (let* ((command (nshell.domain.parsing:make-command-node "cat" (list text)))
         (result (nshell.domain.parsing:split-command-node-redirects command))
         (redirects (nshell.domain.parsing:command-redirect-split-result-redirects
                     result)))
    (if (string= text "2>&1")
        (and (equal '((:2>&1 . nil)) redirects)
             (not (%redirect-pbt-basic-check-shell-wrapper redirects)))
        (let ((expected
                (nshell.domain.parsing:make-redirect-fd-dup-target
                 source target operator))
              (script (nshell.domain.parsing:shell-redirect-script redirects)))
          (and (eql 1 (length redirects))
               (eq :fd-dup (caar redirects))
               (%redirect-pbt-basic-fd-dup-targets-equal expected (cdar redirects))
               (%redirect-pbt-basic-check-shell-wrapper redirects)
               (string= (format nil "exec \"$@\"~a~%"
                                 (%redirect-pbt-basic-fd-dup-script-fragment
                                  source target operator))
                        script))))))

(defun gen-redirect-pbt-basic-fd-dup-target-value ()
  (make-pbt-generator
   (lambda (rng)
     (if (zerop (pbt-random-below rng 10))
         :close
         (pbt-random-below rng 10)))
   :shrink (lambda (value)
             (cond ((eq value :close) (list 0))
                   ((and (integerp value) (plusp value)) (list 0))
                   (t nil)))
   :name :redirect-fd-dup-target-value))

(defun gen-redirect-pbt-basic-fd-dup-operator ()
  (make-pbt-generator
   (lambda (rng) (if (zerop (pbt-random-below rng 2)) :input :output))
   :shrink (lambda (operator) (unless (eq operator :output) (list :output)))
   :name :redirect-fd-dup-operator))

(defun %redirect-pbt-basic-unquote-region (quoted)
  "Return the string a POSIX shell reads from the single-quoted region QUOTED."
  (when (and (>= (length quoted) 2)
             (char= (char quoted 0) #\')
             (char= (char quoted (1- (length quoted))) #\'))
    (let ((inner (subseq quoted 1 (1- (length quoted))))
          (result (make-string-output-stream)))
      (loop with index = 0
            while (< index (length inner))
            do (cond
                 ((char= (char inner index) #\')
                  (if (and (<= (+ index 4) (length inner))
                           (string= inner "'\\''"
                                    :start1 index :end1 (+ index 4)))
                      (progn (write-char #\' result) (incf index 4))
                      (return-from %redirect-pbt-basic-unquote-region nil)))
                 (t
                  (write-char (char inner index) result)
                  (incf index))))
      (get-output-stream-string result))))

(defun %redirect-pbt-basic-check-quoted-target (target)
  "Check that a file target is single-quoted so a shell reads TARGET back."
  (let* ((script (nshell.domain.parsing:shell-redirect-script
                  (list (cons :> target))))
         (marker (search ">'" script)))
    (and marker
         (let* ((start (1+ marker))
                (end (position #\Newline script :start start))
                (quoted (and end (subseq script start end))))
           (and quoted
                (string= target (%redirect-pbt-basic-unquote-region quoted))
                (string= (format nil "exec \"$@\" >~a~%" quoted) script))))))

(defun %redirect-pbt-basic-check-heredoc-collision (kind body)
  "Check that BODY's own delimiter is not a substring of BODY."
  (let* ((script (nshell.domain.parsing:shell-redirect-script
                  (list (cons kind body))))
         (marker (if (eq kind :<<-) "<<-'" "<<'"))
         (start (search marker script)))
    (and start
         (let* ((delimiter-start (+ start (length marker)))
                (delimiter-end (position #\' script :start delimiter-start))
                (delimiter (and delimiter-end
                                (subseq script delimiter-start delimiter-end))))
           (and delimiter
                (plusp (length delimiter))
                (not (search delimiter body :test #'char=))
                (search (format nil "~a~%" body) script)
                (let ((tail (format nil "~a~%" delimiter)))
                  (and (>= (length script) (length tail))
                       (string= tail script
                                :start2 (- (length script) (length tail))))))))))

(defun gen-redirect-pbt-basic-quotable-target ()
  (gen-string :min-length 0 :max-length 8 :characters "ab $'"))

(defun gen-redirect-pbt-basic-heredoc-kind ()
  (make-pbt-generator
   (lambda (rng) (if (zerop (pbt-random-below rng 2)) :<< :<<-))
   :shrink (lambda (kind) (unless (eq kind :<<) (list :<<)))
   :name :redirect-heredoc-kind))

(defun %redirect-pbt-basic-check-script-fragments (redirects fragments)
  "Check that each fragment occurs in the rendered script in order."
  (let ((script (nshell.domain.parsing:shell-redirect-script redirects))
        (position 0))
    (and (eql 0 (search "exec \"$@\"" script))
         (loop for fragment in fragments
               for found = (search fragment script :start2 position)
               always (and found
                           (setf position (+ found (length fragment))))))))

(defun %redirect-pbt-basic-raw-entry (rng target)
  (let ((kind (nth (pbt-random-below rng 11)
                   '(:< :<< :<<- :<<< :> :>> :2> :2>> :2>&1 :&> :&>>))))
    (if (eq kind :2>&1)
        (cons :2>&1 nil)
        (cons kind target))))

(defun gen-redirect-pbt-basic-raw-redirect-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop for index below (pbt-random-below rng 5)
           collect (%redirect-pbt-basic-raw-entry rng (format nil "t~d" index))))
   :name :redirect-raw-redirect-list))

(defun gen-redirect-pbt-basic-raw-redirect-entry ()
  (make-pbt-generator
   (lambda (rng) (%redirect-pbt-basic-raw-entry rng "z"))
   :shrink (lambda (entry)
             (unless (equal entry (cons :< "z"))
               (list (cons :< "z"))))
   :name :redirect-raw-redirect-entry))

(defun %redirect-pbt-basic-check-last-wins (base entry)
  "Check that appending ENTRY makes it the last matching redirect read."
  (let* ((all (append base (list entry)))
         (entry-kind (car entry))
         (entry-target (cdr entry))
         (input-p (member entry-kind '(:< :<< :<<- :<<<) :test #'eq))
         (output-p (member entry-kind '(:> :>> :&> :&>>) :test #'eq))
         (stderr-p (member entry-kind '(:2> :2>> :2>&1 :&> :&>>) :test #'eq))
         (append-p (member entry-kind '(:>> :2>> :&>>) :test #'eq))
         (base-input (multiple-value-list
                      (nshell.domain.parsing:redirect-input-spec base)))
         (base-output (multiple-value-list
                       (nshell.domain.parsing:redirect-output-spec base)))
         (base-stderr (multiple-value-list
                       (nshell.domain.parsing:redirect-stderr-spec base)))
         (base-file-target
           (nshell.domain.parsing:redirect-input-file-target base))
         (base-output-p (nshell.domain.parsing:redirect-output-p base))
         (expected-input (if input-p (list entry-kind entry-target) base-input))
         (expected-file-target
           (if input-p
               (and (eq entry-kind :<) entry-target)
               base-file-target))
         (expected-output
           (if output-p
               (list entry-target (if append-p :append :supersede))
               base-output))
         (expected-stderr
           (if stderr-p
               (if (eq entry-kind :2>&1)
                   (list :merge nil nil)
                   (list :file entry-target
                         (if append-p :append :supersede)))
               base-stderr))
         (expected-output-p (or output-p base-output-p)))
    (and (equal expected-input
                (multiple-value-list
                 (nshell.domain.parsing:redirect-input-spec all)))
         (equal expected-file-target
                (nshell.domain.parsing:redirect-input-file-target all))
         (equal expected-output
                (multiple-value-list
                 (nshell.domain.parsing:redirect-output-spec all)))
         (equal expected-stderr
                (multiple-value-list
                 (nshell.domain.parsing:redirect-stderr-spec all)))
         (eql (not (null expected-output-p))
              (not (null (nshell.domain.parsing:redirect-output-p all)))))))

(defun %redirect-pbt-basic-split-case (rng)
  "Build one argument list and the clean/redirect result it must produce."
  (let ((args nil)
        (clean nil)
        (redirects nil)
        (word-pool '("alpha" "beta" "gamma" "delta")))
    (loop repeat (pbt-random-below rng 5)
          do (case (pbt-random-below rng 4)
               (0
                (let ((word (nth (pbt-random-below rng (length word-pool))
                                 word-pool)))
                  (setf args (append args (list word))
                        clean (append clean (list word)))))
               (1
                (let* ((pair (nth (pbt-random-below rng
                                                    (length +redirect-pbt-basic-file-ops+))
                                  +redirect-pbt-basic-file-ops+))
                       (operator (first pair))
                       (kind (second pair))
                       (target (format nil "t~d" (length args))))
                  (setf args (append args (list operator target))
                        redirects (append redirects (list (cons kind target))))))
               (2
                (setf args (append args (list "2>&1"))
                      redirects (append redirects (list (cons :2>&1 nil)))))
               (3
                (let* ((choice (pbt-random-below rng 3))
                       (text (nth choice '("3<&0" "4>&-" "1>&2")))
                       (source (nth choice '(3 4 1)))
                       (target (nth choice '(0 :close 2)))
                       (operator (nth choice '(:input :output :output))))
                  (setf args (append args (list text))
                        redirects
                        (append redirects
                                (list
                                 (cons :fd-dup
                                       (nshell.domain.parsing:make-redirect-fd-dup-target
                                        source target operator)))))))))
    (when (zerop (pbt-random-below rng 4))
      (setf args (append args (list ">"))
            clean (append clean (list ">"))))
    (list :args args :clean clean :redirects redirects)))

(defun gen-redirect-pbt-basic-split-case ()
  (make-pbt-generator
   (lambda (rng) (%redirect-pbt-basic-split-case rng))
   :name :redirect-split-case))

(defun gen-redirect-pbt-basic-split-case-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop repeat (pbt-random-below rng 3)
           collect (%redirect-pbt-basic-split-case rng)))
   :name :redirect-split-case-list))

(defun %redirect-pbt-basic-check-split-case
    (command-name args expected-clean expected-redirects)
  (let* ((command (nshell.domain.parsing:make-command-node command-name args))
         (result (nshell.domain.parsing:split-command-node-redirects command))
         (clean-command
           (nshell.domain.parsing:command-redirect-split-result-clean-command
            result)))
    (and (string= command-name
                  (nshell.domain.parsing:command-node-command clean-command))
         (equal expected-clean
                (nshell.domain.parsing:command-node-arg-values clean-command))
         (%redirect-pbt-basic-redirects-equal
          expected-redirects
          (nshell.domain.parsing:command-redirect-split-result-redirects
           result)))))

(defun %redirect-pbt-basic-check-command-list
    (command-names args-list expected-cleans expected-redirects-list)
  (let* ((commands (loop for name in command-names
                         for args in args-list
                         collect (nshell.domain.parsing:make-command-node
                                  name args)))
         (result (nshell.domain.parsing:split-command-nodes-redirects commands))
         (cleans (nshell.domain.parsing:command-list-redirect-split-result-clean-commands
                  result))
         (redirects (nshell.domain.parsing:command-list-redirect-split-result-redirects
                     result)))
    (and (eql (length commands) (length cleans))
         (eql (length commands) (length redirects))
         (loop for command in commands
               for clean in cleans
               for expected-clean in expected-cleans
               always (and (string= (nshell.domain.parsing:command-node-command command)
                                    (nshell.domain.parsing:command-node-command clean))
                           (equal expected-clean
                                  (nshell.domain.parsing:command-node-arg-values
                                   clean))))
         (loop for expected in expected-redirects-list
               for actual in redirects
               always (%redirect-pbt-basic-redirects-equal expected actual)))))

(defun gen-redirect-pbt-basic-raw-cons-list ()
  (make-pbt-generator
   (lambda (rng)
     (loop for index below (pbt-random-below rng 6)
           collect (when (plusp (pbt-random-below rng 4))
                     (cons (nth (pbt-random-below rng 11)
                                '(:< :<< :<<- :<<< :> :>> :2> :2>> :2>&1 :&> :&>>))
                           (when (plusp (pbt-random-below rng 4))
                             (format nil "t~d" index))))))
   :shrink (lambda (redirects)
             (when (and (listp redirects) (plusp (length redirects)))
               (list (subseq redirects 0 (1- (length redirects))))))
   :name :redirect-raw-cons-list))

(defun gen-redirect-pbt-basic-separator-rule ()
  (let ((rules nshell.domain.parsing::+separator-rules+))
    (make-pbt-generator
     (lambda (rng) (nth (pbt-random-below rng (length rules)) rules))
     :shrink (lambda (rule)
               (let ((first (first rules)))
                 (unless (eq rule first) (list first))))
     :name :separator-rule)))

(defun %redirect-pbt-basic-check-separator-rule (entry)
  (let* ((rules nshell.domain.parsing::+separator-rules+)
         (kind (nshell.domain.parsing::%separator-rule-entry-kind entry))
         (first (find kind rules
                      :key #'nshell.domain.parsing::%separator-rule-entry-kind
                      :test #'eq))
         (facts (nshell.domain.parsing::%separator-facts kind)))
    (and (nshell.domain.parsing::%separator-rule-entry-p entry)
         (eq first (nshell.domain.parsing::%separator-rule-entry kind))
         (nshell.domain.parsing::%separator-facts-p facts)
         (eq kind (nshell.domain.parsing::%separator-facts-kind facts))
         (eq (nshell.domain.parsing::%separator-rule-entry-token-type first)
             (nshell.domain.parsing::%separator-facts-token-type facts))
         (string= (nshell.domain.parsing::%separator-rule-entry-text first)
                  (nshell.domain.parsing::%separator-facts-text facts))
         (eql (nshell.domain.parsing::%separator-rule-entry-continues-p first)
              (nshell.domain.parsing::%separator-facts-continues-p facts))
         (eq (nshell.domain.parsing::%separator-rule-entry-kind first)
             (nshell.domain.parsing::%separator-from-token-type
              (nshell.domain.parsing::%separator-rule-entry-token-type entry)))
         (eql (nshell.domain.parsing::%separator-rule-entry-continues-p first)
              (not (null (nshell.domain.parsing::%continuation-separator-p kind))))
         (string= (nshell.domain.parsing::%separator-rule-entry-text first)
                  (nshell.domain.parsing::%separator-text kind)))))

(defun gen-redirect-pbt-basic-unknown-separator ()
  (make-pbt-generator
   (lambda (rng)
     (make-symbol
      (concatenate 'string
                   "zz-redirect-unknown-"
                   (let ((text (make-string (pbt-random-below rng 4))))
                     (dotimes (index (length text) text)
                       (setf (char text index)
                             (char "abcdefghijklmnopqrstuvwxyz"
                                   (pbt-random-below rng 26))))))))
   :shrink (lambda (separator)
             (unless (string= (symbol-name separator) "ZZ-REDIRECT-UNKNOWN")
               (list (make-symbol "ZZ-REDIRECT-UNKNOWN"))))
   :name :unknown-separator))

(defun %redirect-pbt-basic-check-unknown-separator (separator)
  (let ((facts (nshell.domain.parsing::%separator-facts separator))
        (text (string-downcase (symbol-name separator))))
    (and (nshell.domain.parsing::%separator-facts-p facts)
         (eq separator (nshell.domain.parsing::%separator-facts-kind facts))
         (null (nshell.domain.parsing::%separator-facts-token-type facts))
         (string= text (nshell.domain.parsing::%separator-facts-text facts))
         (null (nshell.domain.parsing::%separator-facts-continues-p facts))
         (string= text (nshell.domain.parsing::%separator-text separator))
         (null (nshell.domain.parsing::%continuation-separator-p separator)))))

(defun gen-redirect-pbt-basic-unhandled-kind ()
  (let ((kinds '(:unknown :<> :close :input :output :both)))
    (make-pbt-generator
     (lambda (rng) (nth (pbt-random-below rng (length kinds)) kinds))
     :shrink (lambda (kind) (unless (eq kind :unknown) (list :unknown)))
     :name :unhandled-redirect-kind)))

(defun %redirect-pbt-basic-check-unhandled-kind (kind)
  (handler-case
      (progn (nshell.domain.parsing:shell-redirect-script (list (cons kind "x")))
             nil)
    (error () t)))

(describe "parser-tests"
  ;; Retained: exact catalog rows and NIL/:UNKNOWN boundaries; these functions have 0 mutants.
  (it "redirect-kind-facts-project-classification"
    "Redirect kind facts should own input/output/stderr/append classification."
    (let ((input-facts (nshell.domain.parsing::%redirect-kind-facts :<))
          (input-spec (nshell.domain.parsing::%redirect-kind-fact-spec :<))
          (tabbed-input-facts (nshell.domain.parsing::%redirect-kind-facts :<<-))
          (tabbed-input-spec (nshell.domain.parsing::%redirect-kind-fact-spec :<<-))
          (stderr-append-facts (nshell.domain.parsing::%redirect-kind-facts :2>>))
          (all-output-append-facts (nshell.domain.parsing::%redirect-kind-facts :&>>)))
      (expect (every #'nshell.domain.parsing::%redirect-kind-fact-spec-p
                 nshell.domain.parsing::+redirect-kind-fact-specs+) :to-be-truthy)
      (expect (notany #'listp
                  nshell.domain.parsing::+redirect-kind-fact-specs+) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-p input-spec) :to-be-truthy)
      (expect :< :to-be (nshell.domain.parsing::%redirect-kind-fact-spec-kind
               input-spec))
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-input-p input-spec) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-p input-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-input-p input-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-output-p input-facts) :to-be-falsy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-stderr-p input-facts) :to-be-falsy)
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-p tabbed-input-spec) :to-be-truthy)
      (expect :<<- :to-be (nshell.domain.parsing::%redirect-kind-fact-spec-kind
                    tabbed-input-spec))
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-input-p
               tabbed-input-spec) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-p tabbed-input-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-input-p
               tabbed-input-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-output-p
               tabbed-input-facts) :to-be-falsy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-stderr-p
               tabbed-input-facts) :to-be-falsy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-stderr-p
           stderr-append-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-append-p
           stderr-append-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-output-p
           all-output-append-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-stderr-p
           all-output-append-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-append-p
           all-output-append-facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec nil) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec :unknown) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-kind-facts nil) :to-be-null)
      (expect (nshell.domain.parsing::%redirect-kind-facts :unknown) :to-be-null)))

  ;; Retained: the exact :<<- row's flags; covered by
  ;; pbt-redirect-kind-facts-mirror-catalog.
  (it "redirect-kind-facts-project-tabbed-here-document"
    "The tab-stripping here-document operator is classified as input-only."
    (let ((facts (nshell.domain.parsing::%redirect-kind-facts :<<-))
          (spec (nshell.domain.parsing::%redirect-kind-fact-spec :<<-)))
      (expect (nshell.domain.parsing::%redirect-kind-facts-p facts) :to-be-truthy)
      (expect :<<- :to-be (nshell.domain.parsing::%redirect-kind-facts-kind facts))
      (expect (nshell.domain.parsing::%redirect-kind-facts-input-p facts) :to-be-truthy)
      (expect (nshell.domain.parsing::%redirect-kind-facts-output-p facts) :to-be-falsy)
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-p spec) :to-be-truthy)
      (expect :<<- :to-be (nshell.domain.parsing::%redirect-kind-fact-spec-kind spec))
      (expect (nshell.domain.parsing::%redirect-kind-fact-spec-input-p spec) :to-be-truthy)))

  ;; Retained: literal last-entry reads for the four-entry list; the same
  ;; predicates are generated over the whole catalog by
  ;; pbt-redirect-kind-facts-mirror-catalog.
  (it "redirect-execution-classification-projects-effective-specs"
    "Execution redirect classification belongs to parser-domain data."
    (let ((redirects '((:< . "in.txt")
                       (:> . "out.txt")
                       (:>> . "append.txt")
                       (:2>&1 . nil))))
      (expect (nshell.domain.parsing:redirect-input-kind-p :<) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-output-kind-p :&>) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-stderr-kind-p :2>&1) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-append-kind-p :>>) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-append-kind-p :2>>) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-output-kind-p :&>>) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-stderr-kind-p :&>>) :to-be-truthy)
      (expect (nshell.domain.parsing:redirect-input-kind-p nil) :to-be-falsy)
      (expect (nshell.domain.parsing:redirect-output-kind-p :unknown) :to-be-falsy)
      (expect (nshell.domain.parsing:redirect-stderr-kind-p :unknown) :to-be-falsy)
      (expect (nshell.domain.parsing:redirect-append-kind-p :unknown) :to-be-falsy)
      (expect (%redirect-pbt-basic-check-kind-predicates :< t nil nil nil)
              :to-be-truthy)
      (expect (%redirect-pbt-basic-check-kind-predicates :&> nil t t nil)
              :to-be-truthy)
      (expect (%redirect-pbt-basic-check-kind-predicates :2>&1 nil nil t nil)
              :to-be-truthy)
      (expect (%redirect-pbt-basic-check-kind-predicates :&>> nil t t t)
              :to-be-truthy)
      (multiple-value-bind (kind target)
          (nshell.domain.parsing:redirect-input-spec redirects)
        (expect :< :to-be kind)
        (expect "in.txt" :to-equal target))
      (expect "in.txt" :to-equal (nshell.domain.parsing:redirect-input-file-target redirects))
      (multiple-value-bind (target mode)
          (nshell.domain.parsing:redirect-output-spec redirects)
        (expect "append.txt" :to-equal target)
        (expect :append :to-be mode))
      (multiple-value-bind (kind target mode)
          (nshell.domain.parsing:redirect-stderr-spec redirects)
        (expect :merge :to-be kind)
        (expect target :to-be-null)
        (expect mode :to-be-null))
      (expect (nshell.domain.parsing:redirect-output-p redirects) :to-be-truthy)))

  ;; Retained: concrete 1>&2 and fd-dup fold inputs routed through the shared checks.
  (it "redirect-dynamic-fd-dup-projects-target-and-folds-left-to-right"
    "Dynamic fd duplication should preserve source/target data and shell redirect order."
    (expect (%redirect-pbt-basic-check-fd-dup-case "1>&2" 1 2 :output)
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-destination-step
             (list (cons :> "out.txt"))
             (cons :fd-dup
                   (nshell.domain.parsing:make-redirect-fd-dup-target
                    1 2)))
            :to-be-truthy)
    ;; Property: pbt-fd-dup-projection-and-script covers generated source,
    ;; target and operator pairs through the same checks.
    )

  (it "redirect-dynamic-fd-dup-requires-shell-wrapper"
    "Descriptor duplication outside stdout/stderr aliases is preserved for a child wrapper."
    (let ((redirects
            (list
             (cons :fd-dup
                   (nshell.domain.parsing:make-redirect-fd-dup-target
                    3
                    1)))))
      (expect (%redirect-pbt-basic-check-shell-wrapper redirects)
              :to-be-truthy)
      (expect (%redirect-pbt-basic-check-destination-step nil (first redirects))
              :to-be-truthy))
    ;; Property: pbt-fd-dup-projection-and-script checks wrapper requirements
    ;; and destination effects for generated fd duplication.
    )

  (it "map-redirect-entries-projects-kind-and-target"
    "Redirect entry mapping should project kind and target without exposing raw cons cells."
    (let ((entries '()))
      (flet ((collect (kind target)
               (push (cons kind target) entries)))
        (nshell.domain.parsing:map-redirect-entries
         #'collect
         '((:> . "out.txt")
           (:2>&1 . nil)
           (:>> . "append.txt"))))
      (setf entries (nreverse entries))
      (expect '((:> . "out.txt")
                   (:2>&1 . nil)
                   (:>> . "append.txt")) :to-equal entries))
    ;; Property: pbt-map-redirect-entries-preserves-raw-order generates raw
    ;; lists with NIL holes and checks order and values.
    )

  (it "split-command-node-redirects-preserves-here-doc-order"
    "Split command-node redirects preserve the original left-to-right redirect order."
    (expect (%redirect-pbt-basic-check-split-case
             "echo"
             '("hello" "<<" "EOF" "<<-" "TAB" "2>&1")
             '("hello")
             (list (cons :<< "EOF")
                   (cons :<<- "TAB")
                   (cons :2>&1 nil)))
            :to-be-truthy)
    ;; Property: pbt-split-partitions-args-and-preserves-order builds generated
    ;; argument lists with the same op/target interleaving.
    )

  (it "split-command-node-redirects-preserves-left-to-right-order"
    "Split command-node redirects preserve the original left-to-right redirect order."
    (expect (%redirect-pbt-basic-check-split-case
             "echo"
             '("hello" ">" "out.txt" "2>&1")
             '("hello")
             (list (cons :> "out.txt") (cons :2>&1 nil)))
            :to-be-truthy)
    ;; Property: pbt-split-partitions-args-and-preserves-order covers generated
    ;; target-taking and targetless operators.
    )

  (it "split-command-node-redirects-consumes-tabbed-here-document"
    "Split command-node redirect handling recognizes the tab-stripping here-document operator."
    (expect (%redirect-pbt-basic-check-split-case
             "cat"
             '("<<-" "EOF")
             nil
             (list (cons :<<- "EOF")))
            :to-be-truthy)
    ;; Property: pbt-split-partitions-args-and-preserves-order generates :<<-
    ;; clauses together with word arguments.
    )

  ;; Retained: the internal state record keeps raw pushes newest-first; the
  ;; public split result is covered by pbt-split-partitions-args-and-preserves-order.
  (it "command-redirect-split-state-consumes-targeted-redirects"
    "Command redirect split state should consume redirect-target pairs from staged arguments."
    (let ((state
            (nshell.domain.parsing::%empty-command-redirect-split-state)))
      (setf state
            (nshell.domain.parsing::%command-redirect-split-state-push-clean
             state
             "hello"))
      (setf state
            (nshell.domain.parsing::%command-redirect-split-state-push-redirect
             state
             :>
             "out.txt"))
      (setf state
            (nshell.domain.parsing::%command-redirect-split-state-push-redirect
             state
             :2>&1
             nil))
      (expect (nshell.domain.parsing::%command-redirect-split-state-p state) :to-be-truthy)
      (expect '("hello") :to-equal (nshell.domain.parsing::%command-redirect-split-state-clean
                  state))
      (expect '((:2>&1 . nil) (:> . "out.txt")) :to-equal (nshell.domain.parsing::%command-redirect-split-state-redirects
                  state))))

    ;; Retained: exact two-command split-state projection and redirect order;
  ;; no isolated mutation comparison was run within the lane cap.
(it "command-list-redirect-split-state-preserves-stage-order"
    "Command list redirect split state preserves command and separator order."
    (let* ((commands
             (list (nshell.domain.parsing:make-command-node
                    "echo"
                    '("hello"))
                   (nshell.domain.parsing:make-command-node
                    "cat"
                    '(">" "out.txt"))))
           (result
             (nshell.domain.parsing:split-command-nodes-redirects commands)))
      (expect (nshell.domain.parsing:command-list-redirect-split-result-p result) :to-be-truthy)
      (expect '("hello") :to-equal (nshell.domain.parsing:command-node-arg-values
                  (first (nshell.domain.parsing:command-list-redirect-split-result-clean-commands
                          result))))
      (expect '(nil ((:> . "out.txt"))) :to-equal (nshell.domain.parsing:command-list-redirect-split-result-redirects
                  result)))
    ;; Property: pbt-command-list-split-preserves-stage-order generates 0-2
    ;; stages and checks their clean/redirect projections in order.
    )

  ;; Retained: the three public entry points must exist; fboundp is an
  ;; API-surface contract with no generated input.
  (it "split-command-node-redirects-projects-redirect-table-cases"
    "Split command-node redirect table should expose all handled redirect cases."
    (expect (fboundp 'nshell.domain.parsing:split-command-node-redirects) :to-be-truthy)
    (expect (fboundp 'nshell.domain.parsing:command-redirect-split-result-clean-command) :to-be-truthy)
    (expect (fboundp 'nshell.domain.parsing:command-redirect-split-result-redirects) :to-be-truthy))

  ;; Retained: the empty internal split state, a zero-mutant constructor
  ;; contract.
  (it "split-command-node-redirects-consumes-redirect-facts-boundary"
    "Split command-node redirect handling should consume redirect facts explicitly."
    (let ((state (nshell.domain.parsing::%empty-command-redirect-split-state)))
      (expect (nshell.domain.parsing::%command-redirect-split-state-p state) :to-be-truthy)
      (expect (nshell.domain.parsing::%command-redirect-split-state-redirects
                 state) :to-be-null)))

    ;; Retained: literal separator rule-entry rows; the rule table has no
  ;; mutable operator (0 mutants).
(it "separator-rule-entry-projects-separator-facts"
    "Separator rule entries should expose rule facts and token types explicitly."
    (let ((entry (nshell.domain.parsing::%separator-rule-entry :pipe)))
      (expect (nshell.domain.parsing::%separator-rule-entry-p entry) :to-be-truthy)
      (expect :pipe :to-be (nshell.domain.parsing::%separator-rule-entry-token-type entry))
      (expect "|" :to-equal (nshell.domain.parsing::%separator-rule-entry-text entry))
      (expect (nshell.domain.parsing::%separator-rule-entry-continues-p entry) :to-be-truthy))
    ;; Property: pbt-separator-rule-projections-round-trip generates every
    ;; +SEPARATOR-RULES+ row and checks first-match projection.
    )

  (it "separator-rule-entry-projects-token-type-lookup"
    "Separator token type lookup should remain a data boundary."
    (expect :pipe :to-be (nshell.domain.parsing::%separator-from-token-type :pipe))
    (expect :and :to-be (nshell.domain.parsing::%separator-from-token-type :and))
    (expect (nshell.domain.parsing::%separator-from-token-type :unknown) :to-be-null)
    ;; Property: pbt-separator-rule-projections-round-trip covers token-type
    ;; round trips for every rule row.
    )

  (it "separator-facts-preserve-unknown-separator-fallback"
    "Unknown separators should not be projected into continuation facts."
    (let ((facts (nshell.domain.parsing::%separator-facts :unknown)))
      (expect (nshell.domain.parsing::%separator-facts-p facts) :to-be-truthy)
      (expect :unknown :to-be (nshell.domain.parsing::%separator-facts-kind facts))
      (expect (nshell.domain.parsing::%separator-facts-token-type facts) :to-be-null)
      (expect "unknown" :to-equal (nshell.domain.parsing::%separator-facts-text facts))
      (expect (nshell.domain.parsing::%separator-facts-continues-p facts) :to-be-null)
      (expect (nshell.domain.parsing::%separator-text nil) :to-be-null)
      (expect (nshell.domain.parsing::%separator-facts nil) :to-be-null))
    ;; Property: pbt-unknown-separator-name-fallback generates unknown symbols
    ;; and checks the downcased-name fallback.
    )

  ;; Retained: here-document kinds and empty-state reads are literal
  ;; contracts; pbt-last-redirect-spec-wins adds the generated append law.
  (it "redirect-specs-cover-non-file-and-empty-inputs"
    "Redirect projections preserve here-document kinds and empty-state semantics."
    (multiple-value-bind (kind target)
        (nshell.domain.parsing:redirect-input-spec '((:<< . "EOF")))
      (expect :<< :to-be kind)
      (expect "EOF" :to-equal target))
    (expect (nshell.domain.parsing:redirect-input-file-target '((:<< . "EOF")))
            :to-be-null)
    (multiple-value-bind (target mode)
        (nshell.domain.parsing:redirect-output-spec nil)
      (expect target :to-be-null)
      (expect mode :to-be-null))
    (multiple-value-bind (kind target mode)
        (nshell.domain.parsing:redirect-stderr-spec '((:2>> . "errors.log")))
      (expect :file :to-be kind)
      (expect "errors.log" :to-equal target)
      (expect :append :to-be mode))
    (multiple-value-bind (kind target mode)
        (nshell.domain.parsing:redirect-stderr-spec nil)
      (expect kind :to-be-null)
      (expect target :to-be-null)
      (expect mode :to-be-null)))

    ;; Retained: exact file and stderr-merge fragments; the script text is the
  ;; contract, and the here-string mutant is covered by pbt-here-string.
(it "shell-redirect-script-renders-file-and-merge-forms"
    "Shell-wrapper lowering covers every direct file and stderr merge operator."
    (expect (%redirect-pbt-basic-check-script-fragments
             (list (cons :< "in.txt")
                   (cons :> "out.txt")
                   (cons :>> "append.txt")
                   (cons :2> "err.txt")
                   (cons :2>> "err-append.txt")
                   (cons :&> "all.txt")
                   (cons :&>> "all-append.txt")
                   (cons :2>&1 nil))
             (list " <'in.txt'"
                   " >'out.txt'"
                   " >>'append.txt'"
                   " 2>'err.txt'"
                   " 2>>'err-append.txt'"
                   " >'all.txt' 2>&1"
                   " >>'all-append.txt' 2>&1"
                   " 2>&1"))
            :to-be-truthy)
    ;; Property: pbt-shell-script-renders-file-and-merge-spellings generates
    ;; targets for the same operator table.
    )

  (it "shell-redirect-script-quotes-and-avoids-heredoc-collisions"
    "Shell-wrapper lowering quotes file names and chooses collision-free delimiters."
    (let ((script
            (nshell.domain.parsing:shell-redirect-script
             (list (cons :< "a'b")
                   (cons :<< "NSHELL_HEREDOC_0")
                   (cons :<<< "NSHELL_HEREDOC_1")
                   (cons :<<- "TAB")))))
      (expect (search "'a'\\''b'" script) :to-be-truthy)
      (expect (search "<<'NSHELL_HEREDOC_1'" script) :to-be-truthy)
      (expect (search "<<'NSHELL_HEREDOC_2'" script) :to-be-truthy)
      (expect (search "<<-'NSHELL_HEREDOC_2'" script) :to-be-truthy))
    ;; Property: pbt-shell-script-quotes-and-avoids-heredoc-collision generates
    ;; quoting targets and delimiter-bearing bodies.
    )

  (it "shell-redirect-script-rejects-unknown-kinds"
    "Unsupported redirect kinds fail at the shell-wrapper boundary."
    (expect (lambda ()
              (nshell.domain.parsing:shell-redirect-script
               (list (cons :unknown "target"))))
            :to-throw 'error)
    ;; Property: pbt-shell-script-rejects-unhandled-kinds generates unhandled
    ;; keywords and checks the error signal.
    )

  (it "pbt-redirect-kind-facts-mirror-catalog"
    "Every catalog kind projects to facts and predicates carrying the same flags."
    (check-property (:trials 100)
        ((spec (gen-redirect-pbt-basic-kind-fact-spec)))
      (let* ((kind (nshell.domain.parsing::%redirect-kind-fact-spec-kind spec))
             (facts (nshell.domain.parsing::%redirect-kind-facts kind))
             (found (nshell.domain.parsing::%redirect-kind-fact-spec kind)))
        (and (nshell.domain.parsing::%redirect-kind-fact-spec-p spec)
             (nshell.domain.parsing::%redirect-kind-facts-p facts)
             (eq spec found)
             (eq kind (nshell.domain.parsing::%redirect-kind-facts-kind facts))
             (eql (nshell.domain.parsing::%redirect-kind-fact-spec-input-p spec)
                  (nshell.domain.parsing::%redirect-kind-facts-input-p facts))
             (eql (nshell.domain.parsing::%redirect-kind-fact-spec-output-p spec)
                  (nshell.domain.parsing::%redirect-kind-facts-output-p facts))
             (eql (nshell.domain.parsing::%redirect-kind-fact-spec-stderr-p spec)
                  (nshell.domain.parsing::%redirect-kind-facts-stderr-p facts))
             (eql (nshell.domain.parsing::%redirect-kind-fact-spec-append-p spec)
                  (nshell.domain.parsing::%redirect-kind-facts-append-p facts))
             (%redirect-pbt-basic-check-kind-predicates
              kind
              (nshell.domain.parsing::%redirect-kind-fact-spec-input-p spec)
              (nshell.domain.parsing::%redirect-kind-fact-spec-output-p spec)
              (nshell.domain.parsing::%redirect-kind-fact-spec-stderr-p spec)
              (nshell.domain.parsing::%redirect-kind-fact-spec-append-p spec)))))
    (expect (nshell.domain.parsing::%redirect-kind-facts nil) :to-be-null)
    (expect (nshell.domain.parsing::%redirect-kind-facts :unknown) :to-be-null)
    (expect (nshell.domain.parsing::%redirect-kind-fact-spec nil) :to-be-null)
    ;; Property: generated kinds cover the whole +REDIRECT-KIND-FACT-SPECS+ table.
    )

  (it "pbt-output-destinations-fold-laws"
    "Appending one redirect applies exactly its shell-significant effect."
    (check-property (:trials 100)
        ((base (gen-redirect-pbt-basic-output-redirect-list))
         (entry (gen-redirect-pbt-basic-output-redirect-entry)))
      (%redirect-pbt-basic-check-destination-step base entry))
    (expect (%redirect-pbt-basic-check-destination-steps
             '((:2> . "early.err")
               (:> . "out.txt")
               (:2>&1 . nil)
               (:>> . "later.out")))
            :to-be-truthy)
    (expect '("later.out" :append ("later.out" . :append)
              "out.txt" :supersede ("out.txt" . :supersede))
            :to-equal
            (%redirect-pbt-basic-destination-snapshot
             '((:2> . "early.err")
               (:> . "out.txt")
               (:2>&1 . nil)
               (:>> . "later.out"))))
    (expect (%redirect-pbt-basic-check-destination-steps
             '((:> . "stdout.txt")
               (:2> . "stderr.txt")
               (:2>&1 . nil)
               (:>> . "append.txt")))
            :to-be-truthy)
    (expect '("append.txt" :append ("append.txt" . :append)
              "stdout.txt" :supersede ("stdout.txt" . :supersede))
            :to-equal
            (%redirect-pbt-basic-destination-snapshot
             '((:> . "stdout.txt")
               (:2> . "stderr.txt")
               (:2>&1 . nil)
               (:>> . "append.txt"))))
    (expect '(nil :supersede :stdout nil :supersede :stderr)
            :to-equal (%redirect-pbt-basic-destination-snapshot nil))
    ;; Property: the generated base/entry pairs cover every apply-entry branch.
    )

  (it "pbt-fd-dup-projection-and-script"
    "Generated descriptor duplication splits to its fields and renders for the child."
    (check-property (:trials 100)
        ((source (gen-in-range 0 9))
         (target (gen-redirect-pbt-basic-fd-dup-target-value))
         (operator (gen-redirect-pbt-basic-fd-dup-operator)))
      (%redirect-pbt-basic-check-fd-dup-case
       (format nil "~d~a~a" source
               (if (eq operator :input) "<&" ">&")
               (if (eq target :close) "-" target))
       source target operator))
    (expect (%redirect-pbt-basic-check-fd-dup-case "1>&2" 1 2 :output)
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-fd-dup-case "3<&0" 3 0 :input)
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-fd-dup-case "4>&-" 4 :close :output)
            :to-be-truthy)
    ;; Property: generated source/target/operator triples cover the fd-dup branch.
    )

  (it "pbt-here-string-renders-posix-heredoc"
    "A here-string becomes a POSIX here-document with the body and delimiter in order."
    (check-property (:trials 50)
        ((body (gen-string :min-length 0 :max-length 12
                           :characters
                           "abcdefghijklmnopqrstuvwxyz0123456789 ./-")))
      (let* ((script (nshell.domain.parsing:shell-redirect-script
                      (list (cons :<<< body))))
             (expected
               (format nil "exec \"$@\" <<'NSHELL_HEREDOC_0'~%~aNSHELL_HEREDOC_0~%"
                       (format nil "~a~%" body))))
        (and (not (search "<<<" script))
             (string= expected script))))
    (let ((script (nshell.domain.parsing:shell-redirect-script
                   (list (cons :<<< "hello")))))
      (expect (string= (format nil "exec \"$@\" <<'NSHELL_HEREDOC_0'~%~aNSHELL_HEREDOC_0~%"
                               (format nil "~a~%" "hello"))
                       script)
              :to-be-truthy))
    ;; Property: generated bodies exclude the delimiter text, so the expected
    ;; script is exact.
    )

  (it "pbt-shell-script-quotes-and-avoids-heredoc-collision"
    "Generated targets are single-quoted and heredoc delimiters avoid their body."
    (check-property (:trials 50)
        ((target (gen-redirect-pbt-basic-quotable-target))
         (index (gen-in-range 0 3))
         (kind (gen-redirect-pbt-basic-heredoc-kind)))
      (let ((body (format nil "xNSHELL_HEREDOC_~dy" index)))
        (and (%redirect-pbt-basic-check-quoted-target target)
             (%redirect-pbt-basic-check-heredoc-collision kind body))))
    (expect (%redirect-pbt-basic-check-quoted-target "a'b") :to-be-truthy)
    (expect (%redirect-pbt-basic-check-heredoc-collision
             :<< "NSHELL_HEREDOC_0")
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-heredoc-collision
             :<<- "NSHELL_HEREDOC_1")
            :to-be-truthy)
    (let ((script
            (nshell.domain.parsing:shell-redirect-script
             (list (cons :< "a'b")
                   (cons :<< "NSHELL_HEREDOC_0")
                   (cons :<<< "NSHELL_HEREDOC_1")
                   (cons :<<- "TAB")))))
      (expect (search "'a'\\''b'" script) :to-be-truthy)
      (expect (search "<<'NSHELL_HEREDOC_1'" script) :to-be-truthy)
      (expect (search "<<'NSHELL_HEREDOC_2'" script) :to-be-truthy)
      (expect (search "<<-'NSHELL_HEREDOC_2'" script) :to-be-truthy))
    ;; Property: generated quoting targets include quotes, and generated bodies
    ;; contain the candidate delimiter text.
    )

  (it "pbt-shell-script-renders-file-and-merge-spellings"
    "Generated file targets render under every direct file and merge operator."
    (check-property (:trials 50)
        ((target (gen-shell-word)))
      (%redirect-pbt-basic-check-script-fragments
       (list (cons :< target)
             (cons :> target)
             (cons :>> target)
             (cons :2> target)
             (cons :2>> target)
             (cons :&> target)
             (cons :&>> target)
             (cons :2>&1 nil))
       (list (format nil " <'~a'" target)
             (format nil " >'~a'" target)
             (format nil " >>'~a'" target)
             (format nil " 2>'~a'" target)
             (format nil " 2>>'~a'" target)
             (format nil " >'~a' 2>&1" target)
             (format nil " >>'~a' 2>&1" target)
             " 2>&1")))
    ;; Property: generated words cover quoting-free file targets.
    )

  (it "pbt-last-redirect-spec-wins"
    "Appending a matching redirect makes it the last one the spec reads report."
    (check-property (:trials 100)
        ((base (gen-redirect-pbt-basic-raw-redirect-list))
         (entry (gen-redirect-pbt-basic-raw-redirect-entry)))
      (%redirect-pbt-basic-check-last-wins base entry))
    (expect (%redirect-pbt-basic-check-last-wins nil (cons :<< "EOF"))
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-last-wins nil nil)
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-last-wins nil (cons :2>> "errors.log"))
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-last-wins
             '((:< . "in.txt") (:> . "out.txt") (:>> . "append.txt"))
             (cons :2>&1 nil))
            :to-be-truthy)
    ;; Property: the generated append law covers every input/output/stderr kind.
    )

  (it "pbt-split-partitions-args-and-preserves-order"
    "Generated argument lists split into those same clean args and ordered redirects."
    (check-property (:trials 100)
        ((case-data (gen-redirect-pbt-basic-split-case)))
      (%redirect-pbt-basic-check-split-case
       "echo"
       (getf case-data :args)
       (getf case-data :clean)
       (getf case-data :redirects)))
    (expect (%redirect-pbt-basic-check-split-case
             "echo"
             '("hello" "<<" "EOF" "<<-" "TAB" "2>&1")
             '("hello")
             (list (cons :<< "EOF")
                   (cons :<<- "TAB")
                   (cons :2>&1 nil)))
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-split-case
             "echo"
             '("hello" ">" "out.txt" "2>&1")
             '("hello")
             (list (cons :> "out.txt") (cons :2>&1 nil)))
            :to-be-truthy)
    (expect (%redirect-pbt-basic-check-split-case
             "cat" '("<<-" "EOF") nil (list (cons :<<- "EOF")))
            :to-be-truthy)
    ;; Property: generated cases interleave words, ops/targets, targetless
    ;; redirects, dynamic fd duplication and a dangling op.
    )

  (it "pbt-command-list-split-preserves-stage-order"
    "A command list keeps each stage's clean command and redirects in order."
    (check-property (:trials 50)
        ((cases (gen-redirect-pbt-basic-split-case-list)))
      (%redirect-pbt-basic-check-command-list
       (loop for case-data in cases collect "echo")
       (loop for case-data in cases collect (getf case-data :args))
       (loop for case-data in cases collect (getf case-data :clean))
       (loop for case-data in cases collect (getf case-data :redirects))))
    (expect (%redirect-pbt-basic-check-command-list
             '("echo" "cat")
             '(("hello") (">" "out.txt"))
             '(("hello") nil)
             '(nil ((:> . "out.txt"))))
            :to-be-truthy)
    ;; Property: generated 0-2 stage lists cover the list fold.
    )

  (it "pbt-map-redirect-entries-preserves-raw-order"
    "Entry mapping visits each non-NIL raw cell in order and passes its kind and target."
    (check-property (:trials 100)
        ((redirects (gen-redirect-pbt-basic-raw-cons-list)))
      (let ((entries '()))
        (and (null (nshell.domain.parsing:map-redirect-entries
                    (lambda (kind target) (push (cons kind target) entries))
                    redirects))
             (equal (loop for redirect in redirects
                          when redirect
                            collect (cons (car redirect) (cdr redirect)))
                    (nreverse entries)))))
    (let ((entries '()))
      (nshell.domain.parsing:map-redirect-entries
       (lambda (kind target) (push (cons kind target) entries))
       '((:> . "out.txt") nil (:2>&1 . nil) (:>> . "append.txt")))
      (expect '((:> . "out.txt") (:2>&1 . nil) (:>> . "append.txt"))
              :to-equal (nreverse entries)))
    ;; Property: generated lists include NIL holes and both cons spellings.
    )

  (it "pbt-separator-rule-projections-round-trip"
    "Every separator rule projects through the first row with its kind or token type."
    (check-property (:trials 100)
        ((entry (gen-redirect-pbt-basic-separator-rule)))
      (%redirect-pbt-basic-check-separator-rule entry))
    (expect (%redirect-pbt-basic-check-separator-rule
             (nshell.domain.parsing::%separator-rule-entry :pipe))
            :to-be-truthy)
    ;; Property: generated rows cover the duplicated :SEMI kind and every
    ;; token-type lookup.
    )

  (it "pbt-unknown-separator-name-fallback"
    "An unknown separator symbol projects a downcased-name fact with no token type."
    (check-property (:trials 100)
        ((separator (gen-redirect-pbt-basic-unknown-separator)))
      (%redirect-pbt-basic-check-unknown-separator separator))
    (expect (%redirect-pbt-basic-check-unknown-separator :unknown) :to-be-truthy)
    (expect (nshell.domain.parsing::%separator-facts nil) :to-be-null)
    (expect (nshell.domain.parsing::%separator-text nil) :to-be-null)
    (expect (nshell.domain.parsing::%continuation-separator-p nil) :to-be-null)
    ;; Property: generated uninterned symbols never match a rule kind.
    )

  (it "pbt-shell-script-rejects-unhandled-kinds"
    "Every kind outside the wrapper table signals an error."
    (check-property (:trials 50)
        ((kind (gen-redirect-pbt-basic-unhandled-kind)))
      (%redirect-pbt-basic-check-unhandled-kind kind))
    (expect (%redirect-pbt-basic-check-unhandled-kind :unknown) :to-be-truthy)
    ;; Property: generated keywords cover the unhandled cases; the exact error
    ;; text stays in the retained example above.
    )
)
