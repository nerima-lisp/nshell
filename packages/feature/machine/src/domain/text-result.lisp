(in-package #:nshell.feature.machine)

;;; The text form of an envelope, for a reader that pays for every byte: the
;;; model behind --mcp, or the reader of --text.  The first line is the exit
;;; status and, after a failure, its code and message.  The lines before the
;;; first "--- " line are nshell's; everything after it is what the program
;;; wrote, so output cannot pass for a status, an error or a fix.  Only what
;;; the reader does not know yet is written: no empty stream, no unchanged
;;; directory, no verdict of a run that was allowed.

(defconstant +text-result-fixes+ 3)

(defconstant +text-result-slow-ms+ 1000)

(defun %text-member (object &rest path)
  "Return the member of the parsed envelope OBJECT at PATH; null is NIL."
  (loop for name in path do (setf object (mcp-field object name)))
  (if (or (eq object json-kit:+json-null+) (json-kit:json-false-p object)) nil object))

(defun %one-line (text)
  "Return TEXT as it is when it is one line of visible characters, and quoted
with escapes otherwise, so it can neither start a line of its own nor hide."
  (let ((plain (remove-if (lambda (char) (find char "\\\"")) text)))
    (if (string= plain (mcp-visible-text plain))
        text
        (format nil "\"~A\"" (mcp-visible-text text)))))

(defun %nshell-diagnostic-text-p (text message)
  "True when every line of TEXT is nshell's own report, which the first line of
the result already says with MESSAGE."
  (loop with start = 0
        for end = (position #\Newline text :start start)
        for line = (subseq text start end)
        always (or (string= line "")
                   (eql 0 (search "nshell: did you mean: " line))
                   (and message (eql 0 (search "nshell: " line)) (search message line)))
        while end
        do (setf start (1+ end))))

(defun %program-words-p (code message stderr)
  "True when the MESSAGE of a failure with CODE is what a program wrote to
STDERR, which is shown as its output and never as nshell's words."
  (and (plusp (length stderr))
       (or (member code '("E_PERMISSION" "E_INTERRUPTED") :test #'equal)
           (loop with start = 0
                 for end = (position #\Newline stderr :start start)
                 for line = (subseq stderr start end)
                   thereis (string= line message)
                 while end
                 do (setf start (1+ end))))))

(defun %write-text-error (envelope input sh-hint out)
  (let* ((failure (%text-member envelope "error"))
         (code (mcp-field failure "code"))
         (message (%text-member failure "message"))
         (span (%text-member failure "span"))
         (stderr (or (%text-member envelope "stderr" "text") "")))
    (format out " ~A~@[: ~A~]" code
            (and message
                 (not (equal code "E_COMMAND_FAILED"))
                 (not (%program-words-p code message stderr))
                 (%one-line message)))
    (when span
      (format out "~%at line ~D, columns ~D-~D" (mcp-field span "line")
              (mcp-field span "column") (max (mcp-field span "column")
                                             (1- (mcp-field span "end")))))
    (loop for fix across (or (%text-member failure "fixes") #())
          repeat +text-result-fixes+
          for text = (mcp-field fix "input")
          for lang = (%text-member fix "lang")
          for why = (and (not (equal "diagnose/typo" (mcp-field fix "rule")))
                         (null lang)
                         (%text-member fix "why"))
          do (if (and lang (equal text input))
                 (format out "~%fix: to run it as sh, ~A" sh-hint)
                 (format out "~%fix~@[ (lang ~A)~]: ~A~@[  # ~A~]" lang (%one-line text)
                         (and why (%one-line why)))))))

(defun %write-text-safety (envelope out)
  (format out "~%safety: ~A~{; ~A~}" (%text-member envelope "safety" "level")
          (map 'list (lambda (reason)
                       (format nil "~A (~A)" (%one-line (mcp-field reason "text"))
                               (mcp-field reason "rule")))
               (or (%text-member envelope "safety" "reasons") #()))))

(defun %write-text-effects (envelope out)
  (loop for effect across (or (%text-member envelope "effects") #())
        for path = (%text-member effect "path")
        do (format out "~%~A~@[: ~A~]" (mcp-field effect "kind") (and path (%one-line path)))))

(defun %write-text-stream (envelope name out)
  (let* ((output (%text-member envelope name))
         (text (or (%text-member output "text") ""))
         (lines (%text-member output "lines"))
         (path (%text-member output "path")))
    (unless (and (not (%text-member output "truncated"))
                 (or (string= text "")
                     (and (string= name "stderr")
                          (member (%text-member envelope "error" "code")
                                  '("E_PARSE" "E_UNSUPPORTED_SYNTAX" "E_COMMAND_NOT_FOUND")
                                  :test #'equal)
                          (%nshell-diagnostic-text-p
                           text (%text-member envelope "error" "message")))))
      (format out "~%--- ~A~@[ ~D line~:P~]~@[, cut from ~D bytes~]~@[; all in ~A~]~%~A"
              name lines
              (and (%text-member output "truncated") (mcp-field output "bytes"))
              path
              (string-right-trim '(#\Newline) text)))))

(defun envelope-text-result (envelope &key method input last-cwd
                                        (sh-hint "send it again with lang \"sh\""))
  "Return the parsed ENVELOPE, the answer of METHOD to INPUT, as text.  The
working directory is written only when it is not LAST-CWD.  SH-HINT is how the
reader runs the same input as sh."
  (with-output-to-string (out)
    (let ((duration (mcp-field envelope "duration_ms"))
          (cwd (%text-member envelope "state" "cwd"))
          (value-entry (mcp-field-entry envelope "value"))
          (run-p (equal method "run")))
      (format out "exit ~D" (mcp-field envelope "status"))
      (when (%text-member envelope "error")
        (%write-text-error envelope input sh-hint out))
      (when (>= duration +text-result-slow-ms+)
        (format out "~%took ~,1F s" (/ duration 1000)))
      (loop for warning across (or (%text-member envelope "warnings") #())
            do (format out "~%warning ~A: ~A" (mcp-field warning "code")
                       (%one-line (or (%text-member warning "message") ""))))
      (let ((approval (%text-member envelope "approval")))
        (when approval
          (format out "~%approval id ~A, valid ~D s" (mcp-field approval "id")
                  (mcp-field approval "expires_in_s"))))
      (when (and cwd (string/= cwd last-cwd))
        (format out "~%cwd: ~A" (%one-line cwd)))
      (loop for job across (or (%text-member envelope "state" "jobs") #())
            do (format out "~%job: ~A" (json-kit:stringify (mcp-json-value job))))
      (when (equal method "explain")
        (%write-text-safety envelope out)
        (%write-text-effects envelope out))
      (cond
        ((and value-entry (equal method "read_output"))
         (let ((value (cdr value-entry)))
           (format out "~%~:[next offset ~D of ~D bytes~;end of ~*~D bytes~]~%--- ~A~%~A"
                   (eq t (mcp-field value "eof")) (mcp-field value "next_offset")
                   (mcp-field value "bytes") (mcp-field value "stream")
                   (mcp-field value "text"))))
        (value-entry
         (format out "~%--- value~%~A"
                 (json-kit:stringify (mcp-json-value (cdr value-entry))))))
      (when (or run-p (null value-entry))
        (%write-text-stream envelope "stdout" out)
        (%write-text-stream envelope "stderr" out)))))

(defun parse-envelope (json)
  "Return the envelope written as JSON as ENVELOPE-TEXT-RESULT reads it."
  (json-kit:parse json :object-type :alist :array-type :vector))
