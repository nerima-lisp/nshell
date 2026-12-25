; Input state copy-with-overrides: the public COPY-INPUT-STATE-WITH API.
(in-package #:nshell.presentation)

(defmacro define-input-state-copy ()
  (let ((names (mapcar #'first +input-state-fields+)))
    `(defun copy-input-state-with
         (state &key ,@(loop for name in names
                             collect `(,name nil ,(%input-state-supplied-name name))))
       (declare (ignorable ,@(mapcar #'%input-state-supplied-name names)))
       (let* ((old-buffer (input-state-buffer state))
              (old-cursor (input-state-cursor-pos state))
              (new-buffer (or buffer old-buffer))
              (new-cursor (clamp-cursor (or cursor-pos old-cursor) new-buffer)))
         (make-input-state
          ,@(loop for (name nil nil rule) in +input-state-fields+
                  collect (intern (string name) :keyword)
                  collect (%input-state-copy-form name rule)))))))

(define-input-state-copy)

(defun normalize-input-state (state)
  (copy-input-state-with
   state
   :buffer (input-state-buffer state)
   :cursor-pos (clamp-cursor (input-state-cursor-pos state)
                             (input-state-buffer state))))
