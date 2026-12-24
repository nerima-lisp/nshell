;;;; Press generated vi key sequences in fish and in the nshell line editor and
;;;; report where the line, the cursor or the mode differ.
;;;; Usage: sbcl --script scripts/fish-key-diff.lisp SEED COUNT REPORT
;;;; Requires fish 4.9.3, tmux and jq.  Exits 1 when a fixed sequence differs,
;;;; 2 when nothing could be compared, and 0 otherwise: a difference between
;;;; generated sequences is reported, not judged.

(require :asdf)

(let* ((script-directory (uiop:pathname-directory-pathname
                          (or *load-truename* *load-pathname*)))
       (root (uiop:pathname-parent-directory-pathname script-directory))
       (parent (uiop:pathname-parent-directory-pathname root)))
  (load (merge-pathnames #P"asdf-runtime.lisp" script-directory))
  (nshell-configure-writable-asdf-output)
  (asdf:initialize-source-registry
   (if (uiop:getenv "CL_SOURCE_REGISTRY")
       `(:source-registry (:directory ,root) :inherit-configuration)
       `(:source-registry (:directory ,root) (:tree ,parent) :inherit-configuration)))
  (setf asdf:*compile-file-warnings-behaviour* :warn
        asdf:*compile-file-failure-behaviour* :warn)
  (asdf:load-system "nshell/test-unit"))

(in-package #:nshell/test)

(defparameter *key-diff-history* *line-editor-fixed-history*)

(defparameter *key-diff-buffers*
  (list "" "foo bar baz" "echo abc xbz" "echo 'a b' (c) d" "ab_c d.e  fg/h"
        (format nil "one two~%three four")))

;; Keys that run the line, open a pager or an editor, or reach the clipboard are
;; left out: Enter, Tab, Ctrl-D, Ctrl-R, Ctrl-X, Ctrl-V and Alt-#.
(defparameter *key-diff-pool*
  '((24 "h" "l" "w" "b" "e" "W" "B" "E" "0" "^" "$" ";" "," "%" "G" "Home" "End")
    (16 "Up" "Down" "Left" "Right")
    (12 "f" "t" "F" "T")
    (10 "d" "c" "y" "g" "r")
    (14 "x" "X" "D" "C" "s" "S" "Y" "p" "P" "J" "~" "u" ".")
    (10 "v" "o" "O" "i" "a" "I" "A" "R" "Escape")
    (6 "k" "j")
    (5 "1" "2" "3" "9")
    (5 "z" "q" " " "(" "'")
    (8 "C-a" "C-e" "C-k" "C-u" "C-w" "C-y" "C-b" "BSpace" "DC" "M-b" "M-f"
       "M-d" "M-Left" "M-Right" "C-Left" "C-Right" "M-Up" "M-Down" "C-f")))

(defparameter *key-diff-known*
  '((:forward-binding
     "nshell keeps its own forward binding on C-f (fish-vi-table exception)")
    (:undo-without-change
     "u with nothing to undo moves only fish's cursor; the line is put there by commandline -r")
    (:auto-pair
     "the user's fish does the same through the autopair plugin; the fish in CI has no plugin"))
  "Differences that are not defects of the line editor, as (NAME REASON).")

(defun key-diff-generator (seed)
  "Return a function of N that yields a number below N, the same for every run."
  (let ((state seed))
    (lambda (n)
      (setf state (mod (+ (* state 1103515245) 12345) (expt 2 31)))
      (mod (floor state 65536) n))))

(defun key-diff-pick (random list)
  (nth (funcall random (length list)) list))

