(in-package #:nshell/test)

(defun auto-pair-type (text &key (buffer "") (cursor (length buffer)))
  "Type TEXT one character at a time into a state holding BUFFER."
  (let ((state (input-state :buffer buffer :cursor-pos cursor)))
    (loop for character across text
          do (setf state (reduce-once-state state :char character)))
    state))

(defun auto-pair-result (state)
  (list (nshell.presentation:input-state-buffer state)
        (nshell.presentation:input-state-cursor-pos state)))

(describe "auto-pair"
  (it "closes an opening parenthesis at the start of an s-expression"
    (expect (auto-pair-result (auto-pair-type "("))
            :to-equal '("()" 1)))

  (it "pairs nested openers inside an s-expression"
    (expect (auto-pair-result (auto-pair-type "(echo (list"))
            :to-equal '("(echo (list))" 11)))

  (it "steps over the closing parenthesis that was added"
    (expect (auto-pair-result (auto-pair-type "(echo 1)"))
            :to-equal '("(echo 1)" 8))
    (expect (auto-pair-result (auto-pair-type "(a (b))"))
            :to-equal '("(a (b))" 7)))

  (it "steps over a closer while an outer form is still open"
    (expect (auto-pair-result (auto-pair-type ")" :buffer "(a (b)" :cursor 5))
            :to-equal '("(a (b)" 6))
    (expect (auto-pair-result (auto-pair-type "(a (b)"))
            :to-equal '("(a (b))" 6)))

  (it "types a closing parenthesis normally when the next character is not one"
    (expect (auto-pair-result (auto-pair-type ")" :buffer "(a" ))
            :to-equal '("(a)" 3))
    (expect (auto-pair-result (auto-pair-type ")" :buffer "(a b" :cursor 2))
            :to-equal '("(a) b" 3)))

  (it "pairs a parenthesis in a bare-line, because the user's fish does"
    (expect (auto-pair-result (auto-pair-type "echo (a"))
            :to-equal '("echo (a)" 7))
    (expect (auto-pair-result (auto-pair-type "("  :buffer "echo "))
            :to-equal '("echo ()" 6)))

  (it "pairs a bare-line parenthesis where the autopair plugin does"
    (loop for (buffer cursor expected)
            in `(("ab" 1 ("a(b" 2))
                 ("ab" 0 ("(ab" 1))
                 ("a b" 1 ("a() b" 2))
                 ("echo ]" 5 ("echo ()]" 6))
                 ("echo \"a " 8 ("echo \"a ()" 9))
                 ("echo \"a\"" 7 ("echo \"a()\"" 8))
                 ("# x" 3 ("# x()" 4))
                 ("echo $" 6 ("echo $()" 7))
                 (,(format nil "a~%b") 1 (,(format nil "a()~%b") 2)))
          do (expect (list buffer cursor
                           (auto-pair-result
                            (auto-pair-type "(" :buffer buffer :cursor cursor)))
                     :to-equal (list buffer cursor expected))))

  (it "steps over any following ) in a bare-line, as the autopair plugin does"
    (loop for (buffer cursor expected)
            in '(("echo )" 5 ("echo )" 6))
                 ("echo x)" 6 ("echo x)" 7))
                 ("echo \")\"" 6 ("echo \")\"" 7))
                 ("echo " 5 ("echo )" 6)))
          do (expect (list buffer cursor
                           (auto-pair-result
                            (auto-pair-type ")" :buffer buffer :cursor cursor)))
                     :to-equal (list buffer cursor expected))))

  (it "does not pair inside a string"
    (expect (auto-pair-result (auto-pair-type "(echo \"a("))
            :to-equal '("(echo \"a(\")" 9))
    (expect (auto-pair-result (auto-pair-type ")" :buffer "(echo \"a()\")" :cursor 9))
            :to-equal '("(echo \"a())\")" 10)))

  (it "does not pair inside a comment or after a character prefix"
    (expect (auto-pair-result (auto-pair-type "(a ; (b"))
            :to-equal '("(a ; (b)" 7))
    (expect (auto-pair-result (auto-pair-type "(a #\\("))
            :to-equal '("(a #\\()" 6)))

  (it "does not pair before a word"
    (expect (auto-pair-result (auto-pair-type "(" :buffer "(a b" :cursor 3))
            :to-equal '("(a (b" 4)))

  (it "pairs before whitespace and before a closing parenthesis"
    (expect (auto-pair-result (auto-pair-type "(" :buffer "(a )" :cursor 3))
            :to-equal '("(a ())" 4))
    (expect (auto-pair-result (auto-pair-type "(" :buffer "(a b" :cursor 2))
            :to-equal '("(a() b" 3)))

  (it "pairs on a later line of a multi-line s-expression"
    (expect (auto-pair-result
             (auto-pair-type "(x" :buffer (format nil "(a~%  ")))
            :to-equal (list (format nil "(a~%  (x)") 7)))

  (it "pairs brackets, braces and quotes in a bare-line, as fish's autopair does"
    (dolist (row '(("[" "[]") ("{" "{}") ("\"" "\"\"") ("'" "''")))
      (expect (auto-pair-result (auto-pair-type (first row) :buffer "echo "))
              :to-equal (list (format nil "echo ~A" (second row)) 6))))

  (it "keeps the brace of a braced variable single"
    (expect (auto-pair-result (auto-pair-type "{" :buffer "echo $"))
            :to-equal '("echo ${" 7)))

  (it "pairs only where fish's autopair does"
    (expect (auto-pair-result (auto-pair-type "[" :buffer "ab" :cursor 1))
            :to-equal '("a[b" 2))
    (expect (auto-pair-result (auto-pair-type "\"" :buffer "a"))
            :to-equal '("a\"" 2))
    (expect (auto-pair-result (auto-pair-type "\"" :buffer "echo \" x" :cursor 7))
            :to-equal '("echo \" \"x" 8)))

  (it "steps over a closing bracket or quote"
    (expect (auto-pair-result (auto-pair-type "echo \"a b\" [c] {d} 'e'"))
            :to-equal '("echo \"a b\" [c] {d} 'e'" 22)))

  (it "keeps the quote of an s-expression single"
    (expect (auto-pair-result (auto-pair-type "(list 'a)"))
            :to-equal '("(list 'a)" 9)))

  (it "removes both halves of an empty pair on Backspace"
    (dolist (pair '("()" "[]" "{}" "\"\"" "''"))
      (expect (auto-pair-result
               (reduce-once-state (input-state :buffer pair :cursor-pos 1)
                                  :backspace))
              :to-equal '("" 0))))

  (it "removes one character on Backspace outside an empty pair"
    (expect (auto-pair-result
             (reduce-once-state (input-state :buffer "()" :cursor-pos 2) :backspace))
            :to-equal '("(" 1))
    (expect (auto-pair-result
             (reduce-once-state (input-state :buffer "(x)" :cursor-pos 2) :backspace))
            :to-equal '("()" 1)))

  (it "can be switched off"
    (let ((nshell.presentation::*auto-pair-enabled* nil))
      (expect (auto-pair-result (auto-pair-type "(a"))
              :to-equal '("(a" 2))))

  (it "keeps the auto-indent of the next line after a pair was auto-closed"
    (let ((state (reduce-once-state (auto-pair-type "(let ((x 1))") :enter)))
      (expect (nshell.presentation:input-state-buffer state)
              :to-equal (format nil "(let ((x 1))~%  )"))
      (expect (nshell.presentation:input-state-cursor-pos state)
              :to-equal 15))))
