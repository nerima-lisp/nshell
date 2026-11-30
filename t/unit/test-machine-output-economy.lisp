(in-package #:nshell/test)

;;; Output economy of ux/U6: cleaning terminal control out of captured output
;;; and cutting long output to its head and tail around a fixed marker.

(defun machine-economy-text (&rest parts)
  "Concatenate PARTS; a character code in PARTS stands for that character."
  (apply #'concatenate 'string
         (mapcar (lambda (part)
                   (if (integerp part) (string (code-char part)) part))
                 parts)))

(defun machine-economy-numbered-lines (count)
  (with-output-to-string (out)
    (loop for index from 1 to count
          do (format out "line ~D~%" index))))

(defun machine-economy-utf-8-length (text)
  (length (sb-ext:string-to-octets text :external-format :utf-8)))

(defun machine-economy-line-count (text)
  "Lines of TEXT counted without the implementation's %LINE-COUNT:
one per newline, plus one when TEXT is non-empty and does not end in a newline."
  (+ (count #\Newline text)
     (if (and (plusp (length text))
              (char/= (char text (1- (length text))) #\Newline))
         1
         0)))

(defun machine-economy-count-of (needle text)
  (loop for start = 0 then (+ found (length needle))
        for found = (search needle text :start2 start)
        while found
        count t))

(defun machine-economy-marker-line (text)
  (find-if (lambda (line) (search " omitted …" line))
           (uiop:split-string text :separator '(#\Newline))))

(defun machine-economy-cleaned-control-free-p (text)
  "True when TEXT contains no control character other than newline and tab."
  (every (lambda (char)
           (let ((code (char-code char)))
             (or (= code 9) (= code 10)
                 (not (or (< code #x20) (<= #x7f code #x9f))))))
         text))

(defun machine-economy-valid-utf8-p (text)
  "True when TEXT round-trips through a UTF-8 octet encoding unchanged."
  (string= text (sb-ext:octets-to-string
                 (sb-ext:string-to-octets text :external-format :utf-8)
                 :external-format :utf-8)))

(defun machine-economy-split-shown (shown)
  "Return (values HEAD TAIL) of a truncated SHOWN around its omission marker.
HEAD has at most the separator newline removed, so HEAD is a prefix of the
input text and TAIL is a suffix; returns NIL when SHOWN has no marker."
  (let ((marker (machine-economy-marker-line shown)))
    (when marker
      (let* ((marker-with-newline (concatenate 'string marker (string #\Newline)))
             (start (search marker-with-newline shown)))
        (when start
          (let ((head (subseq shown 0 start))
                (tail (subseq shown (+ start (length marker-with-newline)))))
            (when (and (plusp (length head))
                       (char= #\Newline (char head (1- (length head)))))
              (setf head (subseq head 0 (1- (length head)))))
            (values head tail)))))))

(describe "machine output cleaning"
  (it "clean-output-text-removes-all-controls-but-newline-and-tab-and-is-idempotent"
    "Cleaning keeps only newline and tab and leaves a second pass unchanged."
    (check-property (:trials 100)
        ((text (gen-output-text :max-length 40 :control-probability 0.4)))
      (let ((cleaned (nshell.feature.machine:clean-output-text text)))
        (and (machine-economy-cleaned-control-free-p cleaned)
             (string= cleaned (nshell.feature.machine:clean-output-text cleaned))))))

  ;; Regression example: exact output string.
  (it "strips CSI color and cursor sequences"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text 27 "[1;31mred" 27 "[0m " 27 "[2K" 27 "[10;5Hok" 27 "[?25l"))
            :to-equal "red ok"))

  ;; Regression example: exact output string.
  (it "strips OSC sequences ended by BEL or ST and two-character escapes"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text 27 "]0;title" 7 "a" 27 "]8;;http://x" 27 "\\b"
                                   27 "7c" 27 "(Bd" 27 "="))
            :to-equal "abcd"))

  ;; Regression example: exact output string.
  (it "strips C1 CSI sequences"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text #x9b "32mgreen" #x9b "0m"))
            :to-equal "green"))

  ;; Regression example: exact output string.
  (it "removes C0 and C1 controls but keeps newline and tab"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text "a" 0 "b" 7 "c" 8 "d" #x7f "e" #x85 "f" 9 "g" 10))
            :to-equal (machine-economy-text "abcdef" 9 "g" 10)))

  ;; Regression example: exact output string.
  (it "keeps only the last carriage-return segment of a progress line"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text "progress 10%" 13 "progress 55%" 13 "progress 100%" 10
                                   "done" 10))
            :to-equal (machine-economy-text "progress 100%" 10 "done" 10)))

  ;; Regression example: exact output string.
  (it "ignores escape sequences when deciding whether a progress line was overwritten"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text "10%" 13 27 "[K" "100%"))
            :to-equal "100%"))

  ;; Regression example: exact output string.
  (it "treats CR LF as a newline and keeps a segment followed only by CR"
    (expect (nshell.feature.machine:clean-output-text
             (machine-economy-text "one" 13 10 "two" 13 13 10 "three" 13))
            :to-equal (machine-economy-text "one" 10 "two" 10 "three"))))

(describe "machine output truncation"
  (it "economize-output-text-returns-text-within-the-limit-unchanged"
    "Within MAX-BYTES the text is returned unchanged and TRUNCATED is NIL, else truthy."
    (check-property (:trials 100)
        ((text (gen-output-text :max-length 40))
         (max-bytes (gen-in-range 0 64)))
      (let ((total (machine-economy-utf-8-length text)))
        (multiple-value-bind (shown truncated)
            (nshell.feature.machine:economize-output-text text :max-bytes max-bytes)
          (if (<= total max-bytes)
              (and (string= shown text) (null truncated))
              truncated)))))

  (it "economize-output-text-bounds-shown-text-and-keeps-utf-8-valid"
    "Truncated shown text is valid UTF-8, stays within MAX-BYTES plus the marker, and never splits a multibyte character."
    (check-property (:trials 100)
        ((text (gen-output-text :max-length 60 :control-probability 0.4))
         (max-bytes (gen-in-range 1 64)))
      (let ((total (machine-economy-utf-8-length text)))
        (multiple-value-bind (shown truncated)
            (nshell.feature.machine:economize-output-text text :max-bytes max-bytes)
          (or (<= total max-bytes)
              (and truncated
                   (machine-economy-valid-utf8-p shown)
                   (multiple-value-bind (head tail)
                       (machine-economy-split-shown shown)
                     (and (string= head (subseq text 0 (length head)))
                          (string= tail (subseq text (- (length text) (length tail))))))
                   (let ((marker (machine-economy-marker-line shown)))
                     (<= (machine-economy-utf-8-length shown)
                         (+ max-bytes (machine-economy-utf-8-length marker) 2)))))))))

  ;; Regression example: exact output (head and tail lines plus the marker).
  (it "keeps ten head and ten tail lines of a 9120-line output"
    (let* ((text (machine-economy-numbered-lines 9120))
           (shown (nshell.feature.machine:economize-output-text text))
           (lines (uiop:split-string (string-right-trim '(#\Newline) shown)
                                     :separator '(#\Newline))))
      (expect (machine-economy-count-of "… 9,100 lines omitted …" shown) :to-be 1)
      (expect (length lines) :to-be 21)
      (expect (subseq lines 0 10)
              :to-equal (loop for index from 1 to 10
                              collect (format nil "line ~D" index)))
      (expect (nth 10 lines) :to-equal "… 9,100 lines omitted …")
      (expect (subseq lines 11)
              :to-equal (loop for index from 9111 to 9120
                              collect (format nil "line ~D" index)))
      (expect (nth-value 1 (nshell.feature.machine:economize-output-text text))
              :to-be-truthy)))

  ;; Regression example: exact output (thousands separators in the marker).
  (it "writes the omitted-line count with comma thousands separators"
    (flet ((marker-for (omitted)
             (machine-economy-marker-line
              (nshell.feature.machine:economize-output-text
               (machine-economy-numbered-lines (+ omitted 2))
               :max-bytes 8 :head-lines 1 :tail-lines 1))))
      (expect (marker-for 999) :to-equal "… 999 lines omitted …")
      (expect (marker-for 1000) :to-equal "… 1,000 lines omitted …"))
    (let ((text (make-string 1234569 :initial-element #\Newline)))
      (expect (machine-economy-marker-line
               (nshell.feature.machine:economize-output-text
                text :max-bytes 8 :head-lines 1 :tail-lines 1))
              :to-equal "… 1,234,567 lines omitted …")))

  ;; Regression example: exact output (head, marker and tail of a huge line).
  (it "keeps both ends of a single huge line with a bytes marker"
    (let* ((text (concatenate 'string
                              (make-string 50000 :initial-element #\a)
                              (make-string 50000 :initial-element #\z)
                              (string #\Newline)))
           (shown (nshell.feature.machine:economize-output-text text :max-bytes 1000))
           (marker (machine-economy-marker-line shown)))
      (expect (uiop:split-string shown :separator '(#\Newline))
              :to-equal (list (make-string 500 :initial-element #\a)
                              "… 99,001 bytes omitted …"
                              (make-string 499 :initial-element #\z)
                              ""))
      (expect (search "lines omitted" shown) :to-be-null)
      (expect (<= (machine-economy-utf-8-length shown)
                  (+ 1000 (machine-economy-utf-8-length marker) 2))
              :to-be-truthy)))

  ;; Regression example: exact output (multibyte head and tail split).
  (it "keeps both ends of a single huge multibyte line on character boundaries"
    (let* ((text (concatenate 'string
                              (make-string 500 :initial-element (code-char #x3042))
                              (make-string 500 :initial-element (code-char #x3093))))
           (shown (nshell.feature.machine:economize-output-text text :max-bytes 101)))
      (expect (uiop:split-string shown :separator '(#\Newline))
              :to-equal (list (make-string 16 :initial-element (code-char #x3042))
                              "… 2,904 bytes omitted …"
                              (make-string 16 :initial-element (code-char #x3093))))))

  ;; Regression example: exact output (marker text and the length bound).
  (it "bounds the shown text when the kept lines are long"
    (let* ((long-line (format nil "~A~%" (make-string 5000 :initial-element #\y)))
           (text (apply #'concatenate 'string
                        (loop repeat 40 collect long-line)))
           (shown (nshell.feature.machine:economize-output-text text))
           (marker (machine-economy-marker-line shown)))
      (expect marker :to-equal "… 20 lines omitted …")
      (expect (<= (machine-economy-utf-8-length shown)
                  (+ 32768 (machine-economy-utf-8-length marker) 2))
              :to-be-truthy)))

  ;; Regression example: exact output (multibyte head and tail split).
  (it "never splits a multibyte character"
    (let* ((half (make-string 500 :initial-element (code-char #x3042)))
           (text (format nil "~A~%~A" half half))
           (shown (nshell.feature.machine:economize-output-text text :max-bytes 101))
           (kept (make-string 16 :initial-element (code-char #x3042))))
      ;; 50 bytes per side hold 16 three-byte characters.
      (expect (uiop:split-string shown :separator '(#\Newline))
              :to-equal (list kept "… 2,905 bytes omitted …" kept)))))

(describe "machine envelope output for text"
  (it "envelope-output-for-text-agrees-with-output-from-text-for-short-text"
    "For short cleaned text the envelope output is the cleaned text, its bytes and lines counted independently, and drops the path."
    (check-property (:trials 100)
        ((text (gen-output-text :max-length 40)))
      (let* ((cleaned (nshell.feature.machine:clean-output-text text))
             (output (nshell.feature.machine:envelope-output-for-text text :path "/unused")))
        (and (string= (nshell.feature.machine:envelope-output-text output) cleaned)
             (= (nshell.feature.machine:envelope-output-bytes output)
                (machine-economy-utf-8-length cleaned))
             (= (nshell.feature.machine:envelope-output-lines output)
                (machine-economy-line-count cleaned))
             (null (nshell.feature.machine:envelope-output-truncated output))
             (null (nshell.feature.machine:envelope-output-path output))))))

  ;; Regression example: exact output (bytes, lines, path and marker of one fixed run).
  (it "counts bytes and lines of the whole cleaned text"
    (let* ((raw (with-output-to-string (out)
                  (loop for index from 1 to 9120
                        do (format out "~C[32mline ~D~C[0m~%" (code-char 27) index
                                   (code-char 27)))))
           (cleaned (machine-economy-numbered-lines 9120))
           (output (nshell.feature.machine:envelope-output-for-text
                    raw :path "/cache/nshell/out/s_abcdef/1.txt")))
      (expect (nshell.feature.machine:envelope-output-bytes output)
              :to-be (machine-economy-utf-8-length cleaned))
      (expect (nshell.feature.machine:envelope-output-lines output) :to-be 9120)
      (expect (nshell.feature.machine:envelope-output-truncated output) :to-be-truthy)
      (expect (nshell.feature.machine:envelope-output-path output)
              :to-equal "/cache/nshell/out/s_abcdef/1.txt")
      (expect (search "… 9,100 lines omitted …"
                      (nshell.feature.machine:envelope-output-text output))
              :to-be-truthy)
      (let ((envelope (apply #'nshell.feature.machine:result-envelope
                             :stdout output
                             (let ((parts (machine-envelope-parts)))
                               (remf parts :stdout)
                               parts))))
        (expect (machine-envelope-failures (machine-envelope-parse envelope))
                :to-be-null)))))
