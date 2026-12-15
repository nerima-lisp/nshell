(in-package #:nshell/spec)

;;; One entry per L7.1 row (docs/design/language/L7-diff-and-migration.org).
;;; :input strings hold real newlines because the script is written verbatim.
;;; "execution-plan.md:N" cites the private v0.8 execution plan; "ruling N"
;;; cites the coordinator rulings for P1-7a.

(defparameter *l7-rows*
  (quote
   ((:row 7
 :probe "comma-in-word"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:7")
 :v08 (:expect :v07
       :warning (:code "W_MID_WORD_SPECIAL" :rewrite nil)
       :owners ()
       :basis ("language/L7-diff-and-migration.org:7" "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:54" "proposal/02-machine-interface.org:135"
               "execution-plan.md:482" "execution-plan.md:341"))
 :v09 (:expect (:exit 0 :stdout ("a,b") :stdout-final-newline t)
       :input nil
       :basis ("language/L7-diff-and-migration.org:7" "language/L7-diff-and-migration.org:54" "language/L1-lexical.org:25"
               "language/L6-execution-and-errors.org:7"
               "conformance/language-probes-v0.7.0.json:1231")))

(:row 8
 :probe "brace"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:8")
 :v08 (:expect :v07
       :warning (:code "W_BRACE_EXPANSION" :rewrite nil)
       :owners ()
       :basis ("language/L7-diff-and-migration.org:8" "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:55" "proposal/02-machine-interface.org:136"
               "execution-plan.md:482" "execution-plan.md:341"))
 :v09 (:expect (:exit 0 :stdout ("ac bc" "ac bc") :stdout-final-newline t)
       :input nil
       :basis ("language/L7-diff-and-migration.org:8" "language/L7-diff-and-migration.org:55" "language/L3-command-forms.org:7"
               "language/L3-command-forms.org:37" "language/L6-execution-and-errors.org:7"
               "conformance/language-probes-v0.7.0.json:1161")))

(:row 9
 :probe "pipe-char-word"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:9")
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 8) :contains ("\"a|b\""))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:9" "language/L7-diff-and-migration.org:54" "language/L1-lexical.org:29" "language/L6-execution-and-errors.org:3" "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26" "language/L6-execution-and-errors.org:36" "language/L6-execution-and-errors.org:58" "execution-plan.md:76" "execution-plan.md:338" "execution-plan.md:341" "execution-plan.md:482" "tasks/P2-language-and-cuts.org:49"))
 :v09 (:expect (:exit 0 :stdout ("a|b") :stdout-final-newline t)
       :input nil
       :basis ("language/L7-diff-and-migration.org:9" "language/L7-diff-and-migration.org:54" "language/L1-lexical.org:29"
               "language/L6-execution-and-errors.org:7")))

(:row 10
 :probe "escaped-sym"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:10")
 :v08 (:expect (:exit 0 :stdout ("Foo Bar a b") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:10" "language/L1-lexical.org:18" "language/L1-lexical.org:28"
               "language/L1-lexical.org:29" "language/L1-lexical.org:45" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:336")))

(:row 11
 :probe "string-escapes"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:11")
 :v08 (:expect (:exit 0 :stdout ("a" "b t	x") :stdout-final-newline t)   ; TAB between t and x
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:11" "language/L1-lexical.org:41" "language/L3-command-forms.org:8"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:336")))

(:row 12
 :probe "kw-arg"
 :input "(echo :foo)
"
 :input-basis ("language/L7-diff-and-migration.org:12" "language/L7-diff-and-migration.org:46" "execution-plan.md:75")
 :v08 (:expect (:exit 0 :stdout (":foo") :stdout-final-newline t)
       :warning (:code "W_KEYWORD_ARGUMENT" :rewrite nil)
       :owners ()
       :basis ("language/L7-diff-and-migration.org:12" "language/L7-diff-and-migration.org:53" "language/L3-command-forms.org:11"
               "language/L1-lexical.org:47" "proposal/02-machine-interface.org:134" "execution-plan.md:62"
               "execution-plan.md:481" "execution-plan.md:337" "execution-plan.md:341"
               "tasks/P2-language-and-cuts.org:25")))

(:row 13
 :probe "unquote-atoms"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:13")
 :v08 (:expect (:exit 0 :stdout ("true kw str 1.5 a") :stdout-final-newline t)
       :warning nil
       :owners nil
       :basis ("language/L7-diff-and-migration.org:13" "language/L3-command-forms.org:16" "language/L3-command-forms.org:25"
               "language/L3-command-forms.org:27" "language/L3-command-forms.org:28" "language/L3-command-forms.org:29"
               "language/L3-command-forms.org:30" "language/L3-command-forms.org:31" "language/L1-lexical.org:44"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:337")))

(:row 14
 :probe "dollar-braced"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:14")
 :v08 (:expect (:exit 0 :stdout :home)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:14" "language/L1-lexical.org:31" "language/L4-values-and-positions.org:31"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:336")))

(:row 15
 :probe "dollar-list"
 :input "(set xs a b c)
(^printf \"[%s]\" $xs)
"
 :input-basis ("language/L7-diff-and-migration.org:15" "language/L7-diff-and-migration.org:56" "language/L7-diff-and-migration.org:46")
 :v08 (:expect (:exit 0 :stdout ("[a b c]") :stdout-final-newline nil)
       :warning (:code "W_LIST_SPLICE" :rewrite nil)
       :owners ()
       :basis ("language/L7-diff-and-migration.org:15" "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:56" "proposal/02-machine-interface.org:137"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:482" "execution-plan.md:341"))
 :v09 (:expect (:exit 0 :stdout ("[a][b][c]") :stdout-final-newline nil)
       :input "(set xs a b c)
(^printf \"[%s]\" $xs)
"
       :basis ("language/L7-diff-and-migration.org:15" "language/L3-command-forms.org:12" "language/L4-values-and-positions.org:27"
               "language/L6-execution-and-errors.org:7")))

(:row 16
 :probe "redir-2to1"
 :input "(^bash -c \"echo err 1>&2\" 2>&1)
"
 :input-basis ("language/L7-diff-and-migration.org:16" "language/L3-command-forms.org:53" "language/L3-command-forms.org:63")
 :v08 (:expect (:exit 0 :stdout ("err") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:16" "language/L3-command-forms.org:53" "language/L3-command-forms.org:59"
               "language/L3-command-forms.org:63" "language/L2-resolution.org:7" "language/L1-lexical.org:23"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:336")))

(:row 17
 :probe "redir-value-target"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:17" "language/L3-command-forms.org:61")
 :v08 (:expect (:exit 0 :stdout ("hi") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:17" "language/L3-command-forms.org:48" "language/L3-command-forms.org:61"
               "language/L2-resolution.org:14" "language/L2-resolution.org:61" "language/L1-lexical.org:44"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:336")))

(:row 18
 :probe "bg-sexp"
 :input "(sleep 1 &)
(echo after-bg)
"
 :input-basis ("language/L7-diff-and-migration.org:18" "language/L6-execution-and-errors.org:3")
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 10)
                :contains ("(& (sleep 1))") :absent ("after-bg"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:18" "language/L3-command-forms.org:70" "language/L6-execution-and-errors.org:3"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:36" "language/L6-execution-and-errors.org:58"
               "execution-plan.md:76" "execution-plan.md:336" "execution-plan.md:338")))
(:row 19
 :probe "and-cmd"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:19")
 :v08 (:expect (:exit 0 :stdout ("and-ok") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:19"
               "language/L4-values-and-positions.org:13"
               "language/L4-values-and-positions.org:6"
               "language/L2-resolution.org:10"
               "language/L2-resolution.org:23"
               "language/L6-execution-and-errors.org:7")))

(:row 20
 :probe "cmd-in-value"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:20")
 :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 8)
                :contains ("(capture (echo inner))"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:20"
               "language/L6-execution-and-errors.org:19"
               "language/L4-values-and-positions.org:7"
               "language/L6-execution-and-errors.org:47"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:18")))

(:row 21
 :probe "nested-cmd-arg"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:21")
 :v08 (:expect (:exit 0 :stdout ("nested") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:21"
               "language/L3-command-forms.org:18"
               "language/L2-resolution.org:59"
               "language/L6-execution-and-errors.org:7")))

(:row 22
 :probe "var-dollar-in-value"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:22")
 :v08 (:expect (:exit 0 :stdout ("HELLO") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:22"
               "language/L4-values-and-positions.org:27"
               "language/L4-values-and-positions.org:29"
               "language/L2-resolution.org:14"
               "language/L3-command-forms.org:25"
               "language/L6-execution-and-errors.org:7")))

(:row 23
 :probe "sharp-eq"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:23")
 :v08 (:expect (:exit 0 :stdout ("1") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:23"
               "language/L1-lexical.org:44"
               "language/L2-resolution.org:14"
               "language/L3-command-forms.org:26"
               "language/L6-execution-and-errors.org:7")))

(:row 24
 :probe "loop-cmd"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:24")
 :v08 (:expect (:exit 0 :stdout ("i 1" "i 2") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:24"
               "language/L1-lexical.org:44"
               "language/L2-resolution.org:24"
               "language/L4-values-and-positions.org:11"
               "language/L3-command-forms.org:7"
               "language/L3-command-forms.org:16"
               "language/L3-command-forms.org:26"
               "language/L6-execution-and-errors.org:7")))

(:row 25
 :probe "sort-in-value"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:25")
 :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 8))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:25"
               "language/L1-lexical.org:36"
               "language/L2-resolution.org:13"
               "language/L2-resolution.org:45"
               "language/L2-resolution.org:50"
               "language/L4-values-and-positions.org:7"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:18"
               "execution-plan.md:64")))

(:row 26
 :probe "find-in-value"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:26")
 :v08 (:expect :v07
       :warning (:code "W_VALUE_POSITION" :rewrite "(cl:find")
       :owners nil
       :basis ("language/L7-diff-and-migration.org:26"
               "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:52"
               "language/L2-resolution.org:50"
               "proposal/02-machine-interface.org:133"
               "execution-plan.md:64"))
 :v09 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 8))
       :input nil
       :basis ("language/L7-diff-and-migration.org:26"
               "language/L7-diff-and-migration.org:52"
               "language/L2-resolution.org:45"
               "language/L2-resolution.org:50"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:18")))

(:row 27
 :probe "last-top"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:27")
 :v08 (:expect (:exit 0 :stdout ("nshell-spec-last") :stdout-final-newline t) :warning (:code "W_RESOLUTION_ORDER" :rewrite nil) :owners nil :basis ("language/L7-diff-and-migration.org:27"))
 ;; The marker line makes a binary that prints nothing fail: the value of
 ;; (last (list 1 2)) itself is not displayed in a script (L4.8).
 :v09 (:expect (:exit 0 :stdout ("after-last") :stdout-final-newline t)
       :input "(last (list 1 2))
(echo after-last)
"
       :basis ("language/L7-diff-and-migration.org:27"
               "language/L6-execution-and-errors.org:3"
               "language/L7-diff-and-migration.org:51"
               "language/L2-resolution.org:14"
               "language/L2-resolution.org:46"
               "language/L4-values-and-positions.org:95"
               "language/L6-execution-and-errors.org:7")))

(:row 28
 :probe "defun-sym-args"
 :input "(defun g2 (a) (echo got=$a))
(g2 sym)
"
 :input-basis ("language/L7-diff-and-migration.org:28"
               ;; Line 4 (g2 ,(+ 1 1)) is removed by ruling 4; line 3 (g2 "str") is
               ;; removed so W_DEFUN_WORD_ARGS occurs once without an assumption
               ;; about string arguments (coordinator decision, no ruling number).
               "ruling 4")
 :v08 (:expect (:exit 0 :stdout ("got=") :stdout-final-newline t)
       :warning (:code "W_DEFUN_WORD_ARGS" :rewrite "defcmd")
       :owners ()
       :basis ("language/L7-diff-and-migration.org:28"
               "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:58"
               "language/L4-values-and-positions.org:95"
               "language/L6-execution-and-errors.org:7"
               "proposal/02-machine-interface.org:139"))
 :v09 (:expect (:exit 1 :error "E_LISP_ERROR" :position (2 5))
       :input "(defun g2 (a) (echo got=$a))
(g2 sym)
"
       :basis ("language/L7-diff-and-migration.org:28"
               "language/L7-diff-and-migration.org:58"
               "language/L4-values-and-positions.org:53"
               "language/L1-lexical.org:44"
               "language/L6-execution-and-errors.org:35"
               "language/L6-execution-and-errors.org:50"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:24")))

(:row 29
 :probe "set-list-sexp"
 ;; The value of the bare (count $ys) is not displayed in a script (L4.8);
 ;; the echo line shows the count and the last line is a marker.
 :input "(set ys a b c)
(count $ys)
(echo ,(count $ys))
(echo after-count)
"
 :input-basis ("language/L7-diff-and-migration.org:29" "language/L4-values-and-positions.org:95" "language/L6-execution-and-errors.org:3")
 :v08 (:expect (:exit 0 :stdout ("3" "after-count") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:10" "language/L2-resolution.org:27"
               "language/L4-values-and-positions.org:87" "language/L4-values-and-positions.org:90"
               "language/L4-values-and-positions.org:29" "language/L4-values-and-positions.org:95"
               "language/L4-values-and-positions.org:53" "language/L6-execution-and-errors.org:7"
               "tasks/P2-language-and-cuts.org:18" "tasks/P2-language-and-cuts.org:39"
               "execution-plan.md:337" "execution-plan.md:338")))

(:row 30
 :probe "print-top"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:30")
 :v08 (:expect (:exit 0 :stdout ("" "42 ") :stdout-final-newline nil)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:30" "language/L4-values-and-positions.org:95"
               "language/L2-resolution.org:14" "language/L2-resolution.org:46" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:481" "execution-plan.md:338" "tasks/P2-language-and-cuts.org:39")))

(:row 31
 :probe "bare-fish-if"
 :input "if test 1 = 1
 echo fish-if | tr a-z A-Z
end
"
 :input-basis ("language/L7-diff-and-migration.org:31" "language/L5-bare-line.org:30" "language/L5-bare-line.org:9")
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 1)
                :contains ("(if (test 1 = 1)") :absent ("FISH-IF"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:31" "language/L7-diff-and-migration.org:50" "language/L5-bare-line.org:30"
               "language/L5-bare-line.org:34" "language/L6-execution-and-errors.org:45" "language/L5-bare-line.org:51" "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "language/L6-execution-and-errors.org:58" "execution-plan.md:63"
               "execution-plan.md:76" "execution-plan.md:338" "tasks/P2-language-and-cuts.org:41"
               "ruling 2")))

(:row 32
 :probe "bare-paren-mid"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:32")
 :v08 (:expect (:exit 0 :stdout ("3") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:32" "language/L5-bare-line.org:21" "language/L3-command-forms.org:18"
               "language/L3-command-forms.org:26" "inventory/I4-builtins.org:58" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:336" "tasks/P2-language-and-cuts.org:43")))

(:row 33
 :probe "pipe-mixed-2"
 :input "(| (echo before-marker) (tr a-z A-Z))
(echo hi) | tr a-z A-Z
"
 :input-basis ("language/L7-diff-and-migration.org:33" "language/L6-execution-and-errors.org:3" "language/L3-command-forms.org:68")
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (2 11)
                :contains ("(| (echo hi) (tr a-z A-Z))")
                :absent ("BEFORE-MARKER" "HI"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:33" "language/L1-lexical.org:7" "language/L6-execution-and-errors.org:3"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "language/L6-execution-and-errors.org:36"
               "language/L6-execution-and-errors.org:44" "language/L6-execution-and-errors.org:58" "execution-plan.md:66"
               "execution-plan.md:76" "execution-plan.md:338" "tasks/P2-language-and-cuts.org:13"
               "tasks/P2-language-and-cuts.org:15" "ruling 2")))

(:row 34
 :probe "bare-var-list"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:34")
 :v08 (:expect (:exit 0 :stdout ("b" "b") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:34" "language/L3-command-forms.org:14" "language/L5-bare-line.org:17"
               "language/L4-values-and-positions.org:27" "inventory/I4-builtins.org:58"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:336" "tasks/P2-language-and-cuts.org:44")))

(:row 35
 :probe "glob-nomatch"
 :input "(echo *.nomatch)
"
 :input-basis ("language/L7-diff-and-migration.org:35" "language/L7-diff-and-migration.org:59" "execution-plan.md:75")
 :v08 (:expect (:exit 0 :stdout ("*.nomatch") :stdout-final-newline t)
       :warning (:code "W_NO_MATCH" :rewrite "\"*.nomatch\"")
       :owners ()
       :basis ("language/L7-diff-and-migration.org:35" "language/L7-diff-and-migration.org:44" "language/L7-diff-and-migration.org:59"
               "language/L3-command-forms.org:41" "proposal/02-machine-interface.org:140" "execution-plan.md:65"
               "execution-plan.md:482" "execution-plan.md:341" "inventory/I4-builtins.org:58"
               "language/L6-execution-and-errors.org:7" "tasks/P2-language-and-cuts.org:31"
               "tasks/P2-language-and-cuts.org:49"))
 :v09 (:expect (:exit 1 :error "E_NO_MATCH" :position (1 7))
       :input "(echo *.nomatch)
"
       :basis ("language/L7-diff-and-migration.org:35" "language/L7-diff-and-migration.org:59" "language/L3-command-forms.org:41"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:48"
               "language/L6-execution-and-errors.org:59")))

(:row 37
 :probe "mid-dollar"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:37")
 :v08 (:expect (:exit 0 :stdout ("prev vpost" "prev") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:37" "language/L1-lexical.org:31" "language/L3-command-forms.org:15"
               "language/L5-bare-line.org:14" "language/L5-bare-line.org:15" "language/L5-bare-line.org:17"
               "language/L4-values-and-positions.org:27" "inventory/I4-builtins.org:58"
               "execution-plan.md:336" "tasks/P2-language-and-cuts.org:9")))

(:row 38
 :probe "err-lisp"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:38")
 :v08 (:expect (:exit 1 :error "E_LISP_ERROR" :position (1 8)
                :absent ("after-lisp-error"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:38" "language/L6-execution-and-errors.org:18" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:35" "language/L6-execution-and-errors.org:50"
               "language/L6-execution-and-errors.org:59" "execution-plan.md:76" "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:15" "ruling 2")))

(:row 39
 :probe "lines-direction"
 ;; The v0.8 script swaps the directions of the v0.7.0 fixture src (L4.7).
 :input "(echo ,(to-lines (list \"a\" \"b\")))
(echo ,(length (from-lines \"a
b\")))
"
 :input-basis ("language/L7-diff-and-migration.org:39" "language/L4-values-and-positions.org:88")
 :v08 (:expect (:exit 0 :stdout ("a" "b" "" "2") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:39" "language/L4-values-and-positions.org:88")))

(:row 40
 :probe "from-json-length"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:40")
 :v08 (:expect (:exit 0 :stdout ("2") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:40" "language/L4-values-and-positions.org:65"
               "language/L4-values-and-positions.org:71")))

(:row 41
 :probe "bare-sexp-head"
 :input nil
 :input-basis ("language/L7-diff-and-migration.org:41")
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 9) :stdout () :stdout-final-newline nil
                :contains ("use (echo a) (echo b)"))
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:41" "language/L5-bare-line.org:14"
               "language/L1-lexical.org:7" "language/L6-execution-and-errors.org:44"
               "language/L6-execution-and-errors.org:58" "tasks/P2-language-and-cuts.org:12")))
)))

;;; JSON probes outside L7.1 whose v0.8 behaviour differs from the v0.7.0
;;; record per a design line. Same entry form as a row, without :row; :expect
;;; must be an expectation.
(defparameter *probe-changes*
  (quote
   (
(:probe "loop-upper"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("i 1" "i 2") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L1-lexical.org:18" "language/L7-diff-and-migration.org:24")))
(:probe "time-head"
 :input nil
 :v08 (:expect (:exit 0 :stdout-lines-include ("Evaluation took:"))
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:11" "language/L2-resolution.org:24")))
;; ---- r4b-diag: error probes ----
;; ---- E_ARG_TYPE -------------------------------------------------------
(:probe "cl-sort"
 :input nil
 ;; (1 8) = the ( of (cl:sort ...), the offending , argument (convention, as rows 22/27/38).
 ;; ",@(cl:sort" is L6.4's ",@ を使う" applied to the input the way L7.1 row 27 writes it
 ;; ("(echo ,@(cl:sort (list 3 1 2) #'<))"); inferred. Drop :contains to get the
 ;; reviewer-verified shape (exit, code once, position).
 :v08 (:expect (:exit 1 :error "E_ARG_TYPE" :position (1 8) :contains (",@(cl:sort"))
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:9" "language/L3-command-forms.org:16"
               "language/L3-command-forms.org:33" "language/L6-execution-and-errors.org:46"
               "language/L6-execution-and-errors.org:59" "language/L7-diff-and-migration.org:25"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "execution-plan.md:76"
               "execution-plan.md:337" "execution-plan.md:338")))

(:probe "fn-quote"
 :input nil
 ;; (mapcar #'1+ (list 1 2)) is CL (L2.1 row 8); its value (2 3) is a list after , -> E_ARG_TYPE.
 ;; (1 8) = the ( of (mapcar. ",@(mapcar" = L6.4 fix applied; inferred.
 :v08 (:expect (:exit 1 :error "E_ARG_TYPE" :position (1 8) :contains (",@(mapcar"))
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:14" "language/L3-command-forms.org:16"
               "language/L3-command-forms.org:33" "language/L6-execution-and-errors.org:46"
               "language/L6-execution-and-errors.org:59" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "execution-plan.md:76" "execution-plan.md:337" "execution-plan.md:338")))

(:probe "unquote-list"
 :input "(^printf \"[%s]\" ,(list 1 2 3))
"
 :input-basis ("language/L3-command-forms.org:33"
               ;; Lines 2-4 of the fixture are dropped so the expectation does not depend on
               ;; whether an E_ARG_TYPE ends a script: language/L6-execution-and-errors.org:39 names
               ;; only E_LISP_ERROR, language/L6-execution-and-errors.org:60 covers every code.
               "language/L6-execution-and-errors.org:35" "language/L6-execution-and-errors.org:54")
 ;; (1 18) = the ( after the , (the offending , argument). ",@(list" = the L6.4 fix applied;
 ;; inferred, drop it if only exit/code/position are wanted.
 :v08 (:expect (:exit 1 :error "E_ARG_TYPE" :position (1 18) :contains (",@(list"))
       :warning nil
       :owners ()
       :basis ("language/L3-command-forms.org:16" "language/L3-command-forms.org:33"
               "language/L6-execution-and-errors.org:46" "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:7" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "execution-plan.md:76" "execution-plan.md:337" "execution-plan.md:338")))

(:probe "cl-sort-top"
 :input nil
 ;; sort is a collision-table command (L2.1 row 7, L2.3). Its argument #'< is a word-head #
 ;; dispatch in a command word (L1.2 # row), read as (function <) (L1:38); a list in argument
 ;; position is a substitution (L2.4:64); function is an L2.2 form, so the value is a function
 ;; object, which L3.2 converts with "そのほか -> E_ARG_TYPE". (list 3 1 2) before it converts
 ;; to 3 1 2 without error. Inferred chain; (1 20) = the # of #'<.
 ;; No :contains: neither ,@ nor (str ...) (L6.4) fixes a function argument, and no design line
 ;; names the cl:sort rewrite as an error fix (L2.3 lists it only as "もう一方を使うには").
 :v08 (:expect (:exit 1 :error "E_ARG_TYPE" :position (1 20))
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:13" "language/L2-resolution.org:45"
               "language/L1-lexical.org:32" "language/L1-lexical.org:36"
               "language/L2-resolution.org:59" "language/L2-resolution.org:24"
               "language/L3-command-forms.org:18" "language/L3-command-forms.org:34"
               "language/L6-execution-and-errors.org:46" "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "execution-plan.md:76"
               "execution-plan.md:336" "execution-plan.md:337" "execution-plan.md:338")))

;; ---- E_VALUE_POSITION ---------------------------------------------------
(:probe "cmd-let"
 :input nil
 ;; Same shape as the L6.2 example (let binding = value position). (1 10) = the ( of
 ;; (echo inner2). "(capture (echo inner2))" = the L6.2 example rewrite applied; inferred.
 ;; No :absent for "inner2": the rewrite itself contains it.
 :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 10)
                :contains ("(capture (echo inner2))"))
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:7" "language/L6-execution-and-errors.org:16"
               "language/L6-execution-and-errors.org:17" "language/L6-execution-and-errors.org:19"
               "language/L6-execution-and-errors.org:47" "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "execution-plan.md:76"
               "execution-plan.md:337" "execution-plan.md:338" "tasks/P2-language-and-cuts.org:28")))

(:probe "cmd-value"
 :input nil
 ;; (1 10) = the ( of (true). L6.4 names (capture …) and (status …); the L6.2 example for this
 ;; let-binding shape shows capture, so the capture form is checked; inferred.
 :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 10)
                :contains ("(capture (true))"))
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:7" "language/L6-execution-and-errors.org:17"
               "language/L6-execution-and-errors.org:19" "language/L6-execution-and-errors.org:47"
               "language/L6-execution-and-errors.org:59" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "execution-plan.md:76" "execution-plan.md:337" "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:28")))

(:probe "cmd-value-false"
 :input nil
 ;; v0.7.0 ran (false) and signalled command-failed; v0.8 rejects the command in the value
 ;; position instead. (1 10) = the ( of (false). Rewrite as cmd-value; inferred.
 :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 10)
                :contains ("(capture (false))"))
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:7" "language/L6-execution-and-errors.org:17"
               "language/L6-execution-and-errors.org:19" "language/L6-execution-and-errors.org:47"
               "language/L6-execution-and-errors.org:59" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "execution-plan.md:76" "execution-plan.md:337" "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:28")))

;; ---- E_LISP_ERROR -------------------------------------------------------
(:probe "redir-2"
 :input nil
 ;; (> "out2.txt") is a list in argument position -> substitution (L2.4:64). Its head > is not a
 ;; standalone redirect word of the echo form (L3:63) but a HEAD, classified as the CL function
 ;; (L2.1 row 8, L1:36 Lisp column). CL > signals type-error for a non-real argument in safe
 ;; code (CLHS "should signal type-error"). (1 10) = the ( of (> . The script ends (L6.3), so
 ;; (^cat out2.txt) does not run; no :absent because no marker text is free of the source and
 ;; of coreutils wording.
 ;; Owner S3 only (row 38 precedent): the v0.7.0 record already shows the CL type error, so only
 ;; once/position/code change.
 :v08 (:expect (:exit 1 :error "E_LISP_ERROR" :position (1 10))
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:59" "language/L2-resolution.org:14"
               "language/L1-lexical.org:34" "language/L3-command-forms.org:18"
               "language/L3-command-forms.org:59" "language/L6-execution-and-errors.org:35"
               "language/L6-execution-and-errors.org:50" "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "proposal/08-robustness.org:41"
               "execution-plan.md:76" "execution-plan.md:338")))

(:probe "var-set-sexp-list"
 :input nil
 ;; (set xs a b) sets a shell variable (builtin, L2.1 row 6). A plain xs in the Lisp part is the
 ;; CL symbol XS (L1.3), not a shell variable: L4.3 gives shell-variable lookup to $name only.
 ;; Evaluating the unbound XS signals unbound-variable (CL). (2 17) = the x of xs, the form whose
 ;; evaluation fails; inferred (the alternative reading is (2 8), the ( of (type-of xs)).
 :v08 (:expect (:exit 1 :error "E_LISP_ERROR" :position (2 17))
       :warning nil
       :owners ()
       :basis ("language/L2-resolution.org:12" "language/L1-lexical.org:44"
               "language/L4-values-and-positions.org:29" "language/L4-values-and-positions.org:31"
               "language/L2-resolution.org:14" "language/L6-execution-and-errors.org:35"
               "language/L6-execution-and-errors.org:50" "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26" "execution-plan.md:76"
               "execution-plan.md:337" "execution-plan.md:338" "tasks/P2-language-and-cuts.org:32")))

;; ---- v0.8 outcome is not an error -------------------------------------
(:probe "kw-host"
 :input nil
 ;; Same subject as L7.1 row 25: :test reads as :TEST, so position accepts it. getf -> "n",
 ;; position -> 1 (CL, L2.1 row 8); string and integer convert per L3.2. Keywords here are
 ;; Lisp arguments, not command arguments, so no W_KEYWORD_ARGUMENT (L3:13).
 :v08 (:expect (:exit 0 :stdout ("n" "1") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:23" "language/L1-lexical.org:44"
               "language/L1-lexical.org:47" "language/L2-resolution.org:14"
               "language/L3-command-forms.org:16" "language/L3-command-forms.org:25"
               "language/L3-command-forms.org:26" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:336" "tasks/P2-language-and-cuts.org:7")))

(:probe "dollar-in-host"
 :input nil
 ;; Same subject as L7.1 row 24: $v in the Lisp part is the one-element value "hello"
 ;; (L4.3); string= is CL; the if body is a statement position, so echo runs.
 :v08 (:expect (:exit 0 :stdout ("eq") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L7-diff-and-migration.org:22" "language/L4-values-and-positions.org:29"
               "language/L4-values-and-positions.org:31" "language/L2-resolution.org:10"
               "language/L2-resolution.org:14" "language/L4-values-and-positions.org:5"
               "language/L1-lexical.org:31" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:336" "execution-plan.md:337" "tasks/P2-language-and-cuts.org:32")))

(:probe "cmd-capture-dollar"
 :input nil
 ;; $(…) at word head: run the content as bare-line, stdout without the final newline as one
 ;; argument (L3.1).
 :v08 (:expect (:exit 0 :stdout ("cap") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L3-command-forms.org:19" "language/L5-bare-line.org:23"
               "language/L6-execution-and-errors.org:7" "execution-plan.md:337"
               "tasks/P2-language-and-cuts.org:24")))

;; ---- r4b-diag: probes with no writable v0.8 expectation ----
(:probe "quote-arg" :input nil :v08 (:expect (:exit 0 :stdout ("x (a b)") :stdout-final-newline t) :warning nil :owners () :basis ("language/L1-lexical.org:24")))

(:probe "quote-list" :input nil :v08 (:expect (:exit 0 :stdout ("(a b)") :stdout-final-newline t) :warning nil :owners () :basis ("language/L1-lexical.org:24")))

(:probe "redir-3" :input nil :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 13) :stdout () :stdout-final-newline nil) :warning nil :owners () :basis ("language/L4-values-and-positions.org:11")))

(:probe "value-pipe"
 :input nil
 ;; :a reads as :A (L1:47, L1:50); (-> X (select :a)) is (select X :a) (L4:100) and keeps
 ;; the column (L4:95); to-json of a select result is fixed in v0.8 (L4:78) and maps :A to
 ;; "a" (L4:72), the list to an array (L4:73), numbers to numbers (L4:75). echo prints the
 ;; one argument (L3:27). No line fixes the JSON spacing or line layout, so stdout is
 ;; compared as one parsed JSON value with object member order ignored.
 :v08 (:expect (:exit 0 :stdout-json "[{\"a\": 1}, {\"a\": 2}]"
                :stderr () :stderr-final-newline nil)
       :warning nil
       :owners ()
       :basis ("language/L1-lexical.org:44" "language/L1-lexical.org:47"
               "language/L4-values-and-positions.org:90" "language/L4-values-and-positions.org:85"
               "language/L4-values-and-positions.org:71" "language/L4-values-and-positions.org:65"
               "language/L4-values-and-positions.org:66" "language/L4-values-and-positions.org:68"
               "language/L4-values-and-positions.org:88" "language/L3-command-forms.org:25"
               "language/L3-command-forms.org:11" "language/L6-execution-and-errors.org:7"
               "execution-plan.md:340" "tasks/P2-language-and-cuts.org:38")))

(:probe "cl-last" :input nil :v08 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 8) :stdout () :stdout-final-newline nil) :warning (:code "W_RESOLUTION_ORDER" :rewrite nil) :owners () :basis ("language/L7-diff-and-migration.org:27")))

(:probe "dollar-paren-sexp-word"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("x$ y") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L1-lexical.org:5" "language/L1-lexical.org:22" "language/L1-lexical.org:31"
               "language/L3-command-forms.org:18" "language/L2-resolution.org:12"
               "language/L2-resolution.org:59" "inventory/I4-builtins.org:58"
               "language/L6-execution-and-errors.org:7"
               "execution-plan.md:336" "execution-plan.md:337"
               "tasks/P2-language-and-cuts.org:9" "tasks/P2-language-and-cuts.org:24")))

;; ---- r4b-scan-aa ----
(:probe "toplevel-value"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("end") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:95"
               "tasks/P2-language-and-cuts.org:39"
               "execution-plan.md:338"
               "language/L6-execution-and-errors.org:7")))

(:probe "case-keyword"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("1") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L1-lexical.org:44"
               "language/L1-lexical.org:47"
               "language/L2-resolution.org:14"
               "language/L3-command-forms.org:26"
               "execution-plan.md:67"
               "execution-plan.md:336"
               "tasks/P2-language-and-cuts.org:7")))

(:probe "test-pos"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("yes" "right" "and-ok" "or-ok") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:13"
               "language/L4-values-and-positions.org:6"
               "language/L3-command-forms.org:72"
               "language/L2-resolution.org:23"
               "inventory/I4-builtins.org:39"
               "language/L6-execution-and-errors.org:7"
               "execution-plan.md:337"
               "tasks/P2-language-and-cuts.org:28")))

(:probe "status-var"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("s=1 q=$?" "s=0") :stdout-final-newline t)
       :warning (:code "W_NO_MATCH" :rewrite "\"q=$?\"")
       :owners ()
       :basis ("language/L1-lexical.org:31"
               "language/L1-lexical.org:33"
               "language/L3-command-forms.org:37"
               "language/L3-command-forms.org:41"
               "language/L4-values-and-positions.org:33"
               "language/L7-diff-and-migration.org:59"
               "proposal/02-machine-interface.org:140"
               "execution-plan.md:65"
               "execution-plan.md:336"
               "execution-plan.md:341"
               "tasks/P2-language-and-cuts.org:9"
               "language/L6-execution-and-errors.org:7")))

(:probe "eq-status"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("true") :stdout-final-newline t)
       :warning (:code "W_STATUS_AS_VALUE" :rewrite "(status (false))")
       :owners ()
       :basis ("language/L7-diff-and-migration.org:57"
               "language/L3-command-forms.org:30"
               "language/L7-diff-and-migration.org:13"
               "execution-plan.md:481"
               "execution-plan.md:482"
               "proposal/02-machine-interface.org:138"
               "execution-plan.md:337"
               "execution-plan.md:341"))
 :v09 (:expect (:exit 1 :error "E_VALUE_POSITION" :position (1 11))
       :input nil
       :basis ("language/L7-diff-and-migration.org:57"
               "language/L4-values-and-positions.org:7"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:24")))

(:probe "bare-posix-if"
 :input "if true; then echo posix-if | tr a-z A-Z; fi
"
 :input-basis ("language/L5-bare-line.org:30" "language/L6-execution-and-errors.org:3")
 ;; The | tr a-z A-Z marker follows row 32 (AMENDMENT 3 :absent).
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 1)
                :contains ("(if (true)") :absent ("POSIX-IF"))
       :warning nil
       :owners ()
       :basis ("language/L5-bare-line.org:30"
               "language/L5-bare-line.org:34"
               "language/L5-bare-line.org:51"
               "language/L7-diff-and-migration.org:50"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:45"
               "language/L6-execution-and-errors.org:58"
               "execution-plan.md:63"
               "execution-plan.md:76"
               "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:41")))

(:probe "bare-for"
 :input "for i in 1 2
 echo i=$i | tr a-z A-Z
end
"
 :input-basis ("language/L5-bare-line.org:30" "language/L6-execution-and-errors.org:3")
 ;; The | tr a-z A-Z marker follows row 32 (AMENDMENT 3 :absent).
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 1)
                :contains ("(dolist (i") :absent ("I="))
       :warning nil
       :owners ()
       :basis ("language/L5-bare-line.org:30"
               "language/L5-bare-line.org:36"
               "language/L5-bare-line.org:51"
               "language/L7-diff-and-migration.org:50"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:45"
               "language/L6-execution-and-errors.org:58"
               "execution-plan.md:63"
               "execution-plan.md:76"
               "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:41")))

(:probe "bare-heredoc"
 :input "cat <<EOF | tr a-z A-Z
line1
EOF
"
 :input-basis ("language/L5-bare-line.org:30" "language/L6-execution-and-errors.org:3")
 ;; The | tr a-z A-Z marker follows row 32 (AMENDMENT 3 :absent).
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 5)
                :contains ("(cat <<<") :absent ("LINE1"))
       :warning nil
       :owners ()
       :basis ("language/L3-command-forms.org:57"
               "language/L5-bare-line.org:30"
               "language/L5-bare-line.org:41"
               "language/L5-bare-line.org:51"
               "language/L7-diff-and-migration.org:50"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:45"
               "language/L6-execution-and-errors.org:58"
               "execution-plan.md:63"
               "execution-plan.md:73"
               "execution-plan.md:76"
               "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:41")))

(:probe "err-unbalanced"
 :input nil
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 1))
       :warning nil
       :owners ()
       :basis ("language/L6-execution-and-errors.org:3"
               "language/L6-execution-and-errors.org:12"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:36"
               "language/L6-execution-and-errors.org:58"
               "execution-plan.md:76"
               "execution-plan.md:338"
               "tasks/P2-language-and-cuts.org:15")))

