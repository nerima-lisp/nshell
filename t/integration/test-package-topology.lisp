(in-package #:nshell/test)

(defun %package-path (root relative-path)
  (merge-pathnames relative-path root))

(defun %package-directory-present-p (root relative-path)
  (probe-file (%package-path root relative-path)))

(describe "package-by-feature filesystem topology"
  (it "keeps the DDD composition route present"
    (let ((root (asdf:system-source-directory :nshell)))
      (dolist (layer '("packages/core/runtime/src/domain/"
                       "packages/core/runtime/src/application/"
                       "packages/platform/src/infrastructure/"
                       "packages/feature/repl/src/presentation/"))
        (expect (%package-directory-present-p root layer) :to-be-truthy))))

  (it "stores the command-line vertical slice under packages/feature"
    (let ((root (asdf:system-source-directory :nshell)))
      (expect (%package-directory-present-p root
                                           "packages/feature/command-line/src/")
              :to-be-truthy)))

  (it "stores the assistant four-layer vertical slice under packages/feature"
    (let ((root (asdf:system-source-directory :nshell)))
      (dolist (layer '("packages/feature/assistant/src/domain/"
                       "packages/feature/assistant/src/application/"
                       "packages/feature/assistant/src/infrastructure/"
                       "packages/feature/assistant/src/presentation/"))
        (expect (%package-directory-present-p root layer) :to-be-truthy))))

  (it "keeps all three requested test tiers addressable"
    (let ((root (asdf:system-source-directory :nshell)))
      (dolist (tier '("t/unit/" "t/integration/" "t/e2e/"))
        (expect (%package-directory-present-p root tier) :to-be-truthy)))))
