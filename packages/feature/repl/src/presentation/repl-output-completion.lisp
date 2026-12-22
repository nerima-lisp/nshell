;;; REPL completion output helpers
(in-package #:nshell.presentation)

(defun reset-rendered-completion-state ()
  (setf *completion-rendered-lines* 0))

(defun %render-completions-below-prompt (candidates &key selected-index)
  (%render-transient-output-below-prompt
   (lambda ()
     (render-completions candidates :selected-index selected-index
                                     :theme (nshell.domain.configuration:config-theme *config*)))))

(defun %delete-preview-image (stream id)
  (unwind-protect
       (format stream "~c_Ga=d,d=I,i=~d,q=2" #\Esc id)
    (sb-sys:without-interrupts
      (format stream "~c\\" #\Esc)
      (finish-output stream))))

(defun %display-preview-image (stream image protocol columns id)
  (let ((completed nil))
    (unwind-protect
         (progn
           (when (eq protocol :kitty)
             (setf *preview-image-id* id *preview-image-visible-p* t))
           (setf completed (%write-preview-image stream image protocol columns id)))
      (unless completed
        (when (eq protocol :kitty)
          (sb-sys:without-interrupts
            (unwind-protect (%delete-preview-image stream id)
              (setf *preview-image-visible-p* nil))))))))

(defun %clear-preview-image ()
  (when (and *preview-image-visible-p* *preview-image-id*
             *interactive-terminal-installed-p*
             (interactive-stream-p *standard-output*))
    (unwind-protect (%delete-preview-image *standard-output* *preview-image-id*)
      (setf *preview-image-visible-p* nil))))

(defun clear-rendered-completions ()
  (%restore-fish-completion-focus)
  (%clear-preview-image)
  (when (> *completion-rendered-lines* 0)
    (%clear-rendered-transient-output *completion-rendered-lines*)
    (reset-rendered-completion-state)))
