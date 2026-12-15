(in-package #:nshell/test)

(defun %origin-test-payload (origin)
  (format nil "(:TEXT \"echo hi\" :TIMESTAMP 1 :CWD NIL :EXIT-CODE 0 :DURATION-MS 2 :ORIGIN ~S)"
          origin))

(describe "history origin :ai"
  (it "round-trips an :ai origin through the record payload"
    (let* ((record (nshell.infrastructure.persistence::%make-history-record-from-values
                    :text "echo hi" :origin :ai))
           (payload (nshell.infrastructure.persistence::%history-record-payload record))
           (read-back (nshell.infrastructure.persistence::%history-record-payload-value payload)))
      (expect :ai :to-be (nshell.infrastructure.persistence:history-record-origin read-back))))

  (it "keeps :proposal and :agent as valid origins"
    (dolist (origin '(:proposal :agent :typed))
      (let ((read-back (nshell.infrastructure.persistence::%history-record-payload-value
                        (%origin-test-payload origin))))
        (expect origin :to-be (nshell.infrastructure.persistence:history-record-origin read-back)))))

  (it "reads an unknown origin as nil instead of dropping the record"
    (let ((read-back (nshell.infrastructure.persistence::%history-record-payload-value
                      (%origin-test-payload :future))))
      (expect (and read-back t) :to-be-truthy)
      (expect "echo hi" :to-equal (nshell.infrastructure.persistence:history-record-text read-back))
      (expect nil :to-be (nshell.infrastructure.persistence:history-record-origin read-back))))

  (it "matches :ai, :proposal and :agent for origin:ai and the :ai shorthand"
    (let ((history (history-kit:make-history)))
      (add-history-record history "by-ai" :origin :ai)
      (add-history-record history "by-proposal" :origin :proposal)
      (add-history-record history "by-agent" :origin :agent)
      (add-history-record history "by-hand" :origin :typed)
      (dolist (query '("origin:ai by" ":ai by"))
        (expect (interactive-search-results-equal-p
                 history query '("by-ai" "by-proposal" "by-agent") :unordered t)
                :to-be-truthy)))))
