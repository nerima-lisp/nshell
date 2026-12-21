(in-package #:nshell/test)

(describe "foreground handoff"
  (it "requires a known matching process group"
    (:tags (quote (:background-handoff)))
    (expect (nshell.infrastructure.acl::%foreground-handoff-p 42 42) :to-be-truthy)
    (expect (nshell.infrastructure.acl::%foreground-handoff-p 42 43) :to-be-falsy)
    (expect (nshell.infrastructure.acl::%foreground-handoff-p nil 42) :to-be-falsy)
    (expect (nshell.infrastructure.acl::%foreground-handoff-p 42 nil) :to-be-falsy)
    (expect (nshell.infrastructure.acl::%foreground-handoff-p -1 -1) :to-be-falsy)))
