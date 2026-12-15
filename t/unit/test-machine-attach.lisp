(in-package #:nshell/test)

;;; ux/U7: `--serve --attach` and `--mcp --attach`.  The test thread plays the
;;; person's REPL and polls the shared session while the AI side runs in a thread.

(describe "attach target"
  (it "takes a path as it is and builds the path of a session id"
    (expect "/run/x/y.sock" :to-equal (nshell.feature.machine:attach-target-path "/run/x/y.sock"))
    (expect "/run/user/7/nshell/s_abc.sock"
            :to-equal (nshell.feature.machine:attach-target-path
                       "s_abc" :path-for-id (lambda (id)
                                              (format nil "/run/user/7/nshell/~A.sock" id)))))

  (it "uses NSHELL_SESSION_SOCKET when no name is given"
    (expect "/run/x/env.sock"
            :to-equal (nshell.feature.machine:attach-target-path
                       t :environment-socket "/run/x/env.sock"
                         :discover (lambda () (list "/other.sock" "/another.sock")))))

  (it "uses the only socket in the session directory"
    (expect "/run/x/one.sock"
            :to-equal (nshell.feature.machine:attach-target-path
                       nil :environment-socket nil
                           :discover (lambda () (list "/run/x/one.sock")))))

  (it "refuses to choose between several sessions or to find none"
    (expect (lambda () (nshell.feature.machine:attach-target-path
                        nil :environment-socket nil
                            :discover (lambda () (list "/a.sock" "/b.sock"))))
            :to-throw)
    (expect (lambda () (nshell.feature.machine:attach-target-path
                        nil :environment-socket "" :discover (lambda () nil)))
            :to-throw)))

(defun %attach-join (session display thread &optional (seconds 20))
  "Poll SESSION until THREAD ends; return its value, or :timeout."
  (let ((deadline (+ (get-internal-real-time) (* seconds internal-time-units-per-second))))
    (loop
      (nshell.feature.machine:shared-session-poll session :display display)
      (unless (sb-thread:thread-alive-p thread)
        (return (sb-thread:join-thread thread :default :failed)))
      (when (> (get-internal-real-time) deadline) (return :timeout))
      (sleep 0.01))))

(describe "attached machine servers"
  (it "relays --serve lines to the shared session and back"
    (with-shared-session (session display client)
      (let* ((output (make-string-output-stream))
             (thread (sb-thread:make-thread
                      (lambda ()
                        (nshell.feature.machine:run-attach-proxy
                         (nshell.feature.machine:shared-session-path session)
                         :input (make-string-input-stream
                                 (format nil "{\"id\":7,\"method\":\"run\",\"params\":{\"input\":\"echo via-proxy\"}}~%"))
                         :output output)))))
        (expect 0 :to-be (%attach-join session display thread))
        (let ((line (get-output-stream-string output)))
          (expect (and (search "\"id\":7" line) (search "via-proxy" line) t) :to-be-truthy))
        (expect (and (search "ai ❯ echo via-proxy" (get-output-stream-string display)) t)
              :to-be-truthy))))

  (it "reports an unreachable session on the error stream and exits 1"
    (let ((errors (make-string-output-stream)))
      (expect 1 :to-be (nshell.feature.machine:run-attach-proxy
                        "/nonexistent/nshell.sock"
                        :input (make-string-input-stream "") :error-output errors))
      (expect (and (search "nshell:" (get-output-stream-string errors)) t) :to-be-truthy)))

  (it "answers an MCP tool call through the shared session"
    (with-shared-session (session display client)
      (let* ((output (make-string-output-stream))
             (thread (sb-thread:make-thread
                      (lambda ()
                        (nshell.feature.machine:run-mcp-server
                         :attach (nshell.feature.machine:shared-session-path session)
                         :input (make-string-input-stream
                                 (format nil "{\"jsonrpc\":\"2.0\",\"id\":1,\"method\":\"tools/call\",\"params\":{\"name\":\"run\",\"arguments\":{\"input\":\"echo via-mcp\"}}}~%"))
                         :output output)))))
        (expect 0 :to-be (%attach-join session display thread))
        (let ((line (get-output-stream-string output)))
          (expect (and (search "via-mcp" line) (search "\"isError\":false" line) t)
                  :to-be-truthy)))))

  (it "exits 1 when the MCP server cannot reach the session"
    (let ((errors (make-string-output-stream)))
      (expect 1 :to-be (nshell.feature.machine:run-mcp-server
                        :attach "/nonexistent/nshell.sock"
                        :input (make-string-input-stream "") :error-output errors)))))
