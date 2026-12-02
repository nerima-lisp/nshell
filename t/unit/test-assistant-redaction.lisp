(in-package #:nshell/test)

(defparameter +redaction-test-token-prefixes+
  '("sk-" "ghp_" "AKIA" "xox" "Bearer ")
  "Credential prefixes the redactor knows, with their real boundary lengths.")

(defun %redaction-test-token-generator ()
  "Generate one credential token at its real boundary length: AKIA with
exactly 16 suffix characters, every other prefix with at least 20.  Suffixes
use lowercase hexadecimal so they cannot be substrings of \"[REDACTED]\"."
  (let ((suffix (gen-string :min-length 20 :max-length 40
                            :characters "0123456789abcdef")))
    (make-pbt-generator
     (lambda (rng)
       (let* ((prefix (nth (pbt-random-below
                            rng (length +redaction-test-token-prefixes+))
                           +redaction-test-token-prefixes+))
              (body (%pbt-produce-from suffix rng)))
         (concatenate 'string prefix
                      (if (string= prefix "AKIA")
                          (subseq body 0 16)
                          body))))
     :name :redaction-test-token)))

(describe "assistant-environment-denylist-contracts"
  ;; Fixed and generated typed values share the names and denylist predicate.
  (it "excludes only typed settings and unexported internal status"
    (flet ((excludes-p (one two three)
             (with-repl-test-state
               (repl-test-set-env "NSHELL_AI_MAX_STEPS" one t)
               (repl-test-set-env "?" two)
               (repl-test-set-env "status" three)
               (multiple-value-bind (names values)
                   (nshell.presentation::%assistant-export-environment-data)
                 (and (every (lambda (name) (member name names :test #'string=))
                             '("NSHELL_AI_MAX_STEPS" "?" "status"))
                      (notany (lambda (value) (member value values :test #'string=))
                              (list one two three)))))))
      (expect t :to-be (excludes-p "1" "0" "2"))
      (check-property (:trials 50)
        ((number (gen-in-range 10 90)))
        (excludes-p (write-to-string number)
                    (write-to-string (+ 90 number))
                    (write-to-string (+ 160 number))))))

  ;; Fixed invalid settings and generated invalid values share the same export predicate.
  (it "retains invalid settings and exported status values"
    (flet ((retained-p (name value exported-p)
             (with-repl-test-state
               (repl-test-set-env name value exported-p)
               (not (null (member value
                                  (nth-value 1 (nshell.presentation::%assistant-export-environment-data))
                                  :test (function string=)))))))
      (let ((cases (quote (("NSHELL_AI_MAX_STEPS" "0" t)
                           ("NSHELL_AI_MAX_STEPS" "-1" t)
                           ("NSHELL_AI_MAX_STEPS" "private-value" t)
                           ("?" "private-value" nil)
                           ("status" "256" nil)
                           ("status" "0" t)))))
        (cl-weave:expect-assertions (length cases))
        (dolist (case cases)
          (expect (apply (function retained-p) case) :to-be-truthy)))
      (check-property (:trials 50)
          ((suffix (gen-shell-word :max-length 8)))
        (retained-p "NSHELL_AI_MAX_STEPS" (format nil "invalid-~a" suffix) t))))

  ;; Fixed one-character inputs and generated secrets share the same redaction predicate.
  ;; Property: every generated 8-12 character lowercase-hex value is replaced at
  ;; both of its duplicated occurrences, giving
  ;; "alpha:[REDACTED]:omega:[REDACTED]:tail".
  (it "protects unknown one-character secrets including duplicate setting values"
    (flet ((redacts-p (raw expected values &optional absent)
             (let ((redacted (nshell.feature.assistant:redact-text raw :denylist-values values)))
               (and (string= expected redacted)
                    (or (null absent) (not (search absent redacted)))))))
      (cl-weave:expect-assertions 6)
      (dolist (value (list "1" "7" "Q"))
        (with-repl-test-state
          (repl-test-set-env "NSHELL_AI_MAX_STEPS" "1" t)
          (repl-test-set-env "UNKNOWN_VALUE" value t)
          (let ((values (nth-value 1 (nshell.presentation::%assistant-export-environment-data))))
            (expect (member value values :test (function string=)) :to-be-truthy)
            (expect t :to-be
                    (redacts-p (format nil "prefix:~A:suffix" value)
                               "prefix:[REDACTED]:suffix" values)))))
      (check-property (:trials 100)
          ((value (gen-string :min-length 8 :max-length 12
                              :characters "0123456789abcdef")))
        (redacts-p (format nil "alpha:~A:omega:~A:tail" value value)
                   "alpha:[REDACTED]:omega:[REDACTED]:tail" (list value) value)))))

(describe "assistant-redaction-contracts"
  ;; Fixed shell spellings and generated operands share the same denylist predicate.
  (it "P1 denies quoted assigned and option-wrapped command names"
    (flet ((denied-p (text)
             (string= "" (nshell.feature.assistant:redact-lines
                          text :denylist-paths nil :denylist-commands (list "pass")))))
      (let ((cases '("\"pass\" show" "'pass' show" "p'a'ss show" "p\\ass show"
                   "DUMMY=1 pass show" "ONE=1 TWO=2 /usr/bin/pass show"
                   "sudo -uroot pass show" "sudo -n pass show"
                   "sudo -Eu root pass show" "sudo --user=root pass show"
                   "sudo -u root -- pass show" "env -u DUMMY pass show"
                   "env -uDUMMY pass show" "env DUMMY=1 pass show"
                   "nice -n 10 pass show" "nice -n10 pass show"
                   "stdbuf -oL pass show" "command -- 'pass' show"
                   "echo ok & pass show" "echo ok |& pass show"
                   "echo $(sudo -n pass show)" "echo $(DUMMY=1 pass show)"
                   "echo \"$(pass show)\"" "echo <(pass show)"
                   "echo >(pass show)" "echo $(pass show")))
        (cl-weave:expect-assertions (length cases))
        (dolist (line cases)
          (expect (list line t) :to-equal (list line (denied-p line)))))
      (check-property (:trials 100)
          ((word (gen-shell-word :max-length 8)))
        (every (lambda (prefix)
                 (denied-p (format nil "~a f-~a" prefix word)))
               (list "pass show" "sudo -n pass show" "env DUMMY=1 pass show")))))

  ;; Fixed shell spellings and generated arguments share the same unchanged-output predicate.
  ;; Property: a generated simple command after "echo" is returned unchanged by
  ;; redact-lines with the "pass" denylist.
  (it "P1 retains ordinary arguments and wrapper option values"
    (flet ((retains-p (text)
             (string= text (nshell.feature.assistant:redact-lines
                            text :denylist-paths nil :denylist-commands (list "pass")))))
      (let ((cases '("echo pass" "echo 'pass'" "echo 'x | pass show'"
                   "echo 'x ; pass show'" "DUMMY=1 echo pass"
                   "sudo -u pass echo ok" "sudo --user=pass echo ok"
                   "env -u pass echo ok" "env -upass echo ok"
                   "nice -n 10 echo pass" "stdbuf -oL echo pass"
                   "DUMMY=pass" "echo '$(pass show)'")))
        (cl-weave:expect-assertions (length cases))
        (dolist (line cases)
          (expect (list line t) :to-equal (list line (retains-p line)))))
      (check-property (:trials 100)
          ((line (gen-shell-command :min-words 1 :max-words 3)))
        (retains-p (format nil "echo ~A" line)))))

  ;; Retained: "sk-abcdefghijklmnopqrstuvwxyz", "ghp_12345678901234567890",
  ;; "Bearer abcdefghijklmnopqrstuvwxyz" and the -----BEGIN TEST BLOCK----- body
  ;; are absent while "[REDACTED]" is present.
  ;; Property: generated tokens disappear, surrounding words remain, the known
  ;; prefix table is complete, and short Bearer credentials are redacted.
  (it "removes known token shapes and PEM material"
  (flet ((redacts-p (redacted forbidden)
           (notany (lambda (text) (search text redacted)) forbidden)))
    (let* ((pem (format nil "-----BEGIN TEST BLOCK-----~%fixture-material~%-----END TEST BLOCK-----"))
           (raw (format nil "sk-abcdefghijklmnopqrstuvwxyz ghp_12345678901234567890 Bearer abcdefghijklmnopqrstuvwxyz ~a"
                        pem))
           (redacted (nshell.feature.assistant:redact-text raw)))
      (expect t :to-be (redacts-p redacted (list "sk-abcdefghijklmnopqrstuvwxyz" "ghp_12345678901234567890" "Bearer abcdefghijklmnopqrstuvwxyz" "-----BEGIN TEST BLOCK-----")))



      (expect (search "[REDACTED]" redacted) :to-be-truthy))
    (check-property (:trials 100)
        ((token (%redaction-test-token-generator))
         (before (gen-shell-word))
         (after (gen-shell-word)))
      (let* ((text (format nil "~A ~A ~A" before token after))
             (redacted (nshell.feature.assistant:redact-text text)))
        (and (redacts-p redacted (list token))
             (search "[REDACTED]" redacted)
             (and (search before redacted)
                  (equal '("sk-" "ghp_" "AKIA" "xox")
                         nshell.feature.assistant::+assistant-known-token-prefixes+)
                  (let* ((short (subseq "abcdefghijklmno" 0
                                        (1+ (mod (length before) 15))))
                         (bearer (concatenate 'string "Bearer " short)))
                    (string= "Bearer [REDACTED]"
                             (nshell.feature.assistant:redact-text bearer))))
             (search after redacted))))
  ))

  ;; Retained: the six prefix/length pairs (sk- 26, ghp_ 20, AKIA 16, xox- 20,
  ;; Bearer 26, bearer 26) are the real boundary lengths where the suffix goes.
  (it "covers credential prefixes at their real boundary lengths"
    (flet ((redacts-p (prefix suffix)
             (let* ((raw (concatenate 'string prefix suffix))
                    (redacted (nshell.feature.assistant:redact-text raw)))
               (null (search suffix redacted)))))
      (dolist (case '( ("sk-" . "abcdefghijklmnopqrstuvwxyz")
                     ("ghp_" . "12345678901234567890")
                     ("AKIA" . "IOSFODNN7EXAMPLE")
                     ("xox" . "b-12345678901234567890")
                     ("Bearer " . "abcdefghijklmnopqrstuvwxyz")
                     ("bearer " . "abcdefghijklmnopqrstuvwxyz")))
        (expect t :to-be (redacts-p (car case) (cdr case))))
      (check-property (:trials 50)
        ((index (gen-in-range 0 5))
         (letters (gen-string :min-length 26 :max-length 26
                              :characters "ABCDEFGHIJKLMNOPQRSTUVWXYZ")))
        (let* ((prefix (nth index '("sk-" "ghp_" "AKIA" "xox" "Bearer " "bearer ")))
               (suffix (case index
                         (1 (subseq letters 0 20))
                         (2 (subseq letters 0 16))
                         (3 (concatenate 'string "b-" (subseq letters 0 20)))
                         (otherwise letters))))
          (redacts-p prefix suffix)))))

  ;; Retained: token "ghp_12345678901234567890" and the nested PEM vanish from
  ;; the printed payload, "API_TOKEN" and its one environment entry survive.
  ;; Property: a generated token inside the :form/:args vector is absent from the
  ;; printed payload while the generated :output word survives.
  (it "redacts nested S-expression payloads and environment values"
  (flet ((redacted-p (rendered token)
           (and (not (search token rendered)) (not (null (search "[REDACTED]" rendered))))))
    (let* ((token "ghp_12345678901234567890")
           (pem (format nil "-----BEGIN TEST BLOCK-----~%nested-fixture-material~%-----END TEST BLOCK-----"))
           (payload
             (list :form (list :call "echo" :args (vector token pem))
                   :environment (list "API_TOKEN=fake-environment-value")))
           (redacted (nshell.feature.assistant:redact-payload payload))
           (rendered (prin1-to-string redacted)))
      (cl-weave:expect-assertions 5)
      (expect t :to-be (redacted-p rendered token))
      (expect nil :to-be (search "-----BEGIN TEST BLOCK-----" rendered))
      (expect nil :to-be (search "fake-environment-value" rendered))
      (expect "API_TOKEN" :to-equal
              (first (getf redacted :environment)))
      (expect 1 :to-equal (length (getf redacted :environment)))
      )
    (check-property (:trials 50)
        ((token (%redaction-test-token-generator))
         (visible (gen-shell-word)))
      (let* ((payload (list :form (list :call "echo" :args (vector token))
                            :output visible))
             (rendered
               (prin1-to-string
                (nshell.feature.assistant:redact-payload
                 payload :denylist-paths nil :denylist-commands nil))))
        (and (redacted-p rendered token)
             (search visible rendered))))
  ))

  ;; Retained: the built-in defaults remove
  ;; "cat /Users/example/.ssh/id_ed25519" while the adjacent "visible" survives.
  (it "provides built-in denylist defaults"
    (let ((redacted
            (nshell.feature.assistant:redact-payload
             '(("output" . "cat /Users/example/.ssh/id_ed25519")
               ("message" . "visible"))
             :denylist-paths
             nshell.feature.assistant:+assistant-default-denylist-paths+
             :denylist-commands
             nshell.feature.assistant:+assistant-default-denylist-commands+)))
      (expect nil :to-be (search "id_ed25519" (write-to-string redacted)))
      (expect (search "visible" (write-to-string redacted)) :to-be-truthy)))

  ;; Retained: :environment names "API_TOKEN" and "HOME" survive while
  ;; "secret-environment-value" and "/tmp/private.env" do not, and the
  ;; "visible output" line survives.
  ;; Property: generated names NAME and NAMEX survive in order while the
  ;; generated 20-40 character value is absent from the printed payload.
  (it "keeps environment names while dropping values and denylisted lines"
    (let* ((payload
             (list :environment '("API_TOKEN=secret-environment-value"
                                  ("HOME" . "/Users/example"))
                   :output (format nil "cat /tmp/private.env~%visible output")
                   :command "cat /tmp/private.env"))
           (redacted
             (nshell.feature.assistant:redact-payload
              payload
              :denylist-paths '("*/private.env")
              :denylist-commands '("cat")))
           (printed (with-output-to-string (stream)
                      (write redacted :stream stream))))
      (expect (search "API_TOKEN" printed) :to-be-truthy)
      (expect nil :to-be (search "secret-environment-value" printed))
      (expect nil :to-be (search "/tmp/private.env" printed))
      (expect (search "visible output" printed) :to-be-truthy))
    (check-property (:trials 50)
        ((name (gen-shell-variable-name))
         (value (gen-string :min-length 20 :max-length 40
                            :characters "0123456789abcdef")))
      (let* ((second-name (concatenate 'string name "X"))
             (redacted
               (nshell.feature.assistant:redact-payload
                (list :environment
                      (list (format nil "~A=~A" name value)
                            (cons second-name value)))
                :denylist-paths nil :denylist-commands nil)))
        (and (equal (list name second-name) (getf redacted :environment))
             (not (search value (prin1-to-string redacted)))))))

  ;; Fixed shell boundaries and generated separators share the same output predicate.
  ;; Property: a denylisted command after any of "; ", " && ", " | ", " & " is
  ;; removed, and the same command as an argument of "echo" is kept unchanged.
  (it "matches denylisted commands at shell command boundaries"
    (flet ((redaction-p (text expected commands)
             (string= expected (nshell.feature.assistant:redact-lines
                                text :denylist-paths nil :denylist-commands commands))))
      (dolist (case (quote (("op read" . "")
                            ("echo x | op read" . "")
                            ("echo ok; op read" . "")
                            ("echo ok && op read" . "")
                            ("echo $(op read)" . "")
                            ("sudo -E pass show" . "")
                            ("env -- gh auth token" . "")
                            ("command -- gpg --list" . "")
                            ("echo top" . "echo top")
                            ("echo stop" . "echo stop")
                            ("echo option" . "echo option"))))
        (expect t :to-be
                (redaction-p (car case) (cdr case) (list "pass" "gpg" "op" "gh auth token"))))
      (let ((commands (list "pass" "gpg" "op" "ssh-add" "security" "gh auth token"))
            (separators (list "; " " && " " | " " & ")))
        (check-property (:trials 100)
            ((command-index (gen-in-range 0 (1- (length commands))))
             (separator-index (gen-in-range 0 (1- (length separators))))
             (argument (gen-string :min-length 1 :max-length 8
                                   :characters "0123456789abcdef")))
          (let* ((command (nth command-index commands))
                 (separator (nth separator-index separators))
                 (at-command-position (format nil "echo ok~A~A ~A" separator command argument))
                 (as-argument (format nil "echo ~A ~A" command argument)))
            (and (redaction-p at-command-position "" commands)
                 (redaction-p as-argument as-argument commands)))))))

  ;; Property: generated output containing a credential changes on the first
  ;; pass, and a second pass leaves the redacted text unchanged.
  (it "redacts generated text idempotently"
    (check-property (:trials 100)
        ((token (%redaction-test-token-generator))
         (text (gen-output-text :max-length 40)))
      (let* ((raw (format nil "~A ~A" text token))
             (once (nshell.feature.assistant:redact-text raw)))
        (and (not (search token once))
             (search "[REDACTED]" once)
             (string= once (nshell.feature.assistant:redact-text once)))))))