(defun key-diff-key (random previous)
  ;; A key that waits for a character is followed by an arrow half of the time:
  ;; an arrow arriving during that wait is where a past defect was.
  (if (and (member previous '("f" "t" "F" "T" "r") :test #'equal)
           (zerop (funcall random 2)))
      (key-diff-pick random '("Up" "Down" "Left" "Right"))
      (let ((roll (funcall random (reduce #'+ *key-diff-pool* :key #'first))))
        (dolist (class *key-diff-pool*)
          (when (minusp (decf roll (first class)))
            (return (key-diff-pick random (rest class))))))))

(defun key-diff-case (random)
  (let* ((mode (if (zerop (funcall random 3)) "insert" "normal"))
         (buffer (key-diff-pick random *key-diff-buffers*))
         (limit (if (string= mode "insert")
                    (1+ (length buffer))
                    (max 1 (length buffer))))
         (cursor (funcall random limit))
         (keys (loop with previous = nil
                     repeat (+ 2 (funcall random 5))
                     collect (setf previous (key-diff-key random previous)))))
    ;; The cursor of normal mode never rests on a newline.
    (when (and (string= mode "normal") (< cursor (length buffer))
               (char= #\Newline (char buffer cursor)))
      (decf cursor))
    (list mode buffer cursor keys)))

(defun key-diff-fixed-cases ()
  "The sessions shared with the line-editor fuzz that fish can also run, as
(CASE EXPECTED)."
  (flet ((token (key)
           (etypecase key
             (character (string key))
             (keyword (ecase key
                        (:up "Up") (:down "Down") (:left "Left")
                        (:right "Right") (:escape "Escape"))))))
    (loop for (session expected) in *line-editor-fixed-sessions*
          for (mode buffer cursor keys) = session
          when (and expected (eq mode :vi-command))
            collect (list (list "normal" buffer cursor (mapcar #'token keys))
                          (list (first expected) (second expected)
                                (%key-diff-mode-name (third expected) nil))))))

(defun %key-diff-mode-name (mode pending)
  (let ((name (fish-vi-state-mode (input-state :mode mode))))
    (if (or pending (string= name "operator")) "pending" name)))

(defun key-diff-nshell (case)
  "Return (BUFFER CURSOR MODE) after CASE, or (:BROKEN PROPERTY)."
  (destructuring-bind (mode buffer cursor keys) case
    (call-with-line-editor
     *key-diff-history*
     (lambda ()
       (let ((*standard-output* (make-broadcast-stream))
             (nshell.presentation::*vi-mode-enabled* t)
             (nshell.presentation::*history-walk* nil)
             (nshell.presentation::*input-state*
               (input-state :buffer buffer :cursor-pos cursor
                            :mode (if (string= mode "normal") :vi-command :insert)))
             (*line-editor-open-list* nil)
             (nshell.infrastructure.terminal::*clipboard-host-reader* nil)
             (nshell.infrastructure.terminal::*clipboard-host-writer* nil))
         ;; fish runs without autosuggestion, so nshell does too.
         (with-temporary-function
             ('nshell.presentation::%request-current-input-state-suggestion
              (lambda (&optional text) (declare (ignore text)) nil))
           (dolist (key keys)
             (let ((failure (%line-editor-press (fish-vi-key-event key) nil)))
               (when failure
                 (return-from key-diff-nshell (list :broken (first failure)))))))
         (let ((state nshell.presentation::*input-state*))
           (list (nshell.presentation:input-state-buffer state)
                 (nshell.presentation:input-state-cursor-pos state)
                 (%key-diff-mode-name
                  (nshell.presentation:input-state-mode state)
                  (nshell.presentation::%vi-pending-kind state)))))))))

(defun %key-diff-json (object)
  (json-kit:stringify object))

(defun %key-diff-row (case)
  (destructuring-bind (mode buffer cursor keys) case
    (json-kit:alist->json-object
     (list (cons "mode" mode)
           (cons "buffer" buffer)
           (cons "cursor" cursor)
           (cons "history" (coerce *key-diff-history* 'vector))
           (cons "keys" (coerce keys 'vector))))))

(defvar *key-diff-fish-cache* (make-hash-table :test #'equal))

(defun %key-diff-run-fish (cases)
  "Run CASES in fish once; each result is (BUFFER CURSOR MODE) or NIL."
  (uiop:with-temporary-file (:pathname table :type "json")
    (uiop:with-temporary-file (:pathname out :type "json")
      (with-open-file (stream table :direction :output :if-exists :supersede
                                    :external-format :utf-8)
        (write-string
         (%key-diff-json
          (json-kit:alist->json-object
           (list (cons "fish_version" "4.9.3")
                 (cons "cases" (map 'vector #'%key-diff-row cases)))))
         stream))
      (uiop:run-program
       (list "bash"
             (namestring (asdf:system-relative-pathname "nshell" "scripts/fish-vi-table.sh"))
             "dump" (namestring table) (namestring out))
       :output *error-output* :error-output *error-output*)
      (with-open-file (stream out :external-format :utf-8)
        (let ((rows (json-kit:parse (uiop:slurp-stream-string stream)
                                    :object-type :alist :array-type :list)))
          (unless (= (length rows) (length cases))
            (error "fish returned ~D results for ~D cases" (length rows) (length cases)))
          (mapcar (lambda (row)
                    (let ((mode (fish-vi-field row "mode_after")))
                      (when mode
                        (list (fish-vi-field row "buffer_after")
                              (fish-vi-field row "cursor_after")
                              (if (member mode '("operator" "replace_one" "f" "F" "t" "T")
                                          :test #'string=)
                                  "pending"
                                  mode)))))
                  rows))))))

(defun key-diff-fish (cases)
  "Fill the cache with what fish does for CASES."
  (let ((new (remove-if (lambda (case) (nth-value 1 (gethash case *key-diff-fish-cache*)))
                        (remove-duplicates cases :test #'equal))))
    (when new
      (loop for case in new
            for result in (%key-diff-run-fish new)
            do (setf (gethash case *key-diff-fish-cache*) result)))))

(defun key-diff-differs-p (case)
  "True when fish was observed for CASE and nshell ends elsewhere.  While nshell
waits for a second key, fish names that wait differently, so the mode is not
compared."
  (let ((fish (gethash case *key-diff-fish-cache*))
        (nshell (key-diff-nshell case)))
    (and fish
         (not (and (equal (first fish) (first nshell))
                   (eql (second fish) (second nshell))
                   (or (equal (third nshell) "pending")
                       (equal (third fish) (third nshell))))))))

(defun key-diff-confirm (cases)
  "Keep the differing CASES that a second fish run answers the same way."
  (let ((again (and cases (%key-diff-run-fish cases))))
    (loop for case in cases
          for result in again
          if (equal result (gethash case *key-diff-fish-cache*))
            collect case
          else
            do (format *error-output* "~&UNSTABLE in fish, dropped: ~S~%" case))))

(defun key-diff-candidates (case)
  "CASE with one key less, and with the empty line."
  (destructuring-bind (mode buffer cursor keys) case
    (append
     (when (< 1 (length keys))
       (loop for index below (length keys)
             collect (list mode buffer cursor
                           (append (subseq keys 0 index) (nthcdr (1+ index) keys)))))
     (when (plusp (length buffer))
       (list (list mode "" 0 keys))))))

(defun key-diff-shrink (cases)
  "Shrink every differing case at once.  Each accepted candidate has fewer keys
or an empty line, so the rounds end."
  (loop
    (let ((candidates (mapcar #'key-diff-candidates cases)))
      (key-diff-fish (apply #'append candidates))
      (let ((next (loop for case in cases
                        for smaller in candidates
                        collect (or (find-if #'key-diff-differs-p smaller) case))))
        (when (equal next cases)
          (return cases))
        (setf cases next)))))

(defun %key-diff-only-closers-added-p (fish nshell keys)
  "True when NSHELL is FISH with nothing but closers of typed openers inserted
at the cursor, the one difference the autopair plugin makes."
  (let* ((plain (first fish))
         (paired (first nshell))
         (cursor (second fish))
         (added (and (stringp paired) (- (length paired) (length plain))))
         (closers (loop for key in keys
                        for closer = (cdr (assoc key '(("(" . #\)) ("'" . #\')
                                                       ("\"" . #\"))
                                                 :test #'string=))
                        when closer collect closer)))
    (and added
         (plusp added)
         (eql cursor (second nshell))
         (equal (third fish) (third nshell))
         ;; In normal mode Escape leaves the cursor on the opener.
         (loop for at from cursor to (min (1+ cursor) (length plain))
               thereis (and (string= plain paired :end1 at :end2 at)
                            (string= plain paired :start1 at :start2 (+ at added))
                            (let ((left (copy-list closers)))
                              (loop for character across
                                    (subseq paired at (+ at added))
                                    always (when (member character left)
                                             (setf left (remove character left
                                                                :count 1))
                                             t))))))))

(defun key-diff-known-reason (case)
  (let* ((keys (fourth case))
         (fish (gethash case *key-diff-fish-cache*))
         (nshell (key-diff-nshell case))
         (name (cond ((member "C-f" keys :test #'string=) :forward-binding)
                     ((%key-diff-only-closers-added-p fish nshell keys)
                      :auto-pair)
                     ((and (member "u" keys :test #'string=)
                           (equal (first fish) (first nshell)))
                      :undo-without-change))))
    (second (assoc name *key-diff-known*))))

(defun key-diff-describe (case stream)
  (destructuring-bind (mode buffer cursor keys) case
    (format stream "~A buffer=~A cursor=~D keys=~A~%  fish   ~A~%  nshell ~A~%"
            mode (%key-diff-json buffer) cursor
            (%key-diff-json (coerce keys 'vector))
            (let ((fish (gethash case *key-diff-fish-cache*)))
              (if fish (%key-diff-json (coerce fish 'vector)) "not observed"))
            (let ((nshell (key-diff-nshell case)))
              (%key-diff-json
               (coerce (if (eq :broken (first nshell))
                           (list "broken" (symbol-name (second nshell)))
                           nshell)
                       'vector))))))

(defun key-diff-main (seed count report)
  (let* ((fixed (key-diff-fixed-cases))
         (random (key-diff-generator seed))
         (cases (loop repeat count collect (key-diff-case random))))
    (unless fixed
      (error "there is no fixed sequence to compare"))
    (key-diff-fish (append (mapcar #'first fixed) cases))
    (let* ((fixed-failures
             (loop for (case expected) in fixed
                   unless (and (equal expected (gethash case *key-diff-fish-cache*))
                               (equal expected (key-diff-nshell case)))
                     collect case))
           (observed (count-if (lambda (case) (gethash case *key-diff-fish-cache*)) cases))
           (found (remove-if-not #'key-diff-differs-p
                                 (remove-duplicates cases :test #'equal :from-end t)))
           (shrunk (remove-duplicates (key-diff-shrink (key-diff-confirm found))
                                      :test #'equal :from-end t))
           (known (remove-if-not #'key-diff-known-reason shrunk))
           (unknown (remove-if #'key-diff-known-reason shrunk)))
      (with-open-file (stream report :direction :output :if-exists :supersede
                                     :external-format :utf-8)
        (format stream "seed=~D cases=~D observed=~D fixed=~D fixed-failures=~D ~
differing=~D shrunk=~D known=~D unclassified=~D~%"
                seed count observed (length fixed) (length fixed-failures)
                (length found) (length shrunk) (length known) (length unknown))
        (dolist (case fixed-failures)
          (format stream "~%FIXED ")
          (key-diff-describe case stream))
        (dolist (case unknown)
          (format stream "~%UNCLASSIFIED ")
          (key-diff-describe case stream))
        (dolist (case known)
          (format stream "~%KNOWN (~A) " (key-diff-known-reason case))
          (key-diff-describe case stream)))
      (write-string (uiop:read-file-string report :external-format :utf-8))
      (finish-output)
      (cond (fixed-failures 1)
            ((< observed (ceiling count 2)) 2)
            (t 0)))))

(let ((arguments (uiop:command-line-arguments)))
  (unless (= 3 (length arguments))
    (format *error-output* "usage: fish-key-diff.lisp SEED COUNT REPORT~%")
    (sb-ext:exit :code 2))
  (sb-ext:exit
   :code (handler-case
             (let ((seed (parse-integer (first arguments)))
                   (count (parse-integer (second arguments))))
               (unless (and (< 0 seed (expt 2 31)) (plusp count))
                 (error "SEED must be a positive 31-bit integer and COUNT positive"))
               (key-diff-main seed count (third arguments)))
           (error (condition)
             (format *error-output* "~&fish-key-diff failed: ~A~%" condition)
             2))))
