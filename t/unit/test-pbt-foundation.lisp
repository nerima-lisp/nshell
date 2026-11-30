;;; Tests for the seeded PBT runner and the generators of support/pbt (the
;;; domain generators of the other support file have their own test file).
;;; None of these tests depends on the default seed: each binds
;;; CL-WEAVE:*PROPERTY-SEED*, and every comparison is between two runs under
;;; the same effective seed, so CL_WEAVE_PROPERTY_SEED may be set when this
;;; file runs.

(in-package #:nshell/test)

(defun pbt-foundation-generator-cases ()
  "Each entry is (NAME GENERATOR PROJECTION).  PROJECTION turns a generated
value into something comparable with EQUAL."
  (list (list "integer" (gen-integer :min -50 :max 50) #'identity)
        (list "string" (gen-string :max-length 10) #'identity)
        (list "shell-word" (gen-shell-word) #'identity)
        (list "shell-command" (gen-shell-command) #'identity)
        (list "shell-variable-name" (gen-shell-variable-name) #'identity)
        (list "prompt-text" (gen-prompt-text :cjk-probability 0.3) #'identity)))

(defun pbt-foundation-expect-reproducible (cases)
  "Expect PBT-SAMPLE of every case to be the same list for the same seed."
  (dolist (entry cases)
    (destructuring-bind (name generator projection) entry
      (let ((first-run (mapcar projection (pbt-sample generator 30 :seed 7)))
            (second-run (mapcar projection (pbt-sample generator 30 :seed 7))))
        (expect (list name first-run) :to-equal (list name second-run))))))

(defun pbt-foundation-expect-seeds-differ (cases)
  "Expect two seeds to give different 30-value sequences for every case."
  (dolist (entry cases)
    (destructuring-bind (name generator projection) entry
      (let ((seed-7 (mapcar projection (pbt-sample generator 30 :seed 7)))
            (seed-8 (mapcar projection (pbt-sample generator 30 :seed 8))))
        (expect (list name (equal seed-7 seed-8)) :to-equal (list name nil))))))

(defun pbt-foundation-expect-global-random-state-ignored (cases)
  "Expect a fresh CL random state to leave every case's sample unchanged."
  (dolist (entry cases)
    (destructuring-bind (name generator projection) entry
      (let ((under-one-state (let ((*random-state* (make-random-state t)))
                               (mapcar projection (pbt-sample generator 20 :seed 11))))
            (under-another (let ((*random-state* (make-random-state t)))
                             (mapcar projection (pbt-sample generator 20 :seed 11)))))
        (expect (list name under-one-state) :to-equal (list name under-another))))))

(defun pbt-foundation-failure-text (thunk)
  "Return the text of the assertion failure THUNK signals, or NIL when it does not fail."
  (handler-case (progn (funcall thunk) nil)
    (cl-weave::assertion-failure (failure)
      (cl-weave::assertion-detail-actual (cl-weave::failure-detail failure)))))

(defun pbt-foundation-below-ten (&optional (seed 20240607))
  "A counterexample for the false property \"every N in [0, 1000] is below 10\"."
  (let ((cl-weave:*property-seed* seed))
    (pbt-find-counterexample 100 '(n) (list (gen-in-range 0 1000)) (list nil)
                             (lambda (values) (< (first values) 10)))))

(defun pbt-foundation-call-with-env (name value thunk)
  "Call THUNK with environment variable NAME set to VALUE (unset when NIL),
then restore the variable's previous state."
  (let ((previous (uiop:getenv name)))
    (unwind-protect
         (progn (if value
                    (sb-posix:setenv name value 1)
                    (sb-posix:unsetenv name))
                (funcall thunk))
      (if previous
          (sb-posix:setenv name previous 1)
          (sb-posix:unsetenv name)))))

(describe "pbt-foundation-runner"
  (it "pbt-same-seed-yields-the-same-values-for-every-generator"
    "PBT-SAMPLE is a pure function of the generator and the seed."
    (pbt-foundation-expect-reproducible (pbt-foundation-generator-cases)))

  (it "pbt-different-seeds-yield-different-value-sequences"
    "Thirty values from a 2^31-state generator collide for two seeds only by a defect."
    (pbt-foundation-expect-seeds-differ (pbt-foundation-generator-cases)))

  (it "pbt-generation-does-not-read-the-global-random-state"
    "Two different CL random states must not change generated values."
    (pbt-foundation-expect-global-random-state-ignored
     (pbt-foundation-generator-cases)))

  (it "pbt-generator-called-inside-a-property-body-repeats-with-the-seed"
    "A GEN-* function called from a property body draws from the seeded stream."
    (flet ((words-from-bodies ()
             (let ((cl-weave:*property-seed* 99)
                   (words '()))
               (check-property (:trials 5) ((n (gen-in-range 0 3)))
                 (push (funcall (gen-shell-word :min-length 3 :max-length 6)) words)
                 t)
               (nreverse words))))
      (let ((first-run (words-from-bodies)))
        (expect (plusp (length first-run)) :to-be-truthy)
        (expect first-run :to-equal (words-from-bodies)))))

  (it "pbt-body-draws-repeat-for-the-same-bound-values"
    "A generator called from a property body draws the same value when the same bound values are re-evaluated."
    (flet ((draw (values)
             (let ((*pbt-rng* (%pbt-body-rng 12345 values)))
               (funcall (gen-shell-word :min-length 2 :max-length 5)))))
      (expect (draw '(7 "abc")) :to-equal (draw '(7 "abc")))))

  (it "pbt-shrunk-input-signals-the-same-failure-when-re-evaluated-alone"
    "The reported condition is a faithful re-evaluation of the shrunk input, not a different body draw."
    (let ((cl-weave:*property-seed* 7))
      (flet ((body (values)
               (when (evenp (first values))
                 (error "drew ~s" (funcall (gen-shell-word :min-length 2 :max-length 4))))
               t))
        (let* ((counterexample
                 (pbt-find-counterexample 30 '(n) (list (gen-in-range 0 20)) (list nil)
                                          #'body))
               (minimal (pbt-counterexample-minimal counterexample))
               (replayed
                 (let ((*pbt-rng* (%pbt-body-rng (cl-weave::property-seed) minimal)))
                   (handler-case (progn (body minimal) nil)
                     (error (condition) condition)))))
          (expect (princ-to-string replayed)
                  :to-equal (pbt-counterexample-condition counterexample))))))

  (it "pbt-check-property-returns-true-when-the-property-holds"
    (expect (check-property (:trials 20) ((n (gen-in-range 0 9))) (<= 0 n 9))
            :to-equal t))

  (it "pbt-check-property-runs-the-requested-number-of-trials"
    "TRIALS is the default case count; CL_WEAVE_PROPERTY_TESTS overrides it like IT-PROPERTY."
    (let ((cases 0)
          (expected (let ((cl-weave:*property-test-count* 13))
                      (cl-weave::property-test-count))))
      (check-property (:trials 13) ((n (gen-in-range 0 9)))
        (incf cases)
        t)
      (expect cases :to-equal expected)))

  (it "pbt-failure-reports-seed-case-index-original-and-shrunk-input"
    (let ((counterexample (pbt-foundation-below-ten)))
      (expect (pbt-counterexample-p counterexample) :to-equal t)
      (expect (pbt-counterexample-seed counterexample)
              :to-equal (let ((cl-weave:*property-seed* 20240607))
                          (cl-weave::property-seed)))
      (expect (integerp (pbt-counterexample-case-index counterexample)) :to-equal t)
      (expect (<= 0 (pbt-counterexample-case-index counterexample)
                  (1- (pbt-counterexample-trials counterexample)))
              :to-equal t)
      (expect (>= (first (pbt-counterexample-original counterexample)) 10) :to-equal t)
      (expect (pbt-counterexample-minimal counterexample) :to-equal '(10))
      (let ((text (pbt-format-counterexample counterexample)))
        (expect (search (format nil "seed ~d" (pbt-counterexample-seed counterexample))
                        text)
                :to-be-truthy)
        (expect (search "CL_WEAVE_PROPERTY_SEED=" text) :to-be-truthy)
        (expect (search "original counterexample: ((N . " text) :to-be-truthy)
        (expect (search "shrunk counterexample: ((N . 10))" text) :to-be-truthy))))

  (it "pbt-failure-is-reproducible-from-the-reported-seed"
    "The same seed finds the same case, input and shrunk input."
    (let* ((first-run (pbt-foundation-below-ten))
           (second-run (pbt-foundation-below-ten))
           (replayed (let ((cl-weave:*property-seed* (pbt-counterexample-seed first-run)))
                       (pbt-find-counterexample 100 '(n) (list (gen-in-range 0 1000))
                                                (list nil)
                                                (lambda (values) (< (first values) 10))))))
      (dolist (rerun (list second-run replayed))
        (expect (pbt-counterexample-case-index rerun)
                :to-equal (pbt-counterexample-case-index first-run))
        (expect (pbt-counterexample-original rerun)
                :to-equal (pbt-counterexample-original first-run))
        (expect (pbt-counterexample-minimal rerun)
                :to-equal (pbt-counterexample-minimal first-run)))))

  (it "pbt-check-property-signals-the-report-as-an-assertion-failure"
    (let* ((cl-weave:*property-seed* 20240607)
           (text (pbt-foundation-failure-text
                  (lambda ()
                    (check-property (:trials 100) ((n (gen-in-range 0 1000)))
                      (< n 10))))))
      (expect (stringp text) :to-equal t)
      (expect text :to-equal (pbt-format-counterexample (pbt-foundation-below-ten)))))

  (it "pbt-check-property-reports-an-error-in-the-body-as-the-condition"
    (let* ((cl-weave:*property-seed* 5)
           (counterexample
             (pbt-find-counterexample
              20 '(n) (list (gen-in-range 0 50)) (list nil)
              (lambda (values)
                (when (>= (first values) 7) (error "boom ~d" (first values)))
                t))))
      (expect (pbt-counterexample-minimal counterexample) :to-equal '(7))
      (expect (pbt-counterexample-condition counterexample) :to-equal "boom 7")))

  (it "pbt-check-property-uses-a-caller-supplied-shrinker"
    "The optional third binding element replaces the generator's own shrinking."
    (let* ((cl-weave:*property-seed* 20240607)
           (offered '())
           (counterexample
             (pbt-find-counterexample
              100 '(n)
              (list (gen-in-range 0 1000))
              (list (lambda (value) (push value offered) (list 0)))
              (lambda (values) (< (first values) 10)))))
      ;; 0 passes the property, so the shrinker's only candidate is rejected.
      (expect (pbt-counterexample-minimal counterexample)
              :to-equal (pbt-counterexample-original counterexample))
      (expect (member (first (pbt-counterexample-original counterexample)) offered)
              :to-be-truthy)))

  (it "pbt-failure-report-says-when-shrinking-stopped-at-the-candidate-limit"
    "A shrinker that always offers a new failing candidate never converges."
    (let* ((cl-weave:*property-seed* 20240607)
           (limit cl-weave::*property-shrink-max-steps*)
           (capped (pbt-find-counterexample
                    100 '(n) (list (gen-in-range 0 1000))
                    (list (lambda (value) (list (1+ value))))
                    (lambda (values) (< (first values) 10))))
           (converged (pbt-foundation-below-ten)))
      (expect (pbt-counterexample-shrink-limit capped) :to-equal limit)
      (expect (search (format nil "shrinking stopped at the limit of ~d candidates; ~
                                   the shrunk input may not be minimal"
                              limit)
                      (pbt-format-counterexample capped))
              :to-be-truthy)
      (expect (pbt-counterexample-shrink-limit converged) :to-be-falsy)
      (expect (search "shrinking stopped" (pbt-format-counterexample converged))
              :to-be-falsy)))

  (it "pbt-environment-seed-overrides-the-bound-seed"
    "CL_WEAVE_PROPERTY_SEED wins over CL-WEAVE:*PROPERTY-SEED*, as CL_WEAVE_PROPERTY_TESTS wins over :TRIALS."
    (flet ((below-ten-with (env-seed bound-seed)
             (pbt-foundation-call-with-env
              "CL_WEAVE_PROPERTY_SEED" env-seed
              (lambda () (pbt-foundation-below-ten bound-seed)))))
      (expect (pbt-counterexample-seed (below-ten-with nil 111)) :to-equal 111)
      (let ((from-environment (below-ten-with "222" 111))
            (from-binding (below-ten-with nil 222)))
        (expect (pbt-counterexample-seed from-environment) :to-equal 222)
        (expect (pbt-counterexample-case-index from-environment)
                :to-equal (pbt-counterexample-case-index from-binding))
        (expect (pbt-counterexample-original from-environment)
                :to-equal (pbt-counterexample-original from-binding)))))

  (it "pbt-check-property-accepts-cl-weave-generators-and-plain-functions"
    (let ((cl-weave:*property-seed* 3))
      (expect (check-property (:trials 20)
                  ((n (cl-weave:gen-integer :min 0 :max 4))
                   (m (lambda () 2)))
                (and (<= 0 n 4) (= m 2)))
              :to-equal t))))

(describe "pbt-foundation-random-below"
  (it "pbt-random-below-stays-in-range-and-covers-small-ranges"
    (let ((rng (cl-weave::make-property-rng-from-seed 5)))
      (expect (sort (remove-duplicates
                     (loop repeat 200 collect (pbt-random-below rng 5)))
                    #'<)
              :to-equal '(0 1 2 3 4))
      (expect (loop repeat 200
                    always (< -1 (pbt-random-below rng (expt 2 31)) (expt 2 31)))
              :to-be-truthy)))

  (it "pbt-random-below-rejects-limits-above-the-generator-lattice"
    "Above 2^31 the draw would skip values, so it is refused."
    (let ((rng (cl-weave::make-property-rng-from-seed 5)))
      (dolist (limit (list (1+ (expt 2 31)) (expt 2 40) 0 -3))
        (expect (list limit (handler-case (pbt-random-below rng limit)
                              (type-error () :rejected)))
                :to-equal (list limit :rejected))))))
