(in-package #:nshell/test)

;;; ux/U7: the shared session.  The test thread plays the REPL: it polls the
;;; session the way the REPL's key wait does, and a client thread-free socket
;;; stream plays the AI.

(defun %shared-test-runtime (root)
  (string-right-trim "/" (sb-ext:native-namestring root)))

(defun %shared-start (root &key (id "s_sh1"))
  (nshell.feature.machine:shared-session-start
   :session-id id
   :path (nshell.feature.machine:session-socket-path
          id :runtime-dir (%shared-test-runtime root) :tmpdir "/tmp")))

(defun %shared-await (session display predicate &optional (seconds 10))
  "Poll SESSION until PREDICATE is true or SECONDS pass; return PREDICATE's value."
  (let ((deadline (+ (get-internal-real-time)
                     (* seconds internal-time-units-per-second))))
    (loop
      (nshell.feature.machine:shared-session-poll session :display display)
      (let ((value (funcall predicate)))
        (when value (return value)))
      (when (> (get-internal-real-time) deadline) (return nil))
      (sleep 0.01))))

(defun %shared-request (client session display id method params)
  "Send one request on CLIENT, poll until its answer arrives, return it parsed."
  (write-line (json-kit:stringify
               (json-kit:make-json-object
                (list (cons "id" id) (cons "method" method)
                      (cons "params" (json-kit:make-json-object params)))))
              client)
  (finish-output client)
  (let ((line nil))
    (%shared-await session display
                   (lambda () (and (listen client) (setf line (read-line client)))))
    (and line (json-kit:parse line))))

(defun %shared-result (response) (gethash "result" response))

(defmacro with-shared-session ((session display client &key (clients 1)) &body body)
  (declare (ignorable clients))
  `(with-repl-test-state
     (host-kit:with-temporary-directory (root)
       (let* ((original (sb-posix:getcwd))
              (,session (%shared-start root))
              (,display (make-string-output-stream))
              (,client (nshell.feature.machine:session-socket-connect
                        (nshell.feature.machine:shared-session-path ,session))))
         (unwind-protect
              (progn (nshell.presentation::%initialize-batch-state)
                     ,@body)
           (ignore-errors (close ,client))
           (nshell.feature.machine:shared-session-stop ,session)
           (sb-posix:chdir original))))))

(describe "shared session"
  (it "runs a request on the polling thread and shows it as ai ❯"
    (with-shared-session (session display client)
      (let* ((response (%shared-request client session display 1 "run"
                                        (list (cons "input" "echo shared-hello"))))
             (result (%shared-result response)))
        (expect t :to-be (gethash "ok" result))
        (expect (search "shared-hello" (gethash "text" (gethash "stdout" result)))
                :to-be-truthy)
        (let ((shown (get-output-stream-string display)))
          (expect (search "ai ❯ echo shared-hello" shown) :to-be-truthy)))))

  (it "answers requests in arrival order and keeps the working directory"
    (with-shared-session (session display client)
      (host-kit:with-temporary-directory (target)
        (let ((directory (string-right-trim "/" (namestring (truename target)))))
          (let* ((first (%shared-result
                         (%shared-request client session display 1 "run"
                                          (list (cons "input" (format nil "cd ~A" directory))))))
                 (approval (gethash "id" (gethash "approval" first))))
            (expect "E_NEEDS_APPROVAL" :to-equal (gethash "code" (gethash "error" first)))
            (expect (and approval t) :to-be-truthy)
            (expect (and (search "AI からの承認依頼" (get-output-stream-string display)) t)
                    :to-be-truthy)
            (expect (nshell.feature.machine:shared-session-handle-key session :enter)
                    :to-be-truthy)
            (let ((second (%shared-result
                           (%shared-request client session display 2 "run"
                                            (list (cons "input" (format nil "cd ~A" directory))
                                                  (cons "approval" approval))))))
              (expect t :to-be (gethash "ok" second)))
            (let ((third (%shared-result
                          (%shared-request client session display 3 "run"
                                           (list (cons "input" "pwd"))))))
              (expect (search directory (gethash "text" (gethash "stdout" third)))
                      :to-be-truthy)))))))

  (it "denies with Esc and gives no new id for the denied one"
    (with-shared-session (session display client)
      (let* ((first (%shared-result
                     (%shared-request client session display 1 "run"
                                      (list (cons "input" "cd /tmp")))))
             (approval (gethash "id" (gethash "approval" first))))
        (expect (nshell.feature.machine:shared-session-handle-key session :escape)
                :to-be-truthy)
        (let ((second (%shared-result
                       (%shared-request client session display 2 "run"
                                        (list (cons "input" "cd /tmp")
                                              (cons "approval" approval))))))
          (expect "E_NEEDS_APPROVAL" :to-equal (gethash "code" (gethash "error" second)))
          (expect nil :to-be (nth-value 1 (gethash "approval" second)))))))

  (it "consumes no key when no approval is pending"
    (with-shared-session (session display client)
      (expect nil :to-be (nshell.feature.machine:shared-session-handle-key session :enter))))

  (it "records AI runs in the history with origin :ai"
    (host-kit:with-temporary-directory (history-dir)
      (with-shared-session (session display client)
        (let ((nshell.infrastructure.persistence:*history-file-path-override*
                (merge-pathnames "history" history-dir))
              (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
              (nshell.presentation::*history-persistence-enabled-p* t))
          (%shared-request client session display 1 "run"
                           (list (cons "input" "echo recorded-by-ai")))
          (let ((record (find "echo recorded-by-ai"
                              (nshell.infrastructure.persistence:load-history-file)
                              :key #'nshell.infrastructure.persistence:history-record-text
                              :test #'string=)))
            (expect (and record t) :to-be-truthy)
            (expect :ai :to-be
                    (nshell.infrastructure.persistence:history-record-origin record)))))))

  (it "treats the session as unattended once the client disconnects"
    (with-shared-session (session display client)
      (expect (%shared-await session display
                             (lambda () (nshell.feature.machine:shared-session-attached-p session)))
              :to-be-truthy)
      (close client)
      (expect (%shared-await session display
                             (lambda () (not (nshell.feature.machine:shared-session-attached-p session))))
              :to-be-truthy)))

  (it "serves two clients without mixing their answers"
    (with-shared-session (session display first)
      (let ((second (nshell.feature.machine:session-socket-connect
                     (nshell.feature.machine:shared-session-path session))))
        (unwind-protect
             (progn
               (write-line "{\"id\":\"a\",\"method\":\"run\",\"params\":{\"input\":\"echo from-a\"}}" first)
               (finish-output first)
               (write-line "{\"id\":\"b\",\"method\":\"run\",\"params\":{\"input\":\"echo from-b\"}}" second)
               (finish-output second)
               (let (a b)
                 (%shared-await session display
                                (lambda ()
                                  (when (and (not a) (listen first)) (setf a (read-line first)))
                                  (when (and (not b) (listen second)) (setf b (read-line second)))
                                  (and a b)))
                 (expect (and (search "\"a\"" a) (search "from-a" a) t) :to-be-truthy)
                 (expect (and (search "\"b\"" b) (search "from-b" b) t) :to-be-truthy)
                 (expect nil :to-be (search "from-b" a))))
          (ignore-errors (close second)))))))
