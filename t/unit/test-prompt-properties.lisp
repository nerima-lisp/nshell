(in-package #:nshell/test)

(describe "prompt-property-tests"
  (it "pbt-prompt-truncation-never-exceeds-width"
    (check-property (:trials 50)
        ((seg-text (gen-prompt-text)) (term-width (gen-terminal-width)))
      (let* ((segment (list (nshell.domain.prompting:make-prompt-segment seg-text :git)))
             (truncated (nshell.presentation::%truncate-segments segment term-width))
             (actual (format nil "~{~a~}"
                             (mapcar (function nshell.domain.prompting:prompt-segment-text)
                                     truncated))))
        (string= (subseq seg-text 0 (min term-width (length seg-text))) actual))))
  (it "pbt-prompt-multi-segment-truncation"
    (check-property (:trials 50)
        ((text-a (gen-prompt-text)) (text-b (gen-prompt-text))
         (term-width (gen-terminal-width)))
      (let* ((segments (list (nshell.domain.prompting:make-prompt-segment text-a :git)
                             (nshell.domain.prompting:make-prompt-segment text-b :exit-error)))
             (truncated (nshell.presentation::%truncate-segments segments term-width))
             (input (concatenate (quote string) text-a text-b))
             (actual (format nil "~{~a~}"
                             (mapcar (function nshell.domain.prompting:prompt-segment-text)
                                     truncated))))
        (string= (subseq input 0 (min term-width (length input))) actual))))
  (it "pbt-prompt-cjk-truncation-respects-char-width"
    (flet ((actual (text width)
             (let ((truncated
                     (nshell.presentation::%truncate-segments
                      (list (nshell.domain.prompting:make-prompt-segment text :git))
                      width)))
               (format nil "~{~a~}"
                       (mapcar (function nshell.domain.prompting:prompt-segment-text)
                               truncated))))
           (expected (text width)
             (let ((count (loop with used = 0
                                for character across text
                                for char-width = (if (find character "あいうえお漢字") 2 1)
                                while (<= (+ used char-width) width)
                                do (incf used char-width)
                                count t)))
               (subseq text 0 count))))
      ;; Fixed boundaries cover zero width, a wide first character, and exact fits.
      (expect "" :to-equal (actual "あa" 0))
      (expect "" :to-equal (actual "あa" 1))
      (expect "あ" :to-equal (actual "あa" 2))
      (expect "あa" :to-equal (actual "あa" 3))
      (check-property (:trials 50)
          ((cjk-text (gen-prompt-text :cjk-probability 0.7))
           (term-width (gen-terminal-width)))
        (string= (expected cjk-text term-width)
                 (actual cjk-text term-width))))))
