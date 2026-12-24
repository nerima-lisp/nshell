(in-package #:nshell.infrastructure.terminal)

;;; The one place that decides how many terminal columns text occupies.  Every
;;; renderer (prompt, completion, panels, record tables) asks these functions;
;;; none calls cl-tty-kit's width classifiers directly.

(defun char-display-width (char)
  "Terminal column width of CHAR, delegating to cl-tty-kit's Unicode-aware
classifier (control/combining -> 0, wide/emoji -> 2, otherwise 1)."
  (cl-tty-kit:char-width char))

(defun grapheme-display-width (grapheme)
  "Return GRAPHEME display width, correcting emoji clusters reported too narrow
by cl-tty-kit.

VS16 presentations, regional-indicator flags, and joined pictographs can render
as two-column glyphs even when GRAPHEME-WIDTH returns one."
  (let ((width (cl-tty-kit:grapheme-width grapheme)))
    (if (and (= width 1)
             (or (find (code-char #xFE0F) grapheme)
                 (and (= (length grapheme) 2)
                      (every (lambda (char)
                               (<= #x1F1E6 (char-code char) #x1F1FF))
                             grapheme))
                 (and (find (code-char #x200D) grapheme)
                      (some (lambda (char)
                              (let ((code (char-code char)))
                                (or (<= #x2600 code #x27FF)
                                    (<= #x1F000 code #x1FAFF))))
                            grapheme))))
        2
        width)))

(defun string-display-width (text)
  "Return TEXT's terminal width, using grapheme widths outside printable ASCII."
  (if (loop for char across text
            always (<= #x20 (char-code char) #x7e))
      (length text)
      (loop for grapheme in (cl-tty-kit:string-graphemes text)
            sum (grapheme-display-width grapheme))))

(declaim (inline c0-c1-control-char-p directional-control-char-p
                 terminal-control-char-p))

(defun c0-c1-control-char-p (char)
  "True when CHAR is a C0, DEL or C1 control character."
  (let ((code (char-code char)))
    (or (< code #x20)
        (<= #x7f code #x9f))))

(defun directional-control-char-p (char)
  "True when CHAR is a bidirectional control character or a line or paragraph
separator."
  (let ((code (char-code char)))
    (and (>= code #x061c)
         (or (= code #x061c)
             (<= #x200e code #x200f)
             (<= #x2028 code #x202e)
             (<= #x2066 code #x2069)))))

(defun terminal-control-char-p (char)
  "True when CHAR is a C0, DEL, C1 or bidirectional control character, which a
terminal acts on instead of drawing."
  (or (c0-c1-control-char-p char)
      (directional-control-char-p char)))

(defun %visible-text (text replaced-p)
  (if (notany replaced-p text)
      text
      (map '(simple-array character (*))
           (lambda (char)
             (let ((code (char-code char)))
               (cond ((not (funcall replaced-p char)) char)
                     ((< code #x20) (code-char (+ #x2400 code)))
                     ((= code #x7f) (code-char #x2421))
                     (t (code-char #xfffd)))))
           text)))

(defun terminal-visible-text (text &optional (kept '(#\Newline)))
  "TEXT with each control character not in KEPT replaced by one visible
character, so that offsets into TEXT stay valid for the result. C0 and DEL become
their control pictures; the others become U+FFFD."
  (%visible-text text (lambda (char)
                        (and (terminal-control-char-p char)
                             (not (member char kept))))))

(defun terminal-c0-c1-visible-text (text)
  "Like TERMINAL-VISIBLE-TEXT, but replace every C0, DEL and C1 character,
newlines included, and leave directional controls."
  (%visible-text text #'c0-c1-control-char-p))
