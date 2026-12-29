(in-package #:nshell.feature.machine)

;;; The parts of the explain, initialize and policy responses that need no
;;; shell context: converting the classifier's and the knowledge base's
;;; results into envelope parts, and the payloads initialize and policy carry
;;; in the envelope's value.

(defconstant +json-default-timeout-seconds+ 120
  "D-72: the whole-run deadline of --json when --timeout is not given.
initialize announces it.")

(defun %level-name (level)
  (string-downcase (symbol-name level)))

(defun source-span (source start end)
  "Return the ENVELOPE-SPAN of the characters [START, END) of SOURCE: a
1-based line and column, and END as the column after the last character."
  (let* ((start (max 0 (min start (length source))))
         (end (max start (min end (length source))))
         (line-start (let ((newline (position-if (lambda (character) (char= character #\Newline))
                                                 source :end start :from-end t)))
                       (if newline (1+ newline) 0)))
         (column (1+ (- start line-start))))
    (make-envelope-span :line (1+ (count #\Newline source :end start))
                        :column column
                        :end (+ column (- end start)))))

(defun migration-envelope-warning (code source span rewrite)
  (let* ((start (and span (first span)))
         (end (and span (second span)))
         (find-position
          (and source
               start
               end
               (string= code "W_VALUE_POSITION")
               (search "find" source :start2 start :end2 end)))
         (open-position
          (and source
               start
               end
               (string= code "W_RESOLUTION_ORDER")
               (position #\( source :start start :end end)))
         (head-position
          (and open-position
               (position-if-not
                (lambda (c)
                  (find c (list #\Space #\Tab #\Newline #\Return)))
                source
                :start
                (1+ open-position)
                :end
                end)))
         (fix
          (cond
            ((and (string= code "W_BARE_LINE_UNQUOTE") source rewrite)
             (let* ((reader (first (nshell.domain.parsing:read-submission source :reader-context :bare-line)))
                    (node (and reader (nshell.domain.parsing:reader-result-form reader)))
                    (node-span (and (nshell.domain.parsing:command-node-p node)
                                    (nshell.domain.parsing:ast-node-span node))))
               (when node-span
                 (concatenate 'string (subseq source 0 (first node-span)) rewrite
                              (subseq source (second node-span))))))
            ((and (string= code "W_STATUS_AS_VALUE") source start end rewrite)
             (concatenate 'string (subseq source 0 start) rewrite (subseq source end)))
            ((and (or (member code (quote ("W_NO_MATCH" "W_MID_WORD_SPECIAL" "W_BRACE_EXPANSION" "W_KEYWORD_ARGUMENT")) :test #'string=)
                     (and (string= code "W_LIST_SPLICE") rewrite
                          (plusp (length rewrite)) (find (char rewrite 0) ",(")))
                  source start end rewrite)
             (concatenate 'string (subseq source 0 start) rewrite (subseq source end)))
            ((string= code "W_DEFUN_WORD_ARGS") rewrite)
            (find-position
             (concatenate 'string (subseq source 0 find-position) "cl:" (subseq source find-position)))
            (head-position
             (concatenate 'string (subseq source 0 head-position) "^" (subseq source head-position)))))
         (message
          (cond
            ((string= code "W_STATUS_AS_VALUE")
             (format nil "command status used as a value; use ~a" rewrite))
            ((member code '("W_KEYWORD_ARGUMENT" "W_LIST_SPLICE" "W_NO_MATCH" "W_DEFUN_WORD_ARGS" "W_BARE_LINE_UNQUOTE" "W_MID_WORD_SPECIAL" "W_BRACE_EXPANSION") :test #'string=)
             (format nil "review for v0.9.0~@[; use ~a~]" rewrite))
            ((string= code "W_NAME_CONFLICT")
             "conflicting user definitions; the later definition wins")
            ((string= code "W_REDEFINITION") (format nil "a reserved name is rejected in v0.9.0~@[; use ~a~]" rewrite))
            (t (format nil "name resolution changed in v0.9.0; use ~a" rewrite)))))
    (make-envelope-warning :code
                           code
                           :message
                           message
                           :span
                           (and source start end (source-span source start end))
                           :fixes
                           (and fix (list (make-envelope-fix :input fix))))))

(defun classification-safety (result)
  "Return the ENVELOPE-SAFETY of the classifier's RESULT: its level and every
(RULE . TEXT) reason it gives at that level."
  (make-envelope-safety
   :level (nshell.feature.assistant:assistant-safety-result-classification result)
   :reasons (mapcar (lambda (reason)
                      (make-envelope-reason :rule (car reason) :text (cdr reason)))
                    (nshell.feature.assistant:assistant-safety-result-reasons result))))

(defun knowledge-base-effects (effects)
  "Return ENVELOPE-EFFECTs for the effect model's EFFECTS: (DELETES PATH),
(WRITES PATH), :NETWORK, and (READS PATH)."
  (mapcar (lambda (effect)
            (let ((kind (intern (symbol-name (if (consp effect) (first effect) effect))
                                :keyword)))
              (unless (member kind +effect-kinds+)
                (%invalid "~S is not an effect kind of the envelope." effect))
              (make-envelope-effect :kind kind
                                    :path (and (consp effect) (second effect)))))
          effects))

(defun knowledge-base-fixes (fixes)
  "Return ENVELOPE-FIXes for the diagnosis rules' FIXES, plists with :INPUT,
:WHY and :RULE."
  (mapcar (lambda (fix)
            (make-envelope-fix :input (getf fix :input)
                               :why (getf fix :why)
                               :rule (getf fix :rule)))
          fixes))

(defun initialize-value (&key version methods cwd os
                              (rules (nshell.feature.kb:classify-rule-catalog))
                              (user-rules 0) session-id preapproved-p sh-path)
  "Return the value of the initialize response (ux/U5): the version, the
implemented METHODS, the limits, a count of the RULES per level, and the
session's CWD and OS, and its SESSION-ID when there is one."
  (flet ((rules-at (level) (count level rules :key #'second)))
    (json-kit:make-json-object
     (list (cons "version" version)
           (cons "methods" (coerce methods 'vector))
           (cons "limits" (json-kit:make-json-object
                           (list (cons "timeout_s" +json-default-timeout-seconds+)
                                 (cons "max_output_bytes" +default-max-output-bytes+))))
           (cons "languages" (json-kit:make-json-object
                              (list (cons "nshell" version)
                                    (cons "sh" (or sh-path json-kit:+json-null+)))))
           (cons "policy" (json-kit:make-json-object
                           (list (cons "block" (rules-at :block))
                                 (cons "confirm" (rules-at :confirm))
                                 (cons "user_rules" user-rules)
                                 (cons "approval" (if preapproved-p "preapproved" "ask")))))
           (cons "session" (json-kit:make-json-object
                            (append
                             (and session-id (list (cons "id" session-id)))
                             (list (cons "cwd" cwd)
                                   (cons "os" os)
                                   (cons "attached" json-kit:+json-false+)))))))))

(defun policy-value (&key (rules (nshell.feature.kb:classify-rule-catalog))
                          (user-rules 0))
  "Return the value of the policy response (ux/U7): each rule's name, level
and description, and the number of user rules.  A description is null when
the rule takes its text from the input it judges."
  (json-kit:make-json-object
   (list (cons "rules"
               (coerce
                (mapcar (lambda (rule)
                          (destructuring-bind (name level text) rule
                            (json-kit:make-json-object
                             (list (cons "name" name)
                                   (cons "level" (%level-name level))
                                   (cons "description"
                                         (or text json-kit:+json-null+))))))
                        rules)
                'vector))
         (cons "user_rules" user-rules))))
