(in-package #:nshell.presentation)

;;; A table of text cells, drawn within a terminal width.  The inline table of a
;;; record value (ux/U9) and the (view) pager of P5-5 both draw through
;;; RENDER-RECORD-TABLE, so truncation, alignment and bars look the same in each.
;;;
;;; A column is a plist: :HEADER string, :ALIGN :LEFT or :RIGHT, and optionally
;;; :BAR-VALUES, one number per row, which adds a bar scaled to the largest value.

(defparameter +record-table-column-gap+ 2)
(defparameter +record-table-bar-width+ 20)
(defparameter +record-table-ellipsis+ "…")

(defun %record-table-fit (text width)
  "TEXT cut to WIDTH columns, with an ellipsis when something was cut."
  (let ((ellipsis-width (nshell.infrastructure.terminal:string-display-width +record-table-ellipsis+)))
    (cond ((<= (nshell.infrastructure.terminal:string-display-width text) width) text)
          ((< width ellipsis-width) (%truncate-string-to-width text width))
          (t (concatenate (quote string) (%truncate-string-to-width text (- width ellipsis-width)) +record-table-ellipsis+)))))

(defun %record-table-pad (text width align)
  (let ((padding (max 0 (- width (nshell.infrastructure.terminal:string-display-width
                                  text)))))
    (if (eq align :right)
        (concatenate 'string (make-string padding :initial-element #\Space) text)
        (concatenate 'string text (make-string padding :initial-element #\Space)))))

(defun %record-table-bar (value maximum width)
  "A bar of up to WIDTH columns for VALUE, in half-column steps."
  (if (or (not (realp value)) (not (realp maximum)) (<= maximum 0) (<= value 0))
      ""
      (let* ((halves (max 1 (round (* 2 width value) maximum)))
             (full (floor halves 2)))
        (concatenate 'string
                     (make-string full :initial-element #\█)
                     (if (oddp halves) "▌" "")))))

(defun %record-table-natural-widths (columns rows max-column-width)
  (loop for column in columns
        for index from 0
        collect (min max-column-width
                     (reduce #'max rows
                             :key (lambda (row)
                                    (nshell.infrastructure.terminal:string-display-width
                                     (or (nth index row) "")))
                             :initial-value
                             (nshell.infrastructure.terminal:string-display-width
                              (getf column :header ""))))))

(defun %record-table-shrink (widths available)
  "Narrow the widest columns one step at a time until WIDTHS fit AVAILABLE."
  (let ((widths (copy-list widths)))
    (loop while (and widths (> (reduce (function +) widths) available))
          do (let ((widest (position (reduce (function max) widths) widths)))
               (decf (nth widest widths))))
    widths))

(defun render-record-table (columns rows &key (width 80) (max-rows nil)
                                               (max-column-width 40)
                                               (bar-width +record-table-bar-width+)
                                               (style-function nil))
  "The lines of a table with COLUMNS and ROWS (lists of strings), at most WIDTH
columns wide.  Over-long cells end in an ellipsis; wide columns give up width
first.  MAX-ROWS keeps the first rows and adds a line that counts the rest.
STYLE-FUNCTION, when given, is called as (ROLE TEXT) with ROLE :HEADER, :CELL,
:BAR or :MORE on text already padded, so styling never changes the layout."
  (let* ((style (or style-function (lambda (role text) (declare (ignore role)) text)))
         (shown (if (and max-rows (> (length rows) max-rows))
                    (subseq rows 0 max-rows)
                    rows))
         (hidden (- (length rows) (length shown)))
         (natural-widths (%record-table-natural-widths columns rows max-column-width))
         (gaps (* +record-table-column-gap+ (max 0 (1- (length columns)))))
         (bar-candidates (loop for column in columns
                            for index from 0
                            when (getf column :bar-values) collect index))
         (bar-columns (when (<= (+ gaps (reduce (function +) natural-widths :initial-value 0)
                                   (* (length bar-candidates) (+ +record-table-column-gap+ bar-width)))
                                width)
                        bar-candidates))
         (bar-reserve (* (length bar-columns) (+ +record-table-column-gap+ bar-width)))
         (widths (%record-table-shrink natural-widths (max 0 (- width gaps bar-reserve))))
         (gap (make-string +record-table-column-gap+ :initial-element #\Space)))
    (flet ((line (cells role bars)
             (with-output-to-string (out)
               (let ((remaining (max 0 width)))
                 (flet ((emit (text &optional role)
                          (let ((part (%truncate-string-to-width text remaining)))
                            (decf remaining (nshell.infrastructure.terminal:string-display-width part))
                            (write-string (if role (funcall style role part) part) out))))
                   (loop for cell in cells
                         for column in columns
                         for cell-width in widths
                         for first = t then nil
                         do (unless first (emit gap))
                            (emit (%record-table-pad (%record-table-fit cell cell-width)
                                                    cell-width (getf column :align :left)) role))
                   (dolist (bar bars)
                     (emit gap)
                     (emit bar :bar)))))))
      (append
       (list (string-right-trim
              " " (line (mapcar (lambda (column) (getf column :header "")) columns)
                        :header
                        (mapcar (lambda (index)
                                  (declare (ignore index))
                                  "")
                                bar-columns))))
       (loop for row in shown
             for row-index from 0
             collect (string-right-trim
                      " "
                      (line (loop for index from 0 below (length columns)
                                  collect (or (nth index row) ""))
                            :cell
                            (mapcar (lambda (index)
                                      (let* ((values (getf (nth index columns)
                                                           :bar-values))
                                             (maximum (reduce #'max values
                                                              :initial-value 0)))
                                        (%record-table-bar (nth row-index values)
                                                           maximum bar-width)))
                                    bar-columns))))
       (when (plusp hidden)
         (list (funcall style :more (%record-table-fit (format nil "~a ~d more row~:p" +record-table-ellipsis+
                                hidden) (max 0 width)))))))))
(progn
  (defun %record-value-rows-p (value)
    (labels ((proper-length (item)
               (handler-case (list-length item) (type-error () nil)))
             (record-p (item)
               (and (consp item)
                    (let ((size (proper-length item)))
                      (and size (evenp size)
                           (loop for tail on item by (function cddr)
                                 always (keywordp (car tail))))))))
      (and (consp value) (proper-length value) (every (function record-p) value))))
  (defun %record-value-cell-text (value)
    (let* ((*print-case* :downcase) (*print-circle* t) (*print-length* 50) (*print-level* 5)
           (text (if (stringp value) value (prin1-to-string value))))
      (map (quote string)
           (lambda (character)
             (if (or (<= (char-code character) #x1f) (<= #x7f (char-code character) #x9f))
                 #\Space character))
           text)))
  (defun %render-record-value (value width)
    (when (%record-value-rows-p value)
      (let ((keys nil))
        (dolist (row value)
          (loop for tail on row by (function cddr)
                do (pushnew (car tail) keys :test (function eq))))
        (setf keys (nreverse keys))
        (let ((columns
                (mapcar (lambda (key)
                          (let* ((name (symbol-name key))
                                 (header (if (string= name (string-upcase name))
                                             (string-downcase name) name))
                                 (values (mapcar (lambda (row) (getf row key)) value)))
                            (if (every (function realp) values)
                                (list :header (%record-value-cell-text header)
                                      :align :right :bar-values values)
                                (list :header (%record-value-cell-text header) :align :left))))
                        keys))
              (rows (mapcar (lambda (row)
                              (mapcar (lambda (key) (%record-value-cell-text (getf row key))) keys))
                            value)))
          (write-line "⇒")
          (dolist (line (render-record-table columns rows :width width)) (write-line line))
          t)))))