(:probe "err-where"
 :input nil
 :v08 (:expect (:exit 1 :error "E_ARG_TYPE" :position (1 8))
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:84"
               "language/L4-values-and-positions.org:90"
               "language/L2-resolution.org:27"
               "language/L1-lexical.org:34"
               "language/L3-command-forms.org:33"
               "language/L6-execution-and-errors.org:46"
               "language/L6-execution-and-errors.org:59"
               "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24"
               "execution-plan.md:337"
               "execution-plan.md:338"
               "execution-plan.md:340"
               "tasks/P2-language-and-cuts.org:38")))

(:probe "num-arg" :input nil :v08 (:expect (:exit 0 :stdout ("1.50 007 1/2 #x10 1e3") :stdout-final-newline t) :warning nil :owners () :basis ("language/L1-lexical.org:43")))

(:probe "dollar-undefined" :input nil :v08 (:expect (:exit 0 :stdout ("<  >") :stdout-final-newline t) :warning (:code "W_LIST_SPLICE" :rewrite nil) :owners () :basis ("language/L3-command-forms.org:12")))

(:probe "pipe-mixed-1"
 :input nil
 ;; A ( at a pipeline stage's command name is E_PARSE (L5.2, L7.1 row 42); the pipeline does not run.
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 11)
 :stdout () :stdout-final-newline nil
 :contains ("use (| (echo hi) (tr a-z A-Z))")
 :stderr ("✗ A bare-line command name cannot be an S-expression;"
          "  use (| (echo hi) (tr a-z A-Z))."
          "E_PARSE"
          "  $WORK/case.nsh:1:11"
          "  echo hi | (tr a-z A-Z)"
          "            ^^^^^^^^^^^^")
 :stderr-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L5-bare-line.org:14"
               "language/L7-diff-and-migration.org:41"
               "language/L3-command-forms.org:18"
               "language/L1-lexical.org:7")))

