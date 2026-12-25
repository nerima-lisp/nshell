(in-package #:nshell/test)

(describe "host-form-binding-tests"
  (it "a compiled form reads a list or a symbol bound outside it"
    (dolist (case '(("(let ((l (list 1 2))) (unwind-protect (length l)))" 2)
                    ("(let ((l (list 'car 1))) (unwind-protect (first l)))" car)
                    ("(let ((s 'car)) (unwind-protect s))" car)
                    ("(let ((l (list 1 2))) (unwind-protect (progn (setf (first l) 3) (first l))))"
                     3)))
      (destructuring-bind (source value) case
        (expect (list source value)
                :to-equal
                (list source (%query-evaluate (make-test-shell-context) source)))))))

(defparameter *checkpointed-forms*
  '(;; Loops.
    (loop repeat 3 collect 1)
    (loop for i below 4 when (evenp i) collect i)
    (loop for x in '(1 2) do (return x))
    (loop (return 5))
    (let ((n 0)) (loop (when (> (incf n) 3) (return n))))
    (dotimes (i 3 :done) (princ i))
    (dolist (x '(1 2 3) :done) (princ x))
    (let ((sum 0)) (dolist (x '(1 2 3) sum) (incf sum x)))
    (do ((i 0 (1+ i)) (acc nil (cons i acc))) ((= i 3) acc))
    (do* ((i 0 (1+ i)) (j i i)) ((= i 3) j))
    (do-symbols (s "KEYWORD" 1) (return 2))
    (prog ((n 0)) again (incf n) (when (< n 3) (go again)) (return n))
    (tagbody 1 (princ "a") (go 2) 3 (princ "b") 2 (princ "c"))
    (let ((n 0)) (tagbody again (incf n) (when (< n 3) (go again))) n)
    (tagbody (princ "no label"))
    (tagbody)
    (map 'list (lambda (x) (loop repeat x collect x)) '(1 2))
    (block outer
      (dotimes (i 5) (dotimes (j 5) (when (= j 2) (return-from outer (list i j))))))
    ;; Functions.
    ((lambda (x) (* x 2)) 4)
    (funcall (lambda (&optional (x 1 given-p) &key (y (+ x 1))) (list x given-p y)) 3)
    (funcall (lambda (x) "Documentation." (declare (type fixnum x)) (1+ x)) 1)
    (funcall (lambda () "only a value"))
    (funcall (lambda ()))
    (funcall (lambda (x) (declare (ignore x))) 1)
    (funcall #'(lambda (&rest xs) (reduce #'+ xs)) 1 2 3)
    (funcall (sb-int:named-lambda "named" (x) (declare (ignorable x)) (list x)) 1)
    (labels ((down (n) (if (zerop n) :zero (down (1- n))))) (down 5))
    (labels ((first-p (n) (or (zerop n) (second-p (1- n))))
             (second-p (n) (and (plusp n) (first-p (1- n)))))
      (list (first-p 4) (second-p 4)))
    (flet ((f (x) "Doc." (declare (integer x)) (values x (1+ x)))) (f 1))
    (flet ((f ())) (f))
    (flet () 1)
    (flet (((setf place) (new cell) (setf (car cell) new)))
      (let ((cell (list 1))) (setf (place cell) 2) cell))
    (unwind-protect
         (progn (defun %checkpoint-test-function (n)
                  "Doc."
                  (declare (fixnum n))
                  (if (zerop n) :end (%checkpoint-test-function (1- n))))
                (list (%checkpoint-test-function 3)
                      (documentation '%checkpoint-test-function 'function)))
      (fmakunbound '%checkpoint-test-function))
    (mapcar (lambda (x) (block nil (when (oddp x) (return :odd)) :even)) '(1 2))
    (sort (list 3 1 2) (lambda (a b) (< a b)))
    (let ((fs (loop for i below 3 collect (let ((i i)) (lambda () i)))))
      (mapcar #'funcall fs))
    ;; Cleanup forms.
    (unwind-protect 1 (princ "cleanup"))
    (unwind-protect (values 1 2 3) (princ "a") (princ "b"))
    (unwind-protect 1)
    (block b (unwind-protect (return-from b 1) (princ "cleanup")) 2)
    (block b (unwind-protect 1 (return-from b 2)))
    (catch 'tag (unwind-protect (throw 'tag 1) (princ "cleanup")))
    (unwind-protect (unwind-protect 1 (princ "inner")) (princ "outer"))
    (unwind-protect 1 (unwind-protect 2 (princ "inner")) (princ "outer"))
    (handler-case (unwind-protect (error "first") (princ "cleanup"))
      (error (c) (princ-to-string c)))
    (handler-case (unwind-protect 1 (error "in cleanup"))
      (error (c) (princ-to-string c)))
    (unwind-protect (error "leaves") (princ "cleanup"))
    ;; Forms that hold other forms.
    (handler-case (loop (error "stop")) (error () :caught))
    (handler-bind ((warning #'muffle-warning)) (warn "quiet") :after)
    (restart-case (invoke-restart 'again 3) (again (x) (list x)))
    (values (ignore-errors (error "ignored")))
    (with-output-to-string (s) (dotimes (i 2) (princ i s)))
    (with-input-from-string (s "a b") (list (read-char s) (read-char s)))
    (macrolet ((twice (form) `(progn ,form ,form))) (twice (dotimes (i 2) (princ i))))
    (macrolet ((many (n) (let ((r nil)) (dotimes (i n `(list ,@r)) (push i r)))))
      (many 3))
    (macrolet ((loud () (princ "expanded") 1)) (loud))
    (macrolet ((loud () (princ "expanded") 1)) (unwind-protect (loud) (loud)))
    (symbol-macrolet ((x (list 1 2))) (loop for y in x collect y))
    (let ((x 1)) (symbol-macrolet ((y x)) (setq y 2) (dotimes (i 2) (incf y))) x)
    (let* ((x 1) (f (lambda () x))) (declare (type function f)) (funcall f))
    (let ((*print-base* 2)) (dotimes (i 2) (princ 5)))
    (multiple-value-bind (a b) (values 1 2) (loop repeat 1 collect (list a b)))
    (multiple-value-prog1 (values 1 2) (dotimes (i 1) (princ i)))
    (multiple-value-call #'list (values 1 2) (loop repeat 1 collect 3))
    (progv '(*print-base*) '(2) (dotimes (i 1) (princ 5)))
    (let (a b) (setq a (lambda () 1) b 2) (list (funcall a) b))
    (case 2 (1 :one) (2 (loop repeat 2 collect :two)))
    (the fixnum (loop for i below 3 sum i))
    (eval-when (:execute) (loop repeat 1 collect 1))
    (locally (declare (optimize (speed 1))) (loop repeat 1 collect 1))
    '(tagbody again (lambda () (loop)))
    ;; Malformed or failing forms.
    (lambda)
    (progn (lambda) (loop repeat 1 collect 1))
    (funcall (lambda x x))
    (when)
    (progn (when) (dotimes (i 1) (princ i)))
    (if 1 2 3 4)
    (let ((a 0) (b 1)) (setq a (lambda () 1) b))
    (labels ((f)) (f))
    (labels (f) 1)
    (dotimes (i) (princ i) (return 1))
    (tagbody a a)
    (dotimes (i 2) (go nowhere))
    (loop repeat 1 collect (car 1))
    (loop for x in 5 collect x)
    (macrolet ((noisy () (warn "from a macro") '(loop repeat 1 collect 1))) (noisy)))
  "Forms that must mean the same with interrupt checks and without.")

(defun %checkpoint-form-outcome (form transform)
  "Evaluate what TRANSFORM makes of FORM. Return its values or the type of its
error, the output of both steps, and the types of their warnings and compiler
notes."
  (let ((notices nil)
        (result nil))
    (let ((output
            (with-output-to-string (*standard-output*)
              (let ((*error-output* (make-broadcast-stream)))
                (setf result
                      (handler-case
                          (handler-bind
                              ((sb-ext:compiler-note
                                 (lambda (condition)
                                   (push (type-of condition) notices)))
                               (warning
                                 (lambda (condition)
                                   (push (type-of condition) notices)
                                   (muffle-warning condition))))
                            (cons :values (multiple-value-list
                                           (eval (funcall transform form)))))
                        (error (condition) (list :error (type-of condition)))))))))
      (list result output (reverse notices)))))

(defun %checkpoint-count (form)
  (cond ((atom form) 0)
        ((eq (car form) 'nshell.infrastructure.acl:check-evaluation-interrupt) 1)
        (t (loop for rest = form then (cdr rest)
                 while (consp rest)
                 sum (%checkpoint-count (car rest))))))

(defun %result-of-interrupted-source (source)
  "Evaluate SOURCE and interrupt it once it has had the time to start."
  (%forget-global-interrupt-requests)
  (let* ((started-p nil)
         (interrupter
           (sb-thread:make-thread
            (lambda ()
              (loop until started-p do (sleep 0.01))
              (sleep 0.2)
              (nshell.infrastructure.acl:request-evaluation-interrupt)))))
    (unwind-protect
         (handler-case
             (sb-ext:with-timeout 20
               (%call-in-interruptible-scope
                (lambda ()
                  (setf started-p t)
                  (%query-evaluate (make-test-shell-context) source))))
           (sb-ext:timeout () :endless))
      (sb-thread:join-thread interrupter))))

(describe "host-form-checkpoint-tests"
  (it "checks do not change what a form does"
    (let ((differences
            (loop for form in *checkpointed-forms*
                  ;; A checked form reports no unreachable code.
                  for before = (destructuring-bind (result output notices)
                                   (%checkpoint-form-outcome (copy-tree form) #'identity)
                                 (list result output
                                       (remove 'sb-ext:code-deletion-note notices)))
                  for after = (%checkpoint-form-outcome
                               (copy-tree form)
                               #'nshell.application::insert-evaluation-checkpoints)
                  unless (equal before after)
                    collect (list form before after))))
      (expect nil :to-equal differences)))

  (it "every label, function body and cleanup form gets one check"
    (dolist (case '((1 (loop))
                    (3 (tagbody a 1 (go b) b))
                    (0 (tagbody (princ 1)))
                    (1 (lambda (x) "Doc." (declare (ignore x)) 1))
                    (1 ((lambda (x) x) 1))
                    (2 (labels ((f () (g)) (g () (f))) (f)))
                    (1 (flet ((f () 1) (g ())) (f)))
                    (1 (defun f () (f)))
                    (1 (sb-int:named-lambda f () (f)))
                    (1 (lambda (&optional (x (lambda ()))) x))
                    (1 (unwind-protect 1 2 3))
                    (2 (unwind-protect 1 (unwind-protect 2 3)))
                    (0 (unwind-protect 1))
                    (0 '(tagbody a (lambda () 1)))
                    (0 (let ((x 1)) (if x (list x) 2)))
                    (0 (lambda))
                    (0 (progn (lambda x x) (tagbody a)))))
      (destructuring-bind (count form) case
        (let ((checked (nshell.application::insert-evaluation-checkpoints form)))
          (expect (list form count) :to-equal (list form (%checkpoint-count checked)))
          (when (zerop count)
            (expect form :to-be checked))))))

  (it "a check outside a scope lets a loop end"
    (with-fresh-interrupt-state
      (nshell.infrastructure.acl:request-evaluation-interrupt)
      (expect '(1 1 1) :to-equal
              (eval (nshell.application::insert-evaluation-checkpoints
                     '(loop repeat 3 collect 1)))))))

(describe "endless-form-interrupt-tests"
  (it "an interrupt leaves each kind of endless form"
    (dolist (source '("(loop)"
                      "(unwind-protect (dotimes (i 1000000000000)))"
                      "(labels ((f () (f))) (f))"
                      "(unwind-protect (let ((f nil)) (setf f (lambda () (funcall f))) (funcall f)))"
                      "(flet ((f (&optional (x (loop))) x)) (f))"
                      "(progn (defun checkpoint-endless (&optional (x (loop))) x) (checkpoint-endless))"))
      (expect (list source :interrupted sb-unix:sigint) :to-equal
              (cons source (%result-of-interrupted-source source))))))
