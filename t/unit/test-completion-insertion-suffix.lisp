(in-package #:nshell/test)

(defun %suffix-press (&rest keys)
  "Feed KEYS to the line editor. A string is typed, a keyword is one key."
  (dolist (key keys)
    (dolist (event (if (stringp key)
                       (map 'list (lambda (char) (input-key-event :char char)) key)
                       (list (input-key-event key))))
      (multiple-value-bind (state output)
          (nshell.presentation:reduce-input-state nshell.presentation::*input-state* event)
        (setf nshell.presentation::*input-state* state)
        (when (member output '(:complete :complete-search))
          (capture-process-output-event output))))))

(defun %suffix-applied (input cursor kind text)
  (multiple-value-list
   (nshell.presentation:apply-completion
    input (nshell.domain.completion:make-candidate text :kind kind) :cursor cursor)))

(defmacro %with-suffix-git-repl (&body body)
  `(with-test-file-filesystem ((lambda (directory) (declare (ignore directory)) nil)
                               (lambda (directory) (declare (ignore directory)) nil))
     (with-repl-test-state
       (nshell.presentation::seed-repl-completion-knowledge-base nshell.presentation::*kb*)
       (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
       (let ((nshell.domain.completion::*git-branch-lister*
               (lambda (directory) (declare (ignore directory)) (list "feature-one")))
             (nshell.domain.completion::*git-dynamic-cache* (make-hash-table :test #'equal)))
         ,@body))))

(describe "completion-history-trailing-space"
  (it "records an executed line without the space a completion left, as fish does"
    (with-repl-test-state
      (let ((nshell.presentation::*history-persistence-enabled-p* t)
            (appended '()))
        (with-temporary-functions
            (('nshell.presentation::execute-ast
              (lambda (ast) (declare (ignore ast)) 0))
             ('nshell.infrastructure.persistence:append-history-entry
              (lambda (text) (push text appended)))
             ('nshell.presentation::render-prompt-cont
              (lambda () nil)))
          (dolist (input (list "git status " "git status" "echo a\\  " "echo b \\\\ "
                               (format nil "echo c  ~%~%") (format nil "echo d~C" #\Tab)
                               (format nil "echo e \\~%") (format nil "~%")))
            (with-repl-input-state (:mode :insert
                                    :buffer input
                                    :cursor-pos (length input))
              (capture-process-output-event :execute))))
        (expect (list "git status" "git status" "echo a\\ " "echo b \\\\"
                      "echo c" (format nil "echo d~C" #\Tab) (format nil "echo e \\~%"))
                :to-equal
                (reverse appended))
        (expect (find "git status "
                      (history-kit:history-entry-texts
                       (history-kit:history-entries nshell.presentation::*history*))
                      :test #'string=)
                :to-be-falsy)))))

(describe "completion-insertion-suffix"
  (it "separates a sole completion from what is typed next"
    (%with-suffix-git-repl
      (dolist (row '((("git chec" :tab "main") "git checkout main")
                     (("git commit --am" :tab "x") "git commit --amend x")
                     (("git checkout feat" :tab "x") "git checkout feature-one x")))
        (destructuring-bind (keys expected) row
          (with-repl-input-state ()
            (apply #'%suffix-press keys)
            (expect (list keys (nshell.presentation:input-state-buffer
                                nshell.presentation::*input-state*))
                    :to-equal (list keys expected)))))))

  (it "inserts a sole candidate once from Shift-Tab"
    (%with-suffix-git-repl
      (with-repl-input-state ()
        (%suffix-press "git chec" :shift-tab)
        (expect "git checkout "
                :to-equal (nshell.presentation:input-state-buffer
                           nshell.presentation::*input-state*))
        (expect (nshell.presentation::input-state-completion-pager
                 nshell.presentation::*input-state*)
                :to-be-null))))

  (it "keeps the cursor on a word the candidate expects more of"
    (dolist (row '((:option "eq=" "zz eq=")
                   (:command "colon:" "zz colon:")
                   (:command "at@" "zz at@")
                   (:command "dot." "zz dot.")
                   (:command "comma," "zz comma,")
                   (:option "dash-" "zz dash-")
                   (:command "slash/" "zz slash/")
                   (:directory "src/" "zz src/")
                   (:command "plus+" "zz plus+ ")
                   (:command "under_" "zz under_ ")
                   (:file "trail=" "zz trail= ")))
      (destructuring-bind (kind text expected) row
        (expect (list text (%suffix-applied "zz " 3 kind text))
                :to-equal (list text (list expected (length expected)))))))

  (it "moves past an existing space instead of adding another"
    (dolist (row '(("mkdi foo" 4 :command "mkdir" "mkdir foo" 6)
                   ("cat filea foo" 9 :file "filea.txt" "cat filea.txt foo" 14)
                   ("echo $MYPL foo" 10 :variable "$MYPLAIN" "echo $MYPLAIN foo" 14)
                   ("zz eq foo" 5 :option "eq=" "zz eq= foo" 6)))
      (destructuring-bind (input cursor kind text expected position) row
        (expect (list input (%suffix-applied input cursor kind text))
                :to-equal (list input (list expected position))))))

  (it "separates before a newline, a tab or an operator"
    (dolist (next (list #\Newline #\Tab #\; #\| #\> #\< #\& #\)))
      (expect (list next (%suffix-applied (format nil "mkdi~Cx" next) 4 :command "mkdir"))
              :to-equal (list next (list (format nil "mkdir ~Cx" next) 6)))))

  (it "closes an open quote only when a space follows it"
    (dolist (row '(("echo \"plu" 9 :command "plus+" "echo \"plus+\" " 13)
                   ("echo 'plu" 9 :command "plus+" "echo 'plus+' " 13)
                   ("echo \"e" 7 :option "eq=" "echo \"eq=" 9)
                   ("echo \"$MYPL" 11 :variable "$MYPLAIN" "echo \"$MYPLAIN\" " 16)
                   ("echo \"plu\" x" 9 :command "plus+" "echo \"plus+\" x" 13)))
      (destructuring-bind (input cursor kind text expected position) row
        (expect (list input (%suffix-applied input cursor kind text))
                :to-equal (list input (list expected position))))))

  (it "ends a variable with a slash when its value names a directory"
    (host-kit:with-temporary-directory (root)
      (ensure-directories-exist (merge-pathnames "src/" root))
      (with-repl-test-state
        (with-temporary-function
            ('nshell.presentation::repl-completion-environment-arguments
             (lambda ()
               (list :variable-names (list (cons "MYDIRVAR" (namestring root))
                                           (cons "MYREL" "src")
                                           (cons "MYPLAIN" "hello")
                                           (cons "MYEMPTY" ""))
                     :directory (namestring root))))
          (dolist (row '((("echo $MYD" :tab "x") "echo $MYDIRVAR/x")
                         (("echo $MYR" :tab "x") "echo $MYREL/x")
                         (("echo $MYP" :tab "x") "echo $MYPLAIN x")
                         (("echo $MYE" :tab "x") "echo $MYEMPTY x")
                         (("echo ${MYP" :tab "}") "echo ${MYPLAIN}")))
            (destructuring-bind (keys expected) row
              (with-repl-input-state ()
                (apply #'%suffix-press keys)
                (expect (list keys (nshell.presentation:input-state-buffer
                                    nshell.presentation::*input-state*))
                        :to-equal (list keys expected)))))
          ;; fish 4.9.3 adds no slash when a space already follows the word.
          (with-repl-input-state ()
            (%suffix-press "echo $MYD tail" :left :left :left :left :left :tab)
            (expect (list (nshell.presentation:input-state-buffer
                           nshell.presentation::*input-state*)
                          (nshell.presentation:input-state-cursor-pos
                           nshell.presentation::*input-state*))
                    :to-equal (list "echo $MYDIRVAR tail" 15)))))))

  (it "keeps the slash of a directory variable before an operator"
    (expect (multiple-value-list
             (nshell.presentation:apply-completion
              "echo $MYD;x"
              (nshell.domain.completion:make-candidate
               "$MYDIRVAR" :kind :variable :directory-p t)
              :cursor 9))
            :to-equal (list "echo $MYDIRVAR/;x" 15)))

  (it "completes the word before an operator and keeps the rest of the line"
    (host-kit:with-temporary-directory (root)
      (with-repl-test-state
        (with-temporary-function
            ('nshell.presentation::repl-completion-environment-arguments
             (lambda ()
               (list :variable-names (list (cons "MYPLAIN" "hello"))
                     :directory (namestring root))))
          (dolist (operator '(";" "|" "&" ">" "<" "&&" "||"))
            (with-repl-input-state ()
              (%suffix-press "echo $MYPL" operator "x")
              (dotimes (index (1+ (length operator)))
                (%suffix-press :left))
              (%suffix-press :tab)
              (expect (list (nshell.presentation:input-state-buffer
                             nshell.presentation::*input-state*)
                            (nshell.presentation:input-state-cursor-pos
                             nshell.presentation::*input-state*))
                      :to-equal (list (format nil "echo $MYPLAIN ~Ax" operator)
                                      14)))))))))

(defmacro %with-suffix-variables ((root) &body body)
  `(host-kit:with-temporary-directory (,root)
     (with-repl-test-state
       (with-temporary-function
           ('nshell.presentation::repl-completion-environment-arguments
            (lambda ()
              (list :variable-names (list (cons "MYDIRVAR" (namestring ,root)))
                    :directory (namestring ,root))))
         ,@body))))

(defun %suffix-tab-at (line back)
  "LINE typed, the cursor moved BACK characters and Tab pressed."
  (with-repl-input-state ()
    (%suffix-press line)
    (dotimes (index back)
      (%suffix-press :left))
    (%suffix-press :tab)
    (nshell.presentation:input-state-buffer nshell.presentation::*input-state*)))

(describe "completion-at-a-quote-or-an-operator"
  (it "does not finish a variable name after its closing quote, as fish does not"
    (%with-suffix-variables (root)
      (dolist (row '(("echo \"$MYD\"" 0) ("echo \"$MYD\" tail" 5)))
        (destructuring-bind (line back) row
          (expect (list line (%suffix-tab-at line back)) :to-equal (list line line))))
      (expect (%suffix-tab-at "echo \"$MYD\"" 1) :to-equal "echo \"$MYDIRVAR/\"")))

  (it "puts a space, not a slash, before a parenthesis that closes nothing"
    (flet ((applied (line cursor)
             (multiple-value-list
              (nshell.presentation:apply-completion
               line
               (nshell.domain.completion:make-candidate
                "$MYDIRVAR" :kind :variable :directory-p t)
               :cursor cursor))))
      (expect (applied "echo $MYD)x" 9) :to-equal (list "echo $MYDIRVAR )x" 15))
      (expect (applied "echo \"(\" $MYD)x" 13) :to-equal (list "echo \"(\" $MYDIRVAR )x" 19))
      (expect (applied "(echo $MYD)" 10) :to-equal (list "(echo $MYDIRVAR/)" 16))))

  (it "completes nothing inside an operator, as fish does"
    (with-test-file-filesystem
        ((lambda (directory) (declare (ignore directory)) (list "zfile"))
         (lambda (directory) (declare (ignore directory)) nil))
      (with-repl-test-state
        (setf nshell.presentation::*repl-filesystem* *completion-test-filesystem*)
        (dolist (operator '("&&" "||" "&>" "&|" "|&"))
          (let ((line (format nil "echo x ~ay" operator)))
            (expect (list line (%suffix-tab-at line 2)) :to-equal (list line line)))))))

  (it "tells an operator from quoted and escaped characters"
    (flet ((kept (line cursor)
             (nshell.presentation::%completion-candidates-keeping-word
              line cursor (list "zfile"))))
      (expect (kept "echo x &&y" 8) :to-be-null)
      (expect (kept "echo x &&y" 7) :to-equal (list "zfile"))
      (expect (kept "echo x && y" 9) :to-equal (list "zfile"))
      (expect (kept "echo x \\&&y" 9) :to-equal (list "zfile")))))
