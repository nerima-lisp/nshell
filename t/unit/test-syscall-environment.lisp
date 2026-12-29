(in-package #:nshell/test)

(describe "syscall-environment"
  (it "reads the process environment and working directory"
    (let ((entries (nshell.infrastructure.acl:current-environment-entries)))
      (expect entries :to-be-truthy)
      (expect (some (lambda (entry)
                      (and (stringp entry)
                           (find #\= entry)))
                    entries)
              :to-be-truthy))
    (expect (or (stringp (nshell.infrastructure.acl:current-working-directory))
                (pathnamep (nshell.infrastructure.acl:current-working-directory)))
            :to-be-truthy))

  (it "reads a named process environment value"
    (expect (stringp
             (nshell.infrastructure.acl:current-environment-value "PATH"))
            :to-be-truthy))

  (it "validates environment variable names at the boundary"
    (expect (lambda ()
              (nshell.infrastructure.acl:current-environment-value 42))
            :to-throw 'type-error))

  (it "returns nil for an unset process environment value"
    (expect nil :to-equal
            (nshell.infrastructure.acl:current-environment-value
             "NSHELL_VALUE_THAT_IS_NOT_SET")))

  (it "delegates working-directory lookup to the host"
    (with-temporary-function
        ('host-kit:getcwd (lambda () #p"/tmp/nshell-test/"))
      (expect #p"/tmp/nshell-test/"
              :to-equal
              (nshell.infrastructure.acl:current-working-directory))))

  (it "keeps a directory name that is not a Lisp pattern as it is"
    (let ((original (sb-posix:getcwd)))
      (host-kit:with-temporary-directory (parent)
        (dolist (name '("a[b" "[id]" "a*b?" "a\\b"))
          (let ((path (format nil "~A/~A"
                              (string-right-trim "/" (sb-ext:native-namestring (truename parent)))
                              name)))
            (sb-posix:mkdir (sb-ext:parse-native-namestring path) #o700)
            (unwind-protect
                 (progn
                   (nshell.infrastructure.acl:change-working-directory path)
                   (expect (string-right-trim
                            "/" (sb-ext:native-namestring
                                 (nshell.infrastructure.acl:current-working-directory)))
                           :to-equal path))
              (sb-posix:chdir original)
              (sb-posix:rmdir (sb-ext:parse-native-namestring path))))))))

  (it "prefers explicitly exported environment entries"
    (let ((nshell.infrastructure.acl:*exported-environment*
            '("NSHELL_TEST_VALUE=explicit")))
      (expect nshell.infrastructure.acl:*exported-environment*
              :to-equal
              (nshell.infrastructure.acl::%get-environment))))

  (it "inherits the process environment when no exports are set"
    (let ((nshell.infrastructure.acl:*exported-environment* nil))
      (expect (some (lambda (entry)
                      (and (stringp entry)
                           (find #\= entry)))
                    (nshell.infrastructure.acl::%get-environment))
              :to-be-truthy))))