(:probe "defun-rest" :input nil :v08 (:expect (:exit 0 :stdout ("  " "p q") :stdout-final-newline t) :warning (:code "W_DEFUN_WORD_ARGS" :rewrite "defcmd") :owners () :basis ("language/L7-diff-and-migration.org:28")))

;; ---- r4b-scan-ab ----
(:probe "lt-host"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("true") :stdout-final-newline t)
       :warning nil
       :owners nil
       :basis ("language/L3-command-forms.org:30" "language/L7-diff-and-migration.org:13"
               "execution-plan.md:481" "language/L1-lexical.org:34" "language/L2-resolution.org:14"
               "language/L6-execution-and-errors.org:7" "tasks/P2-language-and-cuts.org:24"
               "execution-plan.md:337")))

(:probe "or-cmd"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("or-ok") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:13" "language/L4-values-and-positions.org:6"
               "language/L3-command-forms.org:72" "language/L2-resolution.org:23"
               "language/L6-execution-and-errors.org:7" "tasks/P2-language-and-cuts.org:28"
               "execution-plan.md:337")))

(:probe "defun-lisp-call"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("9") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L4-values-and-positions.org:95" "language/L7-diff-and-migration.org:30"
               "execution-plan.md:481" "language/L4-values-and-positions.org:53"
               "language/L3-command-forms.org:26" "language/L6-execution-and-errors.org:7"
               "tasks/P2-language-and-cuts.org:39" "execution-plan.md:338")))

