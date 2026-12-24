(in-package #:nshell/test)

(defun %completion-common-prefix-model (candidates)
  "Return the longest common prefix of CANDIDATES, compared character by character."
  (when candidates
    (let ((prefix (first candidates)))
      (dolist (candidate (rest candidates) prefix)
        (let ((limit (min (length prefix) (length candidate))))
          (setf prefix (subseq prefix 0 limit))
          (dotimes (index limit)
            (unless (char= (char prefix index) (char candidate index))
              (setf prefix (subseq prefix 0 index))
              (return))))))))

(defun %completion-common-prefix-case-p (candidates typed-length)
  "Check MAYBE-EXTEND-COMPLETION-COMMON-PREFIX against the character model."
  (let* ((common (%completion-common-prefix-model candidates))
         (typed-length (min typed-length (length common)))
         (typed (subseq common 0 typed-length))
         (state (input-state :buffer typed :cursor-pos typed-length)))
    (multiple-value-bind (new-state extended-p)
        (nshell.presentation::maybe-extend-completion-common-prefix state candidates)
      (if (> (length common) typed-length)
          (and extended-p
               (string= common (nshell.presentation:input-state-buffer new-state))
               (= (length common)
                  (nshell.presentation:input-state-cursor-pos new-state)))
          (and (null extended-p)
               (string= typed (nshell.presentation:input-state-buffer new-state))
               (= typed-length
                  (nshell.presentation:input-state-cursor-pos new-state)))))))

(describe "input-state-tests"
  ;; Property: Cycling replaces only the token and preserves the suffix.
  (it "pbt-input-state-tab-cycling-preserves-suffix-after-cursor-token" (with-explicit-completion-cycle-bindings "Completion cycling at a middle cursor preserves text after the completed token."
    (check-property (:trials 50)
        ((command (gen-shell-word :min-length 1 :max-length 10))
         (prefix (gen-shell-word :min-length 1 :max-length 6))
         (suffix (gen-shell-word :min-length 1 :max-length 10))
         (first-candidate (gen-shell-word :min-length 1 :max-length 10))
         (second-candidate (gen-shell-word :min-length 1 :max-length 10)))
      (let* ((buffer (format nil "~a ~a ~a" command prefix suffix))
             (cursor (+ (length command) 1 (length prefix)))
             (state (input-state
                     :buffer buffer
                     :cursor-pos cursor
                     :completion-index -1
                     :last-candidates (list first-candidate second-candidate))))
        (with-reduced-input-states state
            (((first-state) :tab)
             ((second-state) :tab))
          (and (string= (format nil "~a ~a ~a"
                                command first-candidate suffix)
                        (nshell.presentation:input-state-buffer first-state))
               (string= (format nil "~a ~a ~a"
                                 command second-candidate suffix)
                        (nshell.presentation:input-state-buffer second-state))
               (= (+ (length command) 1 (length (%fish-completed-word second-candidate)))
                  (nshell.presentation:input-state-cursor-pos second-state))))))))

  ;; Property: Cycling preserves candidate metadata across successive candidates.
  (it "pbt-input-state-tab-cycling-preserves-structured-candidate-metadata" (with-explicit-completion-cycle-bindings "Completion cycling uses candidate text without discarding candidate metadata."
    (check-property (:trials 50)
        ((command (gen-shell-word :min-length 1 :max-length 10))
         (prefix (gen-shell-word :min-length 1 :max-length 6))
         (first-candidate-text (gen-shell-word :min-length 1 :max-length 10))
         (second-candidate-text (gen-shell-word :min-length 1 :max-length 10))
         (first-description (gen-shell-word :min-length 1 :max-length 12))
         (second-description (gen-shell-word :min-length 1 :max-length 12)))
      (let* ((buffer (format nil "~a ~a" command prefix))
             (first-candidate
               (nshell.domain.completion:make-candidate
                first-candidate-text
                :kind :command
                :description first-description
                :score 20))
             (second-candidate
               (nshell.domain.completion:make-candidate
                second-candidate-text
                :kind :option
                :description second-description
                :score 10))
             (candidates (list first-candidate second-candidate))
             (state (input-state
                     :buffer buffer
                     :cursor-pos (length buffer)
                     :completion-index -1
                     :last-candidates candidates)))
        (with-reduced-input-states state
            (((first-state) :tab)
             ((second-state) :tab))
          (let ((stored (nshell.presentation:input-state-last-candidates second-state)))
            (and (eq candidates stored)
                 (string= (format nil "~a ~a" command (%fish-completed-word first-candidate-text))
                          (nshell.presentation:input-state-buffer first-state))
                 (string= (format nil "~a ~a" command (%fish-completed-word second-candidate-text))
                          (nshell.presentation:input-state-buffer second-state))
                 (string= first-description
                          (nshell.domain.completion:candidate-description (first stored)))
                 (string= second-description
                          (nshell.domain.completion:candidate-description (second stored))))))))))

  ;; Property: The common prefix is the character model's longest shared prefix.
  ;; The shorter trailing candidate is a fixed input; seed 8675309 does not generate it.
  (it "pbt-input-state-common-prefix-extension-matches-candidates"
    "Common-prefix completion extends the token to the exact shared candidate prefix."
    (dolist (case '(("abc" "" "x" "y" 1)
                    ("abc" "" "x" "y" 3)
                    ("abc" "de" "x" "y" 5)
                    ("abc" "de" "tail" "tail" 1)
                    ("abc" "de" "tail" "tail" 9)
                    ("abc" "" "de" "d" 1)))
      (destructuring-bind (stem shared left right typed-length) case
        (expect t :to-be
                (%completion-common-prefix-case-p
                 (list (concatenate 'string stem shared left)
                       (concatenate 'string stem shared right))
                 typed-length))))
    (check-property (:trials 50)
        ((stem (gen-shell-word :min-length 2 :max-length 8))
         (shared (gen-shell-word :min-length 0 :max-length 6))
         (left (gen-shell-word :min-length 1 :max-length 6))
         (right (gen-shell-word :min-length 1 :max-length 6))
         (typed-mode (gen-in-range 0 1) nil))
      (let* ((candidates
               (list (concatenate 'string stem shared left)
                     (concatenate 'string stem shared right)))
             (common (%completion-common-prefix-model candidates))
             (typed-length (if (zerop typed-mode) 1 (length common))))
        (%completion-common-prefix-case-p candidates typed-length))))
  ;; Retained: abcc0442 fixed empty-token bounds; "echo " at cursor 5 is the regression input.
  (it "completion-common-prefix-extension-handles-empty-token"
    "Completion extends an empty token without invalid sequence bounds."
    (let ((state (input-state :buffer "echo " :cursor-pos 5))
          (candidates (list "alpha" "alpine")))
      (multiple-value-bind (new-state extended-p)
          (nshell.presentation::maybe-extend-completion-common-prefix state candidates)
        (expect t :to-be
                (and extended-p
                     (string= "echo alp"
                              (nshell.presentation:input-state-buffer new-state))
                     (= 8 (nshell.presentation:input-state-cursor-pos new-state))))))))
