(in-package #:nshell.application)

;;; Background jobs normally inherit this process's standard output and write
;;; standard error to *error-output*.  A machine server binds these streams
;;; for a run so a background job's output goes to the session's output store
;;; instead of the protocol and can be read with read_output.

(defvar *background-job-output-stream* nil
  "When non-NIL, the stream background jobs write standard output to instead
of inheriting this process's standard output.")

(defvar *background-job-error-output-stream* nil
  "When non-NIL, the stream background jobs write standard error to instead of
*ERROR-OUTPUT*.")

(defun %background-job-output-target ()
  (or *background-job-output-stream* t))

(defun %background-job-error-target ()
  (or *background-job-error-output-stream* *error-output*))

(defun %spawn-background-pipeline-async (commands &key redirects)
  "Spawn COMMANDS as a background job, with the background output targets
bound by the caller when it has them."
  (let ((*error-output* (%background-job-error-target)))
    (nshell.infrastructure.acl:spawn-pipeline-async
     commands
     :redirects redirects
     :default-output (%background-job-output-target))))
