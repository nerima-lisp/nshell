;;; Auto-pairing for the pure input reducer (ux/U8).
;;; A bare-line follows fish's autopair plugin.  In an s-expression line
;;; parentheses pair only outside strings, comments and character literals, and
;;; ' stays the reader's quote.

(in-package #:nshell.presentation)

(defvar *auto-pair-enabled* t
  "When true, an opening delimiter also inserts its closer, and Backspace between
the two removes both.")

(defun %auto-pair-closer (character)
  (case character
    (#\( #\))
    (#\[ #\])
    (#\{ #\})
    ((#\" #\') character)))

(defun %auto-pair-sexp-text-p (text)
  "True when the first non-blank character of TEXT is an opening parenthesis."
  (let ((first (position-if-not
                (lambda (character)
                  (member character '(#\Space #\Tab #\Newline #\Return)))
                text)))
    (and first (char= (char text first) #\())))

(defun %auto-pair-scan (text)
  (ignore-errors
   (nshell.domain.parsing:scan-input
    text
    :reader-context :sexp
    :head-classifier (lambda (head)
                       (declare (ignore head))
                       :host-form))))

(defun %auto-pair-string-open-p (token-text)
  "True when the string token TOKEN-TEXT has no closing quote."
  (let ((length (length token-text)))
    (or (< length 2)
        (char/= (char token-text (1- length)) #\")
        (oddp (loop for index downfrom (- length 2) to 0
                    while (char= (char token-text index) #\\)
                    count t)))))

(defun %auto-pair-literal-context-p (prefix)
  "True when text typed after PREFIX is string, comment or character data."
  (let* ((scan (%auto-pair-scan prefix))
         (token (and scan (car (last (nshell.domain.parsing:scan-result-tokens
                                      scan))))))
    (and token
         (= (second (nshell.domain.parsing:scan-token-span token))
            (length prefix))
         (let ((text (nshell.domain.parsing:scan-token-text token)))
           (case (nshell.domain.parsing:scan-token-kind token)
             (:string (%auto-pair-string-open-p text))
             (:line-comment t)
             (:block-comment (not (and (>= (length text) 4)
                                       (string= "|#" text
                                                :start2 (- (length text) 2)))))
             (:character-literal
              (and (>= (length text) 2)
                   (string= "#\\" text :start2 (- (length text) 2))))
             (t nil))))))

(defun %auto-pair-open-delimiter-p (prefix)
  (let ((scan (%auto-pair-scan prefix)))
    (and scan
         (nshell.domain.parsing:scan-result-open-delimiters scan)
         t)))

(defun %auto-pair-before-boundary-p (buffer cursor)
  "True when nothing, a blank or a closer follows CURSOR."
  (or (= cursor (length buffer))
      (find (char buffer cursor) '(#\Space #\Newline #\) #\] #\} #\" #\'))))

(defun %auto-pair-open-allowed-p (buffer cursor)
  (if (%auto-pair-sexp-text-p
       (concatenate 'string (subseq buffer 0 cursor) "("
                    (subseq buffer cursor)))
      (let ((next (and (< cursor (length buffer)) (char buffer cursor))))
        (and (or (null next)
                 (member next '(#\Space #\Tab #\Newline #\Return #\))))
             (not (%auto-pair-literal-context-p (subseq buffer 0 cursor)))))
      (%auto-pair-before-boundary-p buffer cursor)))

(defun %auto-pair-skip-allowed-p (buffer cursor)
  (and (< cursor (length buffer))
       (char= (char buffer cursor) #\))
       (or (not (%auto-pair-sexp-text-p buffer))
           (let ((prefix (subseq buffer 0 cursor)))
             (and (not (%auto-pair-literal-context-p prefix))
                  (%auto-pair-open-delimiter-p prefix))))))

(defun %auto-pair-after-boundary-p (buffer cursor)
  "True when nothing, a blank or an opener precedes CURSOR."
  (or (zerop cursor)
      (find (char buffer (1- cursor))
            '(#\Space #\Newline #\( #\[ #\{ #\" #\'))))

(defun %auto-pair-literal-in-sexp-p (buffer cursor)
  (and (%auto-pair-sexp-text-p buffer)
       (%auto-pair-literal-context-p (subseq buffer 0 cursor))))

(defun %auto-pair-quote-action (buffer cursor ch)
  "How typing the quote CH acts: :STEP over it, :PAIR it or only :INSERT it."
  (cond ((and (char= ch #\') (%auto-pair-sexp-text-p buffer)) :insert)
        ((oddp (count ch buffer)) :insert)
        ((and (< cursor (length buffer)) (char= (char buffer cursor) ch)) :step)
        ((%auto-pair-literal-in-sexp-p buffer cursor) :insert)
        ((and (%auto-pair-after-boundary-p buffer cursor)
              (%auto-pair-before-boundary-p buffer cursor))
         :pair)
        (t :insert)))

(defun %auto-pair-action (buffer cursor ch)
  (case ch
    (#\( (if (%auto-pair-open-allowed-p buffer cursor) :pair :insert))
    (#\) (if (%auto-pair-skip-allowed-p buffer cursor) :step :insert))
    ((#\[ #\{)
     ;; Completion reads ${NAME up to the cursor, so its brace stays single.
     (if (and (not (and (char= ch #\{)
                        (plusp cursor)
                        (char= (char buffer (1- cursor)) #\$))) (%auto-pair-before-boundary-p buffer cursor)
              (not (%auto-pair-literal-in-sexp-p buffer cursor)))
         :pair
         :insert))
    ((#\] #\})
     (if (and (< cursor (length buffer)) (char= (char buffer cursor) ch))
         :step
         :insert))
    ((#\" #\') (%auto-pair-quote-action buffer cursor ch))
    (otherwise :insert)))

(defun insert-char-with-auto-pair (state ch)
  "Insert CH at the cursor, adding a closer after an opener and stepping over a
closer that is already there."
  (let ((buffer (input-state-buffer state))
        (cursor (input-state-cursor-pos state)))
    (ecase (if *auto-pair-enabled*
               (%auto-pair-action buffer cursor ch)
               :insert)
      (:insert (insert-char-with-abbreviation-expansion state ch))
      (:step (move-cursor-clearing-suggestion state 1))
      (:pair
       (multiple-value-bind (opened output)
           (insert-char-with-abbreviation-expansion state ch)
         (multiple-value-bind (closed closed-output)
             (insert-char-at-cursor opened (%auto-pair-closer ch))
           (values (move-cursor-clearing-suggestion closed -1)
                   (or closed-output output))))))))

(defun backspace-with-auto-pair (state)
  "Delete the character before the cursor, and between the two halves of a pair
also the closer, as fish's autopair does."
  (let ((buffer (input-state-buffer state))
        (cursor (input-state-cursor-pos state)))
    (if (and *auto-pair-enabled*
             (< 0 cursor (length buffer))
             (eql (char buffer cursor)
                  (%auto-pair-closer (char buffer (1- cursor)))))
        (backspace-before-cursor (nth-value 0 (delete-char-at-cursor state)))
        (backspace-before-cursor state))))

(defun auto-pair-enter-splits-form-p (buffer cursor)
  "True when Enter at CURSOR should open a new line inside the form instead of
running it: the text after the cursor is only closing parentheses (as auto-pair
leaves them) and the text before it still has an open form."
  (let ((suffix (string-trim '(#\Space #\Tab) (subseq buffer cursor))))
    (and *auto-pair-enabled*
         (plusp (length suffix))
         (every (lambda (character) (char= character #\))) suffix)
         (%auto-pair-sexp-text-p buffer)
         (let ((prefix (subseq buffer 0 cursor)))
           (and (not (%auto-pair-literal-context-p prefix))
                (%auto-pair-open-delimiter-p prefix))))))
