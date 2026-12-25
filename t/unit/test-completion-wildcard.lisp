(in-package #:nshell/test)

(defun %wildcard-test-filesystem (tree)
  "A filesystem of TREE, a list of (DIRECTORY NAME...); a NAME ending in
/ is a directory and one ending in @ is a link to one."
  (nshell.domain.filesystem:make-filesystem
   :directory-files (constantly nil)
   :subdirectories (constantly nil)
   :executable-p (constantly nil)
   :completion-entries
   (lambda (directory)
     (loop for name in (rest (assoc directory tree :test #'string=))
           for mark = (position-if (lambda (char) (find char "/@")) name
                                   :start (1- (length name)))
           collect (if (and mark (char= (char name mark) #\@))
                       (nshell.domain.filesystem:make-filesystem-completion-entry
                        :name (subseq name 0 mark) :kind :symbolic-link
                        :target-kind :directory)
                       (nshell.domain.filesystem:make-filesystem-completion-entry
                        :name (subseq name 0 mark)
                        :kind (if mark :directory :regular-file)))))))

(defparameter *wildcard-test-tree*
  '(("./" "alpha.txt" "alpine.txt" "beta.md" "my file.txt" ".hidden" "docs/" "docs2/")
    ("docs/" "a.md" "read me.md")
    ("docs2/" "a.md")
    ("docs3/" ".git/" ".rc" "seen")
    ("docs3/.git/" "config")
    ("/home/t/" "work/")
    ("one/" "only.txt" "onlydir/")
    ("num/" "-x" "B" "F3" "_z" "a" "e1" "f1" "f10" "f2")
    ("zero/" "z" "z-1" "z.1" "z001" "z01" "z01b" "z02" "z1" "z10" "z1a" "z2")
    ("lnk/" "d/" "sd@")
    ("lnk/d/" "in.txt")
    ("lnk/sd/" "in.txt" "back@")
    ("lnk/sd/back/" "in.txt")))

(defun %line-after-tab (line &key (cursor (length line)) (mode :insert)
                               (tree *wildcard-test-tree*))
  "The line, its cursor and whether a list is open after Tab on LINE."
  (with-repl-test-state
    (let ((nshell.presentation::*repl-filesystem* (%wildcard-test-filesystem tree))
          (nshell.presentation::*input-state*
            (input-state :buffer line :cursor-pos cursor :mode mode)))
      (capture-standard-output
        (nshell.presentation::%process-complete-output-event))
      (let ((state nshell.presentation::*input-state*))
        (list (nshell.presentation:input-state-buffer state)
              (nshell.presentation:input-state-cursor-pos state)
              (not (null (nshell.presentation::input-state-completion-pager state))))))))

(defun %expanded (line)
  (list line (length line) nil))

(describe "completion-wildcard"
  (it "replaces a wildcard with every path it matches"
    (loop for (line expected)
            in `(("zz *.txt" "zz alpha.txt alpine.txt my\\ file.txt ")
                 ("zz be*" "zz beta.md ")
                 ("zz doc*" "zz docs docs2 ")
                 ("zz doc*/a*" "zz docs/a.md docs2/a.md ")
                 ("zz docs/*" "zz docs/a.md docs/read\\ me.md ")
                 ("zz .h*" "zz .hidden ")
                 ("zz **.md" "zz beta.md docs/a.md docs/read\\ me.md docs2/a.md ")
                 ("zz \"my \"*" "zz my\\ file.txt ")
                 ("zz one/'only'*" "zz one/only.txt one/onlydir ")
                 ("zz {al,be}*" "zz alpha.txt alpine.txt beta.md ")
                 ("zz {al*,beta.md}" "zz alpha.txt alpine.txt beta.md ")
                 ("zz {al*,nosuch}" "zz alpha.txt alpine.txt nosuch ")
                 ("zz {zzz*,beta.md}" "zz beta.md ")
                 ("zz {be*,be*}" "zz beta.md beta.md ")
                 ("zz docs3/*" "zz docs3/seen ")
                 ("zz docs3/**" "zz docs3/seen ")
                 ("zz ./al*" "zz ./alpha.txt ./alpine.txt ")
                 ("zz one//*" "zz one/only.txt one/onlydir ")
                 ("zz num/*" "zz num/-x num/_z num/a num/B num/e1 num/f1 num/f2 num/F3 num/f10 ")
                 ("zz zero/z*" ,(format nil "zz ~{zero/~a ~}" '("z" "z-1" "z.1" "z001" "z01" "z1" "z1a" "z01b" "z02" "z2" "z10")))
                 ("zz lnk/**" "zz lnk/d lnk/d/in.txt lnk/sd lnk/sd/back lnk/sd/in.txt ")
                 ("zz a > be*" "zz a > beta.md ")
                 ("al*" "alpha.txt alpine.txt "))
          do (expect (%expanded expected) :to-equal (%line-after-tab line))))
  (it "leaves a word alone when nothing matches or the wildcard is quoted"
    (dolist (line '("zz nothing*" "zz \"*.txt\"" "zz '*.txt'" "zz \\*.txt" "zz $x*"))
      (expect (%expanded line) :to-equal (%line-after-tab line))))
  (it "replaces the word the cursor is in and keeps the rest of the line"
    (loop for cursor in '(3 6 8)
          do (expect '("zz alpha.txt alpine.txt my\\ file.txt  foo" 37 nil) :to-equal
                     (%line-after-tab "zz *.txt foo" :cursor cursor))))
  (it "quotes a name as one word, as fish does unless nshell reads the mark"
    (loop for (name quoted)
            in '(("a b" "a\\ b") ("a'b" "a\\'b") ("a\"b" "a\\\"b") ("c$d" "c\\$d")
                 ("e(f)" "e\\(f\\)") ("-dash" "./-dash") ("~tilde" "\\~tilde")
                 ("x#y" "x#y") ("%p" "\\%p") ("a%b" "a%b") ("#hash" "\\#hash") ("日本" "日本")
                 ("star*" "star\\*") ("b[c]" "b\\[c\\]") ("br{a,b}" "br\\{a,b\\}")
                 ("bs\\x" "bs\\\\x") ("s;c" "s\\;c") ("a&b" "a\\&b") ("p|q" "p\\|q")
                 ("lt<gt>" "lt\\<gt\\>") ("eq=" "eq=") ("ca^" "ca^") ("^a^b" "\\^a^b") (",c" "\\,c") ("x,y" "x,y")
                 ("a:b" "a:b") ("@at" "@at") ("ab!" "ab\\!") ("q?" "q\\?") ("bt`x" "bt\\`x") ("it's $x" "it\\'s\\ \\$x"))
          do (expect (%expanded (format nil "zz ~a " quoted)) :to-equal
                     (%line-after-tab "zz *" :tree (list (list "./" name))))))
  (it "puts ./ before a matched name that a command would read as an option"
    (loop for (name quoted)
            in '(("-rf" "./-rf") ("--help" "./--help") ("--" "./--") ("-" "./-")
                 ("-a b" "./-a\\ b") ("-it's" "./-it\\'s") ("-$x" "./-\\$x")
                 ("-x;y" "./-x\\;y") ("-~" "./-~"))
          do (expect (%expanded (format nil "rm ~a " quoted)) :to-equal
                     (%line-after-tab "rm *" :tree (list (list "./" name))))))
  (it "protects a dash name however the pattern was typed, except after --"
    (let ((tree '(("./" "-rf"))))
      (loop for (line expected)
              in '(("rm -*" "rm ./-rf ")
                   ("rm \"-r\"*" "rm ./-rf ")
                   ("rm ./*" "rm ./-rf ")
                   ("rm {x,*}" "rm x ./-rf ")
                   ("sudo -- rm *" "sudo -- rm ./-rf ")
                   ("rm -- a; rm *" "rm -- a; rm ./-rf ")
                   ("rm -- *" "rm -- -rf ")
                   ("sudo rm -- *" "sudo rm -- -rf "))
            do (expect (%expanded expected) :to-equal (%line-after-tab line :tree tree)))))
  (it "reads a -- that is the value of a grep option as no terminator"
    (let ((tree '(("./" "-rf"))))
      (loop for (line expected)
              in '(("grep -e -- *" "grep -e -- ./-rf ")
                   ("grep -f -- *" "grep -f -- ./-rf ")
                   ("grep -ie -- *" "grep -ie -- ./-rf ")
                   ("sudo rg --regexp -- *" "sudo rg --regexp -- ./-rf ")
                   ("grep -e x -- *" "grep -e x -- -rf ")
                   ("grep -e -- -- *" "grep -e -- -- -rf ")
                   ("grep -- -e *" "grep -- -e -rf "))
            do (expect (%expanded expected) :to-equal (%line-after-tab line :tree tree)))))
  (it "protects a dash directory and keeps a dash that was typed, not matched"
    (loop for (line expected tree)
            in '(("rm */*" "rm ./-d/x " (("./" "-d/") ("-d/" "x")))
                 ("zz {-n,ke*}" "zz -n keep " (("./" "keep")))
                 ("zz --file=*" "zz --file=x " (("./" "--file=x"))))
          do (expect (%expanded expected) :to-equal (%line-after-tab line :tree tree))))
  (it "keeps the line when a name has a control character or the paths are too many"
    (dolist (names (list (list (format nil "t~cb" #\Tab))
                         (loop for index below 257 collect (format nil "f~d" index))))
      (expect (%expanded "zz *") :to-equal
              (%line-after-tab "zz *" :tree (list (cons "./" names))))))
  (it "leaves the head of an S-expression alone"
    (dolist (line '("(al*" "( al*"))
      (expect (%expanded line) :to-equal (%line-after-tab line))))
  (it "never turns a file name into the home directory"
    (let ((tree '(("./" "~/" "~old/") ("~/" "in") ("~old/" "x") ("/home/t/" "work/"))))
      (loop for (line expected)
              in '(("zz ~*" "zz \\~ \\~old ")
                   ("zz *" "zz \\~ \\~old ")
                   ("zz */*" "zz \\~/in \\~old/x ")
                   ("zz \\~/*" "zz \\~/in ")
                   ("zz ~old/*" "zz ~old/*"))
            do (expect (%expanded expected) :to-equal (%line-after-tab line :tree tree)))))
  (it "lists HOME for a typed ~/ and keeps the ~ as typed"
    (with-repl-test-state
      (expect "zz ~/work " :to-equal
              (nshell.presentation:input-state-buffer
               (nshell.presentation::expand-wildcard-at-cursor
                (input-state :buffer "zz ~/wo*" :cursor-pos 8)
                (%wildcard-test-filesystem *wildcard-test-tree*)
                :home-directory "/home/t")))))
  (it "leaves a ~ inside a brace alone"
    (expect (%expanded "zz {~/a,be*}") :to-equal (%line-after-tab "zz {~/a,be*}")))
  (it "refuses a brace expansion that names too many words before building them"
    (dolist (line '("zz {1..999999999}*"
                    "zz {a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}{a,b}*"))
      (expect (%expanded line) :to-equal (%line-after-tab line))))
  (it "keeps the visual selection inside a line that became shorter"
    (with-repl-test-state
      (let ((expanded (nshell.presentation::expand-wildcard-at-cursor
                       (input-state :buffer "zz be**********" :cursor-pos 5
                                    :mode :vi-visual :vi-visual-anchor 14)
                       (%wildcard-test-filesystem *wildcard-test-tree*))))
        (expect "zz beta.md " :to-equal (nshell.presentation:input-state-buffer expanded))
        (expect 10 :to-equal
                (nshell.presentation::input-state-vi-visual-anchor expanded))))))
