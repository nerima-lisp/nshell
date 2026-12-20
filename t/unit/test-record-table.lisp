(in-package #:nshell/test)

(defun record-table-columns ()
  (list (list :header "name") (list :header "type") (list :header "size" :align :right)))

(describe "record pager"
  (it "filters, sorts, selects columns and renders a bounded page"
    (let ((lines (nshell.presentation::render-record-pager
                  '((:name "beta" :kind "file") (:name "alpha" :kind "file")
                    (:name "other" :kind "dir"))
                  :query "file" :sort-key :name :columns '(:name)
                  :offset 0 :height 1 :width 40)))
      (expect (some (lambda (line) (search "alpha" line)) lines) :to-be-truthy)
      (expect nil :to-be (some (lambda (line) (search "beta" line)) lines))
      (expect nil :to-be (some (lambda (line) (search "kind" line)) lines)))))

(describe "record table"
  (it "aligns columns to their widest cell"
    (expect '("name     type  size"
              "a.lisp   file    86"
              "bb.lisp  dir      7")
            :to-equal
            (nshell.presentation::render-record-table
             (record-table-columns)
             '(("a.lisp" "file" "86") ("bb.lisp" "dir" "7"))
             :width 80)))

  (it "cuts a cell that does not fit and ends it with an ellipsis"
    (let ((lines (nshell.presentation::render-record-table
                  (list (list :header "name") (list :header "n"))
                  '(("abcdefghijklmnopqrstuvwxyz" "1"))
                  :width 14)))
      (expect t :to-be (every (lambda (line)
                                (<= (nshell.infrastructure.terminal:string-display-width line)
                                    14))
                              lines))
      (expect t :to-be (and (search "…" (second lines)) t))))

  (it "measures wide characters by terminal columns"
    (let ((lines (nshell.presentation::render-record-table
                  (list (list :header "名前") (list :header "n"))
                  '(("あいう" "1") ("ab" "2"))
                  :width 80)))
      (expect '("名前    n" "あいう  1" "ab      2") :to-equal lines)))

  (it "adds a bar scaled to the largest value"
    (let ((lines (nshell.presentation::render-record-table
                  (list (list :header "name")
                        (list :header "size" :align :right
                              :bar-values '(10 5)))
                  '(("a" "10") ("b" "5"))
                  :width 80 :bar-width 8)))
      (expect t :to-be (and (search "████████" (second lines)) t))
      (expect t :to-be (and (search "████" (third lines)) t))
      (expect nil :to-be (and (search "█████" (third lines)) t))))

  (it "keeps the first rows and counts the rest"
    (let ((lines (nshell.presentation::render-record-table
                  (list (list :header "n"))
                  '(("1") ("2") ("3") ("4"))
                  :width 80 :max-rows 2)))
      (expect '("n" "1" "2" "… 2 more rows") :to-equal lines)))

  (it "styles padded text without changing the layout"
    (let ((lines (nshell.presentation::render-record-table
                  (list (list :header "n") (list :header "m"))
                  '(("1" "2"))
                  :width 80
                  :style-function (lambda (role text)
                                    (if (eq role :header)
                                        (format nil "<~a>" text)
                                        text)))))
      (expect "<n>  <m>" :to-equal (first lines))))
  (it "fits every line at narrow widths"
    (dolist (width (loop for n from 0 to 30 collect n))
      (dolist (case (list (list nil nil)
                          (list (list (list :header "name")) nil)
                          (list (list (list :header "名前" :bar-values (list 2 1))
                                      (list :header "long"))
                                (list (list "あいう" "abcdef") (list "x" "z")))))
        (dolist (line (nshell.presentation::render-record-table
                       (first case) (second case) :width width :max-rows 1))
          (expect (<= (nshell.infrastructure.terminal:string-display-width line) width)
                  :to-be t)))))
  (it "keeps numeric headers and values at the bar reservation boundary"
    (dolist (width (quote (4 5 21 22 23 25 26 80)))
      (let ((lines (nshell.presentation::render-record-table
                    (list (list :header "size" :align :right :bar-values (list 2)))
                    (list (list "2")) :width width)))
        (expect (search "size" (first lines)) :to-be-truthy)
        (expect (search "2" (second lines)) :to-be-truthy)
        (expect (every (lambda (line) (<= (nshell.infrastructure.terminal:string-display-width line) width)) lines) :to-be-truthy)))))
