(in-package #:nshell/test)

(describe "prompt-truncation-tests"
  ;; Generated text and widths check prefix, segment kind, and discarded remainder.
  (it "ascii-truncation-preserves-prefix-and-segment-kind"
    ;; The former fixed case remains a regression input for multi-segment truncation.
    (flet ((holds (text width)
             (let* ((segments (list (nshell.domain.prompting:make-prompt-segment text :git)
                                    (nshell.domain.prompting:make-prompt-segment "12" :exit-error)))
                    (result (nshell.presentation::%truncate-segments segments width)))
               (and (= width (nshell.presentation::%segments-visible-width result))
                    (string= (subseq text 0 width)
                             (nshell.domain.prompting:prompt-segment-text (first result)))
                    (eq :git (nshell.domain.prompting:prompt-segment-kind (first result)))
                    (null (rest result))))))
      (expect (holds "abcdef" 4) :to-be-truthy)
      (check-property (:trials 50)
          ((text (gen-string :min-length 2 :characters "abcdefghijklmnopqrstuvwxyz"))
           (offset (gen-in-range 1 100)))
        (holds text (1+ (mod offset (1- (length text))))))))

  ;; Retained: the fixed wide-character boundary distinguishes one from two columns.
  (it "right-prompt-width-counts-cjk-as-two-columns"
    "Prompt visible width and truncation use terminal display columns."
    (let* ((segments (list (nshell.domain.prompting:make-prompt-segment "あb" :git)))
           (truncated (nshell.presentation::%truncate-segments segments 2)))
      (expect 3 :to-equal (nshell.presentation::%segments-visible-width segments))
      (expect 2 :to-equal (nshell.presentation::%segments-visible-width truncated))
      (expect "あ" :to-equal (nshell.domain.prompting:prompt-segment-text (first truncated))))))
