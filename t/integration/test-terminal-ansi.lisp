(in-package #:nshell/test)

(describe
 "terminal-integration-tests"
 (it "terminal-ansi-emits-advanced-control-sequences"
  "Advanced terminal mode helpers emit standard ANSI control sequences."
  (with-temporary-function
      ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
       (lambda () t))
    (let ((output
         (with-output-to-string (stream)
           (nshell.infrastructure.terminal:ansi-hide-cursor stream)
           (nshell.infrastructure.terminal:ansi-show-cursor stream)
           (nshell.infrastructure.terminal:ansi-enable-bracketed-paste stream)
           (nshell.infrastructure.terminal:ansi-disable-bracketed-paste stream)
           (nshell.infrastructure.terminal:ansi-enable-focus-reporting stream)
           (nshell.infrastructure.terminal:ansi-disable-focus-reporting stream)
           (nshell.infrastructure.terminal:ansi-disable-sgr-mouse stream)
           (nshell.infrastructure.terminal:ansi-enable-alternate-screen stream)
           (nshell.infrastructure.terminal:ansi-disable-alternate-screen stream))))
    (expect (search (format nil "~C[?25l" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?25h" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?2004h" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?2004l" #\Esc) output) :to-be-truthy)
    (expect
     (search (format nil "~C[?1006l~C[?1000l" #\Esc #\Esc) output)
     :to-be-truthy)
    (expect (search (format nil "~C[?1004h" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?1004l" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?1049h" #\Esc) output) :to-be-truthy)
    (expect (search (format nil "~C[?1049l" #\Esc) output) :to-be-truthy))))
 (it "terminal-ansi-focus-reporting-resets-the-focus-state"
  "A disabled or re-enabled report stream leaves the state unknown, so a command that ran meanwhile still notifies."
  (with-temporary-function
      ((quote nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
       (lambda () t))
    (let ((nshell.infrastructure.terminal:*terminal-focus-state* :focused))
      (with-output-to-string (stream)
        (nshell.infrastructure.terminal:ansi-disable-focus-reporting stream))
      (expect :unknown :to-be nshell.infrastructure.terminal:*terminal-focus-state*)
      (expect (nshell.presentation::long-command-notification-sequence
               (lambda (name) (and (equal name "TERM_PROGRAM") "ghostty"))
               "sleep 30" 0 30000
               nshell.infrastructure.terminal:*terminal-focus-state*)
              :not :to-equal nil)
      (setf nshell.infrastructure.terminal:*terminal-focus-state* :focused)
      (with-output-to-string (stream)
        (nshell.infrastructure.terminal:ansi-enable-focus-reporting stream))
      (expect :unknown :to-be nshell.infrastructure.terminal:*terminal-focus-state*))))
 (it
  "terminal-ansi-cursor-motion-is-byte-identical-to-the-hand-rolled-form"
  "The cursor helpers emit exactly the sequences the presentation tier used to
build with (format t \"~~C[~~dA\" #\\Esc n) and friends. These are spelled out as
literals rather than delegated to cl-tty-kit so the test would still catch a
byte change if the kit's emitters ever moved."
  (flet ((emitted (thunk)
           (with-output-to-string (stream)
             (funcall thunk stream))))
    (expect
     (format nil "~C[2A" #\Esc)
     :to-equal
     (emitted
      (lambda (s)
        (nshell.infrastructure.terminal:ansi-cursor-up 2 s))))
    (expect
     (format nil "~C[3B" #\Esc)
     :to-equal
     (emitted
      (lambda (s)
        (nshell.infrastructure.terminal:ansi-cursor-down 3 s))))
    (expect
     (format nil "~C[12C" #\Esc)
     :to-equal
     (emitted
      (lambda (s)
        (nshell.infrastructure.terminal:ansi-cursor-forward 12 s))))
    (expect
     (format nil "~C[7D" #\Esc)
     :to-equal
     (emitted
      (lambda (s)
        (nshell.infrastructure.terminal:ansi-cursor-back 7 s))))
    (expect
     (format nil "~C[4G" #\Esc)
     :to-equal
     (emitted
      (lambda (s)
        (nshell.infrastructure.terminal:ansi-cursor-column 4 s))))))
 (it
  "terminal-ansi-sgr-helpers-are-byte-identical-to-the-hand-rolled-form"
  "The style helpers emit exactly the SGR sequences the presentation tier used
to write inline."
  (flet ((emitted (thunk)
           (with-output-to-string (stream)
             (funcall thunk stream))))
    (expect
     (format nil "~C[2m" #\Esc)
     :to-equal
     (emitted #'nshell.infrastructure.terminal:ansi-dim))
    (expect
     (format nil "~C[7m" #\Esc)
     :to-equal
     (emitted #'nshell.infrastructure.terminal:ansi-reverse))
    (expect
     (format nil "~C[0m" #\Esc)
     :to-equal
     (emitted #'nshell.infrastructure.terminal:ansi-reset-style))))
 (it
  "terminal-ansi-emits-exact-osc52-clipboard-sequence"
  "The clipboard helper emits OSC 52 with a base64 payload and BEL terminator."
  (let ((output
         (with-output-to-string (stream)
           (nshell.infrastructure.terminal:ansi-copy-to-clipboard
            "Hello, nshell!"
            stream))))
    (expect
     (format nil "~C]52;c;SGVsbG8sIG5zaGVsbCE=~C" #\Esc #\Bell)
     :to-equal
     output)))
 (it
  "terminal-ansi-osc52-encodes-utf8-before-base64"
  "Non-ASCII clipboard text is encoded as UTF-8 before base64."
  (let ((output
         (with-output-to-string (stream)
           (nshell.infrastructure.terminal:ansi-copy-to-clipboard "café" stream))))
    (expect (format nil "~C]52;c;Y2Fmw6k=~C" #\Esc #\Bell) :to-equal output)))
 (it
  "terminal-ansi-utf8-encoder-covers-code-point-widths"
  "UTF-8 conversion handles one-, two-, three-, and four-byte characters."
  (flet ((encoded (text)
           (nshell.infrastructure.terminal::%base64-encode-octets
            (nshell.util:utf-8-octets text))))
    (expect "QQ==" :to-equal (encoded "A"))
    (expect "w6k=" :to-equal (encoded "é"))
    (expect "4oKs" :to-equal (encoded (string (code-char #x20ac))))
    (expect "8J+YgA==" :to-equal (encoded (string (code-char #x1f600))))))
 (it
  "terminal-ansi-base64-encoder-handles-all-padding-widths"
  "The Base64 encoder handles empty, padded, and complete triplet input."
  (labels ((octets (&rest values)
             (make-array
              (length values)
              :element-type
              '(unsigned-byte 8)
              :initial-contents
              values))
           (encoded (&rest values)
             (nshell.infrastructure.terminal::%base64-encode-octets
              (apply #'octets values))))
    (expect "" :to-equal (encoded))
    (expect "QQ==" :to-equal (encoded 65))
    (expect "QUI=" :to-equal (encoded 65 66))
    (expect "QUJD" :to-equal (encoded 65 66 67))))
 (it
  "host-clipboard-feeds-input-to-native-process"
  "Host clipboard commands receive their input through the process layer."
  (skip-in-sandbox "Host clipboard integration requires an available cat command."
    (let ((nshell.infrastructure.terminal::+host-clipboard-commands+
            '(("cat"))))
      (expect t :to-equal
        (nshell.infrastructure.terminal::%write-host-clipboard "clipboard text")))))
 (it
  "terminal-ansi-color-code-falls-back-for-unknown-colors"
  "Known highlight colors use their configured code and unknown colors use the default."
  (expect 1 :to-equal (nshell.infrastructure.terminal:ansi-color-code "FF0000"))
  (expect
   7
   :to-equal
   (nshell.infrastructure.terminal:ansi-color-code "not-a-color"))))
