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

(defun %shared-await (session display predicate &optional (seconds 10) diagnostic)
  "Poll SESSION until PREDICATE is true or SECONDS pass; return PREDICATE's value."
  (let ((deadline (+ (get-internal-real-time)
                     (* seconds internal-time-units-per-second))))
    (loop
      (nshell.feature.machine:shared-session-poll session :display display)
      (let ((value (funcall predicate)))
        (when value (return value)))
      (when (> (get-internal-real-time) deadline)
        (sb-thread:with-mutex ((nshell.feature.machine::shared-session-lock session))
          (error "Shared session timed out: clients=~D accept-alive=~S queued-lines=~S display=~S received=~S"
                 (nshell.feature.machine::shared-session-clients session)
                 (sb-thread:thread-alive-p (nshell.feature.machine::shared-session-accept-thread session))
                 (mapcar #'nshell.feature.machine::%shared-job-line
                         (nshell.feature.machine::shared-session-jobs session))
                 (get-output-stream-string display)
                 (and diagnostic (funcall diagnostic)))))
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

  (it "records AI runs without trailing blanks, as typed lines are recorded"
    (host-kit:with-temporary-directory (history-dir)
      (with-shared-session (session display client)
        (let ((nshell.infrastructure.persistence:*history-file-path-override*
                (merge-pathnames "history" history-dir))
              (nshell.infrastructure.persistence:*history-file-mutations-enabled-p* t)
              (nshell.presentation::*history-persistence-enabled-p* t))
          (%shared-request client session display 1 "run"
                           (list (cons "input" (format nil "echo trimmed-by-ai  ~%~%"))))
          (%shared-request client session display 2 "run"
                           (list (cons "input" (format nil "~%~%"))))
          (expect '("echo trimmed-by-ai") :to-equal
                  (mapcar #'nshell.infrastructure.persistence:history-record-text
                          (nshell.infrastructure.persistence:load-history-file)))))))

  (it "shows one approval panel at a time and aims the keys at the one shown"
    (with-shared-session (session display client)
      (let* ((first (%shared-result
                     (%shared-request client session display 1 "run"
                                      (list (cons "input" "cd /tmp")))))
             (second (%shared-result
                      (%shared-request client session display 2 "run"
                                       (list (cons "input" "cd /var")))))
             (shown (get-output-stream-string display)))
        (expect (and (search "│ cd /tmp" shown) t) :to-be-truthy)
        (expect nil :to-be (search "│ cd /var" shown))
        ;; Enter answers the request on screen: the first.
        (expect (nshell.feature.machine:shared-session-handle-key session :enter)
                :to-be-truthy)
        ;; The second is pending but not on screen yet, so no key reaches it.
        (expect nil :to-be (nshell.feature.machine:shared-session-handle-key session :enter))
        (nshell.feature.machine:shared-session-poll session :display display)
        (expect (and (search "│ cd /var" (get-output-stream-string display)) t)
                :to-be-truthy)
        (expect (nshell.feature.machine:shared-session-handle-key session :escape)
                :to-be-truthy)
        (let ((denied (%shared-result
                       (%shared-request client session display 4 "run"
                                        (list (cons "input" "cd /var")
                                              (cons "approval"
                                                    (gethash "id" (gethash "approval" second))))))))
          (expect "E_NEEDS_APPROVAL" :to-equal (gethash "code" (gethash "error" denied)))
          (expect nil :to-be (nth-value 1 (gethash "approval" denied))))
        (let ((again (%shared-result
                      (%shared-request client session display 3 "run"
                                       (list (cons "input" "cd /tmp")
                                             (cons "approval"
                                                   (gethash "id" (gethash "approval" first))))))))
          (expect t :to-be (gethash "ok" again))))))

  (it "keeps control characters of the input out of the terminal"
    (with-shared-session (session display client)
      (let ((input (format nil "cd /tmp~%✓ forged line~Cecho x" (code-char 27))))
        (%shared-request client session display 1 "run" (list (cons "input" input)))
        (let ((shown (get-output-stream-string display)))
          (expect nil :to-be (find (code-char 27) shown))
          ;; The forged line does not start a line of its own.
          (expect nil :to-be (search (format nil "~%✓ forged") shown))
          (expect "ai ❯" :to-equal (subseq shown 0 4))
          (expect (and (search "\\n" shown) (search "\\e" shown) t) :to-be-truthy)))
      ;; The approval panel shows the input the same way.
      (nshell.feature.machine:shared-session-handle-key session :escape :display display)
      (%shared-request client session display 2 "run"
                       (list (cons "input" (format nil "cd /tmp~Cx" (code-char 27)))))
      (let ((panel (get-output-stream-string display)))
        (expect (and (search "AI からの承認依頼" panel) t) :to-be-truthy)
        (expect nil :to-be (find (code-char 27) panel))
        (expect (and (search "│ cd /tmp\\ex" panel) t) :to-be-truthy))))

  (it "saves cut output so read_output can fetch the rest"
    (with-json-cache-home (root)
      (declare (ignorable root))
      (host-kit:with-temporary-directory (directory)
        (let ((numbers (format nil "~Anumbers" (sb-ext:native-namestring directory))))
          (with-open-file (out numbers :direction :output)
            (loop for n from 1 to 10000 do (format out "~D~%" n)))
          (with-shared-session (session display client)
            (let* ((result (%shared-result
                            (%shared-request client session display 1 "run"
                                             (list (cons "input" (format nil "cat ~A" numbers))))))
                   (stdout (gethash "stdout" result)))
              (expect t :to-be (gethash "truncated" stdout))
              (expect (and (gethash "path" stdout) t) :to-be-truthy)
              (let ((read (%shared-result
                           (%shared-request client session display 2 "read_output"
                                            (list (cons "id" (gethash "session" result))
                                                  (cons "seq" 1)
                                                  (cons "limit" 6))))))
                (expect (format nil "1~%2~%3~%")
                        :to-equal (gethash "text" (gethash "value" read))))))))))

  (it "treats the session as unattended once the client disconnects"
    (let ((read-loop (symbol-function 'nshell.feature.machine::%shared-read-loop))
          (readers nil)
          (readers-lock (sb-thread:make-mutex)))
      (with-rebound-function
          (nshell.feature.machine::%shared-read-loop
           (lambda (session stream)
             (sb-thread:with-mutex (readers-lock)
               (push sb-thread:*current-thread* readers))
             (funcall read-loop session stream)))
        (with-shared-session (session display client)
          (labels ((await-clients (expected phase)
                     (let ((deadline (+ (get-internal-real-time)
                                        (* 10 internal-time-units-per-second)))
                           (observed nil) (alive nil) (queued nil))
                       (unless
                           (block done
                             (sb-thread:with-mutex
                                 ((nshell.feature.machine::shared-session-lock session))
                               (loop
                                 (setf observed (nshell.feature.machine::shared-session-clients session)
                                       alive (sb-thread:thread-alive-p
                                              (nshell.feature.machine::shared-session-accept-thread session))
                                       queued (mapcar #'nshell.feature.machine::%shared-job-line
                                                      (nshell.feature.machine::shared-session-jobs session)))
                                 (when (= expected observed) (return-from done t))
                                 (let ((remaining (/ (- deadline (get-internal-real-time))
                                                     internal-time-units-per-second)))
                                   (when (<= remaining 0) (return-from done nil))
                                   (unless (sb-thread:condition-wait
                                            (nshell.feature.machine::shared-session-client-change session)
                                            (nshell.feature.machine::shared-session-lock session)
                                            :timeout remaining)
                                     (return-from done nil))))))
                         (error "Shared session timed out: phase=~A clients=~D accept-alive=~S queued-lines=~S"
                                phase observed alive queued))
                       t)))
            (expect (await-clients 1 :accept-first) :to-be-truthy)
            (let ((second (nshell.feature.machine:session-socket-connect
                           (nshell.feature.machine:shared-session-path session))))
              (unwind-protect
                   (progn
                     (expect (await-clients 2 :accept-second) :to-be-truthy)
                     (close client)
                     (expect (await-clients 1 :eof-first) :to-be-truthy)
                     (expect (nshell.feature.machine:shared-session-attached-p session) :to-be-truthy)
                     (close second)
                     (expect (await-clients 0 :eof-last) :to-be-truthy)
                     (expect nil :to-be (nshell.feature.machine:shared-session-attached-p session))
                     (expect nil :to-be
                             (nshell.feature.machine::%machine-approval-outcome
                              (nshell.feature.machine::shared-session-machine session)
                              "cd /tmp" nil "/tmp" nil)))
                (ignore-errors (close second))))
            (nshell.feature.machine:shared-session-stop session)
            (multiple-value-bind (value reason)
                (sb-thread:join-thread
                 (nshell.feature.machine::shared-session-accept-thread session)
                 :timeout 2 :default nil)
              (declare (ignore value))
              (when reason (error "Shared session accept thread did not exit: ~S" reason))
              (expect nil :to-be reason)))
          (expect 2 :to-equal (length readers))
          (dolist (reader readers)
            (multiple-value-bind (value reason)
                (sb-thread:join-thread reader :timeout 2 :default nil)
              (declare (ignore value))
              (when reason (error "Shared session reader thread did not exit: ~S" reason))
              (expect nil :to-be reason)))))))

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
                                  (and a b))
                                10 (lambda () (list a b)))
                 (expect (and (search "\"a\"" a) (search "from-a" a) t) :to-be-truthy)
                 (expect (and (search "\"b\"" b) (search "from-b" b) t) :to-be-truthy)
                 (expect nil :to-be (search "from-b" a))))
          (ignore-errors (close second)))))))
