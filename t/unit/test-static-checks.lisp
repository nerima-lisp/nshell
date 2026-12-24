(in-package #:nshell/test)

;; Consume #. data without evaluation so the surrounding form remains readable.
(defun static-check-skip-reader-eval (stream sub-character argument)
  (declare (ignore sub-character argument))
  (read stream t nil t)
  :static-check-reader-eval-placeholder)

(progn
  (progn
  (defparameter +static-check-layer-rules+ '((:domain :application :infrastructure :presentation)
      (:application :presentation)
      (:infrastructure :application :presentation)))
  (defparameter +static-check-layer-neutral-files+
    '("packages/core/kernel/src/package.lisp"
      "packages/feature/assistant/src/feature.lisp"
      "packages/feature/assistant/src/package.lisp"
      "packages/feature/command-line/src/feature.lisp"
      "packages/feature/command-line/src/package.lisp"
      "packages/feature/kb/src/package.lisp"
      "packages/feature/machine/src/feature.lisp"
      "packages/feature/machine/src/package.lisp"
      "src/main.lisp"
      "src/package-domain-completion.lisp"
      "src/package-domain-configuration-prompting.lisp"
      "src/package-domain-signals-input-abbreviation.lisp"
      "src/package-user.lisp"
      "src/package.lisp"
      "src/util/strings.lisp"
      "src/util/struct-macros.lisp")))
  (defparameter +static-check-definition-operators+
    '("DEFUN" "DEFMACRO"
              "DEFGENERIC"
              "DEFMETHOD"
              "DEFPARAMETER"
              "DEFVAR"
              "DEFCONSTANT"
              "DEFCLASS"
              "DEFTYPE"
              "DEFINE-CONDITION"
              "DEFSTRUCT"
              "DEFINE-VALUE-STRUCT"))
  (defparameter +static-check-test-declaration-operators+
    '("IT" "IT-EACH" "IT-FAILS" "DESCRIBE" "DESCRIBE-EACH"))
  (defun static-check-form-operator-name (form)
    (when (and (consp form) (symbolp (first form)))
      (string-upcase (symbol-name (first form)))))
  (defun static-check-project-root ()
    (uiop:pathname-directory-pathname
     (asdf:system-source-file (asdf:find-system "nshell"))))
  (defun static-check-split-path (text)
    (let ((separator (position #\/ text)))
      (if separator
          (cons (subseq text 0 separator)
                (static-check-split-path (subseq text (1+ separator))))
          (list text))))
  (defun static-check-relative-path (pathname root)
    (enough-namestring (truename pathname)
                       (uiop:ensure-directory-pathname root)))
  (defun static-check-lisp-files-under (directory)
    (labels ((walk (directory)
               (append
                (remove-if-not
                 (lambda (pathname)
                   (and (pathname-type pathname)
                        (string-equal (pathname-type pathname) "lisp")))
                 (uiop:directory-files directory))
                (mapcan #'walk (uiop:subdirectories directory)))))
      (sort
       (mapcar #'truename (walk (uiop:ensure-directory-pathname directory)))
       #'string<
       :key
       #'namestring)))
  (defun static-check-discovered-lisp-files (root)
    (mapcan
     (lambda (directory)
       (static-check-lisp-files-under (merge-pathnames directory root)))
     '("src/" "packages/" "t/")))
  (defun static-check-system-source-paths (system)
    (labels ((visit (component)
               (append
                (when
                    (and (pathname-type (asdf:component-pathname component))
                         (string-equal
                          (pathname-type (asdf:component-pathname component))
                          "lisp"))
                  (list (truename (asdf:component-pathname component))))
                (when (typep component 'asdf:module)
                  (mapcan #'visit (asdf:component-children component))))))
      (visit (asdf:find-system system))))
  (defun static-check-registered-lisp-files (root)
    (remove-duplicates
     (mapcar
      (lambda (pathname)
        (static-check-relative-path pathname root))
      (append (static-check-system-source-paths "nshell")
              (static-check-system-source-paths "nshell/test")
              (static-check-system-source-paths "nshell/test-unit")
              (static-check-system-source-paths "nshell/weave")
              (static-check-system-source-paths "nshell/spec")))
     :test
     #'string=))
  (defun static-check-unregistered-files-from-paths (discovered registered)
    (sort (set-difference discovered registered :test #'string=) #'string<))
  (defun static-check-unregistered-lisp-files (&optional
                                               (root
                                                (static-check-project-root)))
    (static-check-unregistered-files-from-paths
     (mapcar
      (lambda (pathname)
        (static-check-relative-path pathname root))
      (static-check-discovered-lisp-files root))
     (static-check-registered-lisp-files root)))
  (defun static-check-read-forms (pathname &key (allow-unknown-package nil))
    (with-open-file (stream pathname :direction :input :external-format :utf-8)
      (let ((*read-eval* nil)
            (*readtable* (copy-readtable nil))
            (*package* (find-package "CL-USER"))
            (forms nil))
        (set-dispatch-macro-character #\# #\. #'static-check-skip-reader-eval)
        (loop for form = (read stream nil :eof)
              until (eq form :eof)
              do (progn
                   (when
                       (string= (or (static-check-form-operator-name form) "")
                                "IN-PACKAGE")
                     (let* ((designator (second form))
                            (name
                             (if (symbolp designator)
                                 (symbol-name designator)
                                 designator))
                            (package (and (stringp name) (find-package name))))
                       ;; The nested-test scan compares operator names; unknown packages use CL-USER.
                       (cond
                         (package (setf *package* package))
                         (allow-unknown-package
                          (setf *package* (find-package "CL-USER")))
                         (t
                          (error "Unknown package ~s while reading ~a."
                                 name
                                 pathname)))))
                   (push form forms)))
        (nreverse forms))))
  (defun static-check-top-level-forms-named (form operator-name)
    (let ((operator (static-check-form-operator-name form)))
      (cond
        ((member operator '("QUOTE" "FUNCTION") :test #'string=) nil)
        ((string= (or operator "") operator-name) (list form))
        ((string= (or operator "") "EVAL-WHEN")
         (mapcan
          (lambda (child)
            (static-check-top-level-forms-named child operator-name))
          (cddr form)))
        ((string= (or operator "") "PROGN")
         (mapcan
          (lambda (child)
            (static-check-top-level-forms-named child operator-name))
          (cdr form)))
        (t nil))))
  (defun static-check-definition-name-key (name)
    (with-standard-io-syntax
      (let ((*package* (find-package "KEYWORD")))
        (prin1-to-string name))))
  (defun static-check-duplicate-definitions (sources)
    "SOURCES lists (PATH . FORMS). Return (NAME PATH...) for each function or
macro name that more than one top-level DEFUN or DEFMACRO defines."
    (let ((sites (make-hash-table :test #'equal)))
      (loop for (path . forms) in sources
            do (dolist (form forms)
                 (dolist (operator '("DEFUN" "DEFMACRO"))
                   (dolist (definition
                            (static-check-top-level-forms-named form operator))
                     (push path
                           (gethash (static-check-definition-name-key
                                     (second definition))
                                    sites))))))
      (sort (loop for name being the hash-keys of sites using (hash-value paths)
                  when (rest paths)
                    collect (cons name (reverse paths)))
            #'string<
            :key #'first)))
  (defun static-check-repository-duplicate-definitions
      (&optional (root (static-check-project-root)))
    (static-check-duplicate-definitions
     (loop for directory in '("src/" "packages/")
           append (mapcar
                   (lambda (pathname)
                     (cons (static-check-relative-path pathname root)
                           (static-check-read-forms pathname)))
                   (static-check-lisp-files-under
                    (merge-pathnames directory root))))))
  (defun static-check-layer-from-package-name (package-name)
    (when package-name
      (let ((name (string-upcase package-name)))
        (loop for layer in '(:domain :application :infrastructure :presentation)
              for prefix = (concatenate 'string
                                        "NSHELL."
                                        (string-upcase (symbol-name layer)))
              when (and (<= (length prefix) (length name))
                        (string= prefix name :end2 (length prefix))
                        (or (= (length prefix) (length name))
                            (char= #\. (char name (length prefix)))))
                return layer))))
  (progn
  (defun static-check-layer-from-path (pathname root) (let* ((relative (static-check-relative-path pathname root))
           (segments (static-check-split-path relative))
           (file-name (string-downcase (pathname-name pathname))))
      (or
       (loop for layer in '(:domain :application :infrastructure :presentation)
             for segment = (string-downcase (symbol-name layer))
             when (or
                   (string= file-name (concatenate 'string "package-" segment))
                   (member segment segments :test #'string=))
               return layer)
       nil)))
  (defun static-check-file-classification (pathname root)
    (or (static-check-layer-from-path pathname root)
        (and (member (static-check-relative-path pathname root)
                     +static-check-layer-neutral-files+ :test #'equal)
             :layer-neutral))))
  (defun static-check-layer-forbidden-p (source target)
    (member target (cdr (assoc source +static-check-layer-rules+)) :test #'eq))
  (defun static-check-symbol-layer (symbol definitions)
    (let* ((package (symbol-package symbol))
           (package-name (and package (package-name package)))
           (package-layer (static-check-layer-from-package-name package-name)))
      (or package-layer
          (when
              (and package-name
                   (>= (length package-name) (length "NSHELL.FEATURE."))
                   (string= "NSHELL.FEATURE."
                            package-name
                            :end2
                            (length "NSHELL.FEATURE.")))
            (let ((layers
                   (gethash (list package-name (symbol-name symbol))
                            definitions)))
              (when (= (length layers) 1)
                (first layers)))))))
  (defun static-check-feature-definition-map (files root)
    (labels ((register-name (package name layer definitions)
               (let ((package-name (and package (package-name package))))
                 (when
                     (and package-name
                          (stringp name)
                          (>= (length package-name) (length "NSHELL.FEATURE."))
                          (string= "NSHELL.FEATURE."
                                   package-name
                                   :end2
                                   (length "NSHELL.FEATURE.")))
                   (pushnew layer
                            (gethash (list package-name name) definitions)
                            :test
                            #'eq))))
             (register-symbol (symbol layer definitions)
               (when (symbolp symbol)
                 (register-name (symbol-package symbol)
                                (symbol-name symbol)
                                layer
                                definitions)))
             (structure-option (options name)
               (find-if
                (lambda (option)
                  (and (consp option) (eq (first option) name)))
                options))
             (structure-slot-name (slot)
               (if (consp slot)
                   (first slot)
                   slot))
             (defstruct-generated-names (form)
               (let* ((name-spec (second form))
                      (name
                       (if (consp name-spec)
                           (first name-spec)
                           name-spec))
                      (options
                       (if (consp name-spec)
                           (rest name-spec)
                           nil))
                      (body (cddr form))
                      (slots
                       (if (stringp (first body))
                           (rest body)
                           body))
                      (conc-name-option (structure-option options :conc-name))
                      (conc-name
                       (if conc-name-option
                           (let ((value (second conc-name-option)))
                             (cond
                               ((null value) "")
                               ((symbolp value) (symbol-name value))
                               (t value)))
                           (format nil "~a-" (symbol-name name))))
                      (constructor-options
                       (remove-if-not
                        (lambda (option)
                          (and (consp option) (eq (first option) :constructor)))
                        options))
                      (predicate-option (structure-option options :predicate))
                      (copier-option (structure-option options :copier)))
                 (append (list (symbol-name name))
                         (mapcar
                          (lambda (slot)
                            (concatenate 'string
                                         conc-name
                                         (symbol-name (structure-slot-name slot))))
                          (remove-if-not
                           (lambda (slot)
                             (symbolp (structure-slot-name slot)))
                           slots))
                         (if constructor-options
                             (loop for option in constructor-options
                                   when (symbolp (second option))
                                     collect (symbol-name (second option)))
                             (list (format nil "MAKE-~a" (symbol-name name))))
                         (if predicate-option
                             (if (symbolp (second predicate-option))
                                 (list (symbol-name (second predicate-option)))
                                 nil)
                             (list (format nil "~a-P" (symbol-name name))))
                         (if copier-option
                             (if (symbolp (second copier-option))
                                 (list (symbol-name (second copier-option)))
                                 nil)
                             (list (format nil "COPY-~a" (symbol-name name)))))))
             (register-definition-forms (form layer definitions)
               (dolist (operator +static-check-definition-operators+)
                 (dolist
                     (definition
                      (static-check-top-level-forms-named form operator))
                   (let* ((name-spec (second definition))
                          (name
                           (if (consp name-spec)
                               (first name-spec)
                               name-spec))
                          (package (and (symbolp name) (symbol-package name))))
                     (register-symbol name layer definitions)
                     (when (and package (string= operator "DEFSTRUCT"))
                       (dolist
                           (generated-name (defstruct-generated-names definition))
                         (register-name package generated-name layer definitions)))
                     (when
                         (and package
                              (string= operator "DEFINE-VALUE-STRUCT")
                              (>= (length (package-name package))
                                  (length "NSHELL.FEATURE."))
                              (string= "NSHELL.FEATURE."
                                       (package-name package)
                                       :end2
                                       (length "NSHELL.FEATURE.")))
                       (let ((*package* package))
                         (register-definition-forms (macroexpand-1 definition)
                                                    layer
                                                    definitions))))))))
      (let ((definitions (make-hash-table :test #'equal)))
        (dolist (pathname files definitions)
          (let ((layer (static-check-layer-from-path pathname root)))
            (when layer
              (dolist (form (static-check-read-forms pathname))
                (register-definition-forms form layer definitions))))))))
  (defun static-check-layer-reference-keys-in-form (form source-layer definitions)
    (labels ((walk-list (tail)
               (if (consp tail)
                   (append (walk (car tail)) (walk-list (cdr tail)))
                   (walk tail)))
             (walk (node)
               (cond
                 ((symbolp node)
                  (let ((target-layer
                         (static-check-symbol-layer node definitions)))
                    (when
                        (and target-layer
                             (static-check-layer-forbidden-p source-layer
                                                             target-layer))
                      (list (list target-layer (symbol-name node))))))
                 ((consp node)
                  (unless
                      (member (static-check-form-operator-name node)
                              '("QUOTE" "DEFPACKAGE")
                              :test
                              #'string=)
                    (walk-list node)))
                 (t nil))))
      (walk form)))
  (defun static-check-package-designator-name (designator)
    (string-upcase
     (if (symbolp designator)
         (symbol-name designator)
         designator)))
  (defun static-check-package-layer-edges (form source-layer)
    (let* ((package-name (static-check-package-designator-name (second form)))
           (caller-layer
            (or (static-check-layer-from-package-name package-name)
                source-layer))
           (edges nil))
      (when caller-layer
        (dolist (option (cddr form))
          (let* ((option-name (static-check-form-operator-name option))
                 (packages
                  (cond
                    ((member option-name '("USE") :test #'string=) (cdr option))
                    ((member option-name
                             '("IMPORT-FROM" "SHADOWING-IMPORT-FROM")
                             :test
                             #'string=) (list (second option))))))
            (dolist (designator packages)
              (let* ((target-name
                      (static-check-package-designator-name designator))
                     (target-layer
                      (static-check-layer-from-package-name target-name)))
                (when
                    (and target-layer
                         (static-check-layer-forbidden-p caller-layer
                                                         target-layer))
                  (push
                   (list target-layer
                         (concatenate 'string "PACKAGE:" target-name))
                   edges))))))
        edges)))
  (defun static-check-record-layer-edge (table path source target symbol-name)
    (incf (gethash (list path source target symbol-name) table 0)))
  (defun static-check-layer-violations (&optional
                                        (root (static-check-project-root)))
    (let* ((files (static-check-lisp-files-under (merge-pathnames "src/" root)))
           (files
            (append files
                    (static-check-lisp-files-under
                     (merge-pathnames "packages/" root))))
           (definitions (static-check-feature-definition-map files root))
           (counts (make-hash-table :test #'equal)))
      (dolist (pathname files)
        (let ((source-layer (static-check-layer-from-path pathname root))
              (relative (static-check-relative-path pathname root)))
          (when source-layer
            (dolist (form (static-check-read-forms pathname))
              (dolist
                  (package-form
                   (static-check-top-level-forms-named form "DEFPACKAGE"))
                (dolist
                    (edge
                     (static-check-package-layer-edges package-form
                                                       source-layer))
                  (static-check-record-layer-edge counts
                                                  relative
                                                  source-layer
                                                  (first edge)
                                                  (second edge))))
              (dolist
                  (edge
                   (static-check-layer-reference-keys-in-form form
                                                              source-layer
                                                              definitions))
                (static-check-record-layer-edge counts
                                                relative
                                                source-layer
                                                (first edge)
                                                (second edge)))))))
      (sort
       (loop for key being the hash-keys of counts using (hash-value count)
             collect (append key (list count)))
       #'string<
       :key
       #'prin1-to-string)))
  (progn
    (defun static-check-allowlist-entries (key)
      (getf +static-check-allowlist+ key))
    (defun static-check-expected-unregistered-lisp-files ()
      (sort
       (loop for entry in (static-check-allowlist-entries
                           :unregistered-lisp-files)
             for required-feature = (getf (cddr entry) :unless-feature)
             unless (and required-feature (member required-feature *features*))
               collect (first entry))
       #'string<)))
  (defun static-check-allowlist-reasons-present-p ()
    (and
     (every
      (lambda (entry)
        (and (or (= (length entry) 2) (= (length entry) 4))
             (stringp (first entry))
             (stringp (second entry))
             (plusp (length (second entry)))
             (or (= (length entry) 2)
                 (and (eq (third entry) :unless-feature)
                      (keywordp (fourth entry))))))
      (static-check-allowlist-entries :unregistered-lisp-files))
     (every
      (lambda (entry)
        (and (= (length entry) 6)
             (stringp (first entry))
             (keywordp (second entry))
             (keywordp (third entry))
             (stringp (fourth entry))
             (integerp (fifth entry))
             (plusp (fifth entry))
             (stringp (sixth entry))
             (plusp (length (sixth entry)))))
      (static-check-allowlist-entries :layer-violations))
     (every
      (lambda (entry)
        (and (= (length entry) 2)
             (stringp (first entry))
             (stringp (second entry))
             (plusp (length (second entry)))))
      (static-check-allowlist-entries :builtin-document-omissions))
     (every
      (lambda (entry)
        (and (= (length entry) 4)
             (stringp (first entry))
             (stringp (second entry))
             (stringp (third entry))
             (stringp (fourth entry))
             (plusp (length (fourth entry)))))
      (static-check-allowlist-entries :nested-test-declarations))))
  (defun static-check-builtin-source-names (&optional
                                            (root (static-check-project-root)))
    (let* ((pathname
            (merge-pathnames "data/application/builtin-spec-data.lisp" root))
           (definition
            (find-if
             (lambda (form)
               (and
                (string= (or (static-check-form-operator-name form) "")
                         "DEFPARAMETER")
                (symbolp (second form))
                (string= (symbol-name (second form)) "+BUILTIN-REGISTRY-SPECS+")))
             (static-check-read-forms pathname)))
           (value (third definition)))
      (unless
          (and definition
               (consp value)
               (string= (or (static-check-form-operator-name value) "") "QUOTE"))
        (error "Could not read +builtin-registry-specs+ from ~a." pathname))
      (let ((names (mapcar #'first (second value))))
        (unless (every #'stringp names)
          (error "Builtin registry entries must begin with strings."))
        (when
            (/= (length names)
                (length (remove-duplicates names :test #'string=)))
          (error "Builtin registry contains duplicate names."))
        names)))
  (defun static-check-builtin-document-names (&optional
                                              (root (static-check-project-root)))
    (let* ((pathname (merge-pathnames "docs/src/reference/builtins.org" root))
           (text (uiop:read-file-string pathname))
           (start (search "=agent=" text))
           (end
            (and start (search "* Notes on a few of them" text :start2 start))))
      (unless (and start end)
        (error "Could not locate the builtin inventory in ~a." pathname))
      (loop with cursor = start
            for opening = (position #\= text :start cursor)
            while (and opening (< opening end))
            for closing = (position #\= text :start (1+ opening))
            while (and closing (< closing end))
            collect (subseq text (1+ opening) closing)
            do (setf cursor (1+ closing)))))
  (defun static-check-sort-strings (strings)
    (sort (copy-list strings) #'string<))
  (defun static-check-builtin-document-diff (source-names document-names)
    (list :missing-from-documentation
          (static-check-sort-strings
           (set-difference source-names document-names :test #'string=))
          :unknown-in-documentation
          (static-check-sort-strings
           (set-difference document-names source-names :test #'string=))))
  (defun static-check-suite-source-p (pathname root)
    (let ((segments
           (static-check-split-path (static-check-relative-path pathname root))))
      (and (string= (first segments) "t")
           (not
            (member (second segments)
                    '("support" "scripts" "package.lisp" "helpers-runner.lisp")
                    :test
                    #'string=)))))
  (defun static-check-nested-test-sites-in-form (form pathname)
    (labels ((walk-list (tail inside-test-p)
               (if (consp tail)
                   (append (walk (car tail) inside-test-p)
                           (walk-list (cdr tail) inside-test-p))
                   (walk tail inside-test-p)))
             (walk (node inside-test-p)
               (when (consp node)
                 (let* ((operator (static-check-form-operator-name node))
                        (declaration-p
                         (member operator
                                 +static-check-test-declaration-operators+
                                 :test
                                 #'string=))
                        (test-p
                         (member operator
                                 '("IT" "IT-EACH" "IT-FAILS")
                                 :test
                                 #'string=)))
                   (unless (string= (or operator "") "QUOTE")
                     (append
                      (when (and inside-test-p declaration-p)
                        (list
                         (list pathname operator
                               (if (stringp (second node))
                                   (second node)
                                   (prin1-to-string (second node))))))
                      (walk-list (cdr node) (or inside-test-p test-p))))))))
      (walk form nil)))
  (defun static-check-nested-test-sites (&optional
                                         (root (static-check-project-root)))
    (let ((files
           (remove-if-not
            (lambda (pathname)
              (static-check-suite-source-p pathname root))
            (static-check-lisp-files-under (merge-pathnames "t/" root)))))
      (labels ((read-leading-package-definition (pathname)
                 (with-open-file (stream pathname :direction :input :external-format :utf-8)
                   (let ((*read-eval* nil)
                         (*readtable* (copy-readtable nil))
                         (*package* (find-package "CL-USER")))
                     (set-dispatch-macro-character #\# #\. (function static-check-skip-reader-eval))
                     (let ((form (read stream nil :eof)))
                       (when (string= (or (static-check-form-operator-name form) "")
                                      "DEFPACKAGE")
                         form)))))
               (package-dependencies-available-p (form)
                 (loop for option in (cddr form)
                       always
                       (case (first option)
                         (:use
                          (every (function find-package) (rest option)))
                         ((:import-from :shadowing-import-from)
                          (find-package (second option)))
                         (:local-nicknames
                          (every (lambda (entry)
                                   (find-package (second entry)))
                                 (rest option)))
                         (otherwise t)))))
        (dolist (pathname files)
          (let ((form (read-leading-package-definition pathname)))
            (when (and form
                       (not (find-package (second form)))
                       (package-dependencies-available-p form))
              ;; A package declaration is enough for reading external prefixes; loading the file would run test code.
              (eval form))))
        (sort
         (loop for pathname in files
               for relative = (static-check-relative-path pathname root)
               append (mapcan
                       (lambda (form)
                         (static-check-nested-test-sites-in-form form relative))
                       (static-check-read-forms pathname :allow-unknown-package t)))
         (function string<)
         :key
         (function prin1-to-string)))))
  (defun static-check-reasoned-layer-allowlist-keys ()
    (sort
     (mapcar
      (lambda (entry)
        (subseq entry 0 5))
      (static-check-allowlist-entries :layer-violations))
     #'string<
     :key
     #'prin1-to-string)))

;; SBCL up to 2.6.9 on x86-64 compares only the low byte of the last few
;; characters in POSITION and FIND with a true :FROM-END.
(defun static-check-literal-function-name (designator)
  (and (consp designator)
       (member (first designator) '(function quote))
       (symbolp (second designator))
       (second designator)))

(defun static-check-truncating-search-p (form)
  "True when FORM is a POSITION or FIND call that may take SBCL's truncating
from-end path. A sequence written as (THE LIST x) or
(THE (VECTOR (UNSIGNED-BYTE 8)) x) is exempt."
  (and (consp form)
       (member (first form) '(position find))
       (consp (rest form))
       (consp (cddr form))
       (let ((sequence (third form))
             (options (cdddr form)))
         ;; A slot or lambda list may be headed by POSITION or FIND too.
         (and (listp options)
              (null (cdr (last options)))
              (evenp (length options))
              (getf options :from-end)
              (not (and (consp sequence)
                        (eq (first sequence) 'the)
                        (member (second sequence)
                                '(list (vector (unsigned-byte 8)))
                                :test #'equal)))
              (let ((key (getf options :key))
                    (test (getf options :test)))
                (and (or (null key)
                         (eq (static-check-literal-function-name key) 'identity)
                         (symbolp key))
                     (not (getf options :test-not))
                     (or (symbolp test)
                         (member (static-check-literal-function-name test)
                                 '(eq eql equal char=)))))))))

(defun static-check-truncating-searches-in-form (form)
  (cond
    ((sb-int:comma-p form)
     (static-check-truncating-searches-in-form (sb-int:comma-expr form)))
    ((consp form)
     (append (when (static-check-truncating-search-p form)
               (list form))
             (loop for tail = form then (cdr tail)
                   while (consp tail)
                   append (static-check-truncating-searches-in-form (car tail)))))
    (t nil)))

(defun static-check-truncating-searches (&optional (root (static-check-project-root)))
  (loop for pathname in (append
                         (static-check-lisp-files-under (merge-pathnames "src/" root))
                         (static-check-lisp-files-under (merge-pathnames "packages/" root)))
        append (loop for form in (static-check-read-forms pathname)
                     append (loop for site in (static-check-truncating-searches-in-form form)
                                  collect (list (static-check-relative-path pathname root)
                                                (let ((*package* (find-package "CL-USER")))
                                                  (write-to-string site :pretty nil)))))))

(describe "static repository checks"
          (it "finds unregistered and unclassified Lisp files"
  (let ((expected (static-check-expected-unregistered-lisp-files)))
                (expect (static-check-allowlist-reasons-present-p) :to-equal t)
                (expect (static-check-unregistered-lisp-files) :to-equal expected)
                (expect
                 (static-check-unregistered-files-from-paths
                  '("src/registered.lisp" "t/unregistered-fixture.lisp")
                  '("src/registered.lisp"))
                 :to-equal
                 '("t/unregistered-fixture.lisp")))
  (let* ((root (static-check-project-root))
         (files (append (static-check-lisp-files-under (merge-pathnames "src/" root))
                        (static-check-lisp-files-under (merge-pathnames "packages/" root))))
         (neutral (sort (copy-list +static-check-layer-neutral-files+) #'string<))
         (unlayered (sort (loop for path in files
                                unless (static-check-layer-from-path path root)
                                  collect (static-check-relative-path path root))
                          #'string<)))
    (progn
      (expect unlayered :to-equal neutral)
      (expect (loop for path in files
                    unless (static-check-file-classification path root)
                      collect (static-check-relative-path path root))
              :to-equal nil))
    (expect (length (remove-duplicates neutral :test #'equal)) :to-equal (length neutral))))
          (it "enforces layer dependencies and accounts for known references"
              (let* ((expected (static-check-reasoned-layer-allowlist-keys))
                     (actual (static-check-layer-violations))
                     (root (static-check-project-root))
                     (feature-files
                       (static-check-lisp-files-under
                        (merge-pathnames "packages/feature/" root)))
                     (definitions (static-check-feature-definition-map feature-files root))
                     (presentation
                       (find-symbol "HIGHLIGHT-LINE"
                                    (find-package "NSHELL.PRESENTATION")))
                     (assistant-setting
                       (find-symbol "ASSISTANT-SETTING-VALUE"
                                    (find-package "NSHELL.FEATURE.ASSISTANT")))
                     (assistant-context-command
                       (find-symbol "ASSISTANT-CONTEXT-COMMAND"
                                    (find-package "NSHELL.FEATURE.ASSISTANT")))
                     (terminal-api
                       (find-symbol "ANSI-RESET-STYLE"
                                    (find-package "NSHELL.INFRASTRUCTURE.TERMINAL"))))
                (expect (static-check-allowlist-reasons-present-p) :to-equal t)
                (expect actual :to-equal expected)
                (expect
                 (gethash '("NSHELL.FEATURE.ASSISTANT" "ASSISTANT-SETTING-VALUE")
                          definitions)
                 :to-equal
                 '(:application))
                (expect
                 (gethash '("NSHELL.FEATURE.ASSISTANT" "ASSISTANT-CONTEXT-COMMAND")
                          definitions)
                 :to-equal
                 '(:domain))
                (expect
                 (static-check-layer-reference-keys-in-form
                  (list presentation)
                  :application
                  definitions)
                 :to-equal
                 '((:presentation "HIGHLIGHT-LINE")))
                (expect
                 (static-check-layer-reference-keys-in-form
                  (list assistant-setting)
                  :infrastructure
                  definitions)
                 :to-equal
                 '((:application "ASSISTANT-SETTING-VALUE")))
                (expect
                 (static-check-layer-reference-keys-in-form
                  (list assistant-context-command)
                  :infrastructure
                  definitions)
                 :to-equal
                 nil)
                (expect
                 (static-check-symbol-layer assistant-context-command definitions)
                 :to-equal
                 :domain)
                (expect
                 (static-check-layer-reference-keys-in-form
                  (list presentation)
                  :presentation
                  definitions)
                 :to-equal
                 nil)
                (expect (static-check-symbol-layer terminal-api definitions)
                        :to-equal
                        :infrastructure)
                (expect
                 (static-check-layer-reference-keys-in-form
                  (list terminal-api)
                  :presentation
                  definitions)
                 :to-equal
                 nil)
                (expect
                 (static-check-package-layer-edges
                  '(defpackage #:nshell.application.fixture
                    (:import-from #:nshell.presentation #:highlight-line))
                  :application)
                 :to-equal
                 '((:presentation "PACKAGE:NSHELL.PRESENTATION")))))
          (it "defines each function and macro once per package"
              (expect (static-check-repository-duplicate-definitions)
                      :to-equal nil)
              (expect
               (static-check-duplicate-definitions
                '(("first.lisp"
                   (defun static-check-fixture-twice () 1)
                   (defun static-check-fixture-once () 1)
                   (defun cl-user::static-check-fixture-once () 1))
                  ("second.lisp"
                   (progn
                     (progn (defun static-check-fixture-twice () 2))
                     (defmacro static-check-fixture-mixed () 1)))
                  ("third.lisp"
                   (eval-when (:load-toplevel)
                     (defun static-check-fixture-mixed () 1)))))
               :to-equal
               '(("NSHELL/TEST::STATIC-CHECK-FIXTURE-MIXED"
                  "second.lisp" "third.lisp")
                 ("NSHELL/TEST::STATIC-CHECK-FIXTURE-TWICE"
                  "first.lisp" "second.lisp"))))
          (it "rejects from-end searches that SBCL may truncate on x86-64"
              (expect (static-check-truncating-searches) :to-equal nil)
              (expect
               (static-check-truncating-searches-in-form
                '(list (position #\/ path :from-end t)
                  (find #\] pattern :test #'char= :from-end from-end)))
               :to-equal
               '((position #\/ path :from-end t)
                 (find #\] pattern :test #'char= :from-end from-end)))
              (expect
               (static-check-truncating-searches-in-form
                '(list (position #\/ path)
                  (position #\/ path :from-end nil)
                  (position-if #'blank-p line :from-end t)
                  (find cursor parentheses :test #'> :from-end t)
                  (find name rows :key #'first :from-end t)
                  (position :subshell (the list captures) :from-end t)
                  (position 10 (the (vector (unsigned-byte 8)) octets) :from-end t)))
               :to-equal nil))
          (it "matches the builtin registry to the documented inventory"
              (let* ((source (static-check-builtin-source-names))
                     (documented (static-check-builtin-document-names))
                     (diff (static-check-builtin-document-diff source documented))
                     (omissions
                      (mapcar #'first
                              (static-check-allowlist-entries :builtin-document-omissions))))
                (expect (static-check-allowlist-reasons-present-p) :to-equal t)
                (expect
                 (= (length source) (length (remove-duplicates source :test #'string=)))
                 :to-be-truthy)
                (expect
                 (= (length documented)
                    (length (remove-duplicates documented :test #'string=)))
                 :to-be-truthy)
                (expect (getf diff :missing-from-documentation) :to-equal omissions)
                (expect (getf diff :unknown-in-documentation) :to-equal nil)
                (expect
                 (static-check-builtin-document-diff '("echo" "new-command") '("echo"))
                 :to-equal
                 '(:missing-from-documentation ("new-command")
                                               :unknown-in-documentation
                                               nil))))
          (it "matches documented platforms to the flake"
              (let ((flake (uiop:read-file-string (merge-pathnames "flake.nix" (static-check-project-root))))
                    (doc (uiop:read-file-string (merge-pathnames "docs/src/getting-started.org" (static-check-project-root)))))
                (dolist (text '("systems = [" "\"x86_64-linux\"" "\"aarch64-darwin\"" "\"aarch64-linux\""))
                  (expect (search text flake) :to-be-truthy))
                (dolist (text '("Apple Silicon macOS (=aarch64-darwin=)" "x86-64 Linux (=x86_64-linux=)"
                                "ARM64 Linux (=aarch64-linux=)" "It does not declare an Intel macOS target."))
                  (expect (search text doc) :to-be-truthy))))
          (it "documents registration as a login shell"
              (let ((doc (uiop:read-file-string (merge-pathnames "docs/src/getting-started.org" (static-check-project-root)))))
                (dolist (text '("nshell_path=\"$(command -v nshell)\""
                                "grep -Fxq \"$nshell_path\" /etc/shells"
                                "sudo tee -a /etc/shells"
                                "grep -Fx \"$nshell_path\" /etc/shells"
                                "chsh -s \"$nshell_path\""))
                  (expect (search text doc) :to-be-truthy))))
          (it "rejects unallowlisted test declarations in test bodies"
              (let* ((expected
                       (sort
                        (mapcar
                         (lambda (entry) (subseq entry 0 3))
                         (static-check-allowlist-entries
                          :nested-test-declarations))
                        #'string<
                        :key
                        #'prin1-to-string))
                     (actual
                       (sort
                        (copy-list (static-check-nested-test-sites))
                        #'string<
                        :key
                        #'prin1-to-string)))
                (expect (static-check-allowlist-reasons-present-p) :to-equal t)
                (expect actual :to-equal expected)
                (expect
                 (static-check-nested-test-sites-in-form
                  '(describe "root"
                             (it "outer suite" (describe "nested" (it "inner" nil)))
                             (it "outer test" (it "nested test" nil)))
                  "fixture.lisp")
                 :to-equal
                 '(("fixture.lisp" "DESCRIBE" "nested")
                   ("fixture.lisp" "IT" "inner")
                   ("fixture.lisp" "IT" "nested test"))))))
