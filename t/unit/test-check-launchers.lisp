(in-package #:nshell/test)

;;; A check that nothing launches looks like coverage and is none.  These
;;; functions find the check scripts and models no workflow or flake output runs.

(defparameter +check-launch-commands+
  '("python3" "python" "perl" "bash" "sh" "sbcl" "emacs" "tlc" "entryPoint"))

(defun check-file-p (pathname)
  "True for a TLA+ model and for a script named test-*, test_*, check-* or check_*."
  (let ((name (or (pathname-name pathname) ""))
        (type (pathname-type pathname)))
    (or (equal type "tla")
        (and (member type '("py" "pl" "sh" "el" "lisp") :test #'equal)
             (some (lambda (prefix) (uiop:string-prefix-p prefix name))
                   '("test-" "test_" "check-" "check_"))
             t))))

(defun %check-launcher-code (line)
  "LINE without its comment, or an empty string for the name of a workflow step."
  (let ((code (subseq line 0
                      (loop for index from 0 below (length line)
                            when (and (char= (char line index) #\#)
                                      (or (zerop index)
                                          (member (char line (1- index))
                                                  '(#\Space #\Tab))))
                              return index
                            finally (return (length line))))))
    (if (some (lambda (prefix)
                (uiop:string-prefix-p prefix (string-left-trim " " code)))
              '("name:" "- name:"))
        ""
        code)))

(defun %check-launch-command-p (word)
  "True when WORD ends in the name of an interpreter: alone, as a path, in a
variable such as $my_sbcl, or at the start of a quoted command."
  (let ((word (string-trim "\"'(){};$" word)))
    (and (not (find #\. word))
         (member (subseq word (1+ (or (position-if (lambda (character)
                                                     (find character "/_='\"("))
                                                   word :from-end t)
                                      -1)))
                 +check-launch-commands+ :test #'string=)
         t)))

(defun %check-launch-paths (word directory)
  "The repository paths WORD may name in a launcher that lives in DIRECTORY."
  (let* ((word (string-trim "\"'();,}" word))
         (slash (position #\/ word)))
    (cond ((and slash (uiop:string-prefix-p "$" word))
           (let ((rest (subseq word (1+ slash))))
             (list rest (concatenate 'string directory rest))))
          ((uiop:string-prefix-p "./" word) (list (subseq word 2)))
          (t (list word)))))

(defun check-launch-targets (path text)
  "Every path the launcher PATH with contents TEXT passes to an interpreter on
the same line."
  (let ((directory (subseq path 0 (1+ (or (position #\/ path :from-end t) -1)))))
    (loop for line in (uiop:split-string text :separator '(#\Newline))
          for words = (uiop:split-string (%check-launcher-code line)
                                         :separator '(#\Space #\Tab))
          append (loop for word in (rest (member-if #'%check-launch-command-p words))
                       append (%check-launch-paths word directory)))))

(defun unlaunched-checks (checks roots scripts)
  "The CHECKS reached neither from ROOTS nor from a launched one of SCRIPTS.
ROOTS and SCRIPTS are alists from a path to its contents."
  (let ((launched '())
        (pending roots))
    (loop while pending
          do (destructuring-bind (path . text) (pop pending)
               (dolist (target (check-launch-targets path text))
                 (unless (member target launched :test #'string=)
                   (push target launched)
                   (let ((script (assoc target scripts :test #'string=)))
                     (when script (push script pending)))))))
    (remove-if (lambda (check) (member check launched :test #'string=)) checks)))

(defun %check-repository-files (root &rest directories)
  (labels ((walk (directory)
             (append (uiop:directory-files directory)
                     (mapcan #'walk (uiop:subdirectories directory)))))
    (mapcan (lambda (directory) (walk (merge-pathnames directory root)))
            directories)))

(defun repository-unlaunched-checks (root)
  (flet ((contents (files)
           (loop for file in files
                 collect (cons (static-check-relative-path file root)
                               (uiop:read-file-string file)))))
    (let ((files (%check-repository-files root "scripts/" "t/scripts/" "t/models/")))
      (unlaunched-checks
       (sort (loop for file in files
                   when (check-file-p file)
                     collect (static-check-relative-path file root))
             #'string<)
       (contents (cons (merge-pathnames "flake.nix" root)
                       (%check-repository-files root ".github/workflows/")))
       (contents (remove-if-not (lambda (file) (equal (pathname-type file) "sh"))
                                files))))))

(describe "check launchers"
  (it "finds a launcher for every check script and model"
    (let ((root (static-check-project-root)))
      (unless (probe-file (merge-pathnames ".github/workflows/ci.yml" root))
        (skip "the Nix build source leaves out the workflows and most scripts"))
      (expect (repository-unlaunched-checks root) :to-equal nil)))
  (it "takes test and check scripts and models as checks"
    (dolist (path '("scripts/test-dummy.py" "scripts/test_dummy.py"
                    "scripts/check-dummy.sh" "t/scripts/test-dummy.pl"
                    "t/models/Dummy.tla"))
      (expect (list path t) :to-equal (list path (check-file-p path))))
    (dolist (path '("scripts/verify-dummy.pl" "scripts/testing.py"
                    "t/models/Dummy.cfg" "scripts/test-dummy.json"))
      (expect (list path nil) :to-equal (list path (check-file-p path)))))
  (it "accepts each way a launcher names a check"
    (dolist (line '("          python3 -B scripts/test-dummy.py --all"
                    "        run: python3 scripts/test-dummy.py"
                    "  sudo /usr/bin/python3 ./scripts/test-dummy.py"
                    "  python3 ${self}/scripts/test-dummy.py"
                    "  nix shell .#tools --command python3 scripts/test-dummy.py # why"
                    "  alias t='python3 \"$ROOT/scripts/test-dummy.py\"'"
                    "  entryPoint = \"scripts/test-dummy.py\";"))
      (expect (list line nil) :to-equal
              (list line (unlaunched-checks '("scripts/test-dummy.py")
                                            (list (cons "flake.nix" line)) '())))))
  (it "reports a check that is only mentioned"
    (dolist (line '(""
                    "  # python3 scripts/test-dummy.py"
                    "      - name: Run python3 scripts/test-dummy.py"
                    "  python3 t/scripts/test-dummy.py"
                    "  python3 scripts/test-dummy.py.orig"
                    "  python3 scripts/run.py # scripts/test-dummy.py"))
      (expect (list line '("scripts/test-dummy.py")) :to-equal
              (list line (unlaunched-checks '("scripts/test-dummy.py")
                                            (list (cons "flake.nix" line)) '())))))
  (it "follows a shell script only when something launches it"
    (let ((checks '("scripts/test-all.sh" "scripts/test-dummy.lisp"))
          (scripts '(("scripts/test-all.sh"
                      . "\"$my_sbcl\" --script \"$here/test-dummy.lisp\""))))
      (expect (unlaunched-checks
               checks '((".github/workflows/ci.yml" . "run: bash scripts/test-all.sh"))
               scripts)
              :to-equal nil)
      (expect (unlaunched-checks checks '() scripts) :to-equal checks))))
