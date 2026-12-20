(in-package #:nshell/test)

(describe "direnv environment integration"
  (it "keeps the environment when direnv reports no changes"
    (let ((nshell.presentation::*environment*
            (nshell.domain.environment:env-set
             (nshell.domain.environment:make-default-environment) "S5_OLD" "old" t)))
      (nshell.presentation::%apply-direnv-json "")
      (expect "old" :to-equal
              (nshell.domain.environment:env-get nshell.presentation::*environment* "S5_OLD"))))

  (it "exports strings and unsets null entries"
    (let ((nshell.presentation::*environment*
            (nshell.domain.environment:env-set
             (nshell.domain.environment:make-default-environment) "S5_OLD" "old" t)))
      (nshell.presentation::%apply-direnv-json
       "{\"S5_NEW\":\"new\",\"S5_OLD\":null}")
      (expect "new" :to-equal
              (nshell.domain.environment:env-get nshell.presentation::*environment* "S5_NEW"))
      (expect nil :to-be
              (nshell.domain.environment:env-get nshell.presentation::*environment* "S5_OLD"))))

  (it "does not partially apply invalid environment values"
    (let ((nshell.presentation::*environment*
            (nshell.domain.environment:env-set
             (nshell.domain.environment:make-default-environment) "S5_OLD" "old" t)))
      (expect (lambda () (nshell.presentation::%apply-direnv-json
                          "{\"S5_OLD\":\"new\",\"S5_BAD\":42}"))
              :to-throw 'error)
      (expect "old" :to-equal
              (nshell.domain.environment:env-get nshell.presentation::*environment* "S5_OLD")))))