(:probe "regex"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("true") :stdout-final-newline t)
       :warning nil
       :owners nil
       :basis ("inventory/I2-language.org:36" "language/L3-command-forms.org:30"
               "language/L7-diff-and-migration.org:13" "execution-plan.md:481"
               "language/L6-execution-and-errors.org:7" "tasks/P2-language-and-cuts.org:24"
               "execution-plan.md:337")))

(:probe "semicolon-word"
 :input nil
 :v08 (:expect (:exit 2 :error "E_PARSE" :position (1 1))
       :warning nil
       :owners ()
       :basis ("language/L1-lexical.org:26" "language/L1-lexical.org:5" "language/L6-execution-and-errors.org:3"
               "language/L6-execution-and-errors.org:12" "language/L6-execution-and-errors.org:22"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:26"
               "language/L6-execution-and-errors.org:36" "language/L6-execution-and-errors.org:58"
               "tasks/P2-language-and-cuts.org:14" "tasks/P2-language-and-cuts.org:15"
               "execution-plan.md:76" "execution-plan.md:338")))

(:probe "bang"
 :input nil
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 1) :contains ("(not (false))"))
       :warning nil
       :owners ()
       :basis ("language/L5-bare-line.org:42" "language/L5-bare-line.org:30" "language/L5-bare-line.org:51"
               "language/L7-diff-and-migration.org:50" "language/L6-execution-and-errors.org:45"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:58" "tasks/P2-language-and-cuts.org:41"
               "execution-plan.md:63" "execution-plan.md:76" "execution-plan.md:338")))

