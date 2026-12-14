(in-package #:nshell.domain.completion)

;;; Command argument grammar (proposal/06 E).
;;;
;;; The arguments of one resolved command are a DCG over words.  The lexicon is
;;; the HAS-FLAG and EXCLUSIVE-GROUP facts that KB-ADD-COMMAND asserts for the
;;; catalog, the generated external-command data and parsed --help text alike,
;;; so all three sources share this one definition.
;;;
;;;   command_args(Cmd, Seen) --> [].
;;;   command_args(Cmd, Seen) --> [W], { has_flag(Cmd, W), \+ blocked(Cmd, W, Seen) },
;;;                               command_args(Cmd, [W|Seen]).
;;;   command_args(Cmd, Seen) --> [W], { \+ has_flag(Cmd, W) }, command_args(Cmd, Seen).
;;;
;;; The last clause consumes operands, option values and subcommand words.  A
;;; flag that an exclusive peer already excludes is the only word the grammar
;;; rejects, so the next-token check below hides exactly those flags.

(defparameter *grammar-max-inferences* nshell.feature.kb:*classify-max-inferences*
  "Inference budget of one argument-grammar query: the knowledge-base budget
the safety rules use (P1-5).  The wall-clock deadline is
NSHELL.FEATURE.KB:*CLASSIFY-DEADLINE-SECONDS* likewise.")

(defparameter +command-argument-grammar-rules+
  '(;; Sentinels about :NONE, which names no command: they define the predicates
    ;; for a knowledge base that has no flag or group yet, so the grammar's
    ;; lookups fail instead of raising existence_error.
    ((has-flag :none ""))
    ((exclusive-group :none ()))
    ((grammar-blocked ?cmd ?word ?seen)
     (exclusive-group ?cmd ?group) (member ?word ?group)
     (member ?selected ?seen) (member ?selected ?group))
    ;; typed_flags(Cmd, Seen0, Words, Seen): the flags among the typed Words
    ;; that the grammar accepts, newest first.  A flag its exclusive peer
    ;; excludes is dropped, so one such word does not hide later candidates.
    ((typed-flags ?cmd ?seen () ?seen))
    ((typed-flags ?cmd ?seen (?word . ?rest) ?out)
     (has-flag ?cmd ?word) (not (grammar-blocked ?cmd ?word ?seen))
     (typed-flags ?cmd (?word . ?seen) ?rest ?out))
    ((typed-flags ?cmd ?seen (?word . ?rest) ?out)
     (has-flag ?cmd ?word) (grammar-blocked ?cmd ?word ?seen)
     (typed-flags ?cmd ?seen ?rest ?out))
    ((typed-flags ?cmd ?seen (?word . ?rest) ?out)
     (not (has-flag ?cmd ?word)) (typed-flags ?cmd ?seen ?rest ?out))
    ((command-args ?cmd ?seen ?words ?words))
    ((command-args ?cmd ?seen (?word . ?rest) ?out)
     (has-flag ?cmd ?word) (not (grammar-blocked ?cmd ?word ?seen))
     (command-args ?cmd (?word . ?seen) ?rest ?out))
    ((command-args ?cmd ?seen (?word . ?rest) ?out)
     (not (has-flag ?cmd ?word)) (command-args ?cmd ?seen ?rest ?out)))
  "Clauses of the argument grammar, each (HEAD . BODY).")

(defun %assert-command-argument-grammar! (kb)
  (dolist (spec +command-argument-grammar-rules+ kb)
    (assert-rule! kb (%make-rule-from-spec spec))))

(defun %grammar-word (word)
  "The option name of WORD: the text before = when WORD is an option."
  (let ((separator (position #\= word)))
    (if (and separator (%starts-with-p "-" word))
        (subseq word 0 separator)
        word)))

(defun %grammar-accepted-prefix (rulebase command words)
  "The flags among WORDS the grammar accepts, oldest first, from one query."
  (let ((solution (cl-prolog-kit:query-prolog-first
                   rulebase (list 'typed-flags command '() words '?flags)
                   :max-inferences *grammar-max-inferences*
                   :deadline (cl-prolog-kit:prolog-deadline-after
                              nshell.feature.kb:*classify-deadline-seconds*))))
    (reverse (cl-prolog-kit:solution-binding '?flags solution))))

(defun kb-grammar-filter-tokens (kb command typed-words candidates)
  "Return the strings of CANDIDATES that may follow TYPED-WORDS in COMMAND's
argument grammar, in order.  When the P1-5 inference budget or deadline runs
out, return CANDIDATES unfiltered: an unfiltered list only offers a flag the
grammar would have hidden, while an empty one hides every flag."
  (let ((rulebase (completion-rulebase kb)))
    (handler-case
        (cl-prolog-kit:phrase-filter-candidates
         rulebase (list 'command-args command '())
         (%grammar-accepted-prefix
          rulebase command (mapcar #'%grammar-word typed-words))
         candidates
         :max-inferences *grammar-max-inferences*
         :deadline (cl-prolog-kit:prolog-deadline-after
                    nshell.feature.kb:*classify-deadline-seconds*))
      (cl-prolog-kit:prolog-resource-error () candidates))))
