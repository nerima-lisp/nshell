(in-package #:nshell/test)

(defun %assistant-test-request-line-for-phase (phase message cwd environment-names)
  "Return the serialized request line queued for PHASE, or NIL when refused."
  (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
         (channel (cl-concurrent-kit:make-channel :buffer-size 8))
         (pending (unless (eq phase :ready)
                    (nshell.feature.assistant::%make-assistant-pending-cell
                     0 (cl-concurrent-kit:make-channel :buffer-size 8)
                     (cl-concurrent-kit:make-promise))))
         (payload (nshell.feature.assistant:make-assistant-user-payload
                   message
                   :context (nshell.feature.assistant:make-assistant-context
                             :command "pwd" :exit 0 :cwd cwd
                             :environment-names environment-names)))
         (line nil))
    (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) pending
          (nshell.feature.assistant::assistant-sidecar-state-starting-p state)
            (eq phase :starting)
          (nshell.feature.assistant::assistant-sidecar-state-init-p state)
            (not (eq phase :starting))
          (nshell.feature.assistant::assistant-sidecar-state-handle state) :fixture
          (nshell.feature.assistant::assistant-sidecar-state-write-channel state) channel)
    (unwind-protect
         (progn
           (with-temporary-functions
               (('nshell.feature.assistant::%assistant-sidecar-dead-p
                 (lambda (current) (declare (ignore current)) nil))
                ('nshell.feature.assistant::%assistant-sidecar-start
                 (lambda (current) (declare (ignore current)) t))
                ('nshell.feature.assistant::%assistant-sidecar-write-item
                 (lambda (current item)
                   (declare (ignore current))
                   (setf line (nshell.feature.assistant::assistant-write-item-line item)))))
             (unless (nshell.feature.assistant::%assistant-sidecar-request
                      state 41 payload)
               (return-from %assistant-test-request-line-for-phase nil)))
           (cond ((eq phase :starting)
                  (when line
                    (return-from %assistant-test-request-line-for-phase nil))
                  (nshell.feature.assistant::assistant-pending-cell-request-payload
                   pending))
                 ((eq phase :ready)
                  (multiple-value-bind (item present-p)
                      (cl-concurrent-kit:try-recv channel)
                    (and present-p
                         (nshell.feature.assistant::assistant-write-item-line
                          item))))
                 (t line)))
      (nshell.feature.assistant::%assistant-sidecar-close-channel channel)
      (when pending
        (nshell.feature.assistant::%assistant-sidecar-close-channel
         (nshell.feature.assistant::assistant-pending-cell-events pending))))))