(:probe "not-bare"
 :input nil
 :v08 (:expect (:exit 2 :error "E_UNSUPPORTED_SYNTAX" :position (1 1) :contains ("(not (false))"))
       :warning nil
       :owners ()
       :basis ("language/L5-bare-line.org:43" "language/L5-bare-line.org:30" "language/L5-bare-line.org:51"
               "language/L7-diff-and-migration.org:50" "language/L6-execution-and-errors.org:45"
               "language/L6-execution-and-errors.org:22" "language/L6-execution-and-errors.org:24"
               "language/L6-execution-and-errors.org:58" "tasks/P2-language-and-cuts.org:41"
               "execution-plan.md:63" "execution-plan.md:76" "execution-plan.md:338")))

(:probe "question"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("?" "ab") :stdout-final-newline t)
       :warning (:code "W_NO_MATCH" :rewrite "\"?\"")   ; rewrite inferred: L6:53 "引用する" applied to `?`
       :owners ()
       :basis ("language/L1-lexical.org:33" "language/L3-command-forms.org:37" "language/L3-command-forms.org:39"
               "language/L3-command-forms.org:41" "language/L7-diff-and-migration.org:44"
               "language/L7-diff-and-migration.org:59" "language/L6-execution-and-errors.org:48"
               "proposal/02-machine-interface.org:140" "language/L6-execution-and-errors.org:7"
               "tasks/P2-language-and-cuts.org:31" "tasks/P2-language-and-cuts.org:49"
               "execution-plan.md:65" "execution-plan.md:341"))
 :v09 (:expect (:exit 1 :error "E_NO_MATCH" :position (1 7))
       :input "(echo ?)
"
       :basis ("language/L3-command-forms.org:41" "language/L7-diff-and-migration.org:59"
               "language/L6-execution-and-errors.org:24" "language/L6-execution-and-errors.org:48"
               "language/L6-execution-and-errors.org:59")))

