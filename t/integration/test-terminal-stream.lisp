(in-package #:nshell/test)

(describe "terminal-integration-tests"
  (it "terminal-stream-decodes-meta-y"
    "ESC y is decoded as Meta-Y for yank-pop."
    (let ((event (single-key-event-from-string (esc-sequence "y"))))
      (expect :alt-y :to-be (nshell.infrastructure.terminal:key-event-type event))))
  (it "terminal-stream-reads-esc-and-a-fast-character-as-alt-in-every-mode"
    "ESC followed by a character within the escape delay is an Alt chord; a lone ESC stays Escape."
    (let ((event (single-key-event-from-string (esc-sequence "e"))))
      (expect :alt-e :to-be (nshell.infrastructure.terminal:key-event-type event)))
    (let ((events (read-key-events-from-string (format nil "~c" #\Esc))))
      (expect 1 :to-equal (length events))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type (first events)))))
  (it "terminal-stream-waits-the-escape-delay-for-the-next-character"
    "A character arriving after 20 ms but inside the 30 ms delay still joins the ESC."
    (expect 30 :to-equal nshell.infrastructure.terminal::*escape-delay-ms*)
    (let ((ready nil) (polls 0))
      (with-temporary-function
          ('nshell.infrastructure.terminal::input-ready-p
           (lambda (&optional stream)
             (declare (ignore stream))
             (incf polls)
             (when (> polls 25) (setf ready t))
             ready))
        (with-temporary-function
            ('nshell.infrastructure.terminal::next-input-char
             (lambda (&optional stream) (declare (ignore stream)) #\e))
          (let ((event (nshell.infrastructure.terminal::read-escape-key-event)))
            (expect :alt-e :to-be
                    (nshell.infrastructure.terminal:key-event-type event)))))))
  (it "terminal-stream-preserves-unrecognized-escape-prefix-character"
    "An unrecognized ESC prefix leaves the following character available."
    (let* ((events
             (read-key-events-from-string
              (format nil "~cJx" #\Esc)))
           (next-event (second events)))
      (expect 3 :to-equal (length events))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type (first events)))
      (expect :char :to-be
              (nshell.infrastructure.terminal:key-event-type next-event))
      (expect #\J :to-equal
              (nshell.infrastructure.terminal:key-event-char next-event))))


  (it "terminal-stream-decodes-printable-and-control-keys"
    "Terminal input is decoded through the public stream reader."
    (let* ((control-cases '((0 . :ctrl-space)
                            (1 . :ctrl-a)
                            (2 . :ctrl-b)
                            (3 . :ctrl-c)
                            (4 . :ctrl-d)
                            (5 . :ctrl-e)
                            (6 . :ctrl-f)
                            (7 . :ctrl-g)
                            (8 . :backspace)
                            (11 . :ctrl-k)
                            (12 . :ctrl-l)
                            (14 . :ctrl-n)
                            (16 . :ctrl-p)
                            (18 . :ctrl-r)
                            (19 . :ctrl-s)
                            (20 . :ctrl-t)
                            (21 . :ctrl-u)
                            (22 . :ctrl-v)
                            (23 . :ctrl-w)
                            (24 . :ctrl-x)
                            (25 . :ctrl-y)
                            (31 . :ctrl-underscore)))
           (events (read-key-events-from-string
                    (coerce (append (list #\a #\Tab #\Newline)
                                    (mapcar (lambda (case)
                                              (code-char (car case)))
                                            control-cases))
                            'string))))
      (expect (+ 3 (length control-cases)) :to-equal (length events))
      (expect :char :to-be (nshell.infrastructure.terminal:key-event-type (first events)))
      (expect #\a :to-equal (nshell.infrastructure.terminal:key-event-char (first events)))
      (expect :tab :to-be (nshell.infrastructure.terminal:key-event-type (second events)))
      (expect :enter :to-be (nshell.infrastructure.terminal:key-event-type (third events)))
      (loop :for event :in (nthcdr 3 events)
            :for case :in control-cases
            :do (expect (cdr case) :to-be (nshell.infrastructure.terminal:key-event-type event)))))

  (it "terminal-stream-decodes-unicode-graphic-characters"
    "Unicode graphic characters pass through terminal decoding into input state."
    (let* ((line "echo あ漢")
           (events (read-key-events-from-string line))
           (state (apply-key-events-to-input-state
                   (input-state)
                   events)))
      (expect (length line) :to-equal (length events))
      (expect (every (lambda (event)
                   (eq :char (nshell.infrastructure.terminal:key-event-type event)))
                 events) :to-be-truthy)
      (expect line :to-equal (nshell.presentation:input-state-buffer state))
      (expect (length line) :to-equal (nshell.presentation:input-state-cursor-pos state))))

  (it "terminal-stream-decodes-csi-navigation"
    "Common CSI sequences produce navigation events and ignore cursor reports."
    (dolist (case '(("[A" . :up)
                  ("[B" . :down)
                  ("[C" . :right)
                  ("[D" . :left)
                  ("[H" . :home)
                  ("[F" . :end)
                  ("[3~" . :delete)
                  ("[5~" . :page-up)
                  ("[6~" . :page-down)
                  ("[Z" . :shift-tab)
                  ("[1;1R" . :ignore)))
    (let ((event (single-key-event-from-string (esc-sequence (car case)))))
      (expect (cdr case) :to-be
              (nshell.infrastructure.terminal:key-event-type event)))))

  (it "terminal-stream-reads-focus-reports-without-inserting-characters"
    "ESC [ I and ESC [ O update the focus state and never reach the input buffer."
    (let ((nshell.infrastructure.terminal:*terminal-focus-state* :unknown))
      (let* ((events (read-key-events-from-string
                      (concatenate 'string (esc-sequence "[O") "a")))
             (state (apply-key-events-to-input-state (input-state) events)))
        (expect :unfocused :to-be
                nshell.infrastructure.terminal:*terminal-focus-state*)
        (expect :ignore :to-be
                (nshell.infrastructure.terminal:key-event-type (first events)))
        (expect (nshell.presentation:input-state-buffer state) :to-equal "a"))
      (let* ((events (read-key-events-from-string (esc-sequence "[I")))
             (state (apply-key-events-to-input-state (input-state) events)))
        (expect :focused :to-be
                nshell.infrastructure.terminal:*terminal-focus-state*)
        (expect (nshell.presentation:input-state-buffer state) :to-equal ""))))

  (it "terminal-stream-ignores-cursor-report-without-consuming-following-input"
    "A numeric cursor report is ignored while later typed input is applied."
    (let* ((events (read-key-events-from-string
                    (concatenate 'string (esc-sequence "[24;80R") "ab")))
           (state (apply-key-events-to-input-state (input-state) events)))
      (expect 3 :to-equal (length events))
      (expect :ignore :to-be
              (nshell.infrastructure.terminal:key-event-type (first events)))
      (expect :char :to-be
              (nshell.infrastructure.terminal:key-event-type (second events)))
      (expect #\a :to-equal
              (nshell.infrastructure.terminal:key-event-char (second events)))
      (expect :char :to-be
              (nshell.infrastructure.terminal:key-event-type (third events)))
      (expect #\b :to-equal
              (nshell.infrastructure.terminal:key-event-char (third events)))
      (expect "ab" :to-equal (nshell.presentation:input-state-buffer state))
      (expect 2 :to-equal (nshell.presentation:input-state-cursor-pos state))))

  (it "terminal-stream-decodes-bracketed-paste-as-single-event"
    "Bracketed paste content is decoded as one structured paste event."
    (let* ((paste-text (format nil "echo one~%echo two"))
           (events (read-key-events-from-string
                    (concatenate 'string
                                 (esc-sequence "[200~")
                                 paste-text
                                 (esc-sequence "[201~")
                                 "x")))
           (paste (first events))
           (next (second events)))
      (expect 2 :to-equal (length events))
      (expect :paste :to-be (nshell.infrastructure.terminal:key-event-type paste))
      (expect (list :protocol :bracketed :text paste-text) :to-equal (nshell.infrastructure.terminal:key-event-data paste))
      (expect :char :to-be (nshell.infrastructure.terminal:key-event-type next))
      (expect #\x :to-equal (nshell.infrastructure.terminal:key-event-char next))))

  (it "terminal-stream-normalizes-bracketed-paste-newlines"
    "Bracketed paste normalizes CRLF and CR line endings to LF."
    (let* ((raw-paste (format nil "echo one~C~Cecho two~Cecho three"
                              #\Return #\Newline #\Return))
           (normalized-paste (format nil "echo one~%echo two~%echo three"))
           (events (read-key-events-from-string
                    (concatenate 'string
                                 (esc-sequence "[200~")
                                 raw-paste
                                 (esc-sequence "[201~"))))
           (paste (first events)))
      (expect 1 :to-equal (length events))
      (expect :paste :to-be (nshell.infrastructure.terminal:key-event-type paste))
      (expect (list :protocol :bracketed :text normalized-paste) :to-equal (nshell.infrastructure.terminal:key-event-data paste))))

  (it "terminal-stream-caps-bracketed-paste-retention"
    "Bracketed paste input is consumed fully but retained text is bounded."
    (let* ((limit nshell.infrastructure.terminal::*max-bracketed-paste-size*)
           (paste-text (make-string (+ limit 128) :initial-element #\x))
           (events (read-key-events-from-string
                    (concatenate 'string
                                 (esc-sequence "[200~")
                                 paste-text
                                 (esc-sequence "[201~")
                                 "x")))
           (paste (first events))
           (next (second events)))
      (expect 2 :to-equal (length events))
      (expect limit :to-equal
              (length (getf (nshell.infrastructure.terminal:key-event-data paste)
                            :text)))
      (expect :char :to-be (nshell.infrastructure.terminal:key-event-type next))
      (expect #\x :to-equal (nshell.infrastructure.terminal:key-event-char next))))

  (it "terminal-stream-decodes-modified-arrows"
    "Modified terminal navigation keys are normalized before presentation handling."
    (let ((shift-right (single-key-event-from-string (esc-sequence "[1;2C")))
          (shift-left (single-key-event-from-string (esc-sequence "[1;2D")))
          (alt-left (single-key-event-from-string (esc-sequence "[1;3D")))
          (ctrl-right (single-key-event-from-string (esc-sequence "[1;5C")))
          (shift-ctrl-right (single-key-event-from-string (esc-sequence "[1;6C"))))
      (expect :shift-right :to-be (nshell.infrastructure.terminal:key-event-type shift-right))
      (expect :shift-left :to-be (nshell.infrastructure.terminal:key-event-type shift-left))
      (expect :alt-left :to-be (nshell.infrastructure.terminal:key-event-type alt-left))
      (expect :ctrl-right :to-be (nshell.infrastructure.terminal:key-event-type ctrl-right))
      (expect :shift-ctrl-right :to-be (nshell.infrastructure.terminal:key-event-type shift-ctrl-right))))

  (it "terminal-stream-decodes-unknown-escape-events"
    "Unknown CSI, SS3, and SGR mouse forms remain explicit events."
    (let ((unknown-csi (single-key-event-from-string (esc-sequence "[999~")))
          (unknown-ss3 (single-key-event-from-string (esc-sequence "O?")))
          (unknown-sgr-mouse (single-key-event-from-string (esc-sequence "[<0;12;34M")))
          (empty-csi (single-key-event-from-string (esc-sequence "[")))
          (empty-ss3 (single-key-event-from-string (esc-sequence "O"))))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-csi))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-ss3))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-sgr-mouse))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type empty-csi))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type empty-ss3))))

  (it "terminal-stream-decodes-remaining-escape-boundaries"
    "Raw, paste-boundary, modifier, and control input remain explicit events."
    (let ((raw-escape (single-key-event-from-string (string #\Esc)))
          (paste-end (single-key-event-from-string (esc-sequence "[201~")))
          (unterminated-paste
            (single-key-event-from-string
             (concatenate 'string (esc-sequence "[200~") "abc")))
          (unknown-csi (single-key-event-from-string (esc-sequence "[q")))
          (unknown-meta (single-key-event-from-string (esc-sequence "z")))
          (unknown-nul (single-key-event-from-string (string (code-char 0))))
          (carriage-return (single-key-event-from-string (string #\Return)))
          (delete (single-key-event-from-string (string (code-char 127))))
          (shift-alt-right (single-key-event-from-string (esc-sequence "[1;4C")))
          (alt-ctrl-right (single-key-event-from-string (esc-sequence "[1;7C")))
          (all-right (single-key-event-from-string (esc-sequence "[1;8C"))))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type raw-escape))
      (expect :ignore :to-be
              (nshell.infrastructure.terminal:key-event-type paste-end))
      (expect :paste :to-be
              (nshell.infrastructure.terminal:key-event-type unterminated-paste))
      (expect (list :protocol :bracketed :text "abc") :to-equal
              (nshell.infrastructure.terminal:key-event-data unterminated-paste))
      (expect :unknown :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-csi))
      (expect :escape :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-meta))
      ;; A terminal sends NUL for Ctrl-Space.
      (expect :ctrl-space :to-be
              (nshell.infrastructure.terminal:key-event-type unknown-nul))
      (expect :enter :to-be
              (nshell.infrastructure.terminal:key-event-type carriage-return))
      (expect :backspace :to-be
              (nshell.infrastructure.terminal:key-event-type delete))
      (expect :shift-alt-right :to-be
              (nshell.infrastructure.terminal:key-event-type shift-alt-right))
      (expect :alt-ctrl-right :to-be
              (nshell.infrastructure.terminal:key-event-type alt-ctrl-right))
      (expect :shift-alt-ctrl-right :to-be
              (nshell.infrastructure.terminal:key-event-type all-right))))

  (it "terminal-stream-decodes-ss3-and-navigation-aliases"
    "SS3 navigation and tilde home/end aliases map to normalized events."
    (let ((ss3-up (single-key-event-from-string (esc-sequence "OA")))
          (ss3-down (single-key-event-from-string (esc-sequence "OB")))
          (ss3-right (single-key-event-from-string (esc-sequence "OC")))
          (ss3-left (single-key-event-from-string (esc-sequence "OD")))
          (ss3-home (single-key-event-from-string (esc-sequence "OH")))
          (ss3-end (single-key-event-from-string (esc-sequence "OF")))
          (tilde-home (single-key-event-from-string (esc-sequence "[1~")))
          (tilde-end (single-key-event-from-string (esc-sequence "[4~")))
          (tilde-home-alias (single-key-event-from-string (esc-sequence "[7~")))
          (tilde-end-alias (single-key-event-from-string (esc-sequence "[8~"))))
      (expect :up :to-be (nshell.infrastructure.terminal:key-event-type ss3-up))
      (expect :down :to-be (nshell.infrastructure.terminal:key-event-type ss3-down))
      (expect :right :to-be (nshell.infrastructure.terminal:key-event-type ss3-right))
      (expect :left :to-be (nshell.infrastructure.terminal:key-event-type ss3-left))
      (expect :home :to-be (nshell.infrastructure.terminal:key-event-type ss3-home))
      (expect :end :to-be (nshell.infrastructure.terminal:key-event-type ss3-end))
      (expect :home :to-be (nshell.infrastructure.terminal:key-event-type tilde-home))
      (expect :end :to-be (nshell.infrastructure.terminal:key-event-type tilde-end))
      (expect :home :to-be (nshell.infrastructure.terminal:key-event-type tilde-home-alias))
      (expect :end :to-be (nshell.infrastructure.terminal:key-event-type tilde-end-alias))))

  ;; The cursor query tests use heap string streams: a stack-allocated
  ;; WITH-INPUT-FROM-STRING stream can share its address, and so its
  ;; terminal reader state, with a stream created by a later test.
  (it "terminal-stream-queries-cursor-position"
    "Cursor position reports are decoded to 1-based coordinates."
    (let ((response (coerce (list #\Esc #\[ #\6 #\; #\1 #\1 #\R) 'string))
          (captured-output nil)
          (row nil)
          (column nil))
      (let ((input (make-string-input-stream response)))
        (let ((*standard-input* input))
          (setf captured-output
                (with-output-to-string (output)
                  (let ((*standard-output* output))
                    (multiple-value-setq (row column)
                      (nshell.infrastructure.terminal:query-cursor-position
                       :attempts 8 :sleep-seconds 0)))))))
      (expect row :to-equal 6)
      (expect column :to-equal 11)
      (expect captured-output :to-equal (esc-sequence "[6n"))))

  (it "terminal-stream-cursor-query-preserves-ordinary-input"
    "A missing cursor response must not consume the next ordinary key."
    (let ((input (make-string-input-stream "x")))
      (let ((*standard-input* input))
        (with-output-to-string (output)
          (let ((*standard-output* output))
            (multiple-value-bind (row column)
                (nshell.infrastructure.terminal:query-cursor-position
                 :attempts 1 :sleep-seconds 0)
              (expect row :to-equal nil)
              (expect column :to-equal nil)
              (expect (nshell.infrastructure.terminal::next-input-char)
                      :to-equal #\x)))))))

  (it "terminal-stream-cursor-query-handles-empty-and-incomplete-responses"
    "Cursor queries return NIL values and preserve an incomplete escape response."
    (let ((empty-output nil)
          (empty-row :unset)
          (empty-column :unset))
      (let ((input (make-string-input-stream "")))
        (let ((*standard-input* input))
          (setf empty-output
                (with-output-to-string (output)
                  (let ((*standard-output* output))
                    (multiple-value-setq (empty-row empty-column)
                      (nshell.infrastructure.terminal:query-cursor-position
                       :attempts 1 :sleep-seconds 0)))))))
      (expect empty-row :to-equal nil)
      (expect empty-column :to-equal nil)
      (expect empty-output :to-equal (esc-sequence "[6n")))
    (let ((input (make-string-input-stream (string #\Esc))))
      (let ((*standard-input* input))
        (with-output-to-string (output)
          (let ((*standard-output* output))
            (multiple-value-bind (row column)
                (nshell.infrastructure.terminal:query-cursor-position
                 :attempts 1 :sleep-seconds 0)
              (expect row :to-equal nil)
              (expect column :to-equal nil)
              (expect (nshell.infrastructure.terminal::next-input-char)
                      :to-equal #\Esc)))))))

  (it "terminal-stream-decodes-meta-editing-keys"
    "ESC-prefixed Meta editing chords normalize to presentation key events."
    (let ((meta-b (single-key-event-from-string (esc-sequence "b")))
          (meta-f (single-key-event-from-string (esc-sequence "f")))
          (meta-c (single-key-event-from-string (esc-sequence "c")))
          (meta-d (single-key-event-from-string (esc-sequence "d")))
          (meta-l (single-key-event-from-string (esc-sequence "l")))
          (meta-r (single-key-event-from-string (esc-sequence "r")))
          (meta-dot (single-key-event-from-string (esc-sequence ".")))
          (meta-hash (single-key-event-from-string (esc-sequence "#")))
          (meta-s (single-key-event-from-string (esc-sequence "s")))
          (meta-t (single-key-event-from-string (esc-sequence "t")))
          (meta-u (single-key-event-from-string (esc-sequence "u")))
          (meta-shift-s (single-key-event-from-string (esc-sequence "S")))
          (meta-shift-u (single-key-event-from-string (esc-sequence "U")))
          (meta-backspace
            (single-key-event-from-string
             (coerce (list #\Esc (code-char 127)) 'string)))
          (meta-control-h
            (single-key-event-from-string
             (coerce (list #\Esc (code-char 8)) 'string))))
      (expect :alt-b :to-be (nshell.infrastructure.terminal:key-event-type meta-b))
      (expect :alt-f :to-be (nshell.infrastructure.terminal:key-event-type meta-f))
      (expect :alt-c :to-be (nshell.infrastructure.terminal:key-event-type meta-c))
      (expect :alt-d :to-be (nshell.infrastructure.terminal:key-event-type meta-d))
      (expect :alt-l :to-be (nshell.infrastructure.terminal:key-event-type meta-l))
      (expect :alt-r :to-be (nshell.infrastructure.terminal:key-event-type meta-r))
      (expect :alt-dot :to-be (nshell.infrastructure.terminal:key-event-type meta-dot))
      (expect :alt-hash :to-be (nshell.infrastructure.terminal:key-event-type meta-hash))
      (expect :alt-s :to-be (nshell.infrastructure.terminal:key-event-type meta-s))
      (expect :alt-t :to-be (nshell.infrastructure.terminal:key-event-type meta-t))
      (expect :alt-u :to-be (nshell.infrastructure.terminal:key-event-type meta-u))
      (expect :alt-s :to-be (nshell.infrastructure.terminal:key-event-type meta-shift-s))
      (expect :alt-u :to-be (nshell.infrastructure.terminal:key-event-type meta-shift-u))
      (expect :alt-backspace :to-be (nshell.infrastructure.terminal:key-event-type meta-backspace))
      (expect :alt-backspace :to-be (nshell.infrastructure.terminal:key-event-type meta-control-h)))))
