(in-package #:nshell/test)

(defun %screen-replay (bytes columns &optional height)
  "Replay the terminal output BYTES and return the visible rows, right-trimmed.
Models autowrap with a pending wrap column, CR, LF (as the tty's CR LF) and the
cursor and erase controls nshell emits; every character is one column wide.
With HEIGHT the screen scrolls: the rows that left it are returned first."
  (let ((rows (make-array 1 :adjustable t :fill-pointer 1
                            :initial-element (make-string columns :initial-element #\Space)))
        (row 0) (column 0) (wrap-pending nil) (index 0) (end (length bytes))
        (saved (list 0 0)) (top 0))
    (labels ((save () (setf saved (list row column)))
             (restore ()
               (destructuring-bind (saved-row saved-column) saved
                 (setf row saved-row column saved-column wrap-pending nil)))
             (line-feed ()
               (if (and height (>= row (1- height))) (incf top) (incf row)))
             (ensure-row ()
               (loop while (>= (+ top row) (length rows))
                     do (vector-push-extend (make-string columns :initial-element #\Space) rows)))
             (put (character)
               (when wrap-pending
                 (line-feed) (setf column 0 wrap-pending nil))
               (ensure-row)
               (setf (char (aref rows (+ top row)) column) character)
               (if (= column (1- columns))
                   (setf wrap-pending t)
                   (incf column)))
             (erase (from to)
               (ensure-row)
               (fill (aref rows (+ top row)) #\Space :start from :end to))
             (control (parameters final)
               (let ((count (max 1 (or (parse-integer parameters :junk-allowed t) 1))))
                 (case final
                   (#\A (setf row (max 0 (- row count)) wrap-pending nil))
                   (#\B (setf row (if height (min (1- height) (+ row count)) (+ row count))
                              wrap-pending nil))
                   (#\C (setf column (min (1- columns) (+ column count)) wrap-pending nil))
                   (#\D (setf column (max 0 (- column count)) wrap-pending nil))
                   (#\G (setf column (min (1- columns) (1- count)) wrap-pending nil))
                   (#\H (setf top 0 row 0 column 0 wrap-pending nil))
                   (#\s (save))
                   (#\u (restore))
                   (#\K (cond ((string= parameters "2") (erase 0 columns))
                              ((string= parameters "1") (erase 0 (1+ column)))
                              (t (erase column columns))))
                   (#\J (cond
                          ((string= parameters "2")
                           (setf (fill-pointer rows) 0 top 0)
                           (ensure-row))
                          ((member parameters '("" "0") :test #'string=)
                           (erase column columns)
                           (setf (fill-pointer rows) (+ top row 1)))))))))
      (loop while (< index end)
            for character = (char bytes index)
            do (incf index)
               (case character
                 (#\Return (setf column 0 wrap-pending nil))
                 (#\Newline (line-feed) (setf column 0 wrap-pending nil))
                 (#\Escape
                  (when (< index end)
                    (case (char bytes index)
                      (#\[
                       (let ((stop (position-if (lambda (c) (char<= #\@ c #\~))
                                                bytes :start (1+ index))))
                         (if stop
                             (progn
                               (control (subseq bytes (1+ index) stop) (char bytes stop))
                               (setf index (1+ stop)))
                             (setf index end))))
                      (#\]
                       (let ((stop (position-if (lambda (c) (or (char= c (code-char 7))
                                                                (char= c #\\)))
                                                bytes :start (1+ index))))
                         (setf index (if stop (1+ stop) end))))
                      (#\7 (save) (incf index))
                      (#\8 (restore) (incf index))
                      (t (incf index)))))
                 (t (when (graphic-char-p character) (put character))))))
    (map 'list (lambda (line) (string-right-trim " " line)) rows)))

(defun %screen-e2e-rows (bytes columns)
  "The screen rows after replaying BYTES, a PTY capture with one character per octet."
  (%screen-replay
   (sb-ext:octets-to-string
    (map '(vector (unsigned-byte 8)) #'char-code bytes)
    :external-format '(:utf-8 :replacement #\?))
   columns))
