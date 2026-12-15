(in-package #:nshell/test)

(defun frecency-scores-alist (history now)
  (nshell.application:history-directory-scores history now))

(defun frecency-texts (candidates)
  (mapcar #'nshell.domain.completion:candidate-text candidates))

(defun directory-candidates (&rest texts)
  (mapcar (lambda (text)
            (nshell.domain.completion:make-candidate
             text :kind :directory :description "directory"))
          texts))

(describe "directory-frecency"
  (it "ranks directories by visit count and recency"
    (let ((history (history-kit:make-history)) (now 1000000))
      (add-history-record history "a" :cwd "/old" :timestamp (- now 900000))
      (add-history-record history "b" :cwd "/old" :timestamp (- now 900000))
      (add-history-record history "c" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "d" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "e" :cwd "/often" :timestamp (- now 200000))
      (add-history-record history "f" :cwd "/recent" :timestamp (- now 60))
      (expect (mapcar #'car (frecency-scores-alist history now))
              :to-equal '("/recent" "/often" "/old"))))

  (it "ignores records without a directory"
    (let ((history (history-kit:make-history)))
      (add-history-record history "a")
      (expect (frecency-scores-alist history 10) :to-equal nil)))

  (it "moves visited directories first and keeps the rest in order"
    (let ((scores '(("/w/beta" . 9) ("/w/gamma" . 3))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                (directory-candidates "alpha/" "beta/" "gamma/" "delta/")
                scores "/w" "/home/u"))
              :to-equal '("beta/" "gamma/" "alpha/" "delta/"))))

  (it "resolves absolute, home and parent-relative candidate paths"
    (let ((scores '(("/home/u/src" . 5) ("/w" . 4) ("/abs/dir" . 2))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                (directory-candidates "/abs/dir/" "../" "~/src/" "x/")
                scores "/w/sub" "/home/u"))
              :to-equal '("~/src/" "../" "/abs/dir/" "x/"))))

  (it "leaves non-directory candidates in place"
    (let ((scores '(("/w/b" . 9)))
          (candidates (list (nshell.domain.completion:make-candidate
                             "a.txt" :kind :file)
                            (nshell.domain.completion:make-candidate
                             "b/" :kind :directory))))
      (expect (frecency-texts
               (nshell.presentation::rank-directory-candidates-by-frecency
                candidates scores "/w" "/home/u"))
              :to-equal '("a.txt" "b/")))))