(:probe "errexit-like"
 :input nil
 ;; Top level: (^false) only sets $status (L6:37), so no command-failed is signalled and the
 ;; handler-case clause (L6:43) never runs; the progn continues to echo. Exit = the last
 ;; command, echo (L6:9).
 :v08 (:expect (:exit 0 :stdout ("after-false") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L6-execution-and-errors.org:33" "language/L6-execution-and-errors.org:39"
               "language/L6-execution-and-errors.org:7" "language/L4-values-and-positions.org:5"
               "language/L2-resolution.org:7" "language/L2-resolution.org:23"
               "language/L2-resolution.org:25" "inventory/I2-language.org:41")))

(:probe "handler-upper"
 ;; The marker line before the form makes a binary that prints nothing fail;
 ;; it cannot follow the form, which must stay last for the exit code (L6:9).
 :input "(echo before-handler)
(handler-case (^false) (COMMAND-FAILED () (echo caught-upper)))
"
 :input-basis ("language/L6-execution-and-errors.org:7")
 ;; Same rule: nothing is signalled, the clause does not run, nothing is printed. Exit = the
 ;; last command, (^false) (L6:9); false exits 1 (coreutils). COMMAND-FAILED and
 ;; command-failed name the same symbol (L1:47), which this input no longer exercises.
 :v08 (:expect (:exit 1 :stdout ("before-handler") :stdout-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L6-execution-and-errors.org:33" "language/L6-execution-and-errors.org:39"
               "language/L6-execution-and-errors.org:7" "language/L2-resolution.org:7"
               "language/L2-resolution.org:25" "language/L1-lexical.org:44")))

