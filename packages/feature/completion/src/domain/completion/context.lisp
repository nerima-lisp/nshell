(in-package #:nshell.domain.completion)

(nshell.util:define-value-struct completion-context
    ((command "" :type string)
     (argument-prefix "" :type string)
     (argument-words '() :type list :copy :list)
     (command-position-p nil :type boolean)
     (redirection-target-p nil :type boolean)
     (value-pipeline-text nil :type (or null string)))
  :constructor %make-raw-completion-context
  :keyword-constructor t)

(defun %make-completion-context (&key (command "") (argument-prefix "")
                                      command-position-p
                                      (argument-words '())
                                      redirection-target-p
                                      value-pipeline-text)
  (%make-raw-completion-context
   :command command
   :argument-prefix argument-prefix
   :argument-words (copy-list argument-words)
   :command-position-p command-position-p
   :redirection-target-p redirection-target-p
   :value-pipeline-text value-pipeline-text))

(nshell.util:define-value-struct %completion-word
    ((value "" :type string)
     (start 0 :type integer)
     (end 0 :type integer))
  :constructor %make-completion-word
  :public-accessors nil)

(nshell.util:define-value-struct %completion-input-analysis
    ((partial-input "" :type string)
     (cursor 0 :type integer)
     (segment-tokens '() :type list)
     (words '() :type list)
     (current-word nil)
     (command-word nil))
  :constructor %make-completion-input-analysis
  :public-accessors nil)

(defun %starts-with-p (prefix text)
  (and (>= (length text) (length prefix))
       (string-equal prefix text :end2 (length prefix))))

(defun %word-like-token-p (token)
  (not (null (member (nshell.domain.parsing:token-type token)
                     '(:word :error)
                     :test #'eq))))

(defun %redirection-token-p (token)
  (eq :redirect (nshell.domain.parsing:token-type token)))

(defun %command-segment-tokens (tokens)
  "Return tokens in the command segment currently being completed."
  (let ((last-separator (position-if #'nshell.domain.parsing:shell-command-separator-token-p
                                     tokens
                                     :from-end t)))
    (if last-separator
        (subseq tokens (1+ last-separator))
        tokens)))

(defun %trailing-backslash-token-p (token)
  "True for the lone backslash that ends an input in the middle of an escape."
  (and (eq :error (nshell.domain.parsing:token-type token))
       (string= "\\" (nshell.domain.parsing:token-value token))
       (= 1 (- (nshell.domain.parsing:token-end token)
               (nshell.domain.parsing:token-start token)))))

(defun %shell-completion-words (tokens)
  "Coalesce adjacent parser word tokens into shell words.

The tokenizer already emits escaped-space words as single tokens, but quoted
fragments can still be split across adjacent word-like tokens. Completion wants
the logical shell word at the cursor, so adjacent word-like tokens with no
intervening whitespace are merged. A backslash that ends the input right after a
word extends the word without adding to its value."
  (let ((words nil)
        (current-value nil)
        (current-start 0)
        (current-end 0))
    (labels ((flush-current ()
               (when current-value
                 (push (%make-completion-word current-value
                                              current-start
                                              current-end)
                       words)
                 (setf current-value nil))))
      (dolist (token tokens)
        (if (%word-like-token-p token)
            (let ((value (nshell.domain.parsing:token-value token))
                  (start (nshell.domain.parsing:token-start token))
                  (end (nshell.domain.parsing:token-end token)))
              (cond
                ((null current-value)
                 (setf current-value value
                       current-start start
                       current-end end))
                ((= start current-end)
                 (unless (%trailing-backslash-token-p token)
                   (setf current-value
                         (concatenate 'string current-value value)))
                 (setf current-end end))
                (t
                 (flush-current)
                 (setf current-value value
                       current-start start
                       current-end end))))
            (flush-current)))
      (flush-current))
    (nreverse words)))

(defun %token-ending-before-position (tokens position)
  (find-if (lambda (token)
             (<= (nshell.domain.parsing:token-end token) position))
           tokens
           :from-end t))

(defun %redirection-target-position-p (tokens current-word cursor)
  (let ((previous-token
          (%token-ending-before-position
           tokens
           (if current-word
               (%completion-word-start current-word)
               cursor))))
    (and previous-token
         (%redirection-token-p previous-token))))

(defun %command-word (partial-input words)
  "Return the first non-assignment completion word in WORDS."
  (loop for word in words
        for source = (subseq partial-input
                             (%completion-word-start word)
                             (%completion-word-end word))
        unless (nshell.domain.parsing:shell-assignment-word-p source)
          return word))

(defun %argument-word-values-after-command (words command-word)
  (when command-word
    (loop with seen-command-p = nil
          for word in words
          if (eq word command-word)
            do (setf seen-command-p t)
          else
            when seen-command-p
              collect (%completion-word-value word))))

(defun %latest-completion-word (words)
  (loop for word in words
        finally (return word)))

(defun %current-completion-word-at-cursor (words cursor)
  (let ((last-word (%latest-completion-word words)))
    (and last-word
         (= cursor (%completion-word-end last-word))
         last-word)))

(defun %analyze-completion-input (partial-input)
  (let* ((tokenization (nshell.domain.parsing:tokenize partial-input))
         (tokens (nshell.domain.parsing:tokenization-result-tokens tokenization))
         (cursor (length partial-input))
         (segment-tokens (%command-segment-tokens tokens))
         (words (%shell-completion-words segment-tokens))
         (current-word (%current-completion-word-at-cursor words cursor))
         (command-word (%command-word partial-input words)))
    (%make-completion-input-analysis partial-input
                                     cursor
                                     segment-tokens
                                     words
                                     current-word
                                     command-word)))

(defun %completion-command-position-p (command-word current-word cursor)
  (or (null command-word)
      (and (eq current-word command-word)
           (= cursor (%completion-word-end command-word)))))

(defun %completion-analysis-command-position-p (analysis)
  (%completion-command-position-p
   (%completion-input-analysis-command-word analysis)
   (%completion-input-analysis-current-word analysis)
   (%completion-input-analysis-cursor analysis)))

(defun %completion-analysis-command (analysis)
  (let ((command-word (%completion-input-analysis-command-word analysis)))
    (if command-word
        (%completion-word-value command-word)
        "")))

(defun %completion-analysis-argument-prefix (analysis command-position-p)
  (let ((current-word (%completion-input-analysis-current-word analysis)))
    (if (and current-word
             (not command-position-p))
        (%completion-word-value current-word)
        "")))

(defun %completion-analysis-argument-words (analysis)
  (%argument-word-values-after-command
   (%completion-input-analysis-words analysis)
   (%completion-input-analysis-command-word analysis)))

(defun %completion-analysis-redirection-target-p (analysis)
  (%redirection-target-position-p
   (%completion-input-analysis-segment-tokens analysis)
   (%completion-input-analysis-current-word analysis)
   (%completion-input-analysis-cursor analysis)))

(defun %completion-context-from-analysis (analysis)
  (let* ((command-position-p (%completion-analysis-command-position-p analysis))
         (command (%completion-analysis-command analysis))
         (argument-prefix
           (%completion-analysis-argument-prefix analysis command-position-p))
         (argument-words (%completion-analysis-argument-words analysis))
         (redirection-target-p
           (%completion-analysis-redirection-target-p analysis)))
    (%make-completion-context
     :command command
     :argument-prefix argument-prefix
     :argument-words argument-words
     :command-position-p command-position-p
     :redirection-target-p redirection-target-p)))

(defun completion-context-for (partial-input)
  (%completion-context-from-analysis
   (%analyze-completion-input partial-input)))
(defun %completion-scan-source (scan-result)
  (let* ((tokens (nshell.domain.parsing:scan-result-tokens scan-result))
         (length (loop for token in tokens
                       maximize (second (nshell.domain.parsing:scan-token-span token))
                         into maximum
                       finally (return (or maximum 0))))
         (source (make-string length :initial-element #\Space)))
    (dolist (token tokens source)
      (let ((span (nshell.domain.parsing:scan-token-span token)))
        (replace source
                 (nshell.domain.parsing:scan-token-text token)
                 :start1 (first span)
                 :end1 (second span))))))
(defun %completion-scan-segment-prefix (scan-result source cursor)
  (let* ((tokens (nshell.domain.parsing:scan-result-tokens scan-result))
         (stack nil)
         (depth 0))
    (dolist (token tokens)
      (let* ((span (nshell.domain.parsing:scan-token-span token))
             (start (first span))
             (kind (nshell.domain.parsing:scan-token-kind token)))
        (when (>= start cursor)
          (return))
        (case kind
          (:delimiter-open
           (push (second span) stack)
           (incf depth))
          (:delimiter-close
           (when stack
             (pop stack)
             (decf depth))))))
    (let ((target-depth depth)
          (segment-start (car stack)))
      (unless segment-start
        (return-from %completion-scan-segment-prefix
          (subseq source 0 cursor)))
      (setf depth 0)
      (dolist (token tokens)
        (let* ((span (nshell.domain.parsing:scan-token-span token))
               (start (first span))
               (end (second span))
               (kind (nshell.domain.parsing:scan-token-kind token))
               (reader-context
                 (nshell.domain.parsing:scan-token-reader-context token)))
          (when (>= start cursor)
            (return))
          (case kind
            (:delimiter-open
             (incf depth))
            (:delimiter-close
             (decf depth))
            (otherwise
             (when (and (= depth target-depth)
                        (eq reader-context :command-island))
               (cond
                 ((eq kind :command-head)
                  (setf segment-start start))
                 ((member kind
                          '(:pipeline :pipeline-stderr :sequence-separator
                            :and :or :background)
                          :test #'eq)
                  (setf segment-start end))))))))
      (subseq source segment-start cursor))))
(defun %value-pipeline-text-before (source cursor)
  "The text before CURSOR when it ends at a stage position of a (-> ...) form."
  (let ((text (subseq source 0 cursor)))
    (when (nth-value 2 (%pipeline-stage-position text))
      text)))

(defun completion-context-for-scan (scan-result cursor)
  (let* ((source (%completion-scan-source scan-result))
         (tokens (nshell.domain.parsing:scan-result-tokens scan-result))
         (role (nshell.domain.parsing:scan-result-cursor-role scan-result)))
    (unless (and (integerp cursor)
                 (<= 0 cursor (length source)))
      (error "CURSOR must be an offset into the scanned source."))
    (if (not (member role '(:command-head :argument :redirect-target)
                     :test #'eq))
        (%make-completion-context
         :value-pipeline-text (%value-pipeline-text-before source cursor))
        (let* ((sexp-context-p
                 (or (some (lambda (token)
                             (member
                              (nshell.domain.parsing:scan-token-reader-context token)
                              '(:host-form :command-island)
                              :test #'eq))
                           tokens)
                     (let ((first-nonwhite
                             (position-if-not
                              (lambda (character)
                                (find character
                                      '(#\Space #\Tab #\Newline #\Return)))
                              source)))
                       (and first-nonwhite
                            (char= (char source first-nonwhite) #\()))))
               (prefix (if sexp-context-p
                           (%completion-scan-segment-prefix
                            scan-result source cursor)
                           (subseq source 0 cursor)))
               (context
                 (%completion-context-from-analysis
                  (%analyze-completion-input prefix))))
          (if (eq role :command-head)
              (%make-completion-context
               :command (completion-context-command context)
               :command-position-p t
               :value-pipeline-text (%value-pipeline-text-before source cursor))
              (%make-completion-context
               :command (completion-context-command context)
               :argument-prefix
               (completion-context-argument-prefix context)
               :argument-words
               (completion-context-argument-words context)
               :command-position-p
               (and (eq role :argument)
                    (completion-context-command-position-p context))
               :redirection-target-p
               (or (eq role :redirect-target)
                   (completion-context-redirection-target-p context))
               :value-pipeline-text (%value-pipeline-text-before source cursor)))))))
