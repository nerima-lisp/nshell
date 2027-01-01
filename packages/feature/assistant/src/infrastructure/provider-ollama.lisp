(in-package #:nshell.feature.assistant)

;;; Ollama adapter over cl-ollama-kit (which sends through cl-http-kit).  The
;;; chat request never carries `tools`, and a reply that carries tool_calls
;;; is rejected.

(defparameter +assistant-ollama-probe-timeout-seconds+ 5)

(defun %assistant-ollama-client (host)
  (ollama-kit:make-client
   :base-url (concatenate 'string (string-right-trim "/" host) "/api")
   :allow-insecure-http t))

(defun %assistant-ollama-plain (response)
  "Decode a cl-ollama-kit RESPONSE into a string-keyed alist."
  (json-kit:parse (json-kit:stringify response)
                  :object-type :alist :array-type :list))

(defun %assistant-ollama-check (host model)
  "Return (values OK-P VERSION CHECKS) for the Ollama provider at HOST."
  (let ((checks nil) (version nil) (client nil))
    (flet ((note (label ok-p detail) (push (list label ok-p detail) checks)))
      (handler-case
          (progn
            (setf client (%assistant-ollama-client host))
            (let ((response (%assistant-ollama-plain
                             (ollama-kit:version
                              client :timeout +assistant-ollama-probe-timeout-seconds+))))
              (if (assistant-ollama-version-ok-p response)
                  (progn
                    (setf version (cdr (assoc "version" response :test #'string=)))
                    (note "/api/version" t version))
                  (note "/api/version" nil
                        (format nil "~a did not answer like Ollama" host))))
            (let ((tags (%assistant-ollama-plain
                         (ollama-kit:list-models
                          client :timeout +assistant-ollama-probe-timeout-seconds+))))
              (cond
                ((null model)
                 (note "model" nil "Ollama needs a model: ai set model <name>"))
                ((assistant-ollama-model-installed-p tags model)
                 (note "model" t model))
                (t
                 (note "model" nil
                       (format nil "~a is not installed; run: ollama pull ~a"
                               model model))))))
        (error (condition)
          (note "connection" nil
                (format nil "cannot reach ~a: ~a" host condition))))
      (when client (ignore-errors (ollama-kit:close-client client))))
    (setf checks (nreverse checks))
    (values (and checks (every #'second checks) t) version checks)))

(defun %assistant-ollama-format ()
  (json-kit:parse (assistant-sidecar-json-schema)))

(defun %assistant-ollama-turn (host model payload turn)
  (let ((client (%assistant-ollama-client host)))
    (unwind-protect
         (handler-case
             (let ((response
                     (%assistant-ollama-plain
                      (ollama-kit:chat
                       client model
                       (list (ollama-kit:make-message
                              "system" (assistant-sidecar-system-prompt))
                             (ollama-kit:make-message
                              "user" (assistant-provider-prompt payload)))
                       :format (%assistant-ollama-format)
                       :think nil
                       :timeout +assistant-oneshot-turn-timeout-seconds+))))
               (multiple-value-bind (proposal usage reason)
                   (assistant-ollama-response-proposal response)
                 (cond
                   (proposal (values proposal usage nil nil))
                   ;; A tool_calls reply is a safety refusal, not a schema slip.
                   ((cdr (assoc "tool_calls"
                                (cdr (assoc "message" response :test #'string=))
                                :test #'string=))
                    (values nil nil reason nil))
                   (t (values nil nil reason t)))))
           (error (condition)
             (unless (assistant-turn-cancelled-p turn)
               (values nil nil (format nil "request to ~a failed: ~a" host condition)
                       nil))))
      (ignore-errors (ollama-kit:close-client client)))))

(defun make-assistant-ollama-boundary (&key host model host-fn model-fn)
  "HOST and MODEL are fixed values; HOST-FN and MODEL-FN, when given, are read
at each turn so a later `ai set` takes effect."
  (flet ((current-host () (if host-fn (funcall host-fn) host))
         (current-model () (if model-fn (funcall model-fn) model)))
    (make-assistant-oneshot-boundary
     :ollama
     (lambda () (%assistant-ollama-check (current-host) (current-model)))
     (lambda (payload turn)
       (%assistant-ollama-turn (current-host) (current-model) payload turn)))))
