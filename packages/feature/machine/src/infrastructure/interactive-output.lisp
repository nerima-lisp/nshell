(in-package #:nshell.feature.machine)

(defstruct interactive-output-part
  (buffer (make-array 0 :element-type 'character :adjustable t :fill-pointer 0))
  (bytes 0 :type (integer 0 *))
  (start 0 :type (integer 0 *))
  (marker-window "" :type string)
  (sensitive-p nil)
  (truncated-p nil))

(defstruct (interactive-output-collector
            (:constructor %make-interactive-output-collector))
  root private-p max-bytes session
  (sequence 0 :type (integer 0 *))
  (names nil :type list)
  (merged-p nil)
  (skip-finish-p nil)
  (stdout (make-interactive-output-part) :type interactive-output-part)
  (stderr (make-interactive-output-part) :type interactive-output-part)
  (lock (sb-thread:make-mutex :name "interactive output collector")))

(defun make-interactive-output-collector (&key (root (output-store-root))
                                               private-p
                                               (max-bytes +default-max-output-bytes+))
  (check-type root string)
  (check-type max-bytes (integer 1 32768))
  (%make-interactive-output-collector :root root :private-p private-p
                                     :max-bytes max-bytes))

(defun interactive-output-begin (collector)
  (sb-thread:with-mutex ((interactive-output-collector-lock collector))
    (setf (interactive-output-collector-merged-p collector) nil)
    (dolist (part (list (interactive-output-collector-stdout collector)
                        (interactive-output-collector-stderr collector)))
      (setf (fill-pointer (interactive-output-part-buffer part)) 0
            (interactive-output-part-bytes part) 0
            (interactive-output-part-start part) 0
            (interactive-output-part-marker-window part) ""
            (interactive-output-part-sensitive-p part) nil
            (interactive-output-part-truncated-p part) nil))))

(defun interactive-output-mark-merged (collector)
  (sb-thread:with-mutex ((interactive-output-collector-lock collector))
    (setf (interactive-output-collector-merged-p collector) t)))

(defun %interactive-output-mark-sensitive (part character)
  (let* ((marker "-----BEGIN ")
         (window (concatenate 'string (interactive-output-part-marker-window part)
                              (string character)))
         (window (if (> (length window) (length marker)) (subseq window 1) window)))
    (setf (interactive-output-part-marker-window part) window)
    (when (string= window marker)
      (setf (interactive-output-part-sensitive-p part) t))))

(defun %interactive-output-append-tail (collector part character bytes)
  (let ((buffer (interactive-output-part-buffer part))
        (maximum (interactive-output-collector-max-bytes collector)))
    (%interactive-output-mark-sensitive part character)
    (if (> bytes maximum)
        (setf (fill-pointer buffer) 0
              (interactive-output-part-start part) 0
              (interactive-output-part-bytes part) 0
              (interactive-output-part-truncated-p part) t)
        (progn
          (loop while (> (+ bytes (interactive-output-part-bytes part)) maximum)
                do (decf (interactive-output-part-bytes part)
                         (length (nshell.util:utf-8-octets
                                  (string (char buffer (interactive-output-part-start part))))))
                   (incf (interactive-output-part-start part))
                   (setf (interactive-output-part-truncated-p part) t))
          (when (>= (interactive-output-part-start part) maximum)
            (let ((start (interactive-output-part-start part)))
              (replace buffer buffer :start1 0 :start2 start)
              (decf (fill-pointer buffer) start)
              (setf (interactive-output-part-start part) 0)))
          (vector-push-extend character buffer)
          (incf (interactive-output-part-bytes part) bytes)))))

(defun interactive-output-append (collector text &key (stream :stdout))
  (check-type text string)
  (let ((part (ecase stream
                (:stdout (interactive-output-collector-stdout collector))
                (:stderr (interactive-output-collector-stderr collector)))))
    (sb-thread:with-mutex ((interactive-output-collector-lock collector))
      (unless (or (interactive-output-collector-private-p collector)
                  (and (eq stream :stdout) (interactive-output-part-truncated-p part)
                       (not (interactive-output-collector-merged-p collector))))
        (loop for character across text
              for bytes = (length (nshell.util:utf-8-octets (string character)))
              do (if (or (eq stream :stderr)
                         (interactive-output-collector-merged-p collector))
                     (%interactive-output-append-tail collector part character bytes)
                   (if (> (+ bytes (interactive-output-part-bytes part))
                        (interactive-output-collector-max-bytes collector))
                     (progn (setf (interactive-output-part-truncated-p part) t)
                            (return))
                     (progn
                       (vector-push-extend character (interactive-output-part-buffer part))
                       (incf (interactive-output-part-bytes part) bytes)))))))))

(defun %interactive-output-prefix (text max-bytes)
  (let ((bytes 0))
    (loop for character across text
          for index from 0
          for size = (length (nshell.util:utf-8-octets (string character)))
          when (> (+ bytes size) max-bytes) do (return (subseq text 0 index))
          do (incf bytes size)
          finally (return text))))

(defun %interactive-output-remove-partial-secret (text denylist-values)
  (let ((longest 0))
    (dolist (secret denylist-values)
      (when (and (stringp secret) (plusp (length secret)))
        (loop for size from 1 to (min (length text) (1- (length secret)))
              when (and (> size longest)
                        (string= text secret :start1 (- (length text) size) :end2 size))
                do (setf longest size))))
    (subseq text 0 (- (length text) longest))))

(defun %interactive-output-normalize-crlf (text)
  (with-output-to-string (out)
    (loop for index from 0 below (length text)
          for char = (char text index)
          do (if (and (char= char #\Return)
                      (< (1+ index) (length text))
                      (char= (char text (1+ index)) #\Newline))
                 (progn (write-char #\Newline out) (incf index))
                 (write-char char out)))))

(defun %interactive-output-redaction-probe (text)
  (with-output-to-string (out)
    (loop with index = 0
          while (< index (length text))
          for char = (char text index)
          for code = (char-code char)
          do (cond
               ((= code #x1b)
                (cond ((>= (1+ index) (length text)) (incf index))
                      ((char= (char text (1+ index)) #\[)
                       (setf index (%skip-csi text (+ index 2))))
                      ((member (char text (1+ index)) '(#\] #\P #\X #\^ #\_ #\\))
                       (incf index 2))
                      (t (incf index))))
               ((= code #x9b) (setf index (%skip-csi text (1+ index))))
               ((or (< code #x20) (<= #x7f code #x9f))
                (when (member code '(#x09 #x0a)) (write-char char out))
                (incf index))
               (t (write-char char out) (incf index))))))

(defun %interactive-output-part-text (collector part stream denylist-values)
    (let* ((buffer (interactive-output-part-buffer part))
           (start (interactive-output-part-start part))
           (start (if (and (or (eq stream :stderr) (interactive-output-collector-merged-p collector))
                           (interactive-output-part-truncated-p part))
                      (if (interactive-output-part-sensitive-p part)
                          (length buffer)
                          (let ((newline (position #\Newline buffer :start start)))
                            (if newline (1+ newline) (length buffer))))
                      start))
           (raw (nshell.util:normalize-raw-bytes (subseq buffer start)))
           (raw (if (interactive-output-collector-merged-p collector)
                    (%interactive-output-normalize-crlf raw)
                    raw))
           (probe (and (interactive-output-collector-merged-p collector)
                       (%interactive-output-redaction-probe raw)))
           (rendered (and probe (clean-output-text raw)))
           (safe-raw-p
             (and probe
                  (string= (string-right-trim '(#\Newline) probe)
                           (string-right-trim '(#\Newline) (nshell.feature.assistant:redact-lines probe :denylist-values denylist-values)))
                  (string= (string-right-trim '(#\Newline) rendered)
                           (string-right-trim '(#\Newline) (nshell.feature.assistant:redact-lines rendered :denylist-values denylist-values)))))
           (clean (if safe-raw-p raw (clean-output-text raw)))
           (clean (if (and (eq stream :stdout) (interactive-output-part-truncated-p part))
                      (%interactive-output-remove-partial-secret clean denylist-values)
                      clean))
           (text (nshell.feature.assistant:redact-lines clean :denylist-values denylist-values))
           (text (if (and (plusp (length text)) (plusp (length clean))
                          (char= (char clean (1- (length clean))) #\Newline))
                     (concatenate 'string text (string #\Newline))
                     text)))
      (%interactive-output-prefix text (interactive-output-collector-max-bytes collector))))

(defun interactive-output-detach (collector)
  (make-interactive-output-collector
   :root (interactive-output-collector-root collector)
   :private-p (interactive-output-collector-private-p collector)
   :max-bytes (interactive-output-collector-max-bytes collector)))

(defun interactive-output-publish (collector source &key denylist-values)
  (unless (or (interactive-output-collector-private-p collector)
              (interactive-output-collector-private-p source))
    (let ((session nil) (written nil))
      (sb-thread:with-mutex ((interactive-output-collector-lock collector))
        (setf session
              (if (interactive-output-collector-session collector)
                  (reopen-output-session (interactive-output-collector-session collector)
                                         :root (interactive-output-collector-root collector))
                  (setf (interactive-output-collector-session collector)
                        (open-output-session :root (interactive-output-collector-root collector)))))
        (when session
          (let* ((number (incf (interactive-output-collector-sequence collector)))
                 (stdout-name (format nil "interactive-~d.txt" number))
                 (stderr-name (format nil "interactive-~d.stderr.txt" number)))
            (flet ((write-parts ()
                     (and (output-session-write
                           session stdout-name
                           (%interactive-output-part-text source (interactive-output-collector-stdout source) :stdout denylist-values))
                          (output-session-write
                           session stderr-name
                           (%interactive-output-part-text source (interactive-output-collector-stderr source) :stderr denylist-values)))))
              (setf written
                    (if (eq collector source)
                        (write-parts)
                        (sb-thread:with-mutex ((interactive-output-collector-lock source))
                          (write-parts)))))
            (when written
              (push (list stdout-name stderr-name (interactive-output-collector-merged-p source))
                    (interactive-output-collector-names collector))
              (when (> (length (interactive-output-collector-names collector)) 100)
                (setf (cdr (nthcdr 99 (interactive-output-collector-names collector))) nil))))))
      (when written
        (prune-output-sessions :root (interactive-output-collector-root collector)
                               :except session))
      written)))

(defun interactive-output-skip-finish (collector)
  (sb-thread:with-mutex ((interactive-output-collector-lock collector))
    (setf (interactive-output-collector-skip-finish-p collector) t)))

(defun interactive-output-finish (collector &key denylist-values)
  (let ((skip-p (sb-thread:with-mutex ((interactive-output-collector-lock collector))
                  (prog1 (interactive-output-collector-skip-finish-p collector)
                    (setf (interactive-output-collector-skip-finish-p collector) nil)))))
    (or skip-p (interactive-output-publish collector collector :denylist-values denylist-values))))

(defun interactive-output-read (collector index &key (stream :stdout))
  (check-type index (integer 1 *))
  (let* ((names (nth (1- index) (interactive-output-collector-names collector)))
        (name (ecase stream
                (:stdout (first names))
                (:stderr (second names))
                (:diagnostic (if (third names) (first names) (second names)))))
        (session (interactive-output-collector-session collector)))
    (when (and name session)
      (handler-case
          (read-saved-output (output-session-id session) name
                             :root (interactive-output-collector-root collector))
        (saved-output-missing () nil)))))
