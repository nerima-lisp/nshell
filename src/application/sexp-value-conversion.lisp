(in-package #:nshell.application)

(defun argv-scalar-string (value &key source-span)
  (cond
    ((null value) nil)
    ((eq value t) "true")
    ((stringp value) value)
    ((characterp value) (string value))
    ((numberp value) (princ-to-string value))
    ((symbolp value)
     (let ((name (symbol-name value)))
       (if (string= name (string-upcase name))
           (string-downcase name)
           name)))
    (t
     (error 'command-argument-type-error
            :value value
            :source-span source-span))))

(in-package #:nshell.user)

(progn
  (defun %proper-list-p (value)
    (and (listp value)
         (handler-case
             (integerp (list-length value))
           (type-error () nil))))

  (defun %ensure-proper-list (value)
    (unless (%proper-list-p value)
      (error 'type-error :datum value
             :expected-type '(satisfies %proper-list-p)))
    value)

  (defun %malformed-cause (reason)
    (make-condition 'simple-error
                    :format-control "~A"
                    :format-arguments (list reason)))

  (defun %conversion-failure (operation input reason)
    (error 'nshell.application::value-conversion-error
           :operation operation
           :input input
           :cause (if (typep reason 'condition)
                      reason
                      (%malformed-cause reason))))

  (defun %split-literal (text separator)
    (if (zerop (length separator))
        (if (zerop (length text))
            (list "")
            (loop for character across text
                  collect (string character)))
        (let ((parts nil)
              (position 0))
          (loop
            for match = (search separator text :start2 position)
            do (push (subseq text position (or match (length text))) parts)
               (if match
                   (setf position (+ match (length separator)))
                   (return (nreverse parts)))))))

  (defun %join-literal (strings separator)
    (with-output-to-string (output)
      (loop for tail on strings
            do (write-string (car tail) output)
            when (cdr tail)
              do (write-string separator output))))

  (defun %json-object-plist-p (value)
    (and (consp value) (%proper-list-p value) (evenp (length value))
         (loop for tail on value by #'cddr always (keywordp (car tail)))))
  (defun %json-key-for-input (key)
    (intern (if (notany #'upper-case-p key)
                (string-upcase key) key) :keyword))
  (defun %json-key-for-output (key)
    (let ((name (symbol-name key)))
      (if (string= name (string-upcase name)) (string-downcase name) name)))
  (defun %json-value-for-input (value)
    (cond ((json-kit:json-false-p value) :false)
          ((json-kit:json-null-p value) :null)
          ((hash-table-p value)
           (if (zerop (hash-table-count value)) :empty-object
               (loop for key being the hash-keys of value using (hash-value item)
                     append (list (%json-key-for-input key) (%json-value-for-input item)))))
          ((and (vectorp value) (not (stringp value)))
           (map 'list #'%json-value-for-input value))
          (t value)))

  ;; NIL is the public empty-list representation and is encoded as an array.
  (defun %json-value-for-output (value)
    (cond ((eq value :false) json-kit:+json-false+)
          ((eq value :null) json-kit:+json-null+)
          ((eq value :empty-object) (json-kit:make-json-object nil))
          ((eq value t) t)
          ((stringp value) value)
          ((and (numberp value) (realp value)) value)
          ((numberp value) (error 'type-error :datum value :expected-type 'real))
          ((%json-object-plist-p value)
           (json-kit:make-json-object
            (loop for (key item) on value by #'cddr
                  collect (cons (%json-key-for-output key) (%json-value-for-output item)))))
          ((%proper-list-p value) (mapcar #'%json-value-for-output value))
          (t (error 'type-error :datum value :expected-type
                    '(or null string real (satisfies %proper-list-p))))))

  (defun %compile-user-regex (pattern operation &key case-insensitive-p)
    (handler-case
        (cl-regex-kit:compile-regex pattern
                                    :case-insensitive case-insensitive-p)
      (cl-regex-kit:regex-syntax-error (cause)
        (%conversion-failure operation pattern cause))))

  (defun %normalize-crlf (text)
    (with-output-to-string (output)
      (loop for index from 0 below (length text)
            for character = (char text index)
            do (if (and (char= character #\Return)
                        (< (1+ index) (length text))
                        (char= (char text (1+ index)) #\Newline))
                   (progn
                     (write-char #\Newline output)
                     (incf index))
                   (write-char character output)))))

  (defun %replace-literal (text needle replacement all-p)
    (if (zerop (length needle))
        (if all-p
            (with-output-to-string (output)
              (write-string replacement output)
              (loop for character across text
                    do (write-char character output)
                       (write-string replacement output)))
            (concatenate 'string replacement text))
        (if all-p
            (with-output-to-string (output)
              (loop with position = 0
                    for match = (search needle text :start2 position)
                    while match
                    do (write-string (subseq text position match) output)
                       (write-string replacement output)
                       (setf position (+ match (length needle)))
                    finally
                       (write-string (subseq text position) output)))
            (let ((match (search needle text)))
              (if match
                  (concatenate 'string
                               (subseq text 0 match)
                               replacement
                               (subseq text (+ match (length needle))))
                  text))))))

(defun count (records)
  (length records))

(defun to-json (value)
  (json-kit:stringify (%json-value-for-output value)))

(defun from-json (text)
  (check-type text string)
  (handler-case
      (%json-value-for-input (json-kit:parse text :object-type :hash-table :array-type :vector))
    (json-kit:json-parse-error (cause)
      (%conversion-failure :from-json text cause))))

(defun to-tsv (rows)
  (%ensure-proper-list rows)
  (let ((tab (string #\Tab))
        (newline (string #\Newline))
        (records nil))
    (dolist (row rows)
      (%ensure-proper-list row)
      (when (null row)
        (%conversion-failure :to-tsv rows
                             "TSV rows must contain at least one field"))
      (dolist (field row)
        (check-type field string)
        (when (or (find #\Tab field)
                  (find #\Newline field)
                  (find #\Return field))
          (%conversion-failure :to-tsv rows
                               "TSV fields cannot contain tabs or line breaks")))
      (push (%join-literal row tab) records))
    (with-output-to-string (output)
      (dolist (record (nreverse records))
        (write-string record output)
        (write-string newline output)))))

(defun from-tsv (text)
  (check-type text string)
  (when (find #\Return text)
    (%conversion-failure :from-tsv text "TSV must use LF line endings"))
  (cond
    ((zerop (length text)) nil)
    ((not (char= (char text (1- (length text))) #\Newline))
     (%conversion-failure :from-tsv text "TSV records must end with LF"))
    (t
     (let ((records (%split-literal
                     (subseq text 0 (1- (length text)))
                     (string #\Newline))))
       (mapcar (lambda (record)
                 (%split-literal record (string #\Tab)))
               records)))))

(defun from-lines (text)
  (check-type text string)
  (let ((normalized (%normalize-crlf text)))
    (when (find #\Return normalized)
      (%conversion-failure :from-lines text
                           "Line text contains a bare carriage return"))
    (if (zerop (length normalized))
        nil
        (let ((lines (%split-literal normalized (string #\Newline))))
          (if (char= (char normalized (1- (length normalized))) #\Newline)
              (butlast lines)
              lines)))))

(defun to-lines (lines)
  (%ensure-proper-list lines)
  (with-output-to-string (output)
    (dolist (line lines)
      (check-type line string)
      (when (or (find #\Newline line) (find #\Return line))
        (%conversion-failure :to-lines lines
                             "A line value cannot contain a line break"))
      (write-string line output)
      (write-char #\Newline output))))

(defun %regex-subject (text)
  "TEXT as the regex engine can scan it: it rejects a raw-byte character, so each
becomes U+FFFD. The text keeps its length, so match positions stay valid."
  (substitute-if (code-char #xfffd) #'nshell.util:raw-byte-char-p text))

(progn
  (defun %regex-match-p (pattern text &key case-insensitive-p)
    (check-type pattern string)
    (check-type text string)
    (let ((regex (%compile-user-regex
                  pattern :regex-match-p
                  :case-insensitive-p case-insensitive-p)))
      (not (null (cl-regex-kit:scan regex (%regex-subject text))))))

  (defun regex-match-p (pattern text)
    (%regex-match-p pattern text)))

(defun regex-find (pattern text &key (start 0))
  (check-type pattern string)
  (check-type text string)
  (check-type start (integer 0 *))
  (let* ((regex (%compile-user-regex pattern :regex-find))
         (match (when (<= start (length text))
                  (cl-regex-kit:scan regex (%regex-subject text) :start start))))
    (if match
        (values (cl-regex-kit:match-string match text)
                (cl-regex-kit:match-start match)
                (cl-regex-kit:match-end match)
                (coerce (subseq (cl-regex-kit:match-captures match text) 1)
                        'list))
        (values nil nil nil nil))))

(defun regex-replace (pattern replacement text &key (all-p nil))
  (check-type pattern string)
  (check-type replacement string)
  (check-type text string)
  (check-type all-p boolean)
  (let* ((regex (%compile-user-regex pattern :regex-replace))
         (ranges nil)
         (record-match
           (lambda (match input)
             (declare (ignore input))
             (push (cons (cl-regex-kit:match-start match)
                         (cl-regex-kit:match-end match))
                   ranges)
             replacement)))
    (if all-p
        (cl-regex-kit:replace-all regex (%regex-subject text) record-match)
        (cl-regex-kit:replace-first regex (%regex-subject text) record-match))
    ;; The engine saw TEXT with raw-byte characters substituted, so splice the
    ;; replacement into TEXT itself at the recorded match ranges.
    (with-output-to-string (out)
      (let ((position 0))
        (loop for (start . end) in (nreverse ranges)
              do (write-string text out :start position :end start)
                 (write-string replacement out)
                 (setf position end))
        (write-string text out :start position)))))

(defun split-string (text separator &key (omit-empty-p nil))
  (check-type text string)
  (check-type separator string)
  (check-type omit-empty-p boolean)
  (let ((parts (%split-literal text separator)))
    (if omit-empty-p
        (remove "" parts :test #'string=)
        parts)))

(defun join-strings (strings separator)
  (%ensure-proper-list strings)
  (check-type separator string)
  (dolist (string strings)
    (check-type string string))
  (%join-literal strings separator))

(defun replace-string (text needle replacement &key (all-p nil))
  (check-type text string)
  (check-type needle string)
  (check-type replacement string)
  (check-type all-p boolean)
  (%replace-literal text needle replacement all-p))
