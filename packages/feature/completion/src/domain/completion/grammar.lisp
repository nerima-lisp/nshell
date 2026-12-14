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
  "Inference budget of one argument-grammar check: the knowledge-base budget
the safety rules use (P1-5), so both queries share one limit.")

(defparameter +command-argument-grammar-rules+
  '(;; Sentinels about :NONE, which names no command: they define the predicates
    ;; for a knowledge base that has no flag or group yet, so the grammar's
    ;; lookups fail instead of raising existence_error.
    ((has-flag :none ""))
    ((exclusive-group :none ()))
    ((grammar-blocked ?cmd ?word ?seen)
     (exclusive-group ?cmd ?group) (member ?word ?group)
     (member ?selected ?seen) (member ?selected ?group))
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

(defun %grammar-accepted-prefix (rulebase nonterminal words)
  "The longest subsequence of WORDS the grammar accepts, read left to right.
A word the grammar rejects (an option its exclusive peer excludes) is dropped,
so one such word does not hide every later candidate."
  (let ((accepted '()))
    (dolist (word words (nreverse accepted))
      (when (cl-prolog-kit:phrase-token-valid-p
             rulebase nonterminal (reverse accepted) word
             :max-inferences *grammar-max-inferences*)
        (push word accepted)))))

(defun kb-grammar-filter-tokens (kb command typed-words candidates)
  "Return the strings of CANDIDATES that may follow TYPED-WORDS in COMMAND's
argument grammar, in order."
  (let ((rulebase (completion-rulebase kb))
        (nonterminal (list 'command-args command '())))
    (handler-case
        (cl-prolog-kit:phrase-filter-candidates
         rulebase nonterminal
         (%grammar-accepted-prefix
          rulebase nonterminal (mapcar #'%grammar-word typed-words))
         candidates
         :max-inferences *grammar-max-inferences*)
      (cl-prolog-kit:prolog-runtime-error () nil))))
