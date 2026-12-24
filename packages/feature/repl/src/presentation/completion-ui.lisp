(in-package #:nshell.presentation)


(defun %candidate-display-text (candidate)
  "Return the text CANDIDATE renders with, appending a trailing slash to a
directory candidate that does not already end in one."
  (let ((text (%candidate-text candidate)))
    (if (eq (%candidate-kind candidate) :directory)
        (if (and (plusp (length text))
                 (char= (char text (1- (length text))) #\/))
            text
            (concatenate 'string text "/"))
        text)))

(defun %write-styled (text role theme &optional (stream *standard-output*))
  "Write TEXT to STREAM wrapped in THEME's ROLE prefix, resetting afterward.
Writes only TEXT when the role has no styling for THEME."
  (let ((prefix (theme-color->ansi theme role)))
    (if (string= prefix "")
        (write-string text stream)
        (progn
          (write-string prefix stream)
          (write-string text stream)
          (nshell.infrastructure.terminal:ansi-reset-style stream)))))

(defun %format-candidate (candidate)
  (let ((text (%candidate-display-text candidate))
        (description (%candidate-description candidate)))
    (if (and description (plusp (length description)))
        (format nil "~a (~a)" text description)
        text)))

(defun %format-candidate-styled (candidate theme &optional (common-prefix "") (background "") max-width)
  (let* ((text (%candidate-display-text candidate))
         (full-text (%format-candidate candidate))
         (visible-text (if max-width (%truncate-string-to-width full-text max-width) full-text))
         (visible-name (if max-width (%truncate-string-to-width text max-width) text))
         (visible-description (subseq visible-text (length visible-name)))
         (prefix-limit (if (and (plusp (length common-prefix))
                                (<= (length common-prefix) (length text))
                                (string= common-prefix text :end2 (length common-prefix)))
                           (min (length common-prefix) (length visible-name)) 0))
         (prefix-length (loop with length = 0
                              for grapheme in (cl-tty-kit:string-graphemes visible-name)
                              for next = (+ length (length grapheme))
                              while (<= next prefix-limit)
                              do (setf length next)
                              finally (return length))))
    (with-output-to-string (out)
      (write-string background out)
      (when (plusp prefix-length)
        (%write-styled (subseq visible-name 0 prefix-length) :completion-command theme out)
        (write-string background out))
      (write-string (subseq visible-name prefix-length) out)
      (when (plusp (length visible-description))
        (%write-styled visible-description :completion-description theme out)
        (write-string background out)))))

(defun %pad-to-visible-width (text width)
  "Right-pad TEXT with spaces to occupy WIDTH terminal columns, leaving it
unchanged when it is already at least that wide."
  (let ((padding (- width (nshell.infrastructure.terminal:string-display-width text))))
    (if (plusp padding)
        (concatenate 'string text (make-string padding :initial-element #\Space))
        text)))

(defun %pad-styled-cell (styled-text plain-text width)
  "Right-pad STYLED-TEXT to WIDTH columns, measuring visible width from
PLAIN-TEXT since STYLED-TEXT carries SGR bytes that are not visible columns."
  (let ((visible (nshell.infrastructure.terminal:string-display-width plain-text)))
    (if (>= visible width)
        styled-text
        (concatenate (quote string) styled-text
                     (make-string (- width visible) :initial-element #\Space)))))

(defun %write-selected-candidate (candidate visible-text width theme common-prefix &optional marker-p)
  (let* ((background (theme-color->ansi theme :completion-selected))
         (marker (if (and marker-p (string= background ""))
                     ;; Keep a blank before the next cell.
                     (cond ((>= (- width (nshell.infrastructure.terminal:string-display-width
                                          visible-text))
                                3)
                            "► ")
                           ((> width 1) "►")
                           (t ""))
                     ""))
         (content-width (max 0 (- width (length marker))))
         (visible (if (plusp content-width) (%truncate-string-to-width visible-text content-width) ""))
         (styled (let ((style (nshell.domain.configuration:theme-style theme :completion-selected))) (if (and style (nshell.domain.configuration:text-style-reverse style) (plusp (length background))) (concatenate (quote string) background visible) (%format-candidate-styled candidate theme common-prefix background (nshell.infrastructure.terminal:string-display-width visible))))))
    (write-string marker)
    (write-string (%pad-styled-cell styled visible content-width))
    (unless (string= background "")
      (nshell.infrastructure.terminal:ansi-reset-style))))

(defun %compute-columns (candidates &key (terminal-width (terminal-width)) (padding 2))
  (let* ((padding (min padding (max 0 (1- terminal-width))))
         (max-cell-width (max 1 (- terminal-width padding)))
         (max-width (if candidates
                        (min max-cell-width
                             (loop for candidate in candidates
                                   maximize (nshell.infrastructure.terminal:string-display-width
                                             (%format-candidate candidate))))
                        1))
         (column-width (+ max-width padding))
         (columns (max 1 (min (length candidates)
                              (floor terminal-width column-width)))))
    (values columns column-width)))

(defun %completion-footer-visible-p (candidate-count footer-p max-rows)
  (and footer-p
       (or (null max-rows)
           (and (plusp max-rows)
                (or (> max-rows 1)
                    (zerop candidate-count))))))
(defun %completion-preview-visible-lines (preview-lines candidate-count footer-p max-rows)
  (if (or (null preview-lines)
          (zerop candidate-count))
      nil
      (let* ((preview-limit
               (if max-rows
                   (max 0
                        (- max-rows
                           (if (plusp candidate-count) 1 0)
                           (if (%completion-footer-visible-p
                                candidate-count footer-p max-rows)
                               1
                               0)))
                   (length preview-lines))))
        (subseq preview-lines
                0
                (min (length preview-lines) preview-limit)))))
(defun %completion-render-line-count (columns candidates &key max-rows footer-p preview-lines)
  (let* ((candidate-count (length candidates))
         (visible-preview-lines
           (%completion-preview-visible-lines
            preview-lines candidate-count footer-p max-rows))
         (candidate-max-rows
           (and max-rows
                (max 0 (- max-rows (length visible-preview-lines)))))
         (total-rows
           (if (plusp candidate-count)
               (ceiling candidate-count columns)
               0))
         (footer-lines
           (if (%completion-footer-visible-p
                candidate-count footer-p candidate-max-rows)
               1
               0))
         (content-limit
           (if candidate-max-rows
               (max 0 (- candidate-max-rows footer-lines))
               total-rows)))
    (+ (min total-rows content-limit)
       footer-lines
       (length visible-preview-lines))))

(progn
  (defun %completion-side-preview-p (candidates preview-lines terminal-width)
    (and candidates preview-lines (>= terminal-width 40)))
  (defun %completion-side-preview-count (candidates preview-lines max-rows footer)
    (let* ((footer-p (%completion-footer-visible-p (length candidates) footer max-rows))
           (available (if max-rows
                          (max 0 (- max-rows (if footer-p 1 0)))
                          (max (length candidates) (length preview-lines))))
           (body (min available (max (length candidates) (length preview-lines)))))
      (+ body (if footer-p 1 0))))
  (defun %render-completion-side-preview (candidates selected-index terminal-width theme max-rows footer preview-lines common-prefix)
    (let* ((count (length candidates))
           (common-prefix (or common-prefix ""))
           (footer-p (%completion-footer-visible-p count footer max-rows))
           (line-count (%completion-side-preview-count candidates preview-lines max-rows footer))
           (body-rows (- line-count (if footer-p 1 0)))
           (selected (if (and (integerp selected-index) (<= 0 selected-index) (< selected-index count))
                         selected-index 0))
           (start (max 0 (min (max 0 (- count body-rows))
                              (- selected (floor (max 0 (1- body-rows)) 2)))))
           (available-width (max 0 (- (1- terminal-width)
                                      (nshell.infrastructure.terminal:string-display-width " │ "))))
           (left-width (floor available-width 2))
           (right-width (- available-width left-width)))
      (when (plusp line-count)
        (format t "~%")
        (loop for row below body-rows
              for index = (+ start row)
              for candidate = (and (< index count) (nth index candidates))
              for preview = (nth row preview-lines)
              do (let* ((item (if candidate (%format-candidate candidate) ""))
                        (text (%pad-to-visible-width (%truncate-string-to-width item left-width) left-width)))
                   (cond
                     ((and candidate (= index selected))
                      (%write-selected-candidate candidate (%truncate-string-to-width item left-width) left-width theme common-prefix))
                     (candidate
                      (let ((visible (%truncate-string-to-width item left-width)))
                        (write-string (%pad-styled-cell
                                       (%format-candidate-styled candidate theme common-prefix "" left-width)
                                       visible left-width))))
                     (t (write-string text)))
                   (format t " │ ~a~%" (%truncate-string-to-width (or preview "") right-width))))
        (when footer-p
          (format t "~a~%" (%truncate-string-to-width footer terminal-width))))
      line-count)))
(defun completion-render-line-count (candidates
                                      &key
                                        (terminal-width (terminal-width))
                                        max-rows
                                        footer-p
                                        preview-lines)
  (progn
  (when (%completion-side-preview-p candidates preview-lines terminal-width)
    (return-from completion-render-line-count
      (%completion-side-preview-count candidates preview-lines max-rows footer-p)))
  (multiple-value-bind (columns)
      (%compute-columns candidates :terminal-width terminal-width)
    (%completion-render-line-count columns
                                   candidates
                                   :max-rows max-rows
                                   :footer-p footer-p
                                   :preview-lines preview-lines))))

(defun render-completions (candidates &key selected-index (terminal-width (terminal-width))
                           (theme (nshell.domain.configuration:default-theme))
                           max-rows footer empty-message preview-lines selection-marker-p scroll-row
                           (common-prefix (completion-common-prefix candidates)))
  (progn
  (when (%completion-side-preview-p candidates preview-lines terminal-width)
    (return-from render-completions
      (%render-completion-side-preview candidates selected-index terminal-width theme max-rows footer preview-lines common-prefix)))
  (multiple-value-bind (columns column-width)
      (%compute-columns candidates :terminal-width terminal-width)
    (let* ((candidate-count (length candidates))
           (common-prefix (or common-prefix ""))
           (visible-preview-lines
             (%completion-preview-visible-lines
              preview-lines candidate-count footer max-rows))
           (candidate-max-rows
             (and max-rows
                  (max 0 (- max-rows (length visible-preview-lines)))))
           (footer-visible-p
             (%completion-footer-visible-p
              candidate-count footer candidate-max-rows))
           (total-rows (if (plusp candidate-count)
                           (ceiling candidate-count columns)
                           0))
           (content-budget (if candidate-max-rows
                               (max 0 (- candidate-max-rows
                                         (if footer-visible-p 1 0)))
                             (max total-rows (if empty-message 1 0))))
           (visible-rows (min total-rows content-budget))
           (selected-index (and (integerp selected-index)
                                (<= 0 selected-index)
                                (< selected-index candidate-count)
                                selected-index))
           (selected-row (if selected-index
                             (floor selected-index columns)
                             0))
           (start-row
             (if (plusp visible-rows)
                 (let ((maximum (max 0 (- total-rows visible-rows))))
                   (if (integerp scroll-row)
                       (let ((old (max 0 (min maximum scroll-row))))
                         (cond ((null selected-index) old)
                               ((< selected-row old) selected-row)
                               ((>= selected-row (+ old visible-rows))
                                (min maximum (1+ (- selected-row visible-rows))))
                               (t old)))
                       (max 0 (min maximum (- selected-row (floor (1- visible-rows) 2))))))
                 0))
           (empty-row-p (and (zerop candidate-count)
                             empty-message
                             (plusp content-budget)))
           (rendered-lines (+ visible-rows
                              (if empty-row-p 1 0)
                              (length visible-preview-lines)
                              (if footer-visible-p 1 0)))
           (content-width (max 1
                               (- column-width
                                  (min 2 (max 0 (1- terminal-width)))))))
      (when (plusp rendered-lines)
        (format t "~%")
        (when (plusp candidate-count)
          (loop for row from start-row below (+ start-row visible-rows)
                do (progn
                     (loop for index from (* row columns)
                           below (min candidate-count (* (1+ row) columns))
                           for candidate = (nth index candidates)
                           for item = (%format-candidate candidate)
                           for visible-item = (%truncate-string-to-width
                                               item content-width)
                           do (if (eql index selected-index)
                                  (%write-selected-candidate candidate visible-item column-width theme common-prefix selection-marker-p)
                                  (write-string
                                   (%pad-styled-cell
                                    (%format-candidate-styled candidate theme common-prefix "" content-width)
                                    visible-item column-width))))
                     (format t "~%"))))
        (when empty-row-p
          (format t "~a~%"
                  (%truncate-string-to-width empty-message terminal-width)))
        (dolist (line visible-preview-lines)
          (format t "~a~%"
                  (%truncate-string-to-width line terminal-width)))
        (when footer-visible-p
          (format t "~a~%"
                  (%truncate-string-to-width footer terminal-width)))
        (values rendered-lines start-row))))))
