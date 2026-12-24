;;; REPL parse diagnostics
(in-package #:nshell.presentation)

(defun format-parse-diagnostic (diagnostic)
  (format nil "~a at column ~d"
          (nshell.domain.parsing:parse-diagnostic-message diagnostic)
          (1+ (nshell.domain.parsing:parse-diagnostic-start diagnostic))))

(defun format-parse-diagnostic-lines (result)
  (mapcar (lambda (diagnostic)
            (format nil "nshell: syntax error: ~a"
                    (format-parse-diagnostic diagnostic)))
          (nshell.domain.parsing:parse-errors result)))

(defun report-parse-diagnostics (result &optional (stream *error-output*))
  (dolist (line (format-parse-diagnostic-lines result))
    (format stream "~a~%" line)))

(defun short-missing-command-line (diagnostic)
  (let* ((message (nshell.domain.diagnostics:error-diagnostic-message diagnostic))
         (suffix ": command not found")
         (name (subseq message 0 (- (length message) (length suffix)))))
    (format nil "nshell: Unknown command: ~a"
            (map 'string
                 (lambda (char)
                   (let ((code (char-code char)))
                     (cond ((< code 32) (code-char (+ #x2400 code)))
                           ((= code 127) (code-char #x2421))
                           ((<= 128 code 159) (code-char #xfffd))
                           (t char))))
                 name))))
(defun format-error-diagnostic-lines (diagnostic source width &key (offer-apply-p t))
  (labels ((visible (text)
             (map (quote string)
                  (lambda (char)
                    (let ((code (char-code char)))
                      (cond ((< code 32) (code-char (+ #x2400 code)))
                            ((= code 127) (code-char #x2421))
                            ((<= 128 code 159) (code-char #xfffd))
                            (t char)))) text))
           (wrap (text) (%ai-panel-wrap-line (visible text) (max 1 width))))
    (let* ((message (nshell.domain.diagnostics:error-diagnostic-message diagnostic))
           (code (nshell.domain.diagnostics:error-diagnostic-code diagnostic))
           (span (nshell.domain.diagnostics:error-diagnostic-span diagnostic))
           (lines
             (let ((hint-start (and message (search "; use " message))))
               (if (and hint-start
                        (> (nshell.infrastructure.terminal:string-display-width
                            (visible (format nil "✗ ~a  ~a" message code)))
                           (max 1 width)))
                   (append (wrap (format nil "✗ ~a;" (subseq message 0 hint-start)))
                           (wrap (format nil "  ~a" (subseq message (+ hint-start 2))))
                           (wrap code))
                   (if (and message (> (nshell.infrastructure.terminal:string-display-width (visible (format nil "✗ ~a  ~a" message code))) (max 1 width))) (append (wrap (format nil "✗ ~a" message)) (wrap code)) (wrap (if message (format nil "✗ ~a  ~a" message code) (format nil "✗ ~a" code))))))))
      (when (and span (<= 0 (first span) (length source)))
        (let* ((start (first span))
               (end (min (length source) (+ start (second span))))
               (line-start (1+ (or (position-if (lambda (character) (char= character #\Newline))
                                                source :end start :from-end t) -1)))
               (line-end (or (position #\Newline source :start start) (length source)))
               (prefix (visible (subseq source line-start start)))
               (marked (visible (subseq source start (min end line-end))))
               (line (visible (subseq source line-start line-end)))
               (mark-start (nshell.infrastructure.terminal:string-display-width prefix))
               (mark-end (+ mark-start (max 1 (nshell.infrastructure.terminal:string-display-width marked))))
               (offset 0))
          (dolist (row (%ai-panel-wrap-line line (max 1 (- width 2))))
            (let* ((row-width (nshell.infrastructure.terminal:string-display-width row))
                   (left (max 0 (- mark-start offset)))
                   (right (min row-width (- mark-end offset))))
              (setf lines (nconc lines (list (concatenate (quote string) "  " row))))
              (when (or (> right left) (and (= start line-end) (= mark-start (+ offset row-width)))) (setf lines (nconc lines (list (concatenate (quote string) "  " (make-string left :initial-element #\Space) (make-string (max 1 (- right left)) :initial-element #\^))))))
              (incf offset row-width)))))
      (let ((example (nshell.domain.diagnostics:error-diagnostic-example diagnostic)))
        (when example (setf lines (nconc lines (wrap (format nil "  例: ~a" example))))))
      (dolist (fix (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))
        (setf lines (nconc lines (wrap (format nil "  did you mean ~a~a" (nshell.domain.diagnostics:diagnostic-fix-input fix) (if (and offer-apply-p (= (length (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic)) 1)) "  ·  Alt-Enter で置き換え" ""))))))
      lines)))
(defun condition-error-diagnostic (condition source)
  (multiple-value-bind (path span cause source-map)
      (typecase condition
        (nshell.domain.parsing:sexp-reader-error
         (values (nshell.domain.parsing:sexp-reader-error-source-path condition)
                 (nshell.domain.parsing:sexp-reader-error-source-span condition)
                 (nshell.domain.parsing:sexp-reader-error-cause condition)
                 (nshell.domain.parsing:sexp-reader-error-source-map condition)))
        (nshell.application:sexp-evaluation-syntax-error
         (values (nshell.application:sexp-evaluation-syntax-error-source-path condition)
                 (nshell.application:sexp-evaluation-syntax-error-source-span condition)
                 (nshell.application:sexp-evaluation-syntax-error-cause condition) nil))
        (nshell.application:lisp-evaluation-error
         (values (nshell.application:lisp-evaluation-error-source-path condition)
                 (nshell.application:lisp-evaluation-error-source-span condition)
                 (nshell.application:lisp-evaluation-error-cause condition) nil))
        (nshell.application:command-macro-expansion-error
         (values (nshell.application:command-macro-expansion-error-source-path condition)
                 (nshell.application:command-macro-expansion-error-source-span condition)
                 (nshell.application:command-macro-expansion-error-cause condition) nil)))
    (declare (ignore path))
    (let* ((mapped (nshell.domain.parsing:source-map-span source-map span))
           (start (first mapped))
           (end (second mapped))
           (valid (and (integerp start) (integerp end) (<= 0 start end (length source)))))
      (nshell.domain.diagnostics:make-error-diagnostic :code (if (diagnostic-where-example condition source) "E_PARSE" (if (typep condition (quote nshell.domain.error-codes:nshell-error-code-mixin)) (nshell.domain.error-codes:condition-error-code condition) "E_PARSE")) :message (when cause (let* ((message (if (typep cause (quote simple-condition)) (apply (function format) nil (simple-condition-format-control cause) (simple-condition-format-arguments cause)) (princ-to-string cause))) (code (and (typep condition (quote nshell.domain.error-codes:nshell-error-code-mixin)) (nshell.domain.error-codes:condition-error-code condition))) (prefix (and code (concatenate (quote string) code ": ")))) (if (and prefix (<= (length prefix) (length message)) (string= prefix message :end2 (length prefix))) (subseq message (length prefix)) message))) :span (when valid (list start (- end start))) :example (diagnostic-where-example condition source) :fixes (condition-diagnostic-fixes condition source)))))
(defun condition-diagnostic-fixes (condition source) (cond ((and (typep condition (quote nshell.domain.parsing:mid-word-bar-error)) (null (nshell.domain.parsing:sexp-reader-error-source-path condition))) (let* ((map (nshell.domain.parsing:sexp-reader-error-source-map condition)) (word (nshell.domain.parsing:source-map-span map (nshell.domain.parsing:mid-word-bar-error-word-span condition))) (start (first word)) (end (second word))) (when (and (integerp start) (integerp end) (<= 0 start end (length source))) (list (nshell.domain.diagnostics:make-diagnostic-fix :input (concatenate (quote string) (subseq source 0 start) (nshell.domain.parsing:mid-word-bar-error-rewrite condition) (subseq source end)) :why "quote the word"))))) ((and (typep condition (quote nshell.application:command-argument-source-error)) (null (nshell.application:sexp-evaluation-syntax-error-source-path condition)) (nshell.application:command-argument-source-error-rewrite condition)) (let* ((span (nshell.application:sexp-evaluation-syntax-error-source-span condition)) (start (first span)) (end (second span))) (when (and (integerp start) (integerp end) (< 0 start end) (<= end (length source))) (list (nshell.domain.diagnostics:make-diagnostic-fix :input (concatenate (quote string) (subseq source 0 start) "@" (subseq source start)) :why "splice the list into separate arguments")))))))
(defun diagnostic-input-fix-range (input name-span) (when (and name-span (eq (nshell.domain.parsing:text-span-text name-span) input) (not (nshell.domain.parsing:text-span-alias-word-p name-span))) (values (+ (nshell.domain.parsing:text-span-start name-span) (if (nshell.domain.parsing:text-span-forced-external-p name-span) 1 0)) (nshell.domain.parsing:text-span-end name-span))))
(defun single-diagnostic-fix-input (diagnostic) (let ((fixes (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))) (when (= (length fixes) 1) (nshell.domain.diagnostics:diagnostic-fix-input (first fixes)))))
(defun noninteractive-missing-command-message (command name-span &optional path) (let* ((source (if name-span (nshell.domain.parsing:text-span-text name-span) "")) (diagnostic (missing-command-diagnostic command source name-span (%repl-known-command-names))) (span (nshell.domain.diagnostics:error-diagnostic-span diagnostic)) (lines (format-error-diagnostic-lines diagnostic source (terminal-width) :offer-apply-p nil))) (when (and path span) (let* ((start (first span)) (line (1+ (count #\Newline source :end start))) (column (- start (or (position-if (lambda (character) (char= character #\Newline)) source :end start :from-end t) -1))) (safe-path (map (quote string) (lambda (char) (let ((code (char-code char))) (cond ((< code 32) (code-char (+ #x2400 code))) ((= code 127) (code-char #x2421)) ((<= 128 code 159) (code-char #xfffd)) (t char)))) (princ-to-string path)))) (setf lines (append lines (list (format nil "  ~a:~d:~d" safe-path line column)))))) (format nil "~{~a~%~}" lines)))
(defun missing-command-diagnostic (command input name-span known-commands) (let* ((start (and name-span (eq (nshell.domain.parsing:text-span-text name-span) input) (nshell.domain.parsing:text-span-start name-span))) (end (and start (nshell.domain.parsing:text-span-end name-span))) (fix-start (diagnostic-input-fix-range input name-span)) (fixes (and fix-start (mapcar (lambda (fix) (nshell.domain.diagnostics:make-diagnostic-fix :input (getf fix :input) :why (getf fix :why) :rule (getf fix :rule))) (nshell.feature.kb:diagnose-typo :input input :status 127 :command-start fix-start :command-end end :known-commands known-commands))))) (nshell.domain.diagnostics:make-error-diagnostic :code "E_COMMAND_NOT_FOUND" :message (format nil "~a: command not found" command) :span (and start (list start (- end start))) :fixes fixes)))
(defun diagnostic-where-example (condition source) (declare (ignore source)) (let* ((cause (typecase condition (nshell.application:lisp-evaluation-error (nshell.application:lisp-evaluation-error-cause condition)) (nshell.application:sexp-evaluation-syntax-error (nshell.application:sexp-evaluation-syntax-error-cause condition)) (nshell.application:command-macro-expansion-error (nshell.application:command-macro-expansion-error-cause condition)))) (message (and cause (princ-to-string cause))) (prefix "Invalid WHERE predicate: (< :")) (when (and message (<= (length prefix) (length message)) (string-equal prefix message :end2 (length prefix)) (> (length message) (length prefix)) (char= (char message (1- (length message))) #\)) (not (position #\Space message :start (length prefix)))) "(where (< :id 3))")))
(defun format-sexpr-source-diagnostic (condition source)
  (labels ((condition-fields (condition)
             (cond
               ((typep condition 'nshell.domain.parsing:sexp-reader-error)
                (values
                 (nshell.domain.parsing:sexp-reader-error-source-path condition)
                 (nshell.domain.parsing:sexp-reader-error-source-span condition)
                 (nshell.domain.parsing:sexp-reader-error-cause condition)
                 (nshell.domain.parsing:sexp-reader-error-source-map condition)))
               ((typep condition 'nshell.application:sexp-evaluation-syntax-error)
                (values
                 (nshell.application:sexp-evaluation-syntax-error-source-path condition)
                 (nshell.application:sexp-evaluation-syntax-error-source-span condition)
                 (nshell.application:sexp-evaluation-syntax-error-cause condition)
                 nil))
               ((typep condition 'nshell.application:lisp-evaluation-error)
                (values
                 (nshell.application:lisp-evaluation-error-source-path condition)
                 (nshell.application:lisp-evaluation-error-source-span condition)
                 (nshell.application:lisp-evaluation-error-cause condition)
                 nil))
               ((typep condition 'nshell.application:command-macro-expansion-error)
                (values
                 (nshell.application:command-macro-expansion-error-source-path condition)
                 (nshell.application:command-macro-expansion-error-source-span condition)
                 (nshell.application:command-macro-expansion-error-cause condition)
                 nil))
               (t (values nil nil condition nil))))
           (single-line (value)
             (let ((text (if (stringp value) value (princ-to-string value))))
               (with-output-to-string (stream)
                 (loop for character across text
                       do (write-char
                           (if (member character '(#\Newline #\Return) :test #'char=)
                               #\Space
                               character)
                           stream)))))
           (cause-text (cause)
             (cond
               ((null cause) "unknown cause")
               ((typep cause 'simple-condition)
                (let ((control (simple-condition-format-control cause))
                      (arguments (simple-condition-format-arguments cause)))
                  (if (stringp control)
                      (apply #'format nil control arguments)
                      (princ-to-string control))))
               (t (princ-to-string cause)))))
    (multiple-value-bind (path span cause source-map)
        (condition-fields condition)
      (let* ((source-text (if (stringp source) source ""))
             (span (nshell.domain.parsing:source-map-span source-map span))
             (raw-start (and (consp span) (first span)))
             (raw-end (and (consp span) (second span)))
             (start (if (and (integerp raw-start) (not (minusp raw-start)))
                        raw-start
                        0))
             (end (if (and (integerp raw-end) (>= raw-end start))
                      raw-end
                      start))
             (bounded-start (min start (length source-text)))
             (line (1+ (count #\Newline source-text :end bounded-start)))
             (previous-newline
               (position-if (lambda (character) (char= character #\Newline))
                            source-text :end bounded-start :from-end t))
             (column (- bounded-start (or previous-newline -1)))
             (path-text
               (typecase path
                 (null "<input>")
                 (pathname (namestring path))
                 (t (princ-to-string path))))
             (message (cause-text cause)))
        (let ((code (if (typep condition '(or nshell.application:sexp-evaluation-syntax-error
                                              nshell.application:command-macro-expansion-error
                                              nshell.application:lisp-evaluation-error))
                        (nshell.domain.error-codes:condition-error-code condition)
                        "E_PARSE")))
          (if (typep condition 'nshell.application:lisp-evaluation-error)
              (format nil "nshell error: ~a (~a:~d:~d: ~a)"
                      (single-line message) (single-line path-text) line column code)
              (format nil "nshell: ~a:~d:~d: ~a [~d,~d): ~a: ~a"
                      (single-line path-text) line column
                      (cond ((typep condition 'nshell.application:command-macro-expansion-error)
                             "macro expansion error")
                            ((string= code "E_PARSE") "syntax error")
                            (t "error"))
                      start end code (single-line message))))))))
(defun %read-repl-source-text (path)
  (with-open-file (stream path :direction :input)
    (format nil "~{~a~^~%~}"
            (nshell.application:collect-source-lines stream))))
(defun format-sexpr-source-diagnostic-for-input (condition fallback-source)
  (let ((source-path
          (typecase condition
            (nshell.domain.parsing:sexp-reader-error
             (nshell.domain.parsing:sexp-reader-error-source-path condition))
            (nshell.application:sexp-evaluation-syntax-error
             (nshell.application:sexp-evaluation-syntax-error-source-path condition))
            (nshell.application:lisp-evaluation-error
             (nshell.application:lisp-evaluation-error-source-path condition))
            (nshell.application:command-macro-expansion-error
             (nshell.application:command-macro-expansion-error-source-path condition))
            (t nil))))
    (format-sexpr-source-diagnostic
     condition
     (if source-path
         (%read-repl-source-text source-path)
         fallback-source))))
(defun format-condition-diagnostic-lines (condition fallback-source width &optional fallback-path (offer-apply-p t))
  (let* ((path (or (typecase condition (nshell.domain.parsing:sexp-reader-error (nshell.domain.parsing:sexp-reader-error-source-path condition)) (nshell.application:sexp-evaluation-syntax-error (nshell.application:sexp-evaluation-syntax-error-source-path condition)) (nshell.application:lisp-evaluation-error (nshell.application:lisp-evaluation-error-source-path condition)) (nshell.application:command-macro-expansion-error (nshell.application:command-macro-expansion-error-source-path condition))) fallback-path))
         (source (if path (%read-repl-source-text path) fallback-source))
         (diagnostic (condition-error-diagnostic condition source))
         (span (nshell.domain.diagnostics:error-diagnostic-span diagnostic))
         (lines (format-error-diagnostic-lines diagnostic source width :offer-apply-p offer-apply-p)))
    (if (and path span)
        (let* ((start (first span))
               (line (1+ (count #\Newline source :end start)))
               (column (- start (or (position-if (lambda (character) (char= character #\Newline))
                                                 source :end start :from-end t) -1)))
               (path-text (map (quote string) (lambda (char) (let ((code (char-code char))) (cond ((< code 32) (code-char (+ #x2400 code))) ((= code 127) (code-char #x2421)) ((<= 128 code 159) (code-char #xfffd)) (t char)))) (princ-to-string path))))
          (let* ((code (nshell.domain.diagnostics:error-diagnostic-code diagnostic)) (header-end (or (position-if (lambda (row) (search code row)) lines) 0))) (let ((path-lines (%ai-panel-wrap-line (format nil "  ~a:~d:~d" path-text line column) (max 1 width))))
                   (values (append (subseq lines 0 (1+ header-end)) path-lines (nthcdr (1+ header-end) lines))
                           (1+ header-end) (length path-lines) path))))
        lines)))

(defun %diagnostic-link-lines (lines start count uri hyperlink-p)
  (loop for line in lines for index from 0
        collect (if (and start (<= start index) (< index (+ start count)))
                    (if (and uri hyperlink-p)
                        (format nil "~c]8;;~a~c\\~a~c]8;;~c\\" #\Esc uri #\Esc line #\Esc #\Esc)
                        (format nil "~c[4m~a~c[24m" #\Esc line #\Esc))
                    line)))

(defun %write-condition-diagnostic (stream condition source width)
  (multiple-value-bind (lines start count path)
      (format-condition-diagnostic-lines condition source width)
    (let* ((collector-p (typep stream (quote repl-collector-stream)))
           (target (if collector-p (repl-collector-stream-target stream) stream))
           (terminal-p (and start *interactive-terminal-installed-p*
                            (interactive-stream-p target)
                            (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)))
           (uri (and path (ignore-errors
                            (%file-uri-for-path
                             (namestring (merge-pathnames (pathname path) (uiop:getcwd)))))))
           (hyperlink-p (and *terminal-capabilities*
                             (eq :osc-8 (nshell.infrastructure.terminal:terminal-feature-form
                                          *terminal-capabilities* :hyperlink)))))
      (if terminal-p
          (progn
            (%call-with-terminal-link-cleanup
             target (lambda ()
                      (dolist (line (%diagnostic-link-lines lines start count uri hyperlink-p))
                        (%write-terminal-styled-text target line hyperlink-p)
                        (terpri target))) hyperlink-p)
            (when collector-p
              (let ((collector (repl-collector-stream-collector stream)))
                (when collector
                  (nshell.feature.machine:interactive-output-append
                   collector (format nil "~{~a~%~}" lines)
                   :stream (repl-collector-stream-kind stream))))))
          (dolist (line lines) (format stream "~a~%" line))))))

