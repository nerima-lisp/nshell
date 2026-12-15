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
(defun format-error-diagnostic-lines (diagnostic source width)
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
           (lines (wrap (if message (format nil "✗ ~a  ~a" message code)
                            (format nil "✗ ~a" code)))))
      (when (and span (<= 0 (first span) (length source)))
        (let* ((start (first span))
               (end (min (length source) (+ start (second span))))
               (line-start (1+ (or (position #\Newline source :end start :from-end t) -1)))
               (line-end (or (position #\Newline source :start start) (length source)))
               (prefix (visible (subseq source line-start start)))
               (marked (visible (subseq source start (min end line-end))))
               (line (visible (subseq source line-start line-end)))
               (mark-start (%string-visible-width prefix))
               (mark-end (+ mark-start (max 1 (%string-visible-width marked))))
               (offset 0))
          (dolist (row (%ai-panel-wrap-line line (max 1 (- width 2))))
            (let* ((row-width (%string-visible-width row))
                   (left (max 0 (- mark-start offset)))
                   (right (min row-width (- mark-end offset))))
              (setf lines (nconc lines (list (concatenate (quote string) "  " row))))
              (when (> right left)
                (setf lines (nconc lines (list (concatenate (quote string) "  " (make-string left :initial-element #\Space) (make-string (- right left) :initial-element #\^))))))
              (incf offset row-width)))))
      (let ((example (nshell.domain.diagnostics:error-diagnostic-example diagnostic)))
        (when example (setf lines (nconc lines (wrap (format nil "  example: ~a" example))))))
      (dolist (fix (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic))
        (setf lines (nconc lines (wrap (format nil "  did you mean ~a~a" (nshell.domain.diagnostics:diagnostic-fix-input fix) (if (= (length (nshell.domain.diagnostics:error-diagnostic-fixes diagnostic)) 1) "  ·  Alt-Enter で置き換え" ""))))))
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
    (let* ((mapped (nshell.domain.parsing:source-map-span source-map span))
           (start (first mapped))
           (end (second mapped))
           (valid (and (integerp start) (integerp end) (<= 0 start end (length source)))))
      (nshell.domain.diagnostics:make-error-diagnostic
       :code (if (typep condition (quote nshell.domain.error-codes:nshell-error-code-mixin))
                 (nshell.domain.error-codes:condition-error-code condition) "E_PARSE")
       :message (when cause (let* ((message (if (typep cause (quote simple-condition)) (apply (function format) nil (simple-condition-format-control cause) (simple-condition-format-arguments cause)) (princ-to-string cause))) (code (and (typep condition (quote nshell.domain.error-codes:nshell-error-code-mixin)) (nshell.domain.error-codes:condition-error-code condition))) (prefix (and code (concatenate (quote string) code ": ")))) (if (and prefix (<= (length prefix) (length message)) (string= prefix message :end2 (length prefix))) (subseq message (length prefix)) message)))
       :span (when valid (list start (- end start)))
       :fixes (cond ((and (null path) (typep condition (quote nshell.domain.parsing:mid-word-bar-error))) (let* ((word (nshell.domain.parsing:source-map-span source-map (nshell.domain.parsing:mid-word-bar-error-word-span condition))) (begin (first word)) (finish (second word))) (when (and begin finish (<= 0 begin finish (length source))) (list (nshell.domain.diagnostics:make-diagnostic-fix :input (concatenate (quote string) (subseq source 0 begin) (nshell.domain.parsing:mid-word-bar-error-rewrite condition) (subseq source finish)) :why "quote the word"))))) ((and valid (null path) (typep condition (quote nshell.application:command-argument-source-error)) (nshell.application:command-argument-source-error-rewrite condition)
                         (< 0 start end)) (list (nshell.domain.diagnostics:make-diagnostic-fix
                       :input (concatenate (quote string) (subseq source 0 start) "@" (subseq source start))
                       :why "splice the list into separate arguments"))))))))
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
               (position #\Newline source-text :end bounded-start :from-end t))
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
(defun format-condition-diagnostic-lines (condition fallback-source width)
  (let* ((path (typecase condition
                 (nshell.domain.parsing:sexp-reader-error (nshell.domain.parsing:sexp-reader-error-source-path condition))
                 (nshell.application:sexp-evaluation-syntax-error (nshell.application:sexp-evaluation-syntax-error-source-path condition))
                 (nshell.application:lisp-evaluation-error (nshell.application:lisp-evaluation-error-source-path condition))
                 (nshell.application:command-macro-expansion-error (nshell.application:command-macro-expansion-error-source-path condition))))
         (source (if path (%read-repl-source-text path) fallback-source))
         (diagnostic (condition-error-diagnostic condition source))
         (span (nshell.domain.diagnostics:error-diagnostic-span diagnostic))
         (lines (format-error-diagnostic-lines diagnostic source width)))
    (if (and path span)
        (let* ((start (first span))
               (line (1+ (count #\Newline source :end start)))
               (column (- start (or (position #\Newline source :end start :from-end t) -1)))
               (path-text (map (quote string) (lambda (char) (let ((code (char-code char))) (cond ((< code 32) (code-char (+ #x2400 code))) ((= code 127) (code-char #x2421)) ((<= 128 code 159) (code-char #xfffd)) (t char)))) (princ-to-string path))))
          (append (list (first lines)) (%ai-panel-wrap-line (format nil "  ~a:~d:~d" path-text line column) (max 1 width)) (rest lines)))
        lines)))

