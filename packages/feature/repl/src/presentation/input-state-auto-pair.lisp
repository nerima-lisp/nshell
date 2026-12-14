;;; Auto-pairing of parentheses for the pure input reducer (ux/U8).
;;; Active only in an s-expression line: never in a bare-line, a string, a
;;; comment or after a character prefix.

(in-package #:nshell.presentation)

(defvar *auto-pair-enabled* t
  "When true, typing ( in an s-expression line also inserts the closing ).")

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

(defun %auto-pair-balanced-p (text)
  (let ((scan (%auto-pair-scan text)))
    (and scan
         (eq :complete (nshell.domain.parsing:scan-result-status scan)))))

(defun %auto-pair-open-allowed-p (buffer cursor)
  (let ((next (and (< cursor (length buffer)) (char buffer cursor))))
    (and (or (null next)
             (member next '(#\Space #\Tab #\Newline #\Return #\))))
         (%auto-pair-sexp-text-p
          (concatenate 'string (subseq buffer 0 cursor) "("
                       (subseq buffer cursor)))
         (not (%auto-pair-literal-context-p (subseq buffer 0 cursor))))))

(defun %auto-pair-skip-allowed-p (buffer cursor)
  (and (< cursor (length buffer))
       (char= (char buffer cursor) #\))
       (%auto-pair-sexp-text-p buffer)
       (let ((prefix (subseq buffer 0 cursor)))
         (and (not (%auto-pair-literal-context-p prefix))
              (%auto-pair-open-delimiter-p prefix)))
       (%auto-pair-balanced-p buffer)))

(defun insert-char-with-auto-pair (state ch)
  "Insert CH at the cursor, adding a closing parenthesis after an opening one
and stepping over a closing one that is already there."
  (let ((buffer (input-state-buffer state))
        (cursor (input-state-cursor-pos state)))
    (cond
      ((not *auto-pair-enabled*)
       (insert-char-with-abbreviation-expansion state ch))
      ((and (char= ch #\() (%auto-pair-open-allowed-p buffer cursor))
       (multiple-value-bind (opened output)
           (insert-char-with-abbreviation-expansion state ch)
         (multiple-value-bind (closed closed-output)
             (insert-char-at-cursor opened #\))
           (values (move-cursor-clearing-suggestion closed -1)
                   (or closed-output output)))))
      ((and (char= ch #\)) (%auto-pair-skip-allowed-p buffer cursor))
       (move-cursor-clearing-suggestion state 1))
      (t (insert-char-with-abbreviation-expansion state ch)))))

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