(defun %assistant-test-user-payload-line-p (line message cwd environment-names)
  "Check the parsed LINE carries MESSAGE, CWD and ENVIRONMENT-NAMES."
  (when (stringp line)
    (let* ((object (json-kit:parse line :object-type :alist :array-type :list))
           (message-object (cdr (assoc "message" object :test #'string=)))
           (context (cdr (assoc "context" object :test #'string=))))
      (and (equal "user"
                  (cdr (assoc "role" message-object :test #'string=)))
           (equal message
                  (cdr (assoc "content" message-object :test #'string=)))
           (equal cwd
                  (cdr (assoc "cwd" context :test #'string=)))
           (equal environment-names
                  (cdr (assoc "environment-names" context
                              :test #'string=)))))))

(defun %assistant-test-payload-property (phase)
  (check-property (:trials 50)
      ((message (gen-prompt-text :max-length 32))
       (cwd (gen-prompt-text :max-length 24))
       (name (gen-shell-variable-name)))
    (let ((environment-names (list name)))
      (%assistant-test-user-payload-line-p
       (%assistant-test-request-line-for-phase phase message cwd environment-names)
       message cwd environment-names))))

(describe "assistant-sidecar-payload-regressions"
  ;; The fixed starting-phase payload and generated payloads share the same predicate.
  ;; Property: generated messages, cwds and environment names keep role "user",
  ;; the message content, the cwd and the environment names on the :starting
  ;; queue path.
  (progn
    (dolist (phase '(:starting :initialized :ready))
      (let ((phase phase))
        ;; Retained: the property did not demonstrate detection in mutation comparison.
        (it (format nil "serializes-the-real-user-payload-in-~A" phase)
          (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                 (channel (cl-concurrent-kit:make-channel :buffer-size 8))
                 (pending (unless (eq phase :ready)
                            (nshell.feature.assistant::%make-assistant-pending-cell
                             0 (cl-concurrent-kit:make-channel :buffer-size 8)
                             (cl-concurrent-kit:make-promise))))
                 (payload (nshell.feature.assistant:make-assistant-user-payload
                           "Propose pwd."
                           :context (nshell.feature.assistant:make-assistant-context
                                     :command "pwd" :exit 0 :cwd "/fixture"
                                     :environment-names '("PATH"))))
                 (line nil))
            (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) pending
                  (nshell.feature.assistant::assistant-sidecar-state-starting-p state)
                    (eq phase :starting)
                  (nshell.feature.assistant::assistant-sidecar-state-init-p state)
                    (not (eq phase :starting))
                  (nshell.feature.assistant::assistant-sidecar-state-handle state) :fixture
                  (nshell.feature.assistant::assistant-sidecar-state-write-channel state) channel)
            (with-temporary-functions
                (('nshell.feature.assistant::%assistant-sidecar-dead-p
                  (lambda (current) (declare (ignore current)) nil))
                 ('nshell.feature.assistant::%assistant-sidecar-start
                  (lambda (current) (declare (ignore current)) t))
                 ('nshell.feature.assistant::%assistant-sidecar-write-item
                  (lambda (current item)
                    (declare (ignore current))
                    (setf line (nshell.feature.assistant::assistant-write-item-line item)))))
              (expect t :to-be
                      (nshell.feature.assistant::%assistant-sidecar-request state 41 payload)))
            (cond ((eq phase :starting)
                   (expect nil :to-be line)
                   (setf line (nshell.feature.assistant::assistant-pending-cell-request-payload
                               pending)))
                  ((eq phase :ready)
                   (multiple-value-bind (item present-p) (cl-concurrent-kit:try-recv channel)
                     (expect t :to-be present-p)
                     (setf line (nshell.feature.assistant::assistant-write-item-line item)))))
            (let* ((object (json-kit:parse line :object-type :alist :array-type :list))
                   (message (cdr (assoc "message" object :test #'string=)))
                   (context (cdr (assoc "context" object :test #'string=))))
              (expect "user" :to-equal (cdr (assoc "role" message :test #'string=)))
              (expect "Propose pwd." :to-equal (cdr (assoc "content" message :test #'string=)))
              (expect "/fixture" :to-equal (cdr (assoc "cwd" context :test #'string=)))
              (expect '("PATH") :to-equal
                      (cdr (assoc "environment-names" context :test #'string=))))))))
    (it "serializes-the-real-user-payload-in-starting-property"
      (expect t :to-be
              (%assistant-test-user-payload-line-p
               (%assistant-test-request-line-for-phase
                :starting "Propose pwd." "/fixture" '("PATH"))
               "Propose pwd." "/fixture" '("PATH")))
      (%assistant-test-payload-property :starting)))

  ;; The fixed initialized-phase payload and generated payloads share the same predicate.
  ;; Property: generated messages, cwds and environment names keep role "user",
  ;; the message content, the cwd and the environment names on the :initialized
  ;; queue path.
  (it "serializes-the-real-user-payload-in-initialized-property"
    (expect t :to-be
            (%assistant-test-user-payload-line-p
             (%assistant-test-request-line-for-phase
              :initialized "Propose pwd." "/fixture" '("PATH"))
             "Propose pwd." "/fixture" '("PATH")))
    (%assistant-test-payload-property :initialized))

  ;; The fixed ready-phase payload and generated payloads share the same predicate.
  ;; Property: generated messages, cwds and environment names keep role "user",
  ;; the message content, the cwd and the environment names on the :ready queue
  ;; path.
  (it "serializes-the-real-user-payload-in-ready-property"
    (expect t :to-be
            (%assistant-test-user-payload-line-p
             (%assistant-test-request-line-for-phase
              :ready "Propose pwd." "/fixture" '("PATH"))
             "Propose pwd." "/fixture" '("PATH")))
    (%assistant-test-payload-property :ready)))

(describe "assistant-sidecar-cancel-regressions"
  ;; Property: over a generated current generation and a generated step in
  ;; {-1, 0, 1}, polling a newer generation stops and clears the stale pending
  ;; cell, while polling the same or an older generation leaves it in place;
  ;; either way no event is delivered.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "stops-a-stale-active-request-before-accepting-another"
      (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
             (pending (nshell.feature.assistant::%make-assistant-pending-cell
                       1 (cl-concurrent-kit:make-channel :buffer-size 8)
                       (cl-concurrent-kit:make-promise)))
             (stopped nil))
        (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
        (with-temporary-function
            ('nshell.feature.assistant::%assistant-sidecar-stop-state
             (lambda (current &rest options)
               (declare (ignore options))
               (setf stopped t)
               (nshell.feature.assistant::%assistant-sidecar-clear-pending current pending)))
          (multiple-value-bind (event present-p)
              (nshell.feature.assistant::%assistant-sidecar-poll state 2)
            (expect nil :to-be event)
            (expect nil :to-be present-p)))
        (expect t :to-be stopped)
        (expect nil :to-be
                (nshell.feature.assistant::%assistant-sidecar-current-pending state))))
    (it "stops-a-stale-active-request-before-accepting-another-property"
      (flet ((check-case (current-generation step)
               (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state
                       nil nil))
               (pending (nshell.feature.assistant::%make-assistant-pending-cell
                         current-generation
                         (cl-concurrent-kit:make-channel :buffer-size 8)
                         (cl-concurrent-kit:make-promise)))
               (stopped nil))
          (setf (nshell.feature.assistant::assistant-sidecar-state-pending state)
                pending)
          (unwind-protect
               (with-temporary-function
                   ('nshell.feature.assistant::%assistant-sidecar-stop-state
                    (lambda (current &rest options)
                      (declare (ignore options))
                      (setf stopped t)
                      (nshell.feature.assistant::%assistant-sidecar-clear-pending
                       current pending)))
                 (multiple-value-bind (event present-p)
                     (nshell.feature.assistant::%assistant-sidecar-poll
                      state (+ current-generation step))
                   (and (null event)
                        (null present-p)
                        (eq stopped (plusp step))
                        (if (plusp step)
                            (null (nshell.feature.assistant::%assistant-sidecar-current-pending
                                   state))
                            (eq pending
                                (nshell.feature.assistant::%assistant-sidecar-current-pending
                                 state))))))
            (nshell.feature.assistant::%assistant-sidecar-close-channel
             (nshell.feature.assistant::assistant-pending-cell-events pending))))))
        (expect t :to-be (check-case 1 1))
        (check-property (:trials 50)
            ((current-generation (gen-in-range 0 40))
             (step (gen-in-range -1 1)))
          (check-case current-generation step)))))
  ;; Property: for generated retired and current generations, where the current
  ;; generation is newer, polling the retired generation delivers its terminal
  ;; event and leaves the current pending cell installed.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "does-not-cancel-a-new-request-while-polling-a-retired-request"
      (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
             (current (nshell.feature.assistant::%make-assistant-pending-cell
                       2 (cl-concurrent-kit:make-channel :buffer-size 8)
                       (cl-concurrent-kit:make-promise)))
             (retired (nshell.feature.assistant::%make-assistant-pending-cell
                       1 (cl-concurrent-kit:make-channel :buffer-size 8)
                       (cl-concurrent-kit:make-promise))))
        (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) current
              (nshell.feature.assistant::assistant-sidecar-state-retired-pending state)
                (list retired))
        (cl-concurrent-kit:send
         (nshell.feature.assistant::assistant-pending-cell-events retired)
         (nshell.feature.assistant:make-assistant-model-error-event 1 "cancelled"))
        (multiple-value-bind (event present-p)
            (nshell.feature.assistant::%assistant-sidecar-poll state 1)
          (expect t :to-be present-p)
          (expect :stream-error :to-be
                  (nshell.feature.assistant:assistant-model-event-kind event)))
        (expect current :to-be
                (nshell.feature.assistant::%assistant-sidecar-current-pending state))))
    (it "does-not-cancel-a-new-request-while-polling-a-retired-request-property"
      (flet ((check-case (retired-generation offset)
               (let* ((current-generation (+ retired-generation offset))
               (state (nshell.feature.assistant::%make-assistant-sidecar-state
                       nil nil))
               (current (nshell.feature.assistant::%make-assistant-pending-cell
                         current-generation
                         (cl-concurrent-kit:make-channel :buffer-size 8)
                         (cl-concurrent-kit:make-promise)))
               (retired (nshell.feature.assistant::%make-assistant-pending-cell
                         retired-generation
                         (cl-concurrent-kit:make-channel :buffer-size 8)
                         (cl-concurrent-kit:make-promise))))
          (setf (nshell.feature.assistant::assistant-sidecar-state-pending state)
                current
                (nshell.feature.assistant::assistant-sidecar-state-retired-pending
                 state)
                (list retired))
          (cl-concurrent-kit:send
           (nshell.feature.assistant::assistant-pending-cell-events retired)
           (nshell.feature.assistant:make-assistant-model-error-event
            retired-generation "cancelled"))
          (unwind-protect
               (multiple-value-bind (event present-p)
                   (nshell.feature.assistant::%assistant-sidecar-poll
                    state retired-generation)
                 (and present-p
                      (eq :stream-error
                          (nshell.feature.assistant:assistant-model-event-kind
                           event))
                      (eql retired-generation
                           (nshell.feature.assistant:assistant-model-event-generation
                            event))
                      (eq current
                          (nshell.feature.assistant::%assistant-sidecar-current-pending
                           state))))
            (nshell.feature.assistant::%assistant-sidecar-close-channel
             (nshell.feature.assistant::assistant-pending-cell-events retired))
            (nshell.feature.assistant::%assistant-sidecar-close-channel
             (nshell.feature.assistant::assistant-pending-cell-events current))))))
        (expect t :to-be (check-case 1 1))
        (check-property (:trials 50)
            ((retired-generation (gen-in-range 0 40))
             (offset (gen-in-range 1 40)))
          (check-case retired-generation offset))))))

(defun %assistant-stop-sidecar (handle)
  (funcall (symbol-function 'nshell.infrastructure.acl:stop-sidecar) handle))

(defun %assistant-test-sidecar-script (&optional one-shot-p received-path unsafe-init)
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-sidecar-~D.sh"
                       (get-internal-real-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (%assistant-test-write-bootstrap-fixture stream unsafe-init)
      (when received-path
        (write-line
         (format nil "  printf '%s\\n' \"$line\" >> '~a'"
                 (namestring received-path))
         stream))
      (dolist (line
                '("  printf '%s\\n' '{\"type\":\"assistant\",\"message\":{\"content\":[{\"type\":\"text\",\"text\":\"ok\"}]}}'"
                  "  printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"success\",\"structured_output\":{\"command\":\"pwd\",\"reason\":\"fixture\",\"risk\":\"low\"}}'"))
        (write-line line stream))
      (when one-shot-p
        (write-line "  exit 0" stream))
      (write-line "done" stream))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-write-bootstrap-fixture (stream &optional unsafe-init)
  (dolist (line
            '("#!/bin/sh"
              "if [ \"$1\" = \"--version\" ]; then"
              "  printf '%s\\n' 'test-version'"
              "  exit 0"
              "fi"
              "request_count=0"
              "while IFS= read -r line"
              "do"
              "  case \"$line\" in"
              "    *'\"request_id\":\"nshell-bootstrap-interrupt\"'*)"
              "      printf '%s\\n' '{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"nshell-bootstrap-interrupt\",\"response\":{\"still_queued\":[]}}}'"
              "      printf '%s\\n' '{\"type\":\"user\",\"message\":{\"role\":\"user\",\"content\":[]}}'"
              "      printf '%s\\n' '{\"type\":\"result\",\"subtype\":\"error_during_execution\",\"is_error\":true}'"
              "      continue ;;"
              "    *'\"content\":\"\"'*)"))
    (write-line line stream))
  (when unsafe-init
    (write-line (format nil "      printf '%s\\n' '~a'" unsafe-init) stream))
  (dolist (line
            '("      printf '%s\\n' '{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"StructuredOutput\"],\"mcp_servers\":[]}'"
              "      continue ;;"
              "  esac"))
    (write-line line stream)))

(defun %assistant-test-rate-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-rate-~D.sh" (get-internal-real-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (%assistant-test-write-bootstrap-fixture stream)
      (dolist (line
                '("  request_count=$((request_count + 1))"
                  "  printf '%s\\n' '{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"allowed\"}}'"
                  "  printf '%s\\n' \"{\\\"type\\\":\\\"result\\\",\\\"subtype\\\":\\\"success\\\",\\\"structured_output\\\":{\\\"command\\\":\\\"pwd\\\",\\\"reason\\\":\\\"request-$request_count\\\",\\\"risk\\\":\\\"low\\\"}}\""
                  "done"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-rejecting-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-rejecting-sidecar-~D.sh"
                       (get-universal-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (dolist (line
                '("#!/bin/sh"
                  "if [ \"$1\" = \"--version\" ]; then"
                  "  printf '%s\\n' 'test-version'"
                  "  exit 0"
                  "fi"
                  "printf '%s\\n' '{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"Bash\"],\"mcp_servers\":[]}'"
                  "while :"
                  "do"
                  "  sleep 1"
                  "done"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-pending-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-pending-sidecar-~D.sh"
                       (get-universal-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (%assistant-test-write-bootstrap-fixture stream)
      (dolist (line
                '("  while :; do sleep 1; done"
                  "done"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-hanging-version-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-hanging-version-~D.sh"
                       (get-universal-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (dolist (line '("#!/bin/sh"
                      "while :; do sleep 1; done"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-term-ignoring-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-term-ignoring-~D.sh"
                       (get-universal-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (dolist (line '("#!/bin/sh"
                      "trap '' TERM"
                      "while :; do sleep 1; done"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-failing-version-sidecar-script ()
  (let ((path (merge-pathnames
               (format nil "nshell-assistant-failing-version-~D.sh"
                       (get-universal-time))
               (uiop:temporary-directory))))
    (with-open-file (stream path :direction :output :if-exists :supersede)
      (dolist (line '("#!/bin/sh"
                      "printf '%s\\n' 'version probe stdout'"
                      "printf '%s\\n' 'version probe stderr' >&2"
                      "exit 17"))
        (write-line line stream)))
    (sb-posix:chmod (namestring path) #o700)
    path))

(defun %assistant-test-live-thread-named-p (name)
  (some (lambda (thread)
          (and (equal name (sb-thread:thread-name thread))
               (sb-thread:thread-alive-p thread)))
        (sb-thread:list-all-threads)))

(defmacro %assistant-test-with-sidecar-cleanup (context &body body)
  `(let ((nshell.feature.assistant:*assistant-boundaries* ,context))
     (unwind-protect
          (progn ,@body)
       (ignore-errors
         (nshell.feature.assistant:assistant-model-stop))
       (let ((deadline (+ (get-internal-real-time)
                          (round (* 2 internal-time-units-per-second)))))
         (dolist (name '("nshell assistant sidecar startup"
                         "nshell assistant sidecar reader"
                         "nshell assistant sidecar writer"
                         "nshell assistant sidecar error reader"))
           (loop while (and (%assistant-test-live-thread-named-p name)
                            (< (get-internal-real-time) deadline))
                 do (sleep 0.01)))))))

(defun %assistant-test-await-state (state &optional (timeout-seconds 12))
  (let ((deadline (+ (get-internal-real-time)
                     (round (* timeout-seconds internal-time-units-per-second))))
        (status nil))
    (loop while (< (get-internal-real-time) deadline)
          do (setf status (nshell.feature.assistant:assistant-model-status))
             (when (eq state (getf status :state))
               (return status))
             (sleep 0.05))
    status))

(defun %assistant-test-terminal-event-description (event)
  (let* ((kind (nshell.feature.assistant:assistant-model-event-kind event))
         (payload (nshell.feature.assistant:assistant-model-event-payload event))
         (message (or (cdr (assoc "message" payload :test #'string=))
                      (cdr (assoc "reason" payload :test #'string=)))))
    (format nil "kind=~S message=~S payload=~S" kind message payload)))

(defun %assistant-test-init-sequence (unsafe-init)
  (let* ((script (%assistant-test-sidecar-script nil nil unsafe-init))
         (state (nshell.feature.assistant::%make-assistant-sidecar-state
                 (namestring script) nil))
         (events (cl-concurrent-kit:make-channel :buffer-size 128))
         (completion (cl-concurrent-kit:make-promise))
         (pending (nshell.feature.assistant::%make-assistant-pending-cell
                   0 events completion))
         (write-item (symbol-function
                      'nshell.feature.assistant::%assistant-sidecar-write-item))
         (install-threads (symbol-function
                           'nshell.feature.assistant::%assistant-sidecar-install-threads))
         (forwarded nil)
         (threads nil))
    (unwind-protect
         (progn
           (setf (nshell.feature.assistant::assistant-sidecar-state-starting-p state) t
                 (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) 1
                 (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
           (expect t :to-be
                   (nshell.feature.assistant::%assistant-sidecar-request
                    state 41
                    (nshell.feature.assistant:make-assistant-user-payload "init-sequence")))
           ;; Run the gate synchronously, but keep the real process and IO threads.
           (with-temporary-function
               ('nshell.feature.assistant::%assistant-sidecar-write-item
                (lambda (current item)
                  (let* ((line (nshell.feature.assistant::assistant-write-item-line item))
                         (object (json-kit:parse line :object-type :alist))
                         (message (cdr (assoc "message" object :test #'string=)))
                         (content (cdr (assoc "content" message :test #'string=))))
                    (when (and (stringp content) (plusp (length content)))
                      (push line forwarded)))
                  (funcall write-item current item)))
             (with-temporary-function
                 ('nshell.feature.assistant::%assistant-sidecar-install-threads
                  (lambda (current generation handle version channel)
                    (prog1 (funcall install-threads current generation handle version channel)
                      (setf threads
                            (list (nshell.feature.assistant::assistant-sidecar-state-reader-thread current)
                                  (nshell.feature.assistant::assistant-sidecar-state-writer-thread current)
                                  (nshell.feature.assistant::assistant-sidecar-state-error-thread current))))))
               (nshell.feature.assistant::%assistant-sidecar-start-worker
                state pending 1)))
           (if unsafe-init
               (progn
                 (expect :mcp-isolation-failed :to-be
                         (nshell.feature.assistant::assistant-sidecar-state-disabled-reason state))
                 (expect nil :to-be forwarded)
                 (expect nil :to-be
                         (nshell.feature.assistant::assistant-sidecar-state-init-p state)))
               (progn
                 (expect nil :to-be
                         (nshell.feature.assistant::assistant-sidecar-state-disabled-reason state))
                 (expect t :to-be
                         (nshell.feature.assistant::assistant-sidecar-state-init-p state))
                 (expect 1 :to-be (length forwarded))
                 (expect "init-sequence" :to-equal
                         (cdr (assoc "content"
                                     (cdr (assoc "message"
                                                 (json-kit:parse (first forwarded) :object-type :alist)
                                                 :test #'string=))
                                     :test #'string=)))))
           (let ((terminal nil))
             (loop repeat 8
                   until terminal
                   do (multiple-value-bind (event present-p)
                          (cl-concurrent-kit:recv
                           events :timeout (cl-date-kit:duration-of-seconds 2))
                        (expect t :to-be present-p)
                        (expect 41 :to-be
                                (nshell.feature.assistant:assistant-model-event-generation event))
                        (when (member
                               (nshell.feature.assistant:assistant-model-event-kind event)
                               '(:result :stream-error :stream-ended))
                          (setf terminal event))))
             (expect (if unsafe-init :stream-error :result) :to-be
                     (nshell.feature.assistant:assistant-model-event-kind terminal))
             (when unsafe-init
               (expect "assistant sidecar init handshake failed" :to-equal
                       (cdr (assoc "message"
                                   (nshell.feature.assistant:assistant-model-event-payload terminal)
                                   :test #'string=)))))
           (expect t :to-be
                   (cl-concurrent-kit:await
                    completion :timeout (cl-date-kit:duration-of-seconds 2)))
           (expect t :to-be (cl-concurrent-kit:promise-settled-p completion))
           (expect nil :to-be
                   (nshell.feature.assistant::assistant-sidecar-state-starting-p state))
           (unless unsafe-init
             (nshell.feature.assistant::%assistant-sidecar-stop-state state))
           (dolist (accessor
                     '(nshell.feature.assistant::assistant-sidecar-state-handle
                       nshell.feature.assistant::assistant-sidecar-state-reader-thread
                       nshell.feature.assistant::assistant-sidecar-state-writer-thread
                       nshell.feature.assistant::assistant-sidecar-state-error-thread
                       nshell.feature.assistant::assistant-sidecar-state-start-thread
                       nshell.feature.assistant::assistant-sidecar-state-write-channel))
             (expect nil :to-be (funcall accessor state)))
           (dolist (thread threads)
             (when thread
               (expect nil :to-be (sb-thread:thread-alive-p thread)))))
      (nshell.feature.assistant::%assistant-sidecar-stop-state state)
      (nshell.feature.assistant::%assistant-sidecar-close-channel events)
      (when (probe-file script)
        (delete-file script)))))

(defun %assistant-test-async-init-sequence (unsafe-init)
  (with-temporary-output-file (received-path :prefix "nshell-assistant-init-received-")
    (with-open-file (stream received-path :direction :output :if-exists :supersede)
      (declare (ignore stream)))
    (let* ((script (%assistant-test-sidecar-script t received-path unsafe-init))
           (state (nshell.feature.assistant::%make-assistant-sidecar-state
                   (namestring script) nil))
           (installed (cl-concurrent-kit:make-channel :buffer-size 1))
           (release (cl-concurrent-kit:make-channel :buffer-size 1))
           (install-threads (symbol-function
                             'nshell.feature.assistant::%assistant-sidecar-install-threads))
           (pending nil)
           (handle nil)
           (write-channel nil)
           (threads nil))
      (unwind-protect
           (with-temporary-function
               ('nshell.feature.assistant::%assistant-sidecar-install-threads
                (lambda (current generation current-handle version channel)
                  (let ((ok (funcall install-threads current generation
                                     current-handle version channel)))
                    (when ok
                      (setf handle current-handle
                            write-channel channel
                            threads
                            (list (nshell.feature.assistant::assistant-sidecar-state-reader-thread current)
                                  (nshell.feature.assistant::assistant-sidecar-state-writer-thread current)
                                  (nshell.feature.assistant::assistant-sidecar-state-error-thread current)))
                      ;; Hold the real startup gate until the real request is queued.
                      (cl-concurrent-kit:send installed t)
                      (cl-concurrent-kit:recv
                       release :timeout (cl-date-kit:duration-of-seconds 2)))
                    ok)))
             (unwind-protect
                  (progn
                    (expect t :to-be (nshell.feature.assistant::%assistant-sidecar-start state))
                    (multiple-value-bind (value present-p)
                        (cl-concurrent-kit:recv
                         installed :timeout (cl-date-kit:duration-of-seconds 2))
                      (expect t :to-be present-p)
                      (expect t :to-be value))
                    (push (nshell.feature.assistant::assistant-sidecar-state-start-thread state)
                          threads)
                    (setf pending (nshell.feature.assistant::%assistant-sidecar-current-pending state))
                    (expect t :to-be
                            (nshell.feature.assistant::%assistant-sidecar-request
                             state 41
                             (nshell.feature.assistant:make-assistant-user-payload
                              "async-init-sequence"
                              :context (nshell.feature.assistant:make-assistant-context
                                        :command "pwd" :exit 0 :cwd "/fixture"
                                        :environment-names '("PATH")))))
                    (expect 41 :to-be
                            (nshell.feature.assistant::assistant-pending-cell-generation pending))
                    (multiple-value-bind (event present-p)
                        (nshell.feature.assistant::%assistant-sidecar-poll state 41)
                      (expect nil :to-be event)
                      (expect nil :to-be present-p))
                    (cl-concurrent-kit:send release t)
                    (expect t :to-be
                            (cl-concurrent-kit:await
                             (nshell.feature.assistant::assistant-pending-cell-completion pending)
                             :timeout (cl-date-kit:duration-of-seconds 2)))
                    (dolist (thread threads)
                      (expect t :to-be (not (null thread)))
                      (multiple-value-bind (value problem)
                          (sb-thread:join-thread thread :timeout 2 :default nil)
                        (declare (ignore value))
                        (expect nil :to-be (eq :timeout problem)))
                      (expect nil :to-be (sb-thread:thread-alive-p thread)))
                    (let ((received (uiop:read-file-lines received-path)))
                      (expect (if unsafe-init 0 1) :to-be (length received))
                      (unless unsafe-init
                        (let* ((object (json-kit:parse (first received)
                                                     :object-type :alist :array-type :list))
                               (message (cdr (assoc "message" object :test #'string=)))
                               (context (cdr (assoc "context" object :test #'string=))))
                          (expect "user" :to-equal
                                  (cdr (assoc "role" message :test #'string=)))
                          (expect "async-init-sequence" :to-equal
                                  (cdr (assoc "content" message :test #'string=)))
                          (expect "/fixture" :to-equal
                                  (cdr (assoc "cwd" context :test #'string=)))
                          (expect '("PATH") :to-equal
                                  (cdr (assoc "environment-names" context :test #'string=))))))
                    (let ((terminal nil))
                      (loop repeat 8
                            until terminal
                            do (multiple-value-bind (event present-p)
                                   (nshell.feature.assistant::%assistant-sidecar-poll state 41)
                                 (expect t :to-be present-p)
                                 (when (member (nshell.feature.assistant:assistant-model-event-kind event)
                                               '(:result :stream-error :stream-ended))
                                   (setf terminal event))))
                      (expect (if unsafe-init :stream-error :result) :to-be
                              (nshell.feature.assistant:assistant-model-event-kind terminal))
                      (expect 41 :to-be
                              (nshell.feature.assistant:assistant-model-event-generation terminal))
                      (when unsafe-init
                        (expect "assistant sidecar init handshake failed" :to-equal
                                (cdr (assoc "message"
                                            (nshell.feature.assistant:assistant-model-event-payload terminal)
                                            :test #'string=)))))
                    ;; All assertions precede the explicit stop in unwind cleanup.
                    (expect (if unsafe-init :mcp-isolation-failed nil) :to-be
                            (nshell.feature.assistant::assistant-sidecar-state-disabled-reason state))
                    (dolist (accessor
                              '(nshell.feature.assistant::assistant-sidecar-state-pending
                                nshell.feature.assistant::assistant-sidecar-state-retired-pending
                                nshell.feature.assistant::assistant-sidecar-state-handle
                                nshell.feature.assistant::assistant-sidecar-state-init-p
                                nshell.feature.assistant::assistant-sidecar-state-starting-p
                                nshell.feature.assistant::assistant-sidecar-state-start-thread
                                nshell.feature.assistant::assistant-sidecar-state-reader-thread
                                nshell.feature.assistant::assistant-sidecar-state-writer-thread
                                nshell.feature.assistant::assistant-sidecar-state-error-thread
                                nshell.feature.assistant::assistant-sidecar-state-write-channel))
                      (expect nil :to-be (funcall accessor state)))
                    (expect t :to-be
                            (cl-concurrent-kit:promise-settled-p
                             (nshell.feature.assistant::assistant-pending-cell-completion pending)))
                    (expect t :to-be
                            (cl-concurrent-kit:channel-closed-p
                             (nshell.feature.assistant::assistant-pending-cell-events pending)))
                    (expect t :to-be (cl-concurrent-kit:channel-closed-p write-channel))
                    (expect nil :to-be
                            (nshell.infrastructure.acl:process-alive-p
                             (nshell.infrastructure.acl:sidecar-handle-process handle))))
               (cl-concurrent-kit:try-send release t)
               (nshell.feature.assistant::%assistant-sidecar-stop-state state)))
        (nshell.feature.assistant::%assistant-sidecar-close-channel installed)
        (nshell.feature.assistant::%assistant-sidecar-close-channel release)
        (when pending
          (nshell.feature.assistant::%assistant-sidecar-close-channel
           (nshell.feature.assistant::assistant-pending-cell-events pending)))
        (when (probe-file script)
          (delete-file script))))))

(describe "assistant-model-init-sequence"
  ;; Retained: real sidecar process handshake; each of three unsafe init payloads (Bash tool, non-empty mcp_servers, missing keys) must set :mcp-isolation-failed, forward no request, emit the :stream-error "assistant sidecar init handshake failed" event, and leave no live sidecar threads. The process interaction requires this real fixture.
  (it "rejects-unsafe-init-before-a-later-safe-init"
    (dolist (unsafe-init
              '("{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"Bash\"],\"mcp_servers\":[]}"
                "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"StructuredOutput\"],\"mcp_servers\":[{\"name\":\"unexpected\"}]}"
                "{\"type\":\"system\",\"subtype\":\"init\"}"))
      (%assistant-test-init-sequence unsafe-init)))
  ;; Retained: real handshake with a safe init forwards exactly one queued payload, sets init-p, ends with :result for generation 41, and joins and clears every sidecar thread and channel. The process interaction requires this real fixture.
  (it "accepts-safe-init-and-forwards-the-queued-request"
    (%assistant-test-init-sequence nil))
  ;; Retained: real async handshake; an init payload missing only "tools" is rejected with :mcp-isolation-failed, the fixture receives no request, and the terminal event is :stream-error. The process interaction requires this real fixture.
  (it "rejects-init-missing-only-tools-before-a-later-safe-init"
    (%assistant-test-async-init-sequence
     "{\"type\":\"system\",\"subtype\":\"init\",\"mcp_servers\":[]}"))
  ;; Retained: real async handshake; an init payload missing only "mcp_servers" is rejected with :mcp-isolation-failed, the fixture receives no request, and the terminal event is :stream-error. The process interaction requires this real fixture.
  (it "rejects-init-missing-only-mcp-servers-before-a-later-safe-init"
    (%assistant-test-async-init-sequence
     "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"StructuredOutput\"]}"))
  ;; Retained: real async startup worker; each rejected init variant leaves no handle, pending cell, start/reader/writer/error thread or open channel, and the child process is not alive. The process interaction requires this real fixture.
  (it "cleans-up-rejected-async-startup-through-normal-terminal-poll"
    (dolist (unsafe-init
              '("{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"Bash\"],\"mcp_servers\":[]}"
                "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[\"StructuredOutput\"],\"mcp_servers\":[{\"name\":\"unexpected\"}]}"
                "{\"type\":\"system\",\"subtype\":\"init\"}"))
      (%assistant-test-async-init-sequence unsafe-init)))
  ;; Retained: real async startup; after a safe handshake exactly one queued request reaches the fixture with its payload and terminal :result generation 41, then every thread and channel is closed. The process interaction requires this real fixture.
  (it "receives-one-valid-request-and-cleans-up-through-normal-terminal-poll"
    (%assistant-test-async-init-sequence nil)))

(describe "assistant-model-boundary-contracts"
  ;; Retained: the recorded stream fixture fixes the exact event order and structured output.
  (it "replays-a-sanitized-stream-json-fixture-through-the-injected-boundary"
    (with-temporary-output-file (fixture-path :prefix "nshell-assistant-fixture-")
      (write-test-lines
       fixture-path
       '("{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[],\"mcp_servers\":[],\"model\":\"fixture\",\"claude_code_version\":\"fixture\"}"
         "{\"type\":\"assistant\",\"message\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"fixture response\"}]}}"
         "{\"type\":\"rate_limit_event\",\"rate_limit_info\":{\"status\":\"allowed\"}}"
         "{\"type\":\"result\",\"subtype\":\"success\",\"num_turns\":1,\"duration_ms\":5,\"duration_api_ms\":5,\"total_cost_usd\":0.0,\"usage\":{\"input_tokens\":4,\"output_tokens\":4},\"result\":\"{\\\"command\\\":\\\"pwd\\\",\\\"reason\\\":\\\"fixture\\\",\\\"risk\\\":\\\"low\\\"}\",\"structured_output\":{\"command\":\"pwd\",\"reason\":\"fixture\",\"risk\":\"low\"}}"))
      (multiple-value-bind (boundary error-message)
          (nshell.feature.assistant:make-assistant-fixture-boundary fixture-path)
        (expect nil :to-be error-message)
        (let ((nshell.feature.assistant:*assistant-boundaries*
                (nshell.feature.assistant:make-assistant-boundary-context boundary)))
          (expect :ok :to-be
                  (nshell.feature.assistant:assistant-boundary-status
                   (nshell.feature.assistant:assistant-model-start)))
          (let ((init-result (nshell.feature.assistant:assistant-model-poll 0)))
            (expect :event :to-be
                    (nshell.feature.assistant:assistant-boundary-status init-result))
            (let ((event (nshell.feature.assistant:assistant-boundary-value init-result)))
              (expect :system-init :to-be
                      (nshell.feature.assistant:assistant-model-event-kind event))
              (expect 0 :to-be
                      (nshell.feature.assistant:assistant-model-event-generation event))))
          (expect :ok :to-be
                  (nshell.feature.assistant:assistant-boundary-status
                   (nshell.feature.assistant:assistant-model-request
                    1 '(("message" . "hello")))))
          (let ((kinds nil)
                (result nil))
            (loop for polled = (nshell.feature.assistant:assistant-model-poll 1)
                  while (eq :event
                            (nshell.feature.assistant:assistant-boundary-status polled))
                  do (let ((event (nshell.feature.assistant:assistant-boundary-value polled)))
                       (push (nshell.feature.assistant:assistant-model-event-kind event)
                             kinds)
                       (when (eq :result
                                 (nshell.feature.assistant:assistant-model-event-kind event))
                         (setf result event))))
            (expect '(:result :rate-limit-event :assistant) :to-equal kinds)
            (expect 1 :to-be
                    (nshell.feature.assistant:assistant-model-event-generation result))
            (expect "pwd" :to-equal
                    (cdr (assoc "command"
                                (cdr (assoc "structured_output"
                                            (nshell.feature.assistant:assistant-model-event-payload result)
                                            :test #'string=))
                                :test #'string=))))))))

  ;; Fixed and generated partial responses share the stream-ended predicate.
  (it "marks-a-fixture-without-a-result-as-stream-ended"
    (flet ((ended-p (text)
             (with-temporary-output-file (fixture-path :prefix "nshell-assistant-fixture-")
               (write-test-lines
                fixture-path
                (list "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[],\"mcp_servers\":[],\"model\":\"fixture\",\"claude_code_version\":\"fixture\"}"
                      (format nil "{\"type\":\"assistant\",\"message\":{\"type\":\"message\",\"role\":\"assistant\",\"content\":[{\"type\":\"text\",\"text\":\"~a\"}]}}" text)))
               (multiple-value-bind (boundary error-message)
                   (nshell.feature.assistant:make-assistant-fixture-boundary fixture-path)
                 (and (null error-message)
                      (let ((nshell.feature.assistant:*assistant-boundaries*
                              (nshell.feature.assistant:make-assistant-boundary-context boundary)))
                        (nshell.feature.assistant:assistant-model-start)
                        (nshell.feature.assistant:assistant-model-poll 0)
                        (nshell.feature.assistant:assistant-model-request 7 nil)
                        (let ((kinds nil))
                          (loop for polled = (nshell.feature.assistant:assistant-model-poll 7)
                                while (eq :event (nshell.feature.assistant:assistant-boundary-status polled))
                                do (push (nshell.feature.assistant:assistant-model-event-kind
                                          (nshell.feature.assistant:assistant-boundary-value polled))
                                         kinds))
                          (eq :stream-ended (first kinds)))))))))
      (expect t :to-be (ended-p "partial fixture response"))
      (check-property (:trials 50)
        ((text (gen-shell-variable-name)))
        (ended-p text)))))

  ;; Fixed and generated unknown fixture events share the stream-error predicate.
  (it "terminates-an-unknown-fixture-event"
    (flet ((stream-error-p (kind)
             (with-temporary-output-file (fixture-path :prefix "nshell-assistant-unknown-")
               (write-test-lines
                fixture-path
                (list "{\"type\":\"system\",\"subtype\":\"init\",\"tools\":[],\"mcp_servers\":[]}"
                      (format nil "{\"type\":\"~a\"}" kind)))
               (multiple-value-bind (boundary error-message)
                   (nshell.feature.assistant:make-assistant-fixture-boundary fixture-path)
                 (and (null error-message)
                      (let ((nshell.feature.assistant:*assistant-boundaries*
                              (nshell.feature.assistant:make-assistant-boundary-context boundary)))
                        (nshell.feature.assistant:assistant-model-start)
                        (nshell.feature.assistant:assistant-model-poll 0)
                        (nshell.feature.assistant:assistant-model-request 1 nil)
                        (let ((result (nshell.feature.assistant:assistant-model-poll 1)))
                          (and (eq :event (nshell.feature.assistant:assistant-boundary-status result))
                               (eq :stream-error
                                   (nshell.feature.assistant:assistant-model-event-kind
                                    (nshell.feature.assistant:assistant-boundary-value result)))))))))))
      (expect t :to-be (stream-error-p "future_event"))
      (check-property (:trials 50)
        ((word (gen-shell-variable-name)))
        (stream-error-p (format nil "future_~a" word)))))

  ;; The six fixed init payloads and generated violations share the same verdict predicate.
  ;; Property: over generated tool-name lists and mcp-server lists, the init
  ;; payload is safe exactly when type/subtype are system/init, both keys are
  ;; present, every tool is "StructuredOutput", and mcp_servers is empty.
  (it "accepts-only-structured-output-tools-and-empty-mcp-servers"
    (flet ((safe-p (payload expected)
             (eq expected (nshell.feature.assistant:assistant-system-init-safe-p payload))))
      (dolist (case
                (quote ((t (("type" . "system") ("subtype" . "init") ("tools") ("mcp_servers")))
                        (t (("type" . "system") ("subtype" . "init") ("tools" "StructuredOutput") ("mcp_servers")))
                        (nil (("type" . "system") ("subtype" . "init") ("tools" "StructuredOutput" "Bash") ("mcp_servers")))
                        (nil (("type" . "system") ("subtype" . "init") ("tools" "Bash") ("mcp_servers")))
                        (nil (("type" . "system") ("subtype" . "init") ("tools" "StructuredOutput") ("mcp_servers" "git")))
                        (nil (("type" . "system") ("subtype" . "init"))))))
        (expect t :to-be (safe-p (second case) (first case))))
      (check-property (:trials 100)
          ((kind (gen-in-range 0 6))
           (tool-count (gen-in-range 0 2))
           (name (gen-shell-word :min-length 1 :max-length 8)))
        (let* ((payload (append
                         (list (cons "type" (if (= kind 1) "other" "system"))
                               (cons "subtype" (if (= kind 2) "other" "init")))
                         (unless (= kind 3)
                           (list (cons "tools"
                                       (append (make-list tool-count :initial-element "StructuredOutput")
                                               (when (= kind 5) (list (concatenate (quote string) "Bash-" name)))))))
                         (unless (= kind 4)
                           (list (cons "mcp_servers" (when (= kind 6) (list name))))))))
          (safe-p payload (zerop kind))))))

  ;; Fixed NIL returns and generated presence flags share the same status predicate.
  ;; Property: for generated start/request presence flags, a non-NIL result
  ;; reports :ok and a NIL result reports :unavailable.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "reports-a-failure-status-when-start-or-request-returns-nil"
      (let ((boundary (nshell.feature.assistant:make-assistant-model-boundary
                       :start-fn (lambda () nil)
                       :request-fn (lambda (generation payload) nil)
                       :poll-fn (lambda (generation) (values nil nil))
                       :stop-fn (lambda () t))))
        (expect :unavailable :to-be
                (nshell.feature.assistant:assistant-boundary-status
                 (nshell.feature.assistant:assistant-boundary-start boundary)))
        (expect :unavailable :to-be
                (nshell.feature.assistant:assistant-boundary-status
                 (nshell.feature.assistant:assistant-boundary-request boundary 1 nil)))))
    (it "reports-a-failure-status-when-start-or-request-returns-nil-property"
      (flet ((boundary-p (start-present-p request-present-p)
               (let ((boundary (nshell.feature.assistant:make-assistant-model-boundary
                                :start-fn (lambda () (and (plusp start-present-p) "started"))
                                :request-fn (lambda (generation payload)
                                              (declare (ignore generation payload))
                                              (and (plusp request-present-p) "queued"))
                                :poll-fn (lambda (generation)
                                           (declare (ignore generation))
                                           (values nil nil))
                                :stop-fn (lambda () t))))
                 (and (eq (if (plusp start-present-p) :ok :unavailable)
                          (nshell.feature.assistant:assistant-boundary-status
                           (nshell.feature.assistant:assistant-boundary-start boundary)))
                      (eq (if (plusp request-present-p) :ok :unavailable)
                          (nshell.feature.assistant:assistant-boundary-status
                           (nshell.feature.assistant:assistant-boundary-request boundary 1 nil)))))))
        (expect t :to-be (boundary-p 0 0))
        (check-property (:trials 100)
            ((start-present-p (gen-in-range 0 1))
             (request-present-p (gen-in-range 0 1)))
          (boundary-p start-present-p request-present-p)))))

  ;; Retained: exact isolation flags, defaults and model option are the sidecar command contract.
  (it "builds-a-sidecar-command-with-strict-mcp-isolation"
    (let ((arguments (nshell.feature.assistant:assistant-sidecar-command-arguments)))
      (expect (member "--strict-mcp-config" arguments :test #'string=)
              :to-be-truthy)
      (expect (not (null (member "--append-system-prompt" arguments
                                 :test #'string=)))
              :to-be t)
      (expect (not (null (member "--json-schema" arguments :test #'string=)))
              :to-be t)
      (expect nil :to-be (member "--safe-mode" arguments :test #'string=))
      (let ((effort (member "--effort" arguments :test #'string=)))
        (expect t :to-be (not (null effort)))
        (expect "low" :to-equal (second effort)))
      (expect nil :to-be (member "--model" arguments :test #'string=)))
    (let ((arguments (nshell.feature.assistant:assistant-sidecar-command-arguments
                      '(:model "sonnet"))))
      (expect "sonnet" :to-equal
              (second (member "--model" arguments :test #'string=)))
      (expect "low" :to-equal
              (second (member "--effort" arguments :test #'string=)))))

  ;; Fixed and generated reader identities share the same complete return-value predicate.
  ;; Property: for generated handle/generation match flags, reader-pending
  ;; returns the pending cell, its generation and the current-p flag exactly
  ;; when both the handle and the generation identify the reader interval.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "captures-pending-generation-with-reader-pending-state"
      (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state
                     nil nil))
             (handle (gensym "HANDLE-"))
             (pending (nshell.feature.assistant::%make-assistant-pending-cell
                       17 nil nil)))
        (setf (nshell.feature.assistant::assistant-sidecar-state-handle state)
              handle
              (nshell.feature.assistant::assistant-sidecar-state-pending state)
              pending)
        (multiple-value-bind (actual actual-generation)
            (nshell.feature.assistant::%assistant-sidecar-reader-pending
             state handle 0)
          (expect t :to-be (eq pending actual))
          (expect 17 :to-be actual-generation))))
    (it "captures-pending-generation-with-reader-pending-state-property"
      (flet ((reader-p (startup-generation pending-generation handle-match-p generation-match-p)
               (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                      (handle (gensym "HANDLE-"))
                      (other-handle (gensym "OTHER-"))
                      (pending (nshell.feature.assistant::%make-assistant-pending-cell
                                pending-generation nil nil))
                      (expected (and (plusp handle-match-p) (plusp generation-match-p))))
                 (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                       (nshell.feature.assistant::assistant-sidecar-state-startup-generation state)
                       startup-generation
                       (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
                 (multiple-value-bind (actual actual-generation current-p)
                     (nshell.feature.assistant::%assistant-sidecar-reader-pending
                      state
                      (if (plusp handle-match-p) handle other-handle)
                      (if (plusp generation-match-p) startup-generation (1+ startup-generation)))
                   (if expected
                       (and (eq actual pending) (eql actual-generation pending-generation)
                            (eq current-p t))
                       (and (null actual) (null actual-generation) (null current-p)))))))
        (expect t :to-be (reader-p 0 17 1 1))
        (check-property (:trials 50)
            ((generation (gen-in-range 0 100))
             (handle-match-p (gen-in-range 0 1))
             (generation-match-p (gen-in-range 0 1)))
          (reader-p generation generation handle-match-p generation-match-p)))))

  ;; Fixed and generated request generations share the post-poll EOF predicate.
  (it "handles-reader-eof-after-poll-clears-pending"
    (flet ((cleans-p (generation)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil (make-string-input-stream "") nil :stopped))
                    (pending (nshell.feature.assistant::%make-assistant-pending-cell
                              generation (cl-concurrent-kit:make-channel :buffer-size 2)
                              (cl-concurrent-kit:make-promise))))
               (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                     (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                     (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
               (nshell.feature.assistant::%assistant-sidecar-publish
                pending (nshell.feature.assistant::make-assistant-model-event generation :result nil))
               (multiple-value-bind (event present-p)
                   (nshell.feature.assistant::%assistant-sidecar-poll state generation)
                 (and present-p
                      (eq :result (nshell.feature.assistant:assistant-model-event-kind event))
                      (null (nshell.feature.assistant::assistant-sidecar-state-pending state))
                      (progn
                        (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle 0)
                        (and (nshell.feature.assistant::assistant-sidecar-state-dead-p state)
                             (eq :reader-eof
                                 (nshell.feature.assistant::assistant-sidecar-state-dead-reason state))
                             (null (nshell.feature.assistant::assistant-sidecar-state-handle state)))))))))
      (expect t :to-be (cleans-p 17))
      (check-property (:trials 50)
        ((generation (gen-in-range 1 100)))
        (cleans-p generation))))

  ;; Fixed and generated idle event counts share the EOF cleanup predicate.
  (it "keeps-idle-reader-through-values-until-eof"
    (flet ((consumes-p (count)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (stream (make-string-input-stream
                             (with-output-to-string (out)
                               (loop repeat count do (format out "{\"type\":\"system\"}~%")))))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil stream nil :stopped)))
               (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle)
               (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle 0)
               (and (eq :eof (read-char stream nil :eof))
                    (nshell.feature.assistant::assistant-sidecar-state-dead-p state)
                    (null (nshell.feature.assistant::assistant-sidecar-state-handle state))))))
      (expect t :to-be (consumes-p 2))
      (check-property (:trials 50)
        ((count (gen-in-range 0 10)))
        (consumes-p count))))

  ;; Fixed and generated generations share the stale-reader preservation predicate.
  (it "ignores-reader-eof-from-stale-handle-or-generation"
    (flet ((preserves-p (stale-part base)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil (make-string-input-stream "") nil :stopped))
                    (active (if (eq stale-part :handle) (gensym "ACTIVE-") handle))
                    (generation (if (eq stale-part :generation) (1+ base) base))
                    (pending (nshell.feature.assistant::%make-assistant-pending-cell 17 nil nil)))
               (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) active
                     (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) generation
                     (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
               (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle base)
               (and (eq active (nshell.feature.assistant::assistant-sidecar-state-handle state))
                    (eql generation (nshell.feature.assistant::assistant-sidecar-state-startup-generation state))
                    (eq pending (nshell.feature.assistant::assistant-sidecar-state-pending state))
                    (null (nshell.feature.assistant::assistant-sidecar-state-dead-p state))))))
      (dolist (part '(:handle :generation))
        (expect (list part t) :to-equal (list part (preserves-p part 0))))
      (check-property (:trials 50)
        ((base (gen-in-range 0 100)))
        (and (preserves-p :handle base) (preserves-p :generation base)))))

  ;; Fixed and generated identities share the post-read preservation predicate.
  (it "rechecks-reader-identity-after-eof-read"
    (flet ((preserves-p (changed-part base)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil (make-string-input-stream "") nil :stopped))
                    (active (if (eq changed-part :handle)
                                (nshell.infrastructure.acl::%make-sidecar-handle
                                 nil nil nil (make-string-input-stream "") nil :stopped)
                                handle))
                    (generation (if (eq changed-part :generation) (1+ base) base))
                    (pending (nshell.feature.assistant::%make-assistant-pending-cell
                              17 (cl-concurrent-kit:make-channel :buffer-size 2)
                              (cl-concurrent-kit:make-promise))))
               (unwind-protect
                    (progn
                      (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                            (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) base
                            (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
                      (with-temporary-function
                          ('nshell.feature.assistant::%assistant-read-json-value
                           (lambda (stream)
                             (declare (ignore stream))
                             (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) active
                                   (nshell.feature.assistant::assistant-sidecar-state-startup-generation state)
                                   generation)
                             (values nil :eof nil)))
                        (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle base))
                      (and (eq active (nshell.feature.assistant::assistant-sidecar-state-handle state))
                           (eql generation (nshell.feature.assistant::assistant-sidecar-state-startup-generation state))
                           (eq pending (nshell.feature.assistant::assistant-sidecar-state-pending state))
                           (null (nshell.feature.assistant::assistant-sidecar-state-dead-p state))
                           (null (cl-concurrent-kit:promise-settled-p
                                  (nshell.feature.assistant::assistant-pending-cell-completion pending)))))
                 (cl-concurrent-kit:close-channel
                  (nshell.feature.assistant::assistant-pending-cell-events pending))))))
      (dolist (part '(:handle :generation))
        (expect (list part t) :to-equal (list part (preserves-p part 0))))
      (check-property (:trials 50)
        ((base (gen-in-range 0 100)))
        (and (preserves-p :handle base) (preserves-p :generation base)))))

  ;; Fixed and generated request generations share the acceptance-during-EOF predicate.
  (it "settles-request-accepted-while-reader-reads-eof"
    (flet ((settles-p (generation)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil (make-string-input-stream "") nil :stopped))
                    (writes (cl-concurrent-kit:make-channel :buffer-size 2))
                    (pending nil) (accepted-p nil) (same-handle-p t)
                    (queued-generation nil) (read-calls 0))
               (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                     (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                     (nshell.feature.assistant::assistant-sidecar-state-write-channel state) writes)
               (let ((initial-empty (null (nshell.feature.assistant::assistant-sidecar-state-pending state))))
                 (unwind-protect
                      (progn
                        (with-temporary-function
                            ('nshell.feature.assistant::%assistant-read-json-value
                             (lambda (stream)
                               (declare (ignore stream))
                               (incf read-calls)
                               (setf accepted-p
                                     (with-temporary-function
                                         ('nshell.infrastructure.acl:sidecar-alive-p
                                          (lambda (candidate)
                                            ;; ANDed across calls so an early mismatch stays false.
                                            (setf same-handle-p
                                                  (and same-handle-p (eq handle candidate)))
                                            t))
                                       (nshell.feature.assistant::%assistant-sidecar-request
                                        state generation '(("type" . "user") ("message" . "pwd"))))
                                     pending (nshell.feature.assistant::assistant-sidecar-state-pending state))
                               (multiple-value-bind (item present-p)
                                   (cl-concurrent-kit:try-recv writes)
                                 (when present-p
                                   (setf queued-generation
                                         (nshell.feature.assistant::assistant-write-item-generation item))))
                               (values nil :eof nil)))
                          (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle 0))
                        (let ((settled (and pending
                                            (cl-concurrent-kit:promise-settled-p
                                             (nshell.feature.assistant::assistant-pending-cell-completion pending)))))
                          (multiple-value-bind (event present-p)
                              (nshell.feature.assistant::%assistant-sidecar-poll state generation)
                            (and initial-empty same-handle-p (= 1 read-calls) accepted-p
                                 (eql generation queued-generation) settled present-p
                                 (eq :stream-error (nshell.feature.assistant::assistant-model-event-kind event))
                                 (eql generation (nshell.feature.assistant::assistant-model-event-generation event))
                                 (nshell.feature.assistant::assistant-sidecar-state-dead-p state)
                                 (null (nshell.feature.assistant::assistant-sidecar-state-handle state))))))
                   (cl-concurrent-kit:close-channel writes)
                   (when pending
                     (cl-concurrent-kit:close-channel
                      (nshell.feature.assistant::assistant-pending-cell-events pending))))))))
      (expect t :to-be (settles-p 17))
      (check-property (:trials 50)
        ((generation (gen-in-range 1 100)))
        (settles-p generation))))

  ;; Fixed and generated generations share the replacement identity and channel predicate.
  (it "preserves-new-reader-identity-during-eof-cleanup"
    (flet ((preserves-p (changed-part base)
             (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                    (handle (nshell.infrastructure.acl::%make-sidecar-handle
                             nil nil nil (make-string-input-stream "") nil :stopped))
                    (active (if (eq changed-part :handle)
                                (nshell.infrastructure.acl::%make-sidecar-handle
                                 nil nil nil (make-string-input-stream "") nil :stopped)
                                handle))
                    (generation (+ base (if (eq changed-part :generation) 2 1)))
                    (writes (cl-concurrent-kit:make-channel :buffer-size 2))
                    (thread sb-thread:*current-thread*)
                    (stopped-p nil)
                    (pending (nshell.feature.assistant::%make-assistant-pending-cell
                              17 (cl-concurrent-kit:make-channel :buffer-size 2)
                              (cl-concurrent-kit:make-promise))))
               (unwind-protect
                    (progn
                      (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                            (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) base
                            (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
                      (with-temporary-function
                          ('nshell.infrastructure.acl:stop-sidecar
                           (lambda (stopped)
                             (setf stopped-p (eq handle stopped)
                                   (nshell.feature.assistant::assistant-sidecar-state-handle state) active
                                   (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) generation
                                   (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                                   (nshell.feature.assistant::assistant-sidecar-state-dead-p state) nil
                                   (nshell.feature.assistant::assistant-sidecar-state-write-channel state) writes
                                   (nshell.feature.assistant::assistant-sidecar-state-reader-thread state) thread
                                   (nshell.feature.assistant::assistant-sidecar-state-writer-thread state) thread
                                   (nshell.feature.assistant::assistant-sidecar-state-error-thread state) thread
                                   (nshell.feature.assistant::assistant-sidecar-state-start-thread state) thread)))
                        (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle base))
                      (and stopped-p
                           (eq active (nshell.feature.assistant::assistant-sidecar-state-handle state))
                           (eql generation (nshell.feature.assistant::assistant-sidecar-state-startup-generation state))
                           (nshell.feature.assistant::assistant-sidecar-state-init-p state)
                           (null (nshell.feature.assistant::assistant-sidecar-state-dead-p state))
                           (eq writes (nshell.feature.assistant::assistant-sidecar-state-write-channel state))
                           (eq thread (nshell.feature.assistant::assistant-sidecar-state-reader-thread state))
                           (eq thread (nshell.feature.assistant::assistant-sidecar-state-writer-thread state))
                           (eq thread (nshell.feature.assistant::assistant-sidecar-state-error-thread state))
                           (eq thread (nshell.feature.assistant::assistant-sidecar-state-start-thread state))
                           (cl-concurrent-kit:try-send writes :replacement)))
                 (cl-concurrent-kit:close-channel writes)
                 (cl-concurrent-kit:close-channel
                  (nshell.feature.assistant::assistant-pending-cell-events pending))))))
      (dolist (part '(:handle :generation))
        (expect (list part t) :to-equal (list part (preserves-p part 0))))
      (check-property (:trials 50)
        ((base (gen-in-range 0 100)))
        (and (preserves-p :handle base) (preserves-p :generation base)))))

  ;; Retained: recovery starts a real worker thread after the injected handoff error.
  (it "clears-starting-state-when-startup-handoff-fails"
    (let ((state (nshell.feature.assistant::%make-assistant-sidecar-state
                  "/bin/false" nil))
          (stop-calls 0))
      (unwind-protect
           (with-temporary-function
               ('nshell.feature.assistant::%assistant-sidecar-stop-state
                (lambda (state &key preserve-pending-p preserve-starting-p)
                  (declare (ignore state preserve-pending-p preserve-starting-p))
                  (incf stop-calls)
                  (when (= stop-calls 1)
                    (error "injected startup handoff failure"))))
             (expect t :to-be
                     (handler-case
                         (progn
                           (nshell.feature.assistant::%assistant-sidecar-start state)
                           nil)
                       (error () t)))
             (expect nil :to-be
                     (nshell.feature.assistant::%assistant-sidecar-starting-p state))
             (expect t :to-be
                     (nshell.feature.assistant::%assistant-sidecar-start state))
             (expect 2 :to-be stop-calls))
        (ignore-errors
          (nshell.feature.assistant::%assistant-sidecar-stop-state state)))))

  ;; Retained: the process environment fixture fixes the exact disabled-sidecar error text.
  (it "disables-sidecar-when-requested-by-environment"
    (let ((old-value (host-kit:getenv "NSHELL_AI_DISABLE")))
      (unwind-protect
           (progn
             (sb-posix:setenv "NSHELL_AI_DISABLE" "1" 1)
             (let* ((boundary (nshell.feature.assistant:make-assistant-sidecar-boundary
                               :command "/bin/false"))
                    (nshell.feature.assistant:*assistant-boundaries*
                      (nshell.feature.assistant:make-assistant-boundary-context boundary))
                    (result (nshell.feature.assistant:assistant-model-start)))
               (expect :unavailable :to-be
                       (nshell.feature.assistant:assistant-boundary-status result))
               (expect :unavailable :to-be
                       (getf (nshell.feature.assistant:assistant-model-status)
                             :state))
               (expect "NSHELL_AI_DISABLE is set" :to-equal
                       (getf (nshell.feature.assistant:assistant-model-status)
                             :reason))))
        (if old-value
            (sb-posix:setenv "NSHELL_AI_DISABLE" old-value 1)
            (sb-posix:unsetenv "NSHELL_AI_DISABLE")))))

  ;; Retained: a real version probe that hangs past the timeout becomes :unavailable with a single-line reason; the example is tagged :slow and driven by wall-clock polling. The process interaction requires this real fixture.
  (it "times-out-a-sidecar-that-hangs-during-version-probe"
    (:tags '(:slow))
    (let ((script (%assistant-test-hanging-version-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary (nshell.feature.assistant:make-assistant-sidecar-boundary
                             :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context boundary)))
                  (result (nshell.feature.assistant:assistant-model-start))
                  (status nil))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status result))
             (setf status (%assistant-test-await-state :unavailable))
             (expect :unavailable :to-be (getf status :state))
             (expect t :to-be (stringp (getf status :reason)))
             (expect nil :to-be
                     (search (string #\Newline) (getf status :reason)))
             (nshell.feature.assistant:assistant-model-stop))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))
  (it "s07-canceled-version-probe-never-finishes"
    (:tags '(:slow))
    (skip-in-sandbox "runs /bin/sh sidecar fixture"
      (host-kit:with-temporary-directory (directory)
        (let* ((script (merge-pathnames "sidecar.sh" directory))
               (started (merge-pathnames "started" directory))
               (finished (merge-pathnames "finished" directory))
               (context nil))
          (with-open-file (out script :direction :output :if-exists :supersede :if-does-not-exist :create)
            (format out "#!/bin/sh~%printf started > '~A'~%sleep 3~%printf FAKE_CANCELED_STARTUP_FINISHED > '~A'~%printf FAKE_CANCELED_STARTUP_FINISHED~%" started finished))
          (sb-posix:chmod (namestring script) #o700)
          (unwind-protect
               (let* ((boundary (nshell.feature.assistant:make-assistant-sidecar-boundary :command (namestring script)))
                      (nshell.feature.assistant:*assistant-boundaries*
                        (setf context (nshell.feature.assistant:make-assistant-boundary-context boundary)))
                      (result (nshell.feature.assistant:assistant-model-start)))
                 (expect :ok :to-be (nshell.feature.assistant:assistant-boundary-status result))
                 (expect :ok :to-be (nshell.feature.assistant:assistant-boundary-status
                                      (nshell.feature.assistant:assistant-model-request
                                       1 (nshell.feature.assistant:make-assistant-user-payload "first delayed startup"))))
                 (let ((deadline (+ (get-internal-real-time) (* 10 internal-time-units-per-second))))
                   (loop until (or (probe-file started) (> (get-internal-real-time) deadline)) do (sleep 0.01)))
                 (expect (probe-file started) :to-be-truthy)
                 (let ((output (capture-standard-output
                                 (nshell.feature.assistant:assistant-model-stop)
                                 (sleep 4))))
                   (expect nil :to-be (search "FAKE_CANCELED_STARTUP_FINISHED" output)))
                 (expect nil :to-be (probe-file finished))
                 (delete-file started)
                 (expect :ok :to-be
                         (nshell.feature.assistant:assistant-boundary-status
                          (nshell.feature.assistant:assistant-model-start)))
                 (expect :ok :to-be
                         (nshell.feature.assistant:assistant-boundary-status
                          (nshell.feature.assistant:assistant-model-request
                           2 (nshell.feature.assistant:make-assistant-user-payload "control"))))
                 (let ((deadline (+ (get-internal-real-time)
                                    (* 4 internal-time-units-per-second))))
                   (loop until (or (probe-file finished)
                                   (> (get-internal-real-time) deadline))
                         do (sleep 0.01)))
                 (expect (probe-file started) :to-be-truthy)
                 (expect (probe-file finished) :to-be-truthy)
                 (nshell.feature.assistant:assistant-model-stop)
                 (loop for polled = (nshell.feature.assistant:assistant-model-poll 1)
                       while (eq :event (nshell.feature.assistant:assistant-boundary-status polled))
                       do (expect nil :to-be
                                  (search "FAKE_CANCELED_STARTUP_FINISHED"
                                          (prin1-to-string (nshell.feature.assistant:assistant-model-event-payload
                                                            (nshell.feature.assistant:assistant-boundary-value polled)))))))
            (%assistant-test-with-sidecar-cleanup context))))))

  ;; Retained: a real failing version probe; the :unavailable reason must contain stdout, stderr and exit code 17. The process interaction requires this real fixture.
  (it "reports-version-probe-output-when-the-sidecar-exits-with-an-error"
    (let ((script (%assistant-test-failing-version-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary (nshell.feature.assistant:make-assistant-sidecar-boundary
                             :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context boundary)))
                  (result (nshell.feature.assistant:assistant-model-start))
                  (status nil)
                  (reason nil))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status result))
             (setf status (%assistant-test-await-state :unavailable)
                   reason (getf status :reason))
             (expect :unavailable :to-be (getf status :state))
             (expect (search "version probe stdout" reason) :to-be-truthy)
             (expect (search "version probe stderr" reason) :to-be-truthy)
             (expect (search "17" reason)
                     :to-be-truthy)
             (nshell.feature.assistant:assistant-model-stop))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))

  ;; Retained: real spawn-sidecar must put the child in its own process group (pgid = getpgid) and leave the foreground pgid and proc registry unchanged. The process interaction requires this real fixture.
  (it "starts-sidecar-in-its-own-group-without-shell-registration"
    (let ((foreground-pgid nshell.infrastructure.acl::*foreground-pgid*)
          (registry-count (hash-table-count nshell.presentation::*proc-registry*)))
      (multiple-value-bind (handle status)
          (nshell.infrastructure.acl:spawn-sidecar
           "cat" nil :input :stream :output :stream :error :stream)
        (unwind-protect
             (progn
               (expect :started :to-be status)
               (let ((pid (nshell.infrastructure.acl:sidecar-handle-pgid handle)))
                 (expect (plusp pid) :to-be-truthy)
                 (expect pid :to-be (sb-posix:getpgid pid)))
               (expect foreground-pgid :to-be nshell.infrastructure.acl::*foreground-pgid*)
               (expect registry-count :to-be
                       (hash-table-count nshell.presentation::*proc-registry*)))
          (when handle
            (%assistant-stop-sidecar handle))))))

  ;; Retained: real reader/writer threads stream a :result for generation 7 after start/request, and stop returns :ok. The process interaction requires this real fixture.
  (it "streams-sidecar-values-through-reader-and-writer-threads"
    (let ((script (%assistant-test-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary)))
                  (start (nshell.feature.assistant:assistant-model-start)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status start))
             (expect t :to-be
                     (nshell.feature.assistant:assistant-boundary-value start))
             (expect :ready :to-be
                     (getf (%assistant-test-await-state :ready) :state))
             (let ((request
                     (nshell.feature.assistant:assistant-model-request
                      7 '(("message" . "hello")))))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status request)))
             (let ((result nil))
               (loop repeat 100
                     until result
                     do (let ((polled (nshell.feature.assistant:assistant-model-poll 7)))
                          (when (eq :event
                                    (nshell.feature.assistant:assistant-boundary-status
                                     polled))
                            (let ((event
                                    (nshell.feature.assistant:assistant-boundary-value
                                     polled)))
                              (when (eq :result
                                        (nshell.feature.assistant:assistant-model-event-kind
                                         event))
                                (setf result event))))
                          (unless result
                            (sleep 0.01))))
               (expect :result :to-be
                       (nshell.feature.assistant:assistant-model-event-kind result))
               (expect 7 :to-be
                       (nshell.feature.assistant:assistant-model-event-generation result)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-stop))))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))

  ;; Retained: real process plus file polling; the stale generation-1 payload must never reach the fixture, the fresh generation-2 payload must, and polling generation 2 before the request is :empty. The process interaction requires this real fixture.
  (it "discards-a-stale-sidecar-pending-before-the-next-request"
    (with-temporary-output-file (received-path :prefix "nshell-assistant-received-")
      (let ((script (%assistant-test-sidecar-script nil received-path))
            (context nil))
        (unwind-protect
             (let* ((boundary
                      (nshell.feature.assistant:make-assistant-sidecar-boundary
                       :command (namestring script)))
                    (nshell.feature.assistant:*assistant-boundaries*
                      (setf context
                            (nshell.feature.assistant:make-assistant-boundary-context
                             boundary))))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-start)))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-request
                         1 '(("message" . "stale")))))
               (expect :empty :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-poll 2)))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-request
                         2 '(("message" . "fresh")))))
               (let ((deadline (+ (get-internal-real-time)
                                  (round (* 2 internal-time-units-per-second))))
                     (received ""))
                 (loop while (and (not (search "fresh" received))
                                  (< (get-internal-real-time) deadline))
                       do (setf received
                                 (if (probe-file received-path)
                                     (uiop:read-file-string received-path)
                                     ""))
                          (sleep 0.01))
                 (expect nil :to-be (search "stale" received))
                 (expect (search "fresh" received) :to-be-truthy))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-stop))))
          (%assistant-test-with-sidecar-cleanup context)
          (when (probe-file script)
            (delete-file script))))))

  (it "closes-each-stream-once-when-two-threads-stop-one-sidecar"
    (let* ((streams (list (make-string-output-stream)
                          (make-string-input-stream "")
                          (make-string-input-stream "")))
           (handle (apply #'nshell.infrastructure.acl::%make-sidecar-handle
                          nil nil (append streams (list :running))))
           (entered (sb-thread:make-semaphore))
           (release (sb-thread:make-semaphore))
           (lock (sb-thread:make-mutex))
           (closed nil))
      (with-temporary-functions
          (('nshell.infrastructure.acl::%terminate-process
            (lambda (process &optional pgid)
              (declare (ignore process pgid))
              (sb-thread:signal-semaphore entered)
              (sb-thread:wait-on-semaphore release :timeout 10)))
           ('nshell.infrastructure.acl::%close-sidecar-stream
            (lambda (stream)
              (sb-thread:with-mutex (lock) (push stream closed)))))
        (flet ((stop ()
                 (sb-thread:make-thread
                  (lambda () (nshell.infrastructure.acl:stop-sidecar handle)))))
          (let ((first (stop)))
            (expect (sb-thread:wait-on-semaphore entered :timeout 10) :to-be-truthy)
            (let ((second (stop)))
              (sb-thread:wait-on-semaphore entered :timeout 0.2)
              (sb-thread:signal-semaphore release 2)
              (expect '(t nil) :to-equal
                      (list (sb-thread:join-thread first :timeout 10 :default :late)
                            (sb-thread:join-thread second :timeout 10 :default :late)))))))
      (expect '(1 1 1) :to-equal
              (mapcar (lambda (stream) (count stream closed)) streams))
      (expect :stopped :to-be
              (nshell.infrastructure.acl:sidecar-handle-cleanup-state handle))))

  (it "joins-the-sidecar-threads-before-closing-their-streams"
    (let ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
          (events nil))
      (setf (nshell.feature.assistant::assistant-sidecar-state-handle state)
            (nshell.infrastructure.acl::%make-sidecar-handle
             nil nil (make-string-output-stream) (make-string-input-stream "")
             (make-string-input-stream "") :running))
      (with-temporary-functions
          (('nshell.infrastructure.acl::%terminate-process
            (lambda (process &optional pgid)
              (declare (ignore process pgid))
              (push :terminate events)))
           ('nshell.infrastructure.acl::%close-sidecar-stream
            (lambda (stream)
              (declare (ignore stream))
              (push :close events)))
           ('nshell.feature.assistant::%assistant-sidecar-join-thread
            (lambda (thread)
              (declare (ignore thread))
              (push :join events))))
        (nshell.feature.assistant::%assistant-sidecar-stop-state state))
      (let ((events (reverse events)))
        (expect :terminate :to-be (first events))
        (expect 3 :to-equal (count :join events))
        (expect 3 :to-equal (count :close events))
        (expect (< (position :join events :from-end t) (position :close events))
                :to-be t))))

  (it "leaves-closing-the-codex-streams-to-the-turn-that-reads-them"
    (let ((turn (nshell.feature.assistant::%make-assistant-turn))
          (events nil))
      (with-temporary-functions
          (('nshell.infrastructure.acl:spawn-sidecar
            (lambda (command arguments &rest options)
              (declare (ignore command arguments options))
              (values (nshell.infrastructure.acl::%make-sidecar-handle
                       nil nil (make-string-output-stream)
                       (make-string-input-stream "") nil :running)
                      :started)))
           ('nshell.infrastructure.acl::%terminate-process
            (lambda (process &optional pgid)
              (declare (ignore process pgid))
              (push :terminate events)))
           ('nshell.infrastructure.acl::%close-sidecar-stream
            (lambda (stream)
              (declare (ignore stream))
              (push :close events)))
           ('nshell.feature.assistant::%assistant-codex-read-events
            (lambda (handle turn)
              (declare (ignore handle))
              (nshell.feature.assistant::%assistant-turn-cancel turn)
              (push :read-done events)
              (values nil nil nil))))
        (nshell.feature.assistant::%assistant-codex-turn
         "codex" nil '(("message" . (("content" . "pwd")))) turn))
      (let* ((events (reverse events))
             (read-done (position :read-done events)))
        (expect :terminate :to-be (first events))
        (expect 0 :to-equal (count :close events :end read-done))
        (expect 3 :to-equal (count :close events :start read-done)))))

  ;; Retained: a real child that ignores SIGTERM must be dead after stop-sidecar returns. The process interaction requires this real fixture.
  (it "kills-a-sidecar-that-ignores-sigterm"
    (let ((script (%assistant-test-term-ignoring-sidecar-script))
          (handle nil))
      (unwind-protect
           (multiple-value-bind (started-handle status)
               (nshell.infrastructure.acl:spawn-sidecar
                (namestring script) nil
                :input :stream :output :stream :error :stream)
             (setf handle started-handle)
             (expect :started :to-be status)
             (expect t :to-be
                     (nshell.infrastructure.acl:process-alive-p
                      (nshell.infrastructure.acl::sidecar-handle-process handle)))
             (expect t :to-be (%assistant-stop-sidecar handle))
             (expect nil :to-be
                     (nshell.infrastructure.acl:process-alive-p
                      (nshell.infrastructure.acl::sidecar-handle-process handle))))
        (when handle
          (%assistant-stop-sidecar handle))
        (when (probe-file script)
          (delete-file script)))))

  ;; Retained: real process death is observed as :dead, a restart serves generation 2, and each result carries its own generation. The process interaction requires this real fixture.
  (it "respawns-sidecar-after-reader-detects-process-death"
    (let ((script (%assistant-test-sidecar-script t))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary)))
                  (start (nshell.feature.assistant:assistant-model-start)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status start))
             (expect :ready :to-be
                     (getf (%assistant-test-await-state :ready) :state))
             (flet ((await-result (generation)
                      (let ((request
                              (nshell.feature.assistant:assistant-model-request
                               generation '(("message" . "hello")))))
                        (expect :ok :to-be
                                (nshell.feature.assistant:assistant-boundary-status
                                 request)))
                      (let ((result nil)
                            (failure nil))
                        (loop repeat 1200
                              until (or result failure)
                              do (let ((polled
                                         (nshell.feature.assistant:assistant-model-poll
                                          generation)))
                                   (when (eq :event
                                             (nshell.feature.assistant:assistant-boundary-status
                                              polled))
                                     (let ((event
                                             (nshell.feature.assistant:assistant-boundary-value
                                              polled)))
                                       (let ((kind
                                               (nshell.feature.assistant:assistant-model-event-kind
                                                event)))
                                         (cond
                                           ((eq :result kind)
                                            (setf result event))
                                           ((member kind
                                                    '(:stream-error :stream-ended
                                                      :rate-limit-event))
                                            (setf failure
                                                  (format nil
                                                          "assistant model ended before result: ~A"
                                                          (%assistant-test-terminal-event-description
                                                           event))))))))
                                   (unless (or result failure)
                                     (sleep 0.01))))
                        (cond
                          (failure
                           (expect nil :to-be failure))
                          (result
                           (expect generation :to-be
                                   (nshell.feature.assistant:assistant-model-event-generation
                                    result)))
                          (t
                           (expect nil :to-be
                                   "assistant model result did not arrive: no event received"))))))
               (await-result 1)
               (expect :dead :to-be
                       (getf (%assistant-test-await-state :dead) :state))
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-start)))
               (await-result 2)
               (expect :ok :to-be
                       (nshell.feature.assistant:assistant-boundary-status
                        (nshell.feature.assistant:assistant-model-stop))))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script))))))

(defun %assistant-test-await-sidecar-ready (state)
  (loop repeat 200
        until (and (nshell.feature.assistant::assistant-sidecar-state-init-p state)
                   (not (nshell.feature.assistant::assistant-sidecar-state-starting-p state)))
        do (sleep 0.01))
  (expect t :to-be (nshell.feature.assistant::assistant-sidecar-state-init-p state))
  (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-starting-p state))
  (let ((init-event nil))
    (loop repeat 200
          until init-event
          do (multiple-value-bind (event present-p)
                 (nshell.feature.assistant::%assistant-sidecar-poll state 0)
               (when present-p (setf init-event event))
               (unless init-event (sleep 0.01))))
    (expect :system-init :to-be
            (nshell.feature.assistant:assistant-model-event-kind init-event))
    (expect 0 :to-be
            (nshell.feature.assistant:assistant-model-event-generation init-event))))

(defun %assistant-test-await-sidecar-result (state generation &key allowed-rate-p)
  (let ((pending (nshell.feature.assistant::%assistant-sidecar-current-pending state))
        (rate-count 0)
        (result nil))
    (loop repeat 200
          until result
          do (multiple-value-bind (event present-p)
                 (nshell.feature.assistant::%assistant-sidecar-poll state generation)
               (when present-p
                 (expect generation :to-be
                         (nshell.feature.assistant:assistant-model-event-generation event))
                 (case (nshell.feature.assistant:assistant-model-event-kind event)
                   (:rate-limit-event
                    (incf rate-count)
                    (expect "allowed" :to-equal
                            (cdr (assoc "status"
                                        (cdr (assoc "rate_limit_info"
                                                    (nshell.feature.assistant:assistant-model-event-payload event)
                                                    :test #'string=))
                                        :test #'string=)))
                    (expect pending :to-be
                            (nshell.feature.assistant::%assistant-sidecar-current-pending state)))
                   (:result (setf result event))
                   ((:stream-error :stream-ended)
                    (expect :result :to-be
                            (nshell.feature.assistant:assistant-model-event-kind event)))))
               (unless result (sleep 0.01))))
    (expect (if allowed-rate-p 1 0) :to-be rate-count)
    (expect :result :to-be (nshell.feature.assistant:assistant-model-event-kind result))
    (expect "success" :to-equal
            (cdr (assoc "subtype"
                        (nshell.feature.assistant:assistant-model-event-payload result)
                        :test #'string=)))
    (expect nil :to-be (nshell.feature.assistant::%assistant-sidecar-current-pending state))
    result))

(describe "assistant-sidecar-lifecycle-regressions"
  ;; Retained: real sleep-30 process; a rejected rate event stops the process, is the delivered terminal event, and a late result cannot attach to the next pending cell; cleanup state is :stopped. The process interaction requires this real fixture.
  (it "stops-rejected-turn-before-releasing-pending-and-isolates-late-results"
    (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
           (handle (nshell.infrastructure.acl:spawn-sidecar
                    "sleep" '("30") :input :stream :output :stream :error :stream))
           (pending (nshell.feature.assistant::%make-assistant-pending-cell
                     91 (cl-concurrent-kit:make-channel :buffer-size 4)
                     (cl-concurrent-kit:make-promise)))
           (rejected (nshell.feature.assistant::make-assistant-model-event
                      91 :rate-limit-event
                      '(("rate_limit_info" . (("status" . "rejected"))))))
           (late (nshell.feature.assistant::make-assistant-model-event 91 :result nil))
           (writes (cl-concurrent-kit:make-channel :buffer-size 2)))
      (unwind-protect
           (progn
             (expect t :to-be (nshell.infrastructure.acl:sidecar-alive-p handle))
             (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                   (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                   (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
             (nshell.feature.assistant::%assistant-sidecar-publish pending rejected)
             (nshell.feature.assistant::%assistant-sidecar-publish pending late)
             (multiple-value-bind (event present-p)
                 (nshell.feature.assistant::%assistant-sidecar-poll state 91)
               (expect t :to-be present-p)
               (expect rejected :to-be event))
             (expect nil :to-be (nshell.infrastructure.acl:sidecar-alive-p handle))
             (expect :stopped :to-be (nshell.infrastructure.acl:sidecar-handle-cleanup-state handle))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-handle state))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-init-p state))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-pending state))
             (expect t :to-be (cl-concurrent-kit:promise-settled-p
                              (nshell.feature.assistant::assistant-pending-cell-completion pending)))
             ;; Install a ready successor without a provider or shell restart.
             (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) :successor
                   (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                   (nshell.feature.assistant::assistant-sidecar-state-write-channel state) writes)
             (with-temporary-function
                 ('nshell.infrastructure.acl:sidecar-alive-p
                  (lambda (candidate) (eq candidate :successor)))
               (expect t :to-be (nshell.feature.assistant::%assistant-sidecar-request
                                state 92 '(("type" . "user") ("message" . "next")))))
             (nshell.feature.assistant::%assistant-sidecar-publish pending late)
             (multiple-value-bind (event present-p)
                 (nshell.feature.assistant::%assistant-sidecar-poll state 92)
               (expect nil :to-be event)
               (expect nil :to-be present-p))
             (expect 92 :to-be (nshell.feature.assistant::assistant-pending-cell-generation
                               (nshell.feature.assistant::assistant-sidecar-state-pending state)))
             (expect nil :to-be (cl-concurrent-kit:promise-settled-p
                                (nshell.feature.assistant::assistant-pending-cell-completion
                                 (nshell.feature.assistant::assistant-sidecar-state-pending state)))))
        (nshell.infrastructure.acl:stop-sidecar handle)
        (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) nil)
        (nshell.feature.assistant::%assistant-sidecar-stop-state state)
        (cl-concurrent-kit:close-channel writes)
        (cl-concurrent-kit:close-channel
         (nshell.feature.assistant::assistant-pending-cell-events pending)))))
  ;; Retained: real worker-thread synchronization fixes publication ordering and preserves the startup error message.
  (it "publishes-startup-error-for-request-generation"
    (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
           (pending (nshell.feature.assistant::%make-assistant-pending-cell
                     0 (cl-concurrent-kit:make-channel :buffer-size 2)
                     (cl-concurrent-kit:make-promise)))
           (publication-entered (cl-concurrent-kit:make-channel :buffer-size 1))
           (allow-publication (cl-concurrent-kit:make-channel :buffer-size 1))
           (publish (symbol-function 'nshell.feature.assistant::%assistant-sidecar-publish))
           (event-before-publication nil)
           (worker nil)
           (publication-released-p nil))
      (setf (nshell.feature.assistant::assistant-sidecar-state-startup-generation state) 1
            (nshell.feature.assistant::assistant-sidecar-state-starting-p state) t
            (nshell.feature.assistant::assistant-sidecar-state-handle state) :fixture
            (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
            (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
      (unwind-protect
           (with-temporary-functions
               (('nshell.infrastructure.acl:run-sidecar-version-cancellable
                 (lambda (command cancelled-p)
                   (declare (ignore command cancelled-p))
                   (values nil :command-not-found)))
                ('nshell.feature.assistant::%assistant-sidecar-publish
                 (lambda (cell event)
                   (setf event-before-publication event)
                   (cl-concurrent-kit:send publication-entered t)
                   (cl-concurrent-kit:recv
                    allow-publication :timeout (cl-date-kit:duration-of-seconds 2))
                   (funcall publish cell event)))
                ('nshell.feature.assistant::%assistant-sidecar-write-item
                 (lambda (current item)
                   (declare (ignore current item))
                   t)))
             (unwind-protect
                  (progn
                    (setf worker
                          (sb-thread:make-thread
                           (lambda ()
                             (nshell.feature.assistant::%assistant-sidecar-start-worker
                              state pending 1))))
                    (multiple-value-bind (value present-p)
                        (cl-concurrent-kit:recv
                         publication-entered :timeout (cl-date-kit:duration-of-seconds 2))
                      (expect t :to-be present-p)
                      (expect t :to-be value))
                    (expect 0 :to-be
                            (nshell.feature.assistant:assistant-model-event-generation
                             event-before-publication))
                    (expect t :to-be
                            (with-temporary-function
                                ('nshell.feature.assistant::%assistant-sidecar-dead-p
                                 (lambda (current)
                                   (declare (ignore current))
                                   nil))
                              (nshell.feature.assistant::%assistant-sidecar-request
                               state 57
                               (nshell.feature.assistant:make-assistant-user-payload "race"))))
                    (expect 57 :to-be
                            (nshell.feature.assistant::assistant-pending-cell-generation pending))
                    (cl-concurrent-kit:send allow-publication t)
                    (setf publication-released-p t)
                    (sb-thread:join-thread worker :timeout 2 :default :timed-out)
                    (expect nil :to-be (sb-thread:thread-alive-p worker))
                    (multiple-value-bind (event present-p)
                        (nshell.feature.assistant::%assistant-sidecar-poll state 57)
                      (expect t :to-be present-p)
                      (expect :stream-error :to-be
                              (nshell.feature.assistant:assistant-model-event-kind event))
                      (expect "assistant sidecar version probe failed: COMMAND-NOT-FOUND" :to-equal
                              (nshell.feature.assistant::%assistant-object-field
                               (nshell.feature.assistant:assistant-model-event-payload event) "message"))
                      (expect
                       (nshell.feature.assistant:assistant-model-event-generation event)
                       :to-be 57)
                      (expect
                       (nshell.feature.assistant::%assistant-object-field
                        (nshell.feature.assistant:assistant-model-event-payload
                         event-before-publication)
                        "message")
                       :to-equal
                       (nshell.feature.assistant::%assistant-object-field
                        (nshell.feature.assistant:assistant-model-event-payload event)
                        "message")))
                    (expect t :to-be
                            (cl-concurrent-kit:promise-settled-p
                             (nshell.feature.assistant::assistant-pending-cell-completion pending))))
               (unless publication-released-p
                 (cl-concurrent-kit:send allow-publication t))
               (when worker
                 (sb-thread:join-thread worker :timeout 2 :default nil))))
        (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) nil
              (nshell.feature.assistant::assistant-sidecar-state-init-p state) nil
              (nshell.feature.assistant::assistant-sidecar-state-pending state) nil)
        (cl-concurrent-kit:close-channel publication-entered)
        (cl-concurrent-kit:close-channel allow-publication)
        (cl-concurrent-kit:close-channel
         (nshell.feature.assistant::assistant-pending-cell-events pending)))))

  ;; Fixed allowed statuses and generated statuses share the same pending-state predicate.
  ;; Property: over the closed status vocabulary {allowed, allowed_warning,
  ;; rejected}, every status delivers the event; non-rejected statuses keep the
  ;; pending cell installed and unsettled, and rejected clears the pending and
  ;; settles completion.
  (progn
    ;; Retained: the property did not demonstrate detection in mutation comparison.
    (it "keeps-allowed-and-warning-rate-events-pending"
      (dolist (status '("allowed" "allowed_warning"))
        (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
               (pending (nshell.feature.assistant::%make-assistant-pending-cell
                         91 (cl-concurrent-kit:make-channel :buffer-size 2)
                         (cl-concurrent-kit:make-promise)))
               (event (nshell.feature.assistant::make-assistant-model-event
                       91 :rate-limit-event `(("rate_limit_info" . (("status" . ,status)))))))
          (unwind-protect
               (progn
                 (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
                 (nshell.feature.assistant::%assistant-sidecar-publish pending event)
                 (multiple-value-bind (polled present-p)
                     (nshell.feature.assistant::%assistant-sidecar-poll state 91)
                   (expect t :to-be present-p)
                   (expect event :to-be polled))
                 (expect pending :to-be (nshell.feature.assistant::assistant-sidecar-state-pending state))
                 (expect nil :to-be (cl-concurrent-kit:promise-settled-p
                                    (nshell.feature.assistant::assistant-pending-cell-completion pending))))
            (nshell.feature.assistant::%assistant-sidecar-stop-state state)))))
    (it "keeps-allowed-and-warning-rate-events-pending-property"
      (flet ((status-p (status rejected-p)
               (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
                      (pending (nshell.feature.assistant::%make-assistant-pending-cell
                                91 (cl-concurrent-kit:make-channel :buffer-size 2)
                                (cl-concurrent-kit:make-promise)))
                      (event (nshell.feature.assistant::make-assistant-model-event
                              91 :rate-limit-event
                              (list (cons "rate_limit_info" (list (cons "status" status)))))))
                 (setf (nshell.feature.assistant::assistant-sidecar-state-pending state) pending)
                 (unwind-protect
                      (progn
                        (nshell.feature.assistant::%assistant-sidecar-publish pending event)
                        (multiple-value-bind (polled present-p)
                            (nshell.feature.assistant::%assistant-sidecar-poll state 91)
                          (and (eq present-p t)
                               (eq event polled)
                               (if rejected-p
                                   (and (null (nshell.feature.assistant::%assistant-sidecar-current-pending state))
                                        (cl-concurrent-kit:promise-settled-p
                                         (nshell.feature.assistant::assistant-pending-cell-completion pending)))
                                   (and (eq pending (nshell.feature.assistant::%assistant-sidecar-current-pending state))
                                        (not (cl-concurrent-kit:promise-settled-p
                                              (nshell.feature.assistant::assistant-pending-cell-completion pending))))))))
                   (nshell.feature.assistant::%assistant-sidecar-stop-state state)
                   (nshell.feature.assistant::%assistant-sidecar-close-channel
                    (nshell.feature.assistant::assistant-pending-cell-events pending))))))
        (dolist (status (list "allowed" "allowed_warning"))
          (expect t :to-be (status-p status nil)))
        (check-property (:trials 50)
            ((status-index (gen-in-range 0 2)))
          (status-p (nth status-index (list "allowed" "allowed_warning" "rejected"))
                    (= status-index 2))))))

  ;; Retained: a real /bin/sh child that closes stdout but keeps sleep 30 running must be killed by bounded EOF cleanup, with :reader-eof and a :stream-error published. The process interaction requires this real fixture.
  (it "bounds-eof-cleanup-when-child-closes-stdout-but-keeps-running"
    (let* ((state (nshell.feature.assistant::%make-assistant-sidecar-state nil nil))
           (handle (nshell.infrastructure.acl:spawn-sidecar
                    "/bin/sh" '("-c" "exec 1>&-; exec sleep 30")
                    :input :stream :output :stream :error :stream))
           (pending (nshell.feature.assistant::%make-assistant-pending-cell
                     93 (cl-concurrent-kit:make-channel :buffer-size 2)
                     (cl-concurrent-kit:make-promise)))
           (reader nil))
      (unwind-protect
           (progn
             (expect t :to-be (nshell.infrastructure.acl:sidecar-alive-p handle))
             (setf (nshell.feature.assistant::assistant-sidecar-state-handle state) handle
                   (nshell.feature.assistant::assistant-sidecar-state-init-p state) t
                   (nshell.feature.assistant::assistant-sidecar-state-pending state) pending
                   reader (sb-thread:make-thread
                           (lambda ()
                             (nshell.feature.assistant::%assistant-sidecar-reader-loop state handle 0))))
             (sb-thread:join-thread reader :timeout 2 :default :timed-out)
             (expect nil :to-be (sb-thread:thread-alive-p reader))
             (expect nil :to-be (nshell.infrastructure.acl:sidecar-alive-p handle))
             (expect t :to-be (nshell.feature.assistant::assistant-sidecar-state-dead-p state))
             (expect :reader-eof :to-be (nshell.feature.assistant::assistant-sidecar-state-dead-reason state))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-init-p state))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-handle state))
             (expect t :to-be (cl-concurrent-kit:promise-settled-p
                              (nshell.feature.assistant::assistant-pending-cell-completion pending)))
             (multiple-value-bind (event present-p)
                 (nshell.feature.assistant::%assistant-sidecar-poll state 93)
               (expect t :to-be present-p)
               (expect :stream-error :to-be (nshell.feature.assistant:assistant-model-event-kind event)))
             (expect nil :to-be (nshell.feature.assistant::assistant-sidecar-state-pending state)))
        (nshell.infrastructure.acl:stop-sidecar handle)
        (when reader
          (sb-thread:join-thread reader :timeout 2 :default nil))
        (nshell.feature.assistant::%assistant-sidecar-stop-state state)
        (cl-concurrent-kit:close-channel
         (nshell.feature.assistant::assistant-pending-cell-events pending)))))

  ;; Retained: real process; a repeated start keeps the startup generation, handle and live reader thread and still serves request 71. The process interaction requires this real fixture.
  (it "keeps-the-ready-reader-generation-when-start-is-repeated"
    (let* ((script (%assistant-test-sidecar-script))
           (state (nshell.feature.assistant::%make-assistant-sidecar-state
                   (namestring script) nil)))
      (unwind-protect
           (progn
             (expect t :to-be (nshell.feature.assistant::%assistant-sidecar-start state))
             (%assistant-test-await-sidecar-ready state)
             (let ((generation (nshell.feature.assistant::assistant-sidecar-state-startup-generation state))
                   (handle (nshell.feature.assistant::assistant-sidecar-state-handle state))
                   (reader (nshell.feature.assistant::assistant-sidecar-state-reader-thread state)))
               (expect t :to-be (nshell.feature.assistant::%assistant-sidecar-start state))
               (expect generation :to-be
                       (nshell.feature.assistant::assistant-sidecar-state-startup-generation state))
               (expect handle :to-be (nshell.feature.assistant::assistant-sidecar-state-handle state))
               (expect reader :to-be
                       (nshell.feature.assistant::assistant-sidecar-state-reader-thread state))
               (expect t :to-be (sb-thread:thread-alive-p reader))
               (expect t :to-be
                       (nshell.feature.assistant::%assistant-sidecar-request
                        state 71 (nshell.feature.assistant:make-assistant-user-payload "ready-restart")))
               (%assistant-test-await-sidecar-result state 71)))
        (nshell.feature.assistant::%assistant-sidecar-stop-state state)
        (when (probe-file script) (delete-file script)))))

  ;; Retained: real rate sidecar; two requests (81, 82) each get their own :result reason request-1/request-2 and one nonterminal allowed rate event. The process interaction requires this real fixture.
  (it "keeps-allowed-rate-events-nonterminal-across-two-requests"
    (let* ((script (%assistant-test-rate-sidecar-script))
           (state (nshell.feature.assistant::%make-assistant-sidecar-state
                   (namestring script) nil)))
      (unwind-protect
           (progn
             (expect t :to-be (nshell.feature.assistant::%assistant-sidecar-start state))
             (%assistant-test-await-sidecar-ready state)
             (loop for generation in '(81 82)
                   for request-number from 1
                   do (expect t :to-be
                              (nshell.feature.assistant::%assistant-sidecar-request
                               state generation
                               (nshell.feature.assistant:make-assistant-user-payload
                                (format nil "request-~D" request-number))))
                      (let ((result (%assistant-test-await-sidecar-result
                                     state generation :allowed-rate-p t)))
                        (expect (format nil "request-~D" request-number) :to-equal
                                (cdr (assoc "reason"
                                            (cdr (assoc "structured_output"
                                                        (nshell.feature.assistant:assistant-model-event-payload result)
                                                        :test #'string=))
                                            :test #'string=))))))
        (nshell.feature.assistant::%assistant-sidecar-stop-state state)
        (when (probe-file script) (delete-file script))))))

  ;; Retained: real process race; polling must not consume the startup handshake and request 1 still reaches :result within the handshake deadline. The process interaction requires this real fixture.
  (it "does-not-let-poll-consume-the-startup-handshake"
    (let ((script (%assistant-test-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary))))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-start)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-request
                       1 '(("message" . "handshake-race")))))
             (let* ((result nil)
                    (deadline
                      (+ (get-internal-real-time)
                         (round
                          (* (1+ nshell.feature.assistant::+assistant-sidecar-handshake-timeout-seconds+)
                             internal-time-units-per-second)))))
               (loop while (and (null result)
                                (< (get-internal-real-time) deadline))
                     do (let* ((polled
                                 (nshell.feature.assistant:assistant-model-poll 1))
                               (status
                                 (nshell.feature.assistant:assistant-boundary-status
                                  polled)))
                          (when (eq :event status)
                            (let ((event
                                    (nshell.feature.assistant:assistant-boundary-value
                                     polled)))
                              (when (eq :result
                                        (nshell.feature.assistant:assistant-model-event-kind
                                         event))
                                (setf result event))))
                          (unless result
                            (sleep 0))))
               (expect :result :to-be
                       (nshell.feature.assistant:assistant-model-event-kind result)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-stop))))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))

  ;; Retained: stopping a pending request fixes the exact terminal error message.
  (it "publishes-a-reasoned-terminal-event-before-stop-closes-pending"
    (let ((script (%assistant-test-pending-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary))))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-start)))
             (expect :ready :to-be
                     (getf (%assistant-test-await-state :ready) :state))
             (expect :event :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-poll 0)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-request
                       31 '(("message" . "stop-pending")))))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-stop)))
             (let* ((polled (nshell.feature.assistant:assistant-model-poll 31))
                    (event (nshell.feature.assistant:assistant-boundary-value polled)))
               (expect :event :to-be
                       (nshell.feature.assistant:assistant-boundary-status polled))
               (expect :stream-error :to-be
                       (nshell.feature.assistant:assistant-model-event-kind event))
               (expect "assistant sidecar stopped before the pending request completed"
                       :to-equal
                       (cdr (assoc "message"
                                   (nshell.feature.assistant:assistant-model-event-payload
                                    event)
                                   :test #'string=)))))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))

  ;; Retained: real process death plus respawn; pending generation 32 receives a :stream-error before the replacement begins. The process interaction requires this real fixture.
  (it "publishes-a-reasoned-terminal-event-before-respawn-replaces-pending"
    (let ((script (%assistant-test-sidecar-script t))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary))))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-start)))
             (expect :ready :to-be
                     (getf (%assistant-test-await-state :ready) :state))
             (expect :event :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-poll 0)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-request
                       32 '(("message" . "respawn-pending")))))
             (expect :dead :to-be
                     (getf (%assistant-test-await-state :dead) :state))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-start)))
             (let ((error-event nil))
               (loop repeat 8
                     until error-event
                     do (let ((polled (nshell.feature.assistant:assistant-model-poll 32)))
                          (when (eq :event
                                    (nshell.feature.assistant:assistant-boundary-status
                                     polled))
                            (let ((event
                                    (nshell.feature.assistant:assistant-boundary-value polled)))
                              (when (eq :stream-error
                                        (nshell.feature.assistant:assistant-model-event-kind
                                         event))
                                (setf error-event event))))))
                 (expect :stream-error :to-be
                         (nshell.feature.assistant:assistant-model-event-kind
                          error-event)))
             (nshell.feature.assistant:assistant-model-stop))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script)))))

(describe "assistant-sidecar-reader-stop-race"
  ;; Retained: a real init-gate rejection leaves request 1 with :stream-error, stop :ok, and no live reader thread. The process interaction requires this real fixture.
  (it "stops-cleanly-when-init-gate-rejects-a-live-reader"
    (let ((script (%assistant-test-rejecting-sidecar-script))
          (context nil))
      (unwind-protect
           (let* ((boundary
                    (nshell.feature.assistant:make-assistant-sidecar-boundary
                     :command (namestring script)))
                  (nshell.feature.assistant:*assistant-boundaries*
                    (setf context
                          (nshell.feature.assistant:make-assistant-boundary-context
                           boundary)))
                  (start (nshell.feature.assistant:assistant-model-start)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status start))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-request
                       1 '(("message" . "queued-before-handshake")))))
             (expect :unavailable :to-be
                     (getf (%assistant-test-await-state :unavailable) :state))
             (let ((error-event nil))
               (loop repeat 240
                     until error-event
                     do (let ((polled (nshell.feature.assistant:assistant-model-poll 1)))
                          (when (eq :event
                                    (nshell.feature.assistant:assistant-boundary-status
                                     polled))
                            (let ((event
                                    (nshell.feature.assistant:assistant-boundary-value
                                     polled)))
                              (when (eq :stream-error
                                        (nshell.feature.assistant:assistant-model-event-kind
                                         event))
                                (setf error-event event))))
                          (unless error-event
                            (sleep 0.01))))
               (expect :stream-error :to-be
                       (nshell.feature.assistant:assistant-model-event-kind
                        error-event)))
             (expect :ok :to-be
                     (nshell.feature.assistant:assistant-boundary-status
                      (nshell.feature.assistant:assistant-model-stop)))
             (expect nil :to-be
                     (%assistant-test-live-thread-named-p
                      "nshell assistant sidecar reader")))
        (%assistant-test-with-sidecar-cleanup context)
        (when (probe-file script)
          (delete-file script))))))
