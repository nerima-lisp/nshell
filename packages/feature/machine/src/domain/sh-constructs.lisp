(in-package #:nshell.feature.machine)

;;; Constructs of sh that a bare line reads without an error but gives another
;;; meaning, so a caller that writes sh by habit gets a wrong result instead of
;;; a diagnostic.  Machine runs refuse them before anything starts and point to
;;; the sh language.  S-expressions are skipped: a backquote, a brace or a word
;;; such as set has its Lisp or command meaning there.

(defun %sh-word-end (source start)
  "Return the end of the unquoted word at START."
  (or (position-if (lambda (character)
                     (find character '(#\Space #\Tab #\Newline #\Return #\; #\| #\&
                                       #\< #\> #\( #\) #\' #\" #\` #\$ #\\)))
                   source :start start)
      (length source)))

(defun %sh-next-word (source start)
  "Return the unquoted word after the blanks at START and its end, or NIL."
  (let ((begin (position-if-not (lambda (character) (find character '(#\Space #\Tab)))
                                source :start start)))
    (when begin
      (let ((end (%sh-word-end source begin)))
        (when (> end begin)
          (values (subseq source begin end) end))))))

(defun %sh-option-cluster-p (word letters)
  (and (> (length word) 1)
       (find (char word 0) "-+")
       (every (lambda (character) (find character letters)) (subseq word 1))))

(defun %sh-assignment-p (word)
  (let ((equals (and word (position #\= word))))
    (and equals (plusp equals)
         (every (lambda (c) (or (alphanumericp c) (char= c #\_))) (subseq word 0 equals)))))

(defun %sh-argument-end (source start)
  "Return the end of the argument that START is in, quotes and groups included."
  (let ((index start) (length (length source)))
    (loop while (< index length)
          do (let ((character (char source index)))
               (cond ((find character '(#\Space #\Tab #\Newline #\; #\| #\& #\)))
                      (return-from %sh-argument-end index))
                     ((char= character #\() (setf index (%sh-skip-parentheses source index)))
                     ((find character "'\"")
                      (setf index (1+ (or (position character source :start (1+ index))
                                          (1- length)))))
                     ((char= character #\\) (incf index 2))
                     (t (incf index)))))
    length))

(defun %sh-assignment-count (source start)
  "Return how many NAME=value arguments follow the one that START is in, and
true when no other argument does."
  (loop with at = (%sh-argument-end source start)
        with count = 0
        for next = (position-if-not (lambda (c) (find c '(#\Space #\Tab))) source
                                    :start (min at (length source)))
        do (cond ((or (null next) (find (char source next) '(#\Newline #\; #\| #\& #\# #\))))
                  (return (values count t)))
                 ((%sh-assignment-p (%sh-next-word source next))
                  (incf count)
                  (setf at (%sh-argument-end source next)))
                 (t (return (values count nil))))))

(defun %sh-command-construct (word source end)
  "Return the name of the sh construct the command WORD ending at END starts,
or NIL when a bare line runs it as sh does or reports an error."
  (cond
    ((member word '("{" "}") :test #'string=) "{ ...; }")
    ((member word '("[[" "trap" "local" "declare" "typeset" "readonly" "shopt" "shift"
                    "getopts" "let" "mapfile" "readarray" "return" ":" "times" "umask" "ulimit")
             :test #'string=)
     word)
    ((and (string= word "printf") (equal "-v" (%sh-next-word source end))) "printf -v")
    ((and (string= word "export")
          (< 1 (%sh-assignment-count source end)))
     "export A=... B=...")
    ((and (%sh-assignment-p word)
          (multiple-value-bind (count only-p) (%sh-assignment-count source end)
            (and only-p (plusp count))))
     "A=... B=...")
    ((string= word "echo")
     (let ((option (%sh-next-word source end)))
       (when (and option (char= #\- (char option 0)) (%sh-option-cluster-p option "neE"))
         (format nil "echo ~A" option))))
    ((string= word "set")
     (multiple-value-bind (option option-end) (%sh-next-word source end)
       (when (and option (%sh-option-cluster-p option "euxo"))
         (multiple-value-bind (operand operand-end) (%sh-next-word source option-end)
           ;; set -e NAME, set -x NAME and set -o pipefail are nshell's own forms.
           (unless (if (find #\o option)
                       (and (= (length option) 2) (equal operand "pipefail")
                            (null (%sh-next-word source operand-end)))
                       (and operand (not (find #\u option))
                            (not (%sh-option-cluster-p operand "euxovnET"))
                            (or (find (char operand 0) "-_") (alpha-char-p (char operand 0)))))
             (format nil "set ~A" option))))))))

(defun %sh-skip-parentheses (source start)
  "Return the index after the group opened at START, or the end of SOURCE, and
the index of the first semicolon in it that is written as sh writes one, after a
word, as in (cd a; ls), or NIL."
  (let ((depth 0) (quote nil) (index start) (length (length source)) (separator nil))
    (loop while (< index length)
          do (let ((character (char source index)))
               (cond ((char= character #\\) (incf index))
                     (quote (when (char= character quote) (setf quote nil)))
                     ((char= character #\") (setf quote character))
                     ;; A Lisp comment; the semicolon of (cd a; ls) is not one.
                     ((and (char= character #\;)
                           (or (= index start)
                               (find (char source (1- index)) '(#\Space #\Tab #\Newline #\;))))
                      (setf index (or (position #\Newline source :start index) length)))
                     ((and (char= character #\;) (null separator)
                           (char/= #\) (char source (1- index)))
                           (%sh-next-word source (1+ index)))
                      (setf separator index))
                     ((char= character #\() (incf depth))
                     ((and (char= character #\)) (zerop (decf depth)))
                      (return-from %sh-skip-parentheses (values (1+ index) separator)))))
             (incf index))
    (values length separator)))

(defun %sh-text-after-form (source)
  "Return the name, start and end of the first command that follows a top-level
S-expression of SOURCE after one semicolon, as in (cd a); ls, or NIL.  sh runs
it, while Lisp drops it as a comment; a comment there takes two semicolons."
  (let ((index 0) (length (length source)))
    (flet ((line-end (start) (or (position #\Newline source :start start) length))
           (skip-blanks (start)
             (or (position-if-not (lambda (c) (find c '(#\Space #\Tab))) source :start start)
                 length)))
      (loop while (< index length)
            do (setf index (skip-blanks index))
               (cond ((>= index length))
                     ((char= #\( (char source index))
                      (let* ((end (multiple-value-bind (end separator)
                                      (%sh-skip-parentheses source index)
                                    (when separator
                                      (return-from %sh-text-after-form
                                        (values "(COMMAND; COMMAND)" separator (1+ separator))))
                                    (skip-blanks end)))
                             (next (and (< end length) (char= #\; (char source end))
                                        (skip-blanks (1+ end)))))
                        (when (and (< end length) (find (char source end) "|&"))
                          (return-from %sh-text-after-form
                            (values (format nil "(...) ~A COMMAND" (char source end))
                                    end (1+ end))))
                        (when (and next (< next length)
                                   (not (find (char source next) '(#\Newline #\Return #\;))))
                          (return-from %sh-text-after-form
                            (values "(...); COMMAND" end (line-end end))))
                        (setf index end)))
                     ((char= #\Newline (char source index)) (incf index))
                     (t (setf index (line-end index))))))))

(defun sh-only-construct (source &optional (defined-p (constantly nil)))
  "Return the name, start and end of the first construct in the bare line
SOURCE that sh gives a meaning nshell does not, or NIL.  A command name that
DEFINED-P is true of is the user's own."
  (when (eq :sexp (nshell.domain.parsing:submission-reader-context source))
    (return-from sh-only-construct (%sh-text-after-form source)))
  (let ((index 0)
        (length (length source))
        ;; The enclosing quote and $( contexts, innermost first.
        (contexts '())
        (command-p t)
        (word-start-p t))
    (flet ((found (name start end)
             (return-from sh-only-construct (values name start (min end length))))
           (peek (offset)
             (let ((at (+ index offset))) (and (< at length) (char source at)))))
      (loop while (< index length)
            do (let ((character (char source index))
                     (double-p (eq (first contexts) :double)))
                 (cond
                   ((char= character #\\)
                    (when (eql (peek 1) #\Newline)
                      (found "a line continuation" index (+ index 2)))
                    (incf index 2)
                    (setf command-p nil word-start-p nil))
                   ((char= character #\`)
                    (found "`...`" index (1+ index)))
                   ((and (char= character #\$) (eql (peek 1) #\{))
                    (found "${...}" index
                           (1+ (or (position #\} source :start index) (1- length)))))
                   ((and (char= character #\$) (peek 1)
                         (or (digit-char-p (peek 1)) (find (peek 1) "#$-")))
                    (found (format nil "$~A" (peek 1)) index (+ index 2)))
                   ((and (char= character #\$) (%sh-special-variable source (1+ index)))
                    (let ((name (%sh-special-variable source (1+ index))))
                      (found (format nil "$~A" name) index (+ index 1 (length name)))))
                   ((and (char= character #\") (not double-p)
                         (eq (first contexts) :substitution) (member :double contexts))
                    (found "\"$(... \"...\")\"" index (1+ index)))
                   ((and (char= character #\$) (eql (peek 1) #\())
                    (cond ((eql (peek 2) #\()
                           (setf index (%sh-skip-parentheses source (1+ index))
                                 command-p nil word-start-p nil))
                          (t (push :substitution contexts)
                             (incf index 2)
                             (setf command-p t word-start-p t))))
                   (double-p
                    (when (char= character #\") (pop contexts))
                    (incf index)
                    (setf command-p nil word-start-p nil))
                   ((char= character #\")
                    (push :double contexts)
                    (incf index))
                   ((char= character #\')
                    (setf index (1+ (or (position #\' source :start (1+ index))
                                        (1- length)))
                          command-p nil word-start-p nil))
                   ((and (find character "<>") (eql (peek 1) #\())
                    (push :substitution contexts)
                    (incf index 2)
                    (setf command-p t word-start-p t))
                   ((char= character #\()
                    (setf index (%sh-skip-parentheses source index)
                          command-p nil word-start-p nil))
                   ((char= character #\))
                    (when (eq (first contexts) :substitution) (pop contexts))
                    (incf index)
                    (setf command-p nil word-start-p nil))
                   ((find character '(#\Newline #\; #\| #\&))
                    ;; The & of 2>&1 and &> separates no commands.
                    (setf command-p (not (and (char= character #\&)
                                              (or (eql (peek 1) #\>)
                                                  (and (plusp index)
                                                       (find (char source (1- index)) "<>")))))
                          word-start-p t)
                    (incf index))
                   ((find character '(#\Space #\Tab #\Return))
                    (setf word-start-p t)
                    (incf index))
                   ((and word-start-p (char= character #\#))
                    (setf index (or (position #\Newline source :start index) length)))
                   ((and word-start-p command-p)
                    (let* ((end (max (1+ index) (%sh-word-end source index)))
                           (word (subseq source index end))
                           (name (unless (funcall defined-p word)
                                   (%sh-command-construct word source end)))
                           (assignment (position #\= word)))
                      (when name (found name index end))
                      (setf index end
                            word-start-p nil
                            ;; NAME=value stays in front of the command.
                            command-p (and assignment (plusp assignment) t))))
                   (t (incf index)
                      (setf word-start-p nil)))))
      nil)))

(defun %sh-special-variable (source start)
  "Return the name at START when it is a variable sh itself keeps, or NIL."
  (find-if (lambda (name)
             (let ((end (+ start (length name))))
               (and (<= end (length source))
                    (string= name source :start2 start :end2 end)
                    (or (= end (length source))
                        (not (or (alphanumericp (char source end))
                                 (char= #\_ (char source end))))))))
           '("RANDOM" "UID" "EUID" "PPID" "LINENO" "SECONDS" "BASHPID" "FUNCNAME")))

(defun sh-construct-message (name)
  (format nil "nshell does not read ~A as sh does; nothing was run" name))

(defun sh-language-fix (input)
  "Return the fix that runs INPUT unchanged in the sh language."
  (make-envelope-fix :input input
                     :why "run it as sh: lang \"sh\", or -c instead of --command"
                     :rule "machine/sh"
                     :lang "sh"))
