(in-package #:nshell/test)

(describe "nix environment proposals"
  (it "requires a matching project file and an available command"
    (expect '("nix develop") :to-equal
            (nshell.domain.prompting:nix-environment-proposals t nil nil t nil nil))
    (expect '("nix-shell") :to-equal
            (nshell.domain.prompting:nix-environment-proposals nil t nil nil t nil))
    (expect '("nix-shell") :to-equal
            (nshell.domain.prompting:nix-environment-proposals t t nil nil t nil))
    (expect '("direnv allow") :to-equal
            (nshell.domain.prompting:nix-environment-proposals nil nil t t t t))
    (expect nil :to-equal
            (nshell.domain.prompting:nix-environment-proposals t t nil nil nil nil))))

(describe "nix proposal output"
  (it "suppresses proposals by default and permits an explicit opt-in"
    (host-kit:with-temporary-directory (directory)
      (with-open-file (stream (merge-pathnames "flake.nix" directory)
                              :direction :output :if-exists :error)
        (write-string "{}" stream))
      (with-repl-test-state
        (let ((nshell.presentation::*interactive-terminal-installed-p* t)
              (nshell.presentation::*agent-session* nil)
              (nshell.presentation::*nix-proposal-directory* nil))
          (with-temporary-functions
              (('nshell.presentation::boundary-current-directory
                (lambda () (namestring directory)))
               ('nshell.presentation::%repl-external-command-available-p
                (lambda (name) (and (string= name "nix") name))))
            (expect "" :to-equal
                    (capture-standard-output
                      (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))
            (repl-test-set-env "NSHELL_NIX_SUGGESTIONS" "on" t)
            (expect (search "nix develop"
                            (capture-standard-output
                              (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))
                    :to-be-truthy)
            (let ((nshell.application:*safe-mode-p* t)
                  (nshell.presentation::*nix-proposal-directory* nil))
              (expect "" :to-equal
                      (capture-standard-output
                        (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))))))))
  (it "s5 review proposes a flake created after an empty probe"
    (host-kit:with-temporary-directory (directory)
      (let ((old-directory (uiop:getcwd)))
        (unwind-protect
             (with-repl-test-state
               (uiop:chdir directory)
               (let ((nshell.presentation::*interactive-terminal-installed-p* t)
                     (nshell.presentation::*nix-proposal-directory* nil))
                 (repl-test-set-env "NSHELL_NIX_SUGGESTIONS" "on" t)
                 (repl-test-set-env "PATH" (namestring directory) t)
                 (let ((nix (merge-pathnames "nix" directory)))
                   (with-open-file (stream nix :direction :output :if-exists :error)
                     (write-string "unused" stream))
                   (sb-posix:chmod (namestring nix) #o700))
                 (expect "" :to-equal
                         (capture-standard-output
                           (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))
                 (with-open-file (stream (merge-pathnames "flake.nix" directory)
                                         :direction :output :if-exists :error)
                   (write-string "{}" stream))
                 (expect (search "nix develop"
                                 (capture-standard-output
                                   (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))
                         :to-be-truthy)
                 (let ((other (merge-pathnames "other/" directory)))
                   (ensure-directories-exist other)
                   (uiop:chdir other)
                   (capture-standard-output
                     (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0))
                   (uiop:chdir directory)
                   (expect (search "nix develop"
                                   (capture-standard-output
                                     (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0)))
                           :to-be-truthy))))
          (uiop:chdir old-directory)))))

  (it "does not print proposals outside an interactive terminal"
    (host-kit:with-temporary-directory (directory)
      (with-open-file (stream (merge-pathnames "flake.nix" directory)
                              :direction :output :if-exists :error)
        (write-string "{}" stream))
      (let ((nshell.presentation::*interactive-terminal-installed-p* nil)
            (nshell.presentation::*agent-session* nil)
            (nshell.presentation::*nix-proposal-directory* nil))
        (with-temporary-functions
            (('nshell.presentation::boundary-current-directory
              (lambda () (namestring directory)))
             ('nshell.presentation::%repl-external-command-available-p
              (lambda (name) (and (string= name "nix") name))))
          (expect "" :to-equal
                  (capture-standard-output
                    (nshell.presentation::%nix-proposal-postexec-hook "true" 0 0))))))))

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
