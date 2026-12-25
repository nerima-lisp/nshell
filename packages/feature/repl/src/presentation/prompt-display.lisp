(in-package #:nshell.presentation)

;; PREVIEW-PROMPT-FORMAT reads the live session's exit code, duration, and
;; config; REPL-STATE-DATA.LISP, which DEFVARs them, loads after this file in
;; the ASDF serial order, so they need a forward SPECIAL declaration here to
;; avoid an undefined-variable warning.
(declaim (special *last-exit-code* *last-command-duration-ms*
                  *failure-explain-available-p* *config*
                  *prompt-format-environment-reader*))

(defconstant +path-shorten-threshold-width+ 40
  "A cwd wider than this many columns is shortened fish-style regardless of
the terminal width.")

(defconstant +path-shorten-reserved-input-width+ 30
  "The cwd is shortened fish-style when fewer than this many columns would
otherwise remain in the terminal for typed input.")

(defun %segments-visible-width (segments)
  (loop for segment in segments
        sum (nshell.infrastructure.terminal:string-display-width
             (nshell.domain.prompting:prompt-segment-text segment))))

(defun %home-prefix-p (home cwd)
  "Return T when CWD is HOME or a descendant of HOME on a path boundary."
  (let ((home-length (length home))
        (cwd-length (length cwd)))
    (and (<= home-length cwd-length)
         (string= home cwd :end2 home-length)
         (or (= home-length cwd-length)
             (let ((separator (char cwd home-length)))
               (or (char= separator #\/)
                   (char= separator #\\)))))))

(defun %strip-trailing-slash (path)
  "Drop a trailing path separator, except when PATH is the separator alone."
  (if (and (> (length path) 1)
           (char= (char path (1- (length path))) #\/))
      (subseq path 0 (1- (length path)))
      path))

(defun %shorten-path-component (component)
  (let ((graphemes (cl-tty-kit:string-graphemes component)))
    (cond
      ((null graphemes) component)
      ((and (string= (first graphemes) ".") (rest graphemes))
       (concatenate 'string (first graphemes) (second graphemes)))
      (t (first graphemes)))))

(defun %path-leader-and-parts (path)
  "Split PATH into its display leader (\"~\", \"/\", or \"\") and the list of
path components between the leader and the final component."
  (let* ((leader (cond
                   ((and (plusp (length path)) (char= (char path 0) #\~)) "~")
                   ((and (plusp (length path)) (char= (char path 0) #\/)) "")
                   (t nil)))
         (rest (if leader (subseq path (length leader)) path)))
    (values leader
            (remove "" (uiop:split-string rest :separator "/") :test #'string=))))

(defun %shorten-path-fish-style (path)
  "Fish-style path shortening: every component except the last is cut to its
first character, leaving the leader (~ or the leading /) and the final
component untouched."
  (multiple-value-bind (leader parts) (%path-leader-and-parts path)
    (if (or (null leader) (<= (length parts) 1))
        path
        (format nil "~a/~{~a~^/~}/~a"
                leader
                (mapcar #'%shorten-path-component (butlast parts))
                (car (last parts))))))

(defun %shorten-path-fish-two (path)
  (multiple-value-bind (leader parts) (%path-leader-and-parts path)
    (if (or (null leader) (<= (length parts) 2))
        path
        (format nil "~a/~{~a~^/~}" leader
                (append (mapcar #'%shorten-path-component (butlast parts 2))
                        (last parts 2))))))

(defun %should-shorten-path-p (path terminal-width)
  (let ((width (nshell.infrastructure.terminal:string-display-width path)))
    (or (> width +path-shorten-threshold-width+)
        (< (- terminal-width width) +path-shorten-reserved-input-width+))))

(defun %home-candidates (home)
  "HOME as configured plus its resolved form, since the working directory
arrives resolved (macOS keeps /tmp as a symlink to /private/tmp)."
  (let ((resolved (ignore-errors
                   (%strip-trailing-slash
                    (namestring (truename (host-kit:ensure-directory-pathname home)))))))
    (remove-duplicates (remove nil (list home resolved)) :test #'string=)))

(defun %matching-home-prefix (cwd)
  "Return the spelling of HOME that prefixes CWD on a path boundary, or NIL."
  (let ((home (host-kit:getenv "HOME")))
    (when (and home (plusp (length home)))
      (find-if (lambda (candidate) (%home-prefix-p candidate cwd))
               (%home-candidates home)))))

(defun %display-cwd (cwd terminal-width)
  (let* ((home (%matching-home-prefix cwd))
         (substituted (if home
                          (concatenate 'string "~" (subseq cwd (length home)))
                          cwd))
         (trimmed (%strip-trailing-slash substituted))
         (style (unless nshell.application:*safe-mode-p*
                  (funcall *prompt-format-environment-reader* "NSHELL_PATH_STYLE"))))
    (cond
      ((or (null style) (equal style "fish"))
       (%shorten-path-fish-two trimmed))
      ((%should-shorten-path-p trimmed terminal-width)
       (%shorten-path-fish-style trimmed))
      (t trimmed))))

(defun %truncate-string-to-width (text width)
  "Longest prefix of TEXT whose terminal width is at most WIDTH.
Grapheme clusters are kept whole, including ZWJ emoji and combining text."
  (let ((remaining (max 0 width)))
    (with-output-to-string (out)
      (loop for grapheme in (cl-tty-kit:string-graphemes text)
            for grapheme-width = (nshell.infrastructure.terminal:grapheme-display-width grapheme)
            while (<= grapheme-width remaining)
            do (write-string grapheme out)
               (decf remaining grapheme-width)))))
(defun %format-repl-status-line (&key mode directory branch jobs provider rows columns width status failure-explain-p)
  (flet ((safe (value)
           (map (quote string)
                (lambda (character)
                  (if (or (<= (char-code character) #x1f)
                          (<= #x7f (char-code character) #x9f))
                      #\Space
                      character))
                (or value ""))))
    (%truncate-string-to-width
     (format nil "~a~a  ~a  ~a  jobs ~d  ai ~a  ~d×~d"
             (if (and (integerp status) (not (zerop status)))
                 (format nil "✗ ~d~a  " status (if failure-explain-p " · ai why (Alt-W)" ""))
                 "")
             (safe mode) (safe directory) (safe branch) jobs (safe provider) columns rows)
     (max 0 width))))

(defun %truncate-segments (segments width)
  "Return SEGMENTS shortened so their visible terminal width is at most WIDTH."
  (when (plusp width)
    (loop with remaining = width
          for segment in segments
          while (plusp remaining)
          for text = (nshell.domain.prompting:prompt-segment-text segment)
          for kind = (nshell.domain.prompting:prompt-segment-kind segment)
          for text-width = (nshell.infrastructure.terminal:string-display-width text)
          if (<= text-width remaining)
            collect (progn
                      (decf remaining text-width)
                      segment)
          else
            append (let ((truncated (%truncate-string-to-width text remaining)))
                      (when (plusp (length truncated))
                        (setf remaining 0)
                        (list (nshell.domain.prompting:make-prompt-segment
                               truncated
                               kind)))))))

(defun segment-kind->role (kind)
  "Map prompt segment kind to highlight role for theme lookup. :USER and
:JOBS (the {user} and {jobs} format segments) have no dedicated role yet and
borrow the closest existing one."
  (case kind
    (:host :prompt-host)
    (:user :prompt-host)
    (:path :prompt-path)
    (:exit :prompt-ok)
    (:exit-error :prompt-error)
    (:literal :normal)
    (:git :prompt-git)
    (:git-dirty :prompt-git-dirty)
    (:assistant :prompt-assistant)
    (:assistant-not-started :prompt-time)
    (:assistant-starting :prompt-duration)
    (:assistant-ready :prompt-ok)
    (:assistant-unavailable :prompt-error)
    (:assistant-dead :prompt-error)
    (:duration :prompt-duration)
    (:time :prompt-time)
    (:jobs :prompt-time)
    (t :normal)))

(defparameter *prompt-remote-session-p*
  (lambda ()
    (and (or (host-kit:getenv "SSH_CONNECTION")
             (host-kit:getenv "SSH_CLIENT")
             (host-kit:getenv "SSH_TTY"))
         t))
  "Function of no arguments returning T when the session is remote and the
prompt should show its host segment. A hook, like *GIT-STATUS-RESOLVER*, so
tests can force the answer instead of depending on the process environment.")

(defparameter *prompt-user*
  (lambda ()
    (or (host-kit:getenv "USER") (host-kit:getenv "LOGNAME")))
  "Function of no arguments returning the username shown in a remote-session
host segment, or NIL to omit the `user@' prefix. A hook, like
*PROMPT-REMOTE-SESSION-P*, so tests can force the answer.")

(defun %vi-mode-prompt-text ()
  "The {vi-mode} segment text for the current editing mode, or NIL when vi
mode is off: [N] normal, [I] insert, [V] visual, [R] replace."
  (when *vi-mode-enabled*
    (case (case (input-state-mode *input-state*)
            (:search (input-state-search-original-mode *input-state*))
            ((:ask :ask-waiting) (input-state-ask-original-mode *input-state*))
            (otherwise (%vi-shown-mode *input-state*)))
      ((:vi-command :vi-d :vi-c) "[N]")
      (:vi-visual "[V]")
      (:vi-replace "[R]")
      (:insert "[I]")
      (t nil))))

(defun %current-prompt-model (last-exit last-command-duration-ms
                              &optional (terminal-width (terminal-width)))
  ;; Hostname and working directory come from the repl-boundaries so the
  ;; prompt is deterministic under test (see repl-boundaries); the real context
  ;; reads the actual host, preserving interactive behavior. DIRECTORY carries
  ;; the raw filesystem path for the git probe; CWD is the ~-substituted,
  ;; possibly shortened text actually shown, which "git -C" cannot resolve
  ;; (tilde expansion is a shell feature, not something a direct exec gets).
  (let ((directory (boundary-current-directory)))
    (nshell.domain.prompting:make-prompt-model
     :hostname (boundary-hostname)
     :cwd (%display-cwd directory terminal-width)
     :directory directory
     :exit-code last-exit
     :duration-ms last-command-duration-ms
     :remote-session-p (and (funcall *prompt-remote-session-p*) t)
     :nix-environment-p (let ((value (nshell.domain.environment:env-get
                                      (ensure-environment) "IN_NIX_SHELL")))
                          (and value (plusp (length value)) t))
     :user (funcall *prompt-user*)
     :vi-mode (%vi-mode-prompt-text))))

(defun %vi-mode-segment-role (text)
  "The role for the {vi-mode} segment TEXT, see %VI-MODE-PROMPT-TEXT."
  (case (and (> (length text) 1) (char text 1))
    (#\I :prompt-mode-insert)
    (#\N :prompt-mode-normal)
    (#\V :prompt-mode-visual)
    (#\R :prompt-mode-replace)
    (t :normal)))

(defun %segment-ansi (theme kind text)
  (if (eq kind :vi-mode)
      (refined-theme-color->ansi theme (%vi-mode-segment-role text) :normal)
      (theme-color->ansi theme (segment-kind->role kind))))

(defun %write-colored-segments (stream theme segments)
  (dolist (seg segments)
    (let* ((text (nshell.domain.prompting:prompt-segment-text seg))
           (kind (nshell.domain.prompting:prompt-segment-kind seg))
           (sequence (%segment-ansi theme kind text)))
      (if (plusp (length sequence))
          (progn
            (format stream "~a~a" sequence text)
            (nshell.infrastructure.terminal:ansi-reset-style stream))
          (write-string text stream)))))

(defun %colored-segments-string (theme segments)
  (with-output-to-string (stream)
    (%write-colored-segments stream theme segments)))

(defun %emit-right-prompt (theme visible-right-segments padding)
  "Draw VISIBLE-RIGHT-SEGMENTS PADDING columns to the right of the cursor and
restore the cursor, so the left prompt's position is left unchanged. This is the
terminal-effect half of the right prompt; the layout math lives in the caller."
  (nshell.infrastructure.terminal:ansi-save-cursor)
  (nshell.infrastructure.terminal:ansi-cursor-forward padding)
  (format t "~a" (%colored-segments-string theme visible-right-segments))
  (nshell.infrastructure.terminal:ansi-restore-cursor))

(defun %write-right-prompt (theme left-segments right-segments terminal-width)
  (let* ((left-width (%segments-visible-width left-segments))
         (available (- terminal-width left-width 2))
         (visible-right-segments (%truncate-segments right-segments available)))
    (when visible-right-segments
      (let ((padding (- terminal-width left-width
                        (%segments-visible-width visible-right-segments))))
        (when (> padding 0)
          (%emit-right-prompt theme visible-right-segments padding))))))

(defun %assistant-usage-text ()
  "The {ai} format-segment text, or NIL before the assistant's first turn."
  (when (plusp (nshell.feature.assistant:assistant-usage-turns
                nshell.feature.assistant:*assistant-usage*))
    (let ((provider (nshell.feature.assistant:assistant-selected-provider)))
      (format nil "AI ~@[~a ~]~a"
              (and provider
                   (nshell.feature.assistant:assistant-provider-label provider))
              (nshell.feature.assistant:assistant-usage-short-text)))))

(defun %assistant-usage-segment ()
  (let ((text (%assistant-usage-text)))
    (when text
      (nshell.domain.prompting:make-prompt-segment text :assistant))))

(defun %assistant-status-display (status)
  (case (getf status :state)
    (:not-started (values "AI 未起動" :assistant-not-started))
    (:starting (values "AI 起動中" :assistant-starting))
    (:ready (values "AI 準備完了" :assistant-ready))
    (:unavailable (values "AI 利用不可" :assistant-unavailable))
    (:dead (values "AI 停止" :assistant-dead))
    (otherwise (values nil nil))))

(defun %assistant-status-segment ()
  (multiple-value-bind (text kind)
      (%assistant-status-display
       (nshell.feature.assistant:assistant-model-status))
    (when (and text kind)
      (nshell.domain.prompting:make-prompt-segment text kind))))

(defun %background-jobs-count ()
  "The {jobs} format-segment count: the shell's currently tracked jobs."
  (length (nshell.application:jobs)))

(defparameter +safe-mode-prompt-marker+ "[safe] "
  "Fixed text written before the left prompt in safe mode. It is not part of
any prompt format, so a custom format cannot remove it.")

(defparameter *prompt-left-format* nil
  "NIL to render the built-in left-prompt layout, or a format string (see
nshell.domain.prompting:render-prompt-format) installed by the PROMPT
builtin, overriding both this and NSHELL_PROMPT.")

(defparameter *prompt-right-format* nil
  "As *PROMPT-LEFT-FORMAT*, for the right prompt and NSHELL_RIGHT_PROMPT.")

(defparameter *prompt-format-environment-reader*
  (lambda (variable) (nshell.domain.environment:env-get (ensure-environment) variable))
  "Function of one environment-variable NAME returning its value or NIL. A
hook, like *PROMPT-REMOTE-SESSION-P*, so tests can force NSHELL_PROMPT /
NSHELL_RIGHT_PROMPT without depending on the real process environment.")

(defun %prompt-format-from-environment (variable)
  ;; Safe mode ignores NSHELL_PROMPT and NSHELL_RIGHT_PROMPT so a broken
  ;; format cannot keep the shell from drawing a usable prompt.
  (unless nshell.application:*safe-mode-p*
    (let ((value (funcall *prompt-format-environment-reader* variable)))
      (and value (or (plusp (length value))
                     (string= variable "NSHELL_RIGHT_PROMPT")) value))))

(defun %safe-prompt-status (text)
  (remove-if (lambda (character)
               (let ((code (char-code character)))
                 (or (<= code #x1f) (<= #x7f code #x9f))))
             text))
(defun %failure-detail-enabled-p ()
  (and (not nshell.application:*safe-mode-p*)
       (equal (funcall *prompt-format-environment-reader* "NSHELL_FAILURE_DETAIL") "on")))

(defun %customize-status-segments (segments)
  (mapcar (lambda (segment)
            (let* ((kind (nshell.domain.prompting:prompt-segment-kind segment))
                   (name (case kind (:exit "NSHELL_PROMPT_OK")
                                    (:exit-error "NSHELL_PROMPT_ERROR")))
                   (value (and name (not nshell.application:*safe-mode-p*)
                               (funcall *prompt-format-environment-reader* name))))
              (if value
                  (nshell.domain.prompting:make-prompt-segment
                   (%safe-prompt-status value) kind)
                  segment)))
          segments))

(defun %effective-prompt-format (override variable)
  "OVERRIDE (set by the PROMPT builtin) wins; otherwise fall back to the
named environment variable, read once per render since neither changes
mid-session. NIL from both means \"use the built-in layout\"."
  (or override (%prompt-format-from-environment variable)))

(defun %format-segments (format pm failure-explain-p)
  (mapcar (lambda (segment)
            (nshell.domain.prompting:make-prompt-segment
             (%safe-prompt-status (nshell.domain.prompting:prompt-segment-text segment))
             (nshell.domain.prompting:prompt-segment-kind segment)))
          (nshell.domain.prompting:render-prompt-format
           format pm
           :failure-explain-p failure-explain-p
           :jobs-count (%background-jobs-count)
           :assistant-text (%assistant-usage-text))))
(defun %default-prompt-segments (pm width failure-explain-p)
  (let* ((make #'nshell.domain.prompting:make-prompt-segment)
         (budget (max 0 (1- width)))
         (host (when (nshell.domain.prompting:prompt-model-remote-session-p pm)
                 (format nil "~@[~a@~]~a "
                         (nshell.domain.prompting:prompt-model-user pm)
                         (nshell.domain.prompting:prompt-model-hostname pm))))
         (prefix (%safe-prompt-status
                  (concatenate 'string
                               (if nshell.application:*safe-mode-p*
                                   +safe-mode-prompt-marker+ "")
                               (or host ""))))
         (mode (or (nshell.domain.prompting:prompt-model-vi-mode pm) ""))
         (path (%safe-prompt-status (nshell.domain.prompting:prompt-model-cwd pm)))
         (status (first (%customize-status-segments
                         (%format-segments "{status}" pm failure-explain-p))))
         (status-text (nshell.domain.prompting:prompt-segment-text status))
         (kind (nshell.domain.prompting:prompt-segment-kind status))
         (header nil))
    (flet ((size (text) (nshell.infrastructure.terminal:string-display-width text)))
      (when (> (size status-text) budget)
        (setf path "" mode ""
              status-text (cond ((>= budget 2) (if (eq kind :exit-error) "! " "> "))
                                ((= budget 1) (if (eq kind :exit-error) "!" ">"))
                                (t ""))))
      (when (> (+ (size prefix) (size status-text)) budget)
        (setf header prefix prefix ""))
      (let ((graphemes (cl-tty-kit:string-graphemes path)))
        (loop while (and graphemes
                         (> (+ (size prefix) (if (plusp (length mode)) (1+ (size mode)) 0)
                               (if (plusp (length path)) (1+ (size path)) 0)
                               (size status-text))
                            budget))
              do (pop graphemes)
                 (setf path (format nil "~{~a~}" graphemes))))
      (when (> (+ (size prefix) (if (plusp (length mode)) (1+ (size mode)) 0)
                  (size status-text))
               budget)
        (setf mode ""))
      (values
       (append (when (plusp (length prefix)) (list (funcall make prefix :host)))
               (when (plusp (length mode)) (list (funcall make (concatenate 'string mode " ") :vi-mode)))
               (when (plusp (length path)) (list (funcall make (concatenate 'string path " ") :path)))
               (when (plusp (length status-text)) (list (funcall make status-text kind))))
       header))))

(defun apply-prompt-format (side value)
  "Install VALUE (a format string, or NIL to restore the default layout) as
the live session's prompt format for SIDE (:LEFT or :RIGHT)."
  (ecase side
    (:left (setf *prompt-left-format* value))
    (:right (setf *prompt-right-format* value)))
  value)

(defun current-prompt-format ()
  "Return the session's active left and right prompt format text: an
installed override, else the matching environment variable, else the
documented default string."
  (values (or (%effective-prompt-format *prompt-left-format* "NSHELL_PROMPT")
              nshell.domain.prompting:+default-left-prompt-format+)
          (or (%effective-prompt-format *prompt-right-format* "NSHELL_RIGHT_PROMPT")
              nshell.domain.prompting:+default-right-prompt-format+)))

(defun preview-prompt-format (format)
  "Render FORMAT once against the live session state as a left prompt and
return the resulting text, without installing it as the active format."
  (let* ((pm (%current-prompt-model *last-exit-code* *last-command-duration-ms*))
         (theme (nshell.domain.configuration:config-theme *config*)))
    (%colored-segments-string
     theme
     (%customize-status-segments
      (%format-segments format pm *failure-explain-available-p*)))))

(defun render-prompt (config last-exit &key (last-command-duration-ms nil)
                                      (failure-explain-p nil)
                                      (terminal-width (terminal-width))
                                      (window-title-p nil))
  (let* ((theme (nshell.domain.configuration:config-theme config))
         (pm (%current-prompt-model last-exit last-command-duration-ms terminal-width))
         (left-format (%effective-prompt-format *prompt-left-format* "NSHELL_PROMPT"))
         (right-format (%effective-prompt-format *prompt-right-format* "NSHELL_RIGHT_PROMPT")))
    (multiple-value-bind (segments header)
        (if left-format
            (values (append
                     (when nshell.application:*safe-mode-p*
                       (list (nshell.domain.prompting:make-prompt-segment
                              +safe-mode-prompt-marker+ :literal)))
                     (%customize-status-segments
                      (%format-segments left-format pm failure-explain-p)))
                    nil)
            (%default-prompt-segments pm terminal-width failure-explain-p))
      (when window-title-p
        (%emit-terminal-integration-sequence
         :title
         (format nil "nshell: ~a"
                 (or (nshell.domain.prompting:prompt-model-directory pm)
                     (nshell.domain.prompting:prompt-model-cwd pm)))))
      (when (and header (plusp (length header)))
        (%write-colored-segments *standard-output* theme
                                 (list (nshell.domain.prompting:make-prompt-segment header :host)))
        (terpri))
      (%write-colored-segments *standard-output* theme segments)
      (when right-format
        (%write-right-prompt theme segments
                             (%format-segments right-format pm failure-explain-p)
                             terminal-width))
      (finish-output)
      (values (%segments-visible-width segments) header))))
(defun %emit-terminal-integration-sequence (kind value &optional host)
  (when (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
    (labels ((write-osc (payload)
               (write-char #\Esc *standard-output*)
               (write-char #\] *standard-output*)
               (write-string payload *standard-output*)
               (write-char #\Esc *standard-output*)
               (write-char #\\ *standard-output*))
             (safe-title (text)
               (map 'string
                    (lambda (character)
                      (let ((code (char-code character)))
                        (if (or (<= code #x1f)
                                (<= #x7f code #x9f))
                            #\Space
                            character)))
                    text))
             (safe-host (text)
               (let ((filtered
                       (coerce
                        (remove-if-not
                         (lambda (character)
                           (or (alpha-char-p character)
                               (digit-char-p character)
                               (find character "._-:[]")))
                         (coerce (or text "localhost") 'list))
                        'string)))
                 (if (and (find #\: filtered)
                          (not (find #\[ filtered)))
                     (format nil "[~a]" filtered)
                     filtered)))
             (encoded-path (path)
               (with-output-to-string (output)
                 (loop for octet across (nshell.util:utf-8-octets path)
                       for character = (code-char octet)
                       do (if (or (<= (char-code #\A) octet (char-code #\Z))
                                  (<= (char-code #\a) octet (char-code #\z))
                                  (<= (char-code #\0) octet (char-code #\9))
                                  (find character "/-._~"))
                              (write-char character output)
                              (format output "%~2,'0X" octet))))))
      (ecase kind
        (:osc7
         (write-osc (format nil "7;file://~a~a" (safe-host host) (encoded-path value))))
        (:osc133
         (write-osc (concatenate 'string "133;" value)))
        (:title
         (write-osc (concatenate 'string "0;" (safe-title value)))))
      (finish-output *standard-output*)
      t)))
