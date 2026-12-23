(in-package #:nshell.presentation)

(defvar *file-picker-worker* nil)

(defun %active-matching-delimiter-spans (&optional provided-scan-result)
  (when *input-state*
    (let* ((source (input-state-buffer *input-state*))
           (cursor (input-state-cursor-pos *input-state*)))
      (unless (and (integerp cursor)
                   (<= 0 cursor (length source))
                   (or (= cursor (length source))
                       (not (find (char source cursor) "()"))))
        (let* ((scan-result
                 (or provided-scan-result
                     (%repl-input-scan-result
                      source
                      cursor
                      (%repl-reader-context-for-source source))))
               (pair
                 (find-if
                  (lambda (candidate)
                    (or (= cursor
                           (first
                            (nshell.domain.parsing:delimiter-pair-open-span
                             candidate)))
                        (= cursor
                           (first
                            (nshell.domain.parsing:delimiter-pair-close-span
                             candidate)))))
                  (nshell.domain.parsing:scan-result-delimiter-pairs
                   scan-result))))
          (when pair
            (list (nshell.domain.parsing:delimiter-pair-open-span pair)
                  (nshell.domain.parsing:delimiter-pair-close-span pair))))))))

(defun %completion-pager-row-budget ()
  (let ((terminal-rows
          (handler-case
              (multiple-value-bind (rows columns)
                  (nshell.infrastructure.acl:get-terminal-size)
                (declare (ignore columns))
                (if (and (numberp rows) (plusp rows)) rows 24))
            (error () 24))))
    (max 0 (- terminal-rows (or *prompt-rendered-lines* 0) 1
              (if *status-line-rendered-p* 1 0)))))
(defvar *completion-preview-image-cache* nil)

(defun %cached-preview-image (path)
  (let ((stamp (ignore-errors (nshell.infrastructure.acl::path-stat-stamp path))))
    (if (and stamp *completion-preview-image-cache*
             (equal (list path stamp) (subseq *completion-preview-image-cache* 0 2)))
        (third *completion-preview-image-cache*)
        (let ((image (nshell.infrastructure.acl::read-preview-image path)))
          (setf *completion-preview-image-cache*
                (and stamp (list path stamp image)))
          image))))

(defun %candidate-preview-lines (candidate input cursor width)
  (setf *completion-preview-image* nil)
  (when (eq (%candidate-kind candidate) :file)
    (let ((image (%cached-preview-image (%candidate-text candidate))))
      (when image
        (setf *completion-preview-image* image)
        (return-from %candidate-preview-lines
          (list (%image-preview-fallback (%candidate-text candidate) image))))))
  (let* ((kind (%candidate-kind candidate))
         (text (%candidate-text candidate))
         (description (%candidate-description candidate))
         (contents
           (cond
             ((eq kind :file)
              (nshell.infrastructure.acl:read-regular-file-bytes text 4096))
             ((and (eq kind :command) (equal description "branch"))
              (multiple-value-bind (output code)
                  (nshell.infrastructure.acl:%run-git
                   (boundary-current-directory)
                   (list "log" "-1" "--format=%h %s" "--end-of-options"
                         (concatenate (quote string) "refs/heads/" text))
                   :timeout-seconds 0.2)
                (when (zerop code)
                  (sb-ext:string-to-octets (subseq output 0 (min 4096 (length output)))
                                           :external-format :utf-8))))
             ((and (eq kind :option) (plusp (length text)) (char= (char text 0) #\-))
              (let* ((context (nshell.domain.completion:completion-context-for
                               (subseq input 0 (min cursor (length input)))))
                     (command (nshell.domain.completion:completion-context-command context))
                     (groups (and *kb* (stringp command)
                                  (nshell.domain.completion:kb-command-exclusive-options *kb* command)))
                     (peers (remove-duplicates
                             (loop for group in groups
                                   when (member text group :test (function string=))
                                     append (remove text group :test (function string=)))
                             :test (function string=)))
                     (preview (format nil "~a~@[~%Exclusive: ~{~a~^, ~}~]"
                                      (or description "") peers)))
                (sb-ext:string-to-octets preview :external-format :utf-8))))))
    (when contents
      (format-file-preview-lines contents :max-lines 2 :max-width width))))
(progn
  (defun %status-line-enabled-p ()
    (let ((setting (funcall *prompt-format-environment-reader* "NSHELL_STATUS_LINE")))
      (and *interactive-terminal-installed-p*
           (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
           setting
           (plusp (length setting))
           (not (member setting '("off" "0" "false") :test #'string-equal)))))
  (defun %status-line-available-p (prompt-lines &optional columns)
    (and (%status-line-enabled-p)
         (> (%transient-panel-terminal-rows) (+ prompt-lines 1))
         (plusp (or columns (terminal-width)))))
  (defun %clear-repl-status-line () (when *status-line-rendered-p*
      (nshell.infrastructure.terminal:ansi-save-cursor)
      (unwind-protect
           (progn
             (nshell.infrastructure.terminal:ansi-cursor-down
              (1+ (max 0 (- (1- *prompt-rendered-lines*) *prompt-rendered-cursor-row*))))
             (format t "~c" #\Return)
             (nshell.infrastructure.terminal:ansi-clear-line))
        (nshell.infrastructure.terminal:ansi-restore-cursor))
      (setf *status-line-rendered-p* nil)))
  (defun %render-repl-status-line ()
    (when (%status-line-available-p *prompt-rendered-lines*)
      (let ((rows (%transient-panel-terminal-rows))
            (columns (terminal-width)))
        (when (and (> rows (+ *prompt-rendered-lines* 1)) (plusp columns))
          (let* ((directory (boundary-current-directory))
                 (branch (funcall nshell.domain.prompting:*git-status-resolver* directory))
                 (provider (nshell.feature.assistant:assistant-selected-provider))
                 (mode (if *vi-mode-enabled*
                           (case (input-state-mode *input-state*)
                             (:insert "INSERT") (:vi-replace "REPLACE")
                             (:vi-visual "VISUAL") (otherwise "NORMAL"))
                           "INSERT"))
                 (line (%format-repl-status-line :mode mode :directory (%display-cwd directory columns) :branch branch :jobs (%background-jobs-count)
                        :provider (and provider (nshell.feature.assistant:assistant-provider-label provider)) :rows rows :columns columns :width (max 0 (1- columns))
                        :status *last-exit-code* :failure-explain-p (and *failure-explain-available-p* (%failure-detail-enabled-p)))))
            (progn
              (let ((offset (max 0 (- (1- *prompt-rendered-lines*) *prompt-rendered-cursor-row*)))
                    (column (rendered-position-column
                             (%rendered-buffer-position
                              (input-state-buffer *input-state*)
                              (input-state-cursor-pos *input-state*)
                              *prompt-rendered-prompt-width*
                              :terminal-width *prompt-rendered-terminal-width*))))
                (when (plusp offset)
                  (nshell.infrastructure.terminal:ansi-cursor-down offset))
                (format t "~c~%" #\Return)
                (nshell.infrastructure.terminal:ansi-cursor-up (1+ offset))
                (nshell.infrastructure.terminal:ansi-cursor-column (1+ column)))
              (%render-transient-output-below-prompt
               (lambda () (format t "~c~%" #\Return) (write-string line))))
            (setf *status-line-rendered-p* t)))))))

(progn
  (defun %reserve-completion-output (rows)
    (when (plusp rows)
      (let ((offset (%transient-output-row-offset))
            (column (rendered-position-column
                     (%rendered-buffer-position
                      (input-state-buffer *input-state*)
                      (input-state-cursor-pos *input-state*)
                      *prompt-rendered-prompt-width*
                      :terminal-width *prompt-rendered-terminal-width*))))
        (when (plusp offset)
          (nshell.infrastructure.terminal:ansi-cursor-down offset))
        (format t "~c" #\Return)
        (loop repeat rows do (terpri))
        (nshell.infrastructure.terminal:ansi-cursor-up (+ offset rows))
        (nshell.infrastructure.terminal:ansi-cursor-column (1+ column)))))
  (defun %completion-preview-protocol (image)
  (when (and image (getf image :valid-p)
             *interactive-terminal-installed-p*
             (interactive-stream-p *standard-output*)
             (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
             *terminal-capabilities*)
    (case (nshell.infrastructure.terminal:terminal-feature-form *terminal-capabilities* :image)
      (:kitty (when (eq (getf image :format) :png) :kitty))
      (:iterm2 :iterm2))))

(defun %focus-fish-completion-search (query danger-count width)
  (when (and *interactive-terminal-installed-p* (> width 1))
    (let* ((rows (+ (%transient-output-row-offset) danger-count 1))
           (column (rendered-position-column
                    (%rendered-buffer-position (input-state-buffer *input-state*)
                                               (input-state-cursor-pos *input-state*)
                                               *prompt-rendered-prompt-width*
                                               :terminal-width *prompt-rendered-terminal-width*)))
           (visible (%truncate-string-to-width (format nil "search: ~a" query) (1- width))))
      (setf *completion-search-focus-restore* (list rows (1+ column)))
      (nshell.infrastructure.terminal:ansi-cursor-down rows)
      (nshell.infrastructure.terminal:ansi-cursor-column
       (1+ (nshell.infrastructure.terminal:string-display-width visible))))))

(defun %restore-fish-completion-focus ()
  (when *completion-search-focus-restore*
    (destructuring-bind (rows column) *completion-search-focus-restore*
      (setf *completion-search-focus-restore* nil)
      (nshell.infrastructure.terminal:ansi-cursor-up rows)
      (nshell.infrastructure.terminal:ansi-cursor-column column))))

(defun %render-current-completion-results () (let ((finished nil))
  (unwind-protect
       (multiple-value-prog1
           (let* ((state *input-state*)
         (candidates (and state (input-state-last-candidates state)))
         (pager (and state (input-state-completion-pager state)))
         (row-budget (%completion-pager-row-budget))
         (terminal-width (terminal-width))
         (candidate-index (and state (input-state-completion-index state)))
         (selected-candidate-index
           (and candidates
                (if (and (integerp candidate-index)
                         (<= 0 candidate-index)
                         (< candidate-index (length candidates)))
                    candidate-index
                    0)))
         (pager-was-active-p (not (null pager))))
    (setf *completion-preview-image* nil)
    (flet ((preview-for (preview-candidates preview-index)
             (let ((candidate
                     (and (integerp preview-index)
                          (<= 0 preview-index)
                          (< preview-index (length preview-candidates))
                          (nth preview-index preview-candidates))))
               (when (and candidate (getf pager :file-picker))
                 (%candidate-preview-lines
                  (if (stringp candidate)
                      (nshell.domain.completion:make-candidate candidate :kind :file)
                      candidate)
                  (or (input-state-completion-base-buffer state) (input-state-buffer state))
                  (or (input-state-completion-base-cursor state) (input-state-cursor-pos state))
                  terminal-width)))))
      (let ((initial-preview
              (unless pager-was-active-p
                (preview-for candidates selected-candidate-index))))
        (when (and candidates
                   (null pager)
                   (or (> (length candidates)
                          (* row-budget (max 1 terminal-width)))
                       (> (completion-render-line-count
                           candidates
                           :terminal-width terminal-width
                           :preview-lines
                           (%completion-preview-visible-lines
                            initial-preview (length candidates) nil row-budget))
                          row-budget)))
          (let* ((base-buffer (or (input-state-completion-base-buffer state)
                                  (input-state-buffer state)))
                 (base-cursor (or (input-state-completion-base-cursor state)
                                  (input-state-cursor-pos state)))
                 (selected-index
                   (or selected-candidate-index 0)))
            (setf *input-state*
                  (copy-input-state-with
                   state
                   :completion-base-buffer base-buffer
                   :completion-base-cursor base-cursor
                   :completion-pager (list :query "" :index selected-index)
                   :suggestion :clear)
                  state *input-state*
                  pager (input-state-completion-pager state))))
        (when (or candidates (and pager (getf pager :file-picker)))
          (let* ((pager-active-p (not (null pager)))
                 (visible-candidates
                   (if pager-active-p
                       (completion-pager-filtered-candidates state)
                       candidates))
                 (count (length visible-candidates))
                 (selected-index
                   (if pager-active-p
                       (if (getf pager :fish)
                           (let ((index (getf pager :index -1)))
                             (and (<= 0 index) (< index count) index))
                           (if (plusp count) (max 0 (min (1- count) (getf pager :index 0))) 0))
                       (if (and (integerp candidate-index) (<= 0 candidate-index) (< candidate-index count))
                           candidate-index (if (plusp count) 0 nil))))
                 (preview-lines
                   (if pager-was-active-p
                       (preview-for visible-candidates selected-index)
                       initial-preview))
                 (query (and pager-active-p (getf pager :query "")))
                 (footer
                   (when (and pager-active-p (not (getf pager :fish)))
                     (format nil "~a~d/~d  arrows move, Enter accepts, Esc/Ctrl-C cancels"
                             (if (string= query "") "" (format nil "Filter: ~a | " query))
                             (if (plusp count) (1+ selected-index) 0) count))))
            (let* ((lines 0)
                   (danger-count 0)
                   (output (with-output-to-string (*standard-output*)
                             (setf lines (progn (multiple-value-bind (danger-lines level)
                         (if (member (input-state-mode state)
                                     (quote (:search :ask :ask-waiting
                                             :ai-panel :ai-panel-details)))
                             (values nil nil)
                             (%human-danger-lines
                              (input-state-buffer state)
                              (max 1 (- terminal-width
                                        (if (>= terminal-width 3) 2 0)))))
                       (let* ((visible
                                (subseq danger-lines 0
                                        (min (length danger-lines) row-budget)))
                              (role (case level
                                      (:confirm :operator)
                                      (:block :error)))
                              (theme (nshell.domain.configuration:config-theme
                                      *config*)))
                         (setf danger-count (length visible))
                         (dolist (line visible)
                           (terpri)
                           (when (>= terminal-width 3)
                             (write-string "  "))
                           (%write-styled line role theme))
                         (when (and (getf pager :fish) (eq (getf pager :phase) :search) (> row-budget (length visible)))
                           (format t "~%~a" (%truncate-string-to-width (format nil "search: ~a" query) (max 0 (1- terminal-width)))))
                         (+ (length visible) (if (and (getf pager :fish) (eq (getf pager :phase) :search) (> row-budget (length visible))) 1 0)
                            (multiple-value-bind (rendered scroll)
                                (render-completions
                                 visible-candidates
                                 :selected-index selected-index
                                 :selection-marker-p (and pager-active-p (getf pager :fish))
                                 :scroll-row (and (getf pager :fish) (getf pager :scroll 0))
                                 :terminal-width terminal-width
                                 :max-rows (max 0 (- row-budget (length visible)
                                                     (if (and (getf pager :fish) (eq (getf pager :phase) :search) (> row-budget (length visible))) 1 0)))
                                 :footer footer
                                 :empty-message (when pager-active-p
                                                  (cond ((getf pager :fish) "(no matches)")
                                                        ((and (getf pager :file-picker) *file-picker-worker*) "Searching...")
                                                        (t "No matches")))
                                 :preview-lines preview-lines
                                 :theme (nshell.domain.configuration:config-theme *config*))
                              (when (getf pager :fish)
                                (let ((updated (copy-list pager)))
                                  (setf (getf updated :scroll) scroll
                                        *input-state* (copy-input-state-with *input-state* :completion-pager updated))))
                              rendered)))))))))
              (%reserve-completion-output (count #\Newline output))
              (prog1 (setf *completion-rendered-lines*
                    (%render-transient-output-below-prompt
                     (lambda ()
                       (write-string output)
                       (let ((protocol (%completion-preview-protocol *completion-preview-image*)))
                         (when (and protocol visible-candidates preview-lines
                                    (>= terminal-width 40) (> lines danger-count))
                           (let* ((left-width (floor (max 0 (- terminal-width 4)) 2))
                                  (columns (max 1 (- (1- terminal-width) 3 left-width)))
                                  (up (- (count #\Newline output) danger-count 1)))
                             (when (plusp up) (nshell.infrastructure.terminal:ansi-cursor-up up))
                             (nshell.infrastructure.terminal:ansi-cursor-column (+ left-width 4))
                             (unless *preview-image-id*
                               (setf *preview-image-id* (1+ (random #xfffffffe))))
                             (%display-preview-image *standard-output* *completion-preview-image*
                                                     protocol columns *preview-image-id*))))
                       lines)))
                (when (and (getf pager :fish) (eq (getf pager :phase) :search) (> row-budget danger-count)
                           (or selected-index (zerop count)))
                  (%focus-fish-completion-search query danger-count terminal-width)))))))))
         (setf finished t))
    (unless finished (%clear-preview-image))))))

(defun %clip-highlight-spans (spans start end)
  "The parts of SPANS inside [START, END), relative to START."
  (loop for span in spans
        for from = (max start (highlight-span-start span))
        for to = (min end (highlight-span-end span))
        when (< from to)
          collect (%make-highlight-span (- from start) (- to start)
                                        (highlight-span-role span)
                                        (highlight-span-base span))))

(defun %render-edit-buffer-line
    (line absolute-start theme selection-start selection-end matching-spans
     scan-result cursor-position)
  ;; The whole line is highlighted once: a segment tokenized on its own would
  ;; read its first word as a command.
  (loop with spans = (handler-case
                         (highlight-line line
                                         :scan-result scan-result
                                         :cursor-position cursor-position
                                         :absolute-start absolute-start)
                       (error () nil))
        with local-start = 0
        with line-length = (length line)
        while (< local-start line-length)
        do (let* ((absolute-index (+ absolute-start local-start))
                  (selected-p (and (integerp selection-start)
                                   (integerp selection-end)
                                   (<= selection-start absolute-index)
                                   (< absolute-index selection-end)))
                  (matching-p
                    (some (lambda (span)
                            (= absolute-index (first span)))
                          matching-spans))
                  (local-end
                    (or (loop for candidate from (1+ local-start) below line-length
                              for candidate-index = (+ absolute-start candidate)
                              for candidate-selected-p =
                                (and (integerp selection-start)
                                     (integerp selection-end)
                                     (<= selection-start candidate-index)
                                     (< candidate-index selection-end))
                              for candidate-matching-p =
                                (some (lambda (span)
                                        (= candidate-index (first span)))
                                      matching-spans)
                              when (or (not (eql selected-p candidate-selected-p))
                                       (not (eql matching-p candidate-matching-p)))
                                do (return candidate))
                        line-length))
                  (segment (nshell.infrastructure.terminal:terminal-visible-text
                            (subseq line local-start local-end))))
             (cond
               (selected-p
                (%write-styled segment :selection theme))
               (matching-p
                (format t "~c[7m~a~c[0m"
                        (code-char 27) segment (code-char 27)))
               (t
                (write-string
                 (highlight->ansi
                  (%clip-highlight-spans spans local-start local-end)
                  segment theme))))
             (setf local-start local-end))))

(defun render-edit-buffer
    (text theme &key selection-start selection-end matching-spans
                    scan-result cursor-position)
  (loop with start = 0
        with absolute-start = 0
        with first-line = t
        with done = nil
        until done
        do (let ((newline-pos (position #\Newline text :start start)))
             (unless first-line
               (format t "~%")
               (%write-styled "> " :prompt-continuation theme))
             (let ((line (subseq text start (or newline-pos (length text)))))
               (%render-edit-buffer-line
                line absolute-start theme selection-start selection-end
                matching-spans scan-result cursor-position))
             (setf first-line nil)
             (if newline-pos
                 (setf start (1+ newline-pos)
                       absolute-start (1+ newline-pos))
                 (setf done t)))))

(defun %reserve-rows-below-input (count)
  "Scroll, when needed, until COUNT rows exist below the rendered input and keep
the cursor on its input position. A transient panel drawn without this scrolls
the screen under the saved cursor and leaves copies of the input behind."
  (let ((offset (%transient-output-row-offset))
        (column
          (if *input-state*
              (rendered-position-column
               (%rendered-buffer-position
                (input-state-buffer *input-state*)
                (input-state-cursor-pos *input-state*)
                *prompt-rendered-prompt-width*
                :terminal-width *prompt-rendered-terminal-width*))
              0)))
    (when (plusp offset)
      (nshell.infrastructure.terminal:ansi-cursor-down offset))
    (format t "~c" #\Return)
    (loop repeat count do (terpri))
    (nshell.infrastructure.terminal:ansi-cursor-up (+ offset count))
    (nshell.infrastructure.terminal:ansi-cursor-column (1+ column))))

(progn
  (defun %render-human-danger-lines (lines level theme)
    (let* ((available
             (max 0 (- (%transient-panel-terminal-rows)
                       *prompt-rendered-lines* 1 (if *status-line-rendered-p* 1 0))))
           (visible (subseq lines 0 (min (length lines) available)))
           (role (case level
                   (:confirm :operator)
                   (:block :error))))
      (when visible
        (%reserve-rows-below-input (length visible))
        (setf *transient-panel-rendered-lines*
              (%render-transient-output-below-prompt
               (lambda ()
                 (format t "~c" #\Return)
                 (dolist (line visible)
                   (terpri)
                   (when (>= (terminal-width) 3)
                     (write-string "  "))
                   (%write-styled line role theme))
                 (length visible)))))))

  (defun %reset-rendered-prompt-geometry ()
    (setf *prompt-rendered-suggestion-start* nil
        *prompt-rendered-lines* 0
        *prompt-rendered-cursor-row* 0
        *prompt-rendered-terminal-width* +default-terminal-width+
        *prompt-rendered-prompt-width* 0)))

(defun reset-rendered-prompt-state ()
  ;; A new prompt cycle starts here, after a command ran; per-keystroke redraws
  ;; reuse the git probe so typing never forks git.
  (progn
    (setf *human-danger-cache* nil
          *human-block-confirmation* nil)
    (nshell.infrastructure.acl:clear-git-status-cache))
  (%reset-rendered-prompt-geometry))

(defun %erase-rendered-suggestion ()
  "Erase the drawn autosuggestion, leaving the geometry at the end of the typed
text."
  (when *prompt-rendered-suggestion-start*
    (destructuring-bind (row . column) *prompt-rendered-suggestion-start*
      ;; Text ending in the last column leaves the suggestion on the next row.
      (let* ((wrapped-p (>= column *prompt-rendered-terminal-width*))
             (erase-row (if wrapped-p (1+ row) row))
             (rows-down (- erase-row *prompt-rendered-cursor-row*)))
        (cond ((plusp rows-down)
               (nshell.infrastructure.terminal:ansi-cursor-down rows-down))
              ((minusp rows-down)
               (nshell.infrastructure.terminal:ansi-cursor-up (- rows-down))))
        (nshell.infrastructure.terminal:ansi-cursor-column
         (if wrapped-p 1 (1+ column)))
        (format t "~C[J" #\Esc)
        (when wrapped-p
          (nshell.infrastructure.terminal:ansi-cursor-up 1))
        (setf *prompt-rendered-cursor-row* row
              *prompt-rendered-lines* (1+ row)
              *prompt-rendered-suggestion-start* nil)))))

(defun %commit-rendered-input ()
  "Start a new row below the whole drawn input, wherever the cursor is in it, so
that what follows does not overwrite the input's later rows. The committed rows
hold the typed text only."
  (%clear-repl-status-line)
  (%erase-rendered-suggestion)
  (let ((rows-below (max 0 (- (1- *prompt-rendered-lines*)
                              *prompt-rendered-cursor-row*))))
    (when (plusp rows-below)
      (nshell.infrastructure.terminal:ansi-cursor-down rows-below)))
  (format t "~%"))

(defun %fresh-line-supported-p ()
  (and *interactive-terminal-installed-p*
       (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)))

(defun %ensure-fresh-line ()
  "Move to an empty row unless the cursor already is at the start of one, keeping
output that did not end with a newline and marking it with a return symbol.
The cursor column is not queried: the marker and its padding fill exactly one
row, so they wrap only when the row was occupied, and at column zero the marker
is erased again."
  (when (%fresh-line-supported-p)
    (%write-styled "⏎" :comment
                   (nshell.domain.configuration:config-theme *config*))
    (write-string (make-string (max 0 (1- (terminal-width)))
                               :initial-element #\Space))
    (write-char #\Return)
    (nshell.infrastructure.terminal:ansi-clear-line)))

(defun clear-rendered-prompt ()
  (%clear-repl-status-line)
  (if (> *prompt-rendered-lines* 0)
      (let ((rows-below (max 0 (- (1- *prompt-rendered-lines*)
                                  *prompt-rendered-cursor-row*))))
        (format t "~C" #\Return)
        (when (plusp rows-below)
          (nshell.infrastructure.terminal:ansi-cursor-down rows-below))
        (nshell.infrastructure.terminal:ansi-clear-line)
        (loop repeat (1- *prompt-rendered-lines*) do
          (format t "~C[A" #\Esc)
          (nshell.infrastructure.terminal:ansi-clear-line))
        (%reset-rendered-prompt-geometry))
      (progn
        (nshell.infrastructure.terminal:ansi-clear-line)
        (format t "~C" #\Return))))

(defun %call-with-synchronized-redraw (stream enabled-p thunk)
  (if enabled-p
      (unwind-protect
           (progn
             (format stream "~c[?2026h" #\Esc)
             (funcall thunk))
        (sb-sys:without-interrupts
          (format stream "~c[?2026l" #\Esc)
          (finish-output stream)))
      (funcall thunk)))

(defun %synchronized-redraw-p ()
  (and *interactive-terminal-installed-p*
       (interactive-stream-p *standard-output*)
       (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
       *terminal-capabilities*
       (eq :dec-2026
           (nshell.infrastructure.terminal:terminal-feature-form
            *terminal-capabilities* :sync-output))))

(defun render-prompt-cont ()
  (let ((transient-panel-content
          (when *preserve-transient-panel-on-next-prompt-p*
            *transient-panel-content*)))
    (setf *preserve-transient-panel-on-next-prompt-p* nil)
    (when (or (%handle-pending-shell-termination)
              (not *running*))
      (return-from render-prompt-cont +repl-exit+))
    (reap-background-jobs)
    (%export-prompt-state)
    (let ((hook-was-pending-p *prompt-hook-pending-p*))
      (when hook-was-pending-p
        (clear-rendered-completions)
        (clear-rendered-transient-panel)
        (clear-rendered-search-results)
        (if (%fresh-line-supported-p)
            (%ensure-fresh-line)
            (clear-rendered-prompt)))
    (when *prompt-hook-pending-p*
      (setf *prompt-hook-pending-p* nil)
      (refresh-repl-command-path-stamps)
      (%refresh-history-from-file)
      (nshell.application:run-shell-hooks
       :prompt (boundary-current-directory) *last-exit-code*)
      (%ensure-fresh-line))
    (%call-with-synchronized-redraw
     *standard-output* (%synchronized-redraw-p)
     (lambda ()
       (unless hook-was-pending-p
         (clear-rendered-completions)
         (clear-rendered-transient-panel)
         (clear-rendered-search-results)
         (clear-rendered-prompt))
    (let* ((terminal-width (terminal-width)) (header-rows 0)
           (prompt-width
             (progn
               (when (and *interactive-terminal-installed-p*
                          (eq *osc133-state* :none))
                 (%emit-terminal-integration-sequence
                  :osc7
                  (boundary-current-directory)
                  (boundary-hostname))
                 (%emit-terminal-integration-sequence :osc133 "A")
                 (setf *osc133-state* :prompt))
               (multiple-value-bind (width header)
                   (render-prompt *config* *last-exit-code*
                                  :last-command-duration-ms *last-command-duration-ms*
                                  :failure-explain-p *failure-explain-available-p*
                                  :terminal-width terminal-width
                                  :window-title-p (and *interactive-terminal-installed-p*
                                                       (eq *osc133-state* :prompt)))
                 (setf header-rows (if header (%rendered-buffer-line-count header :terminal-width terminal-width) 0))
                 width)))
           (text (input-state-buffer *input-state*))
           (cursor-position (input-state-cursor-pos *input-state*))
           (reader-context (%repl-reader-context-for-source text))
           (scan-result
             (when (eq reader-context :sexp)
               (%repl-input-scan-result text cursor-position reader-context)))
           (highlight-scan-result
             (and (eq reader-context :sexp) scan-result))
           (theme (nshell.domain.configuration:config-theme *config*))
           (suggestion (input-state-suggestion *input-state*))
           (ask-suffix (when (member (input-state-mode *input-state*)
                                     '(:ask :ask-waiting)
                                     :test #'eq)
                        "ask>"))
           (matching-spans (%active-matching-delimiter-spans scan-result)))
      (when ask-suffix
        (format t " ")
        (%write-styled ask-suffix :prompt-assistant theme)
        (incf prompt-width (1+ (nshell.infrastructure.terminal:string-display-width ask-suffix))))
      (multiple-value-bind (selection-start selection-end)
          (when (eq (input-state-mode *input-state*) :vi-visual)
            (%vi-visual-range *input-state*))
        (when (eq *osc133-state* :prompt)
          (%emit-terminal-integration-sequence :osc133 "B")
          (setf *osc133-state* :input))
        (render-edit-buffer
         text theme
         :selection-start selection-start
         :selection-end selection-end
         :matching-spans matching-spans
         :scan-result highlight-scan-result
         :cursor-position cursor-position))
      (when (and suggestion (> (length suggestion) 0))
        (%write-styled (nshell.infrastructure.terminal:terminal-visible-text suggestion)
                       :autosuggestion theme))
      (multiple-value-bind (rendered-lines rendered-cursor)
          (%move-cursor-to-rendered-position text
                                             cursor-position
                                             prompt-width
                                             suggestion
                                             nil
                                             :terminal-width terminal-width)
        (setf *prompt-rendered-lines* (+ header-rows rendered-lines)
              *prompt-rendered-cursor-row* (+ header-rows (rendered-position-row rendered-cursor))
              *prompt-rendered-terminal-width* terminal-width
              *prompt-rendered-prompt-width* prompt-width
              *prompt-rendered-suggestion-start*
              (when (plusp (length suggestion))
                (let ((end (%rendered-buffer-position
                            text (length text) prompt-width
                            :terminal-width terminal-width)))
                  (cons (+ header-rows (rendered-position-row end))
                        (rendered-position-column end)))))))
    (progn
      (%render-repl-status-line)
      (when transient-panel-content
        (render-transient-panel transient-panel-content :terminal-width (terminal-width))))
    (progn
      (when (eq (input-state-mode *input-state*) :search)
        (render-current-history-search-panel))
      (progn
        (%render-current-completion-results)
        (when (and (null transient-panel-content)
                   (zerop *completion-rendered-lines*)
                   (not (member (input-state-mode *input-state*)
                                (quote (:search :ask :ask-waiting :ai-panel :ai-panel-details)))))
          (let ((text (input-state-buffer *input-state*)))
            (unless (%blank-command-text-p text)
              (multiple-value-bind (lines level)
                  (%human-danger-lines text (max 1 (- (terminal-width) 2)))
                (when lines
                  (%render-human-danger-lines
                   lines level (nshell.domain.configuration:config-theme *config*)))))))))
    (when *interactive-terminal-installed-p*
      (if *vi-mode-enabled*
          (nshell.infrastructure.terminal:ansi-set-vi-mode-cursor-shape
           (case (%vi-shown-mode *input-state*)
             (:insert :insert)
             (:vi-replace :replace)
             (t :normal)))
          (write-string (cl-tty-kit:ansi-set-cursor-style :default))))
    (finish-output)
    (lambda () (read-key-cont)))))))
