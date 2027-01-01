(in-package #:nshell.presentation)


(defun autosuggest-token-prefix (input scan-result)
  (let* ((cursor (length input))
         (role (nshell.domain.parsing:scan-result-cursor-role scan-result))
         (wanted-kinds
           (case role
             (:command-head '(:command-head))
             ((:argument :redirect-target)
              '(:command-head :argument :string :here-doc-delimiter))
             (t nil)))
         (token
           (and wanted-kinds
                (find-if
                 (lambda (candidate)
                   (let ((span (nshell.domain.parsing:scan-token-span candidate)))
                     (and (= (second span) cursor)
                          (member (nshell.domain.parsing:scan-token-kind candidate)
                                  wanted-kinds
                                  :test #'eq))))
                 (nshell.domain.parsing:scan-result-tokens scan-result)
                 :from-end t))))
    (if (null token)
        (values "" nil nil nil)
        (let* ((span (nshell.domain.parsing:scan-token-span token))
               (start (first span))
               (end (second span))
               (kind (nshell.domain.parsing:scan-token-kind token))
               (quote-character
                 (and (eq kind :string)
                      (< start end)
                      (member (char input start) '(#\" #\') :test #'char=)
                      (char input start)))
               (quote-context
                 (and quote-character
                      (if (char= quote-character #\') :single :double)))
               (prefix-start (if quote-context (1+ start) start))
               (raw-prefix (subseq input prefix-start cursor))
               (closed-quoted-p
                 (and quote-context
                      (%autosuggest-closed-quoted-token-p input start end)))
               (unsupported-string-fragment-p
                 (and (eq kind :string) (null quote-context))))
          (values (%completion-unescape-token
                   raw-prefix
                   :quote-context quote-context)
                  quote-context
                  closed-quoted-p
                  unsupported-string-fragment-p)))))

(defun %autosuggest-closed-quoted-token-p (input start end)
  ;; A closed quoted token needs at least two characters: an opening quote and a
  ;; matching closing quote.  A lone quote (end - start = 1) is still open.
  (and (< (1+ start) end)
       (member (char input start) '(#\" #\') :test #'char=)
       (char= (char input start) (char input (1- end)))))

(defun %autosuggest-option-like-candidate-p (candidate prefix)
  (%completion-option-like-name-p
   (nshell.domain.completion:candidate-text candidate)
   (nshell.domain.completion:candidate-kind candidate)
   prefix))

(defun completion-suggestion
    (knowledge-base input scan-result &key path
                                        (filesystem (nshell.infrastructure.acl:make-host-filesystem))
                                        alias-table function-table
                                        variable-names directory home-directory process-ids)
  (when (and knowledge-base
             (not (nshell.domain.parsing:shell-input-blank-p input)))
    (ignore-errors
      (multiple-value-bind (prefix quote-context closed-quoted-p
                            unsupported-string-fragment-p)
          (autosuggest-token-prefix input scan-result)
        (unless (or closed-quoted-p unsupported-string-fragment-p
                    ;; fish suggests no git subcommand from completions.
                    (nshell.domain.completion:completion-git-subcommand-word-p input))
          (let* ((paths-allowed-p
                   (or (string/= prefix "")
                       (nshell.domain.completion:completion-empty-word-suggests-path-p input)))
                 (option-terminated-p
                   (%completion-after-option-terminator-p
                    input
                    (completion-token-slice-start
                     (%completion-token-bounds input (length input)))))
                 (candidates
                   (remove-if-not
                    (lambda (candidate)
                      (and (nshell.domain.completion:candidate-prefix-match-p
                            prefix candidate)
                           (or paths-allowed-p
                               (not (member
                                     (nshell.domain.completion:candidate-kind candidate)
                                     '(:file :directory))))
                           ;; A suggestion only appends, so it cannot put ./
                           ;; before a dash that is already typed.
                           (or option-terminated-p
                               (string= prefix "")
                               (not (%autosuggest-option-like-candidate-p
                                     candidate prefix)))))
                    ;; fish reads no commits while typing.
                    (let ((nshell.domain.completion::*git-revision-lister* nil)
                          (nshell.domain.completion::*tool-name-completion-enabled* nil))
                      (%ui-completion-candidates
                       #'nshell.domain.completion:complete
                       knowledge-base
                       input
                       :path path
                       :filesystem filesystem
                       :alias-table alias-table
                       :function-table function-table
                       :variable-names variable-names
                       :directory directory
                       :home-directory home-directory
                       :process-ids process-ids))))
                 (text (if (or (null candidates)
                               (some (lambda (candidate)
                                       (member
                                        (nshell.domain.completion:candidate-kind candidate)
                                        '(:file :directory)
                                        :test #'eq))
                                     candidates))
                           (and candidates
                                (nshell.domain.completion:candidate-text
                                 (first candidates)))
                           (nshell.presentation::completion-common-prefix
                            candidates))))
            (when (and text
                       (<= (length prefix) (length text))
                       (string-equal prefix text :end2 (length prefix))
                       (< (length prefix) (length text)))
              (let ((escaped-prefix
                      (%completion-insertion-text
                       prefix
                       :quote-context quote-context))
                    (escaped-text
                      (%completion-insertion-text
                       text
                       :quote-context quote-context)))
                (cond
                  ((string/= prefix "")
                   (subseq escaped-text (length escaped-prefix)))
                  ((and (not option-terminated-p)
                        (%autosuggest-option-like-candidate-p
                         (first candidates) prefix))
                   (concatenate 'string "./" escaped-text))
                  (t
                   (%completion-literal-lead-text escaped-text quote-context)))))))))))


(defun %file-redirect-pending-p (scan-result)
  "True when the last redirection of SCAN-RESULT takes a file, not a here-doc
delimiter, a here-string or a file descriptor."
  (let ((token (find :redirect (nshell.domain.parsing:scan-result-tokens scan-result)
                     :key #'nshell.domain.parsing:scan-token-kind
                     :from-end t)))
    (and token
         (let ((operator (nshell.domain.parsing:scan-token-text token)))
           (not (or (search "<<" operator)
                    (char= (char operator (1- (length operator))) #\&)))))))

(defun %awaiting-redirect-target-p (input scan-result)
  "True when the only thing wrong with INPUT is that it ends before a redirect target."
  (and (eq (nshell.domain.parsing:scan-result-cursor-role scan-result)
           :redirect-target)
       (equal (nshell.domain.parsing:scan-result-invalid-span scan-result)
              (list (length input) (length input)))
       (%file-redirect-pending-p scan-result)
       (every (lambda (diagnostic)
                (member (nshell.domain.parsing:parse-diagnostic-kind diagnostic)
                        '(:missing-redirection-target :unclosed-block)
                        :test #'eq))
              (nshell.domain.parsing:parse-errors
               (nshell.domain.parsing:parse-command-line input)))))

(defun %suggestion-scan-result (input)
  "Return INPUT's scan result when a suggestion may follow its cursor, or NIL."
  (unless (nshell.domain.parsing:shell-input-blank-p input)
    (let ((scan-result
            (handler-case
                (nshell.domain.parsing:scan-input input)
              (error () nil))))
      (when (and scan-result
                 (or (not (eq (nshell.domain.parsing:scan-result-status scan-result)
                              :invalid))
                     (%awaiting-redirect-target-p input scan-result))
                 (not (some
                       (lambda (token)
                         (let ((span (nshell.domain.parsing:scan-token-span token)))
                           (and (member
                                (nshell.domain.parsing:scan-token-kind token)
                                '(:line-comment :block-comment)
                                :test #'eq)
                                (<= (first span) (length input) (second span)))))
                       (nshell.domain.parsing:scan-result-tokens scan-result)))
                 (member
                  (nshell.domain.parsing:scan-result-cursor-role scan-result)
                  '(:command-head :argument :redirect-target)
                  :test #'eq))
        scan-result))))

(defun %command-word-at (tokens)
  "The text of the command word starting at TOKENS, past blanks and leading
assignments, or NIL when the command has none."
  (dolist (token tokens nil)
    (case (nshell.domain.parsing:scan-token-kind token)
      (:whitespace)
      ((:command-head :argument :string :escaped-symbol)
       (let ((text (nshell.domain.parsing:scan-token-text token)))
         (unless (nshell.domain.parsing:shell-assignment-word-p text)
           (return text))))
      (t (return nil)))))

(defun %fragment-needs-expansion-p (fragment)
  "True when an unescaped character of FRAGMENT may expand when the word runs."
  (let ((special (case (nshell.domain.parsing:command-fragment-quote-style fragment)
                   (:single "")
                   (:double "$`")
                   (t "$*?~(){}`")))
        (escaped (nshell.domain.parsing:command-fragment-escaped-positions fragment)))
    (loop for character across (nshell.domain.parsing:command-fragment-value fragment)
          for position from 0
          thereis (or (char= character #\Newline)
                      (and (find character special)
                           (not (member position escaped)))))))

(defun %literal-command-name (word)
  "The command name the source text WORD spells once its quotes and escapes are
removed, or NIL when WORD is incomplete, empty, or needs expansion."
  (let* ((result (nshell.domain.parsing:tokenize word))
         (tokens (nshell.domain.parsing:tokenization-result-tokens result))
         (fragments (loop for token in tokens
                          append (nshell.domain.parsing:token-fragments token))))
    (when (and (not (nshell.domain.parsing:tokenization-result-incomplete-p result))
               (every (lambda (token)
                        (and (eq (nshell.domain.parsing:token-type token) :word)
                             (nshell.domain.parsing:token-fragments token)))
                      tokens)
               (notany #'%fragment-needs-expansion-p fragments))
      (let ((name (apply #'concatenate 'string
                         (mapcar #'nshell.domain.parsing:command-fragment-value
                                 fragments))))
        (and (plusp (length name)) name)))))

(defun %unknown-command-line-p (text resolvable-p)
  "True when RESOLVABLE-P rejects the name any command word of the line TEXT
spells. A word that needs expansion is never called unknown."
  (let ((scan-result (handler-case (nshell.domain.parsing:scan-input text)
                       (error () nil))))
    (and scan-result
         (loop for tail on (nshell.domain.parsing:scan-result-tokens scan-result)
               thereis
               (and (eq (nshell.domain.parsing:scan-token-kind (first tail))
                        :command-head)
                    (let* ((word (%command-word-at tail))
                           (name (and word (%literal-command-name word))))
                      (and name
                           (not (funcall resolvable-p name)))))))))

(defun compute-history-suggestion (history input &key directory)
  "The history part of COMPUTE-SUGGESTION: an in-memory search with no I/O."
  (when (%suggestion-scan-result input)
    (nshell.application:history-suggestion
     history input
     :cwd directory
     :unknown-command-line-p
     (lambda (text) (%unknown-command-line-p text #'%repl-command-kind)))))

(defun compute-suggestion
    (history input &key knowledge-base path
                         (filesystem (nshell.infrastructure.acl:make-host-filesystem))
                         alias-table function-table
                         variable-names directory home-directory process-ids)
  (let ((scan-result (%suggestion-scan-result input)))
    (when scan-result
      ;; This runs on the suggestion worker too, so it resolves names from its
      ;; arguments instead of the session's memoized lookup.
      (multiple-value-bind (suggestion replacement)
          (nshell.application:history-suggestion
           history input
           :cwd directory
           :unknown-command-line-p
           (lambda (text)
             (%unknown-command-line-p
              text
              (lambda (name)
                (%repl-snapshot-command-p
                 name path alias-table function-table)))))
        (if suggestion
            (values suggestion replacement)
            (completion-suggestion knowledge-base input scan-result
                                   :path path :filesystem filesystem
                                   :alias-table alias-table
                                   :function-table function-table
                                   :variable-names variable-names
                                   :directory directory
                                   :home-directory home-directory
                                   :process-ids process-ids))))))


(defun accept-suggestion (input suggestion)
  (concatenate 'string input suggestion))