(:probe "argv-index-fn" :input nil :v08 (:expect (:exit 0 :stdout ("") :stdout-final-newline t) :warning nil :owners () :basis ("language/L4-values-and-positions.org:31")))

(:probe "set-list-bare"
 :input nil
 :v08 (:expect (:exit 127
                :stdout ("[a b c]")
                :stdout-final-newline t
                :error "E_COMMAND_NOT_FOUND"
                :position (1 1)
                :stderr ("✗ count: command not found  E_COMMAND_NOT_FOUND"
                         "  count $ys"
                         "  ^^^^^"
                         "  $WORK/case.nsh:1:1")
                :stderr-final-newline t)
       :warning (:code "W_LIST_SPLICE" :rewrite nil)
       :owners ()
       :basis ("language/L7-diff-and-migration.org:56")))
(:probe "err-unknown"
 :input nil
 :v08 (:expect (:exit 0 :stdout ("after") :stdout-final-newline t
                :error "E_COMMAND_NOT_FOUND" :position (1 2)
                :stderr ("✗ nosuchcmd-xyz: command not found  E_COMMAND_NOT_FOUND"
                         "  (nosuchcmd-xyz)"
                         "   ^^^^^^^^^^^^^"
                         "  $WORK/case.nsh:1:2")
                :stderr-final-newline t)
       :warning nil
       :owners ()
       :basis ("language/L6-execution-and-errors.org:50"
               "ux/U2-errors.org:16"))))))

;;; Probes whose run must not write a crash log. An owner marks a known crash.
(defparameter *crash-probes*
  (quote
   ((:probe "pipe-mixed-2" :owners ()
  :basis ("proposal/08-robustness.org:41" "language/L6-execution-and-errors.org:3"))
 (:probe "sort-in-value" :owners ()
  :basis ("proposal/08-robustness.org:41" "language/L7-diff-and-migration.org:25"))
 (:probe "redir-value-target" :owners ()
  :basis ("proposal/08-robustness.org:41" "language/L3-command-forms.org:61"))
 (:probe "defun-sym-args" :owners ()
  :basis ("proposal/08-robustness.org:41"))
 (:probe "time-head" :owners ()
  :basis ("proposal/08-robustness.org:41"))
 (:probe "loop-upper" :owners ()
  :basis ("proposal/08-robustness.org:41")))
))
