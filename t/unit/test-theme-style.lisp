(in-package #:nshell/test)
(describe "multiplexer-terminal-tests"
  (it "detects screen and tmux terminal capabilities"
    (let* ((names '("TERM" "COLORTERM" "NO_COLOR"))
           (old-values (mapcar #'host-kit:getenv names))
           (nshell.infrastructure.terminal:*terminal-color-depth* nil))
      (unwind-protect
           (progn
             (sb-posix:unsetenv "COLORTERM")
             (sb-posix:unsetenv "NO_COLOR")
             (dolist (term '("screen-256color" "tmux-256color"))
               (sb-posix:setenv "TERM" term 1)
               (nshell.infrastructure.terminal:reset-terminal-color-depth)
               (expect :256 :to-be (nshell.infrastructure.terminal::%detect-terminal-color-depth))
               (expect :256 :to-be (nshell.infrastructure.terminal:terminal-color-depth))
               (with-temporary-function
                   ('nshell.infrastructure.terminal:interactive-terminal-p
                    (lambda (&optional fd) (declare (ignore fd)) t))
                 (expect (nshell.infrastructure.terminal:terminal-control-sequences-supported-p)
                         :to-be-truthy))))
        (loop for name in names for old in old-values do
          (if old (sb-posix:setenv name old 1) (sb-posix:unsetenv name)))))))

;;; Local generators and helpers for the theme-style properties.  They are
;;; theme-specific, so they live here rather than in t/support; every generator
;;; draws only from the cl-weave seeded RNG, carries a shrink function, and is
;;; given a name, as t/support/pbt-generators.lisp requires.

(defparameter %theme-named-color-tokens
  '("black" "red" "green" "yellow" "blue" "magenta" "cyan" "white"
    "brblack" "brred" "brgreen" "bryellow" "brblue" "brmagenta" "brcyan" "brwhite")
  "One canonical color name per 16-color palette index, used to generate specs.")

(defparameter %theme-named-color-by-index
  '((0 . "black") (1 . "red") (2 . "green") (3 . "yellow") (4 . "blue")
    (5 . "magenta") (6 . "cyan") (7 . "white") (8 . "brblack") (9 . "brred")
    (10 . "brgreen") (11 . "bryellow") (12 . "brblue") (13 . "brmagenta")
    (14 . "brcyan") (15 . "brwhite"))
  "Canonical color name for each palette index, used to re-serialize a style.")

(defparameter %theme-flag-tokens
  '(("--bold" . :bold) ("--dim" . :dim) ("--italic" . :italic)
    ("--underline" . :underline) ("--reverse" . :reverse))
  "Canonical long flag tokens and the text-style attribute each one enables.")

(defparameter %theme-default-roles
  (nshell.domain.configuration:theme-roles
   (nshell.domain.configuration:default-theme))
  "Roles of the default preset, used to pick a role for theme-set-color tests.")

(defun %theme-choose (rng items)
  "Draw one ITEM from a fixed list, using only the cl-weave RNG."
  (nth (pbt-random-below rng (length items)) items))

(defun %theme-hex-color-token (rng)
  "Return a random 3- or 6-digit hex color token, with or without a leading '#'."
  (let* ((digits "0123456789abcdef")
         (length (if (zerop (pbt-random-below rng 2)) 3 6))
         (hash-p (zerop (pbt-random-below rng 2)))
         (body (make-string length)))
    (dotimes (index length body)
      (setf (char body index)
            (char digits (pbt-random-below rng (length digits)))))
    (if hash-p (concatenate 'string "#" body) body)))

(defun %theme-color-token (rng)
  "Return one valid foreground color token: named, hex, or the no-color word."
  (ecase (pbt-random-below rng 3)
    (0 (%theme-choose rng %theme-named-color-tokens))
    (1 (%theme-hex-color-token rng))
    (2 (%theme-choose rng '("normal" "default")))))

(defun %theme-flag-attrs (rng)
  "Return a random subset of the flag attributes (:BOLD :DIM :ITALIC :UNDERLINE :REVERSE)."
  (let ((attrs '()))
    (dolist (pair %theme-flag-tokens (nreverse attrs))
      (when (zerop (pbt-random-below rng 2))
        (push (cdr pair) attrs)))))

(defun %theme-flag-token (attr)
  "Return the canonical long flag token for ATTR."
  (car (rassoc attr %theme-flag-tokens)))

(defun %theme-spec-parts (rng)
  "Return a list (FG BG ATTRS): a foreground token, a background token or NIL,
  and a list of flag attributes."
  (list (%theme-color-token rng)
        (when (zerop (pbt-random-below rng 2)) (%theme-color-token rng))
        (%theme-flag-attrs rng)))

(defun %theme-render-spec (parts)
  "Serialize (FG BG ATTRS) parts into a valid style spec string."
  (destructuring-bind (fg bg attrs) parts
    (format nil "~{~a~^ ~}"
            (append (list fg)
                    (mapcar #'%theme-flag-token attrs)
                    (when bg (list (format nil "--background=~a" bg)))))))

(defun %theme-valid-spec (rng)
  "Return a valid style spec string (see %THEME-SPEC-PARTS)."
  (%theme-render-spec (%theme-spec-parts rng)))

(defun gen-theme-valid-spec ()
  "Generator for a valid style spec string (see %THEME-VALID-SPEC)."
  (make-pbt-generator
   #'%theme-valid-spec
   :shrink (lambda (spec)
             (when (stringp spec)
               (remove spec (list "normal") :test #'string=)))
   :name :theme-valid-spec))

(defun gen-theme-spec-parts ()
  "Generator for structured (FG BG ATTRS) spec parts."
  (make-pbt-generator
   #'%theme-spec-parts
   :shrink (lambda (parts)
             (when (and (listp parts) (= (length parts) 3))
               (remove parts (list (list "normal" nil nil)) :test #'equal)))
   :name :theme-spec-parts))

(defun gen-theme-distinct-color-pair ()
  "Generator for two distinct color tokens, joined by a space in the property."
  (make-pbt-generator
   (lambda (rng)
     (let ((a (%theme-color-token rng)))
       (loop for b = (%theme-color-token rng)
             until (not (string= a b))
             finally (return (list a b)))))
   :shrink (lambda (pair)
             (when (and (listp pair) (= (length pair) 2))
               (remove pair (list (list "normal" "default")) :test #'equal)))
   :name :theme-distinct-color-pair))

(defun %theme-unknown-word (rng)
  "Return a lowercase token containing #\\%, which no color name, hex digit or
  flag token contains.  The token is therefore not a color, a flag or a
  background token, whatever the parser does."
  (let* ((alphabet "abcdefghijklmnopqrstuvwxyz%")
         (length (1+ (pbt-random-below rng 6)))
         (word (make-string length)))
    (dotimes (index length word)
      (setf (char word index)
            (char alphabet (pbt-random-below rng (length alphabet)))))
    (setf (char word (pbt-random-below rng length)) #\%)
    word))

(defun %theme-malformed-hex (rng)
  "Return a digit-bearing token whose length is not 3 or 6.  Color names are
  letters only and a hex color is exactly 3 or 6 hex digits, so the token is
  neither, whatever the parser does."
  (let* ((digits "0123456789abcdef")
         (length (%theme-choose rng '(1 2 4 5 7 8)))
         (token (make-string length)))
    (dotimes (index length token)
      (setf (char token index)
            (char digits (pbt-random-below rng (length digits)))))
    (setf (char token (pbt-random-below rng length))
          (char "0123456789" (pbt-random-below rng 10)))
    token))

(defun gen-theme-unknown-token ()
  "Generator for a token that is invalid by construction, without asking the
  parser: a word containing #\\%, a digit-bearing token that is not 3 or 6 hex
  digits, or a background token whose color is such a word.  None of the three
  can be a color, a flag or a valid background token."
  (make-pbt-generator
   (lambda (rng)
     (case (pbt-random-below rng 3)
       (0 (%theme-unknown-word rng))
       (1 (%theme-malformed-hex rng))
       (2 (format nil "--background=~a" (%theme-unknown-word rng)))))
   :shrink (lambda (token)
             (when (stringp token)
               (remove token (list "bogus") :test #'string=)))
   :name :theme-unknown-token))

(defun gen-theme-role ()
  "Generator for one role of the default preset."
  (make-pbt-generator
   (lambda (rng) (%theme-choose rng %theme-default-roles))
   :shrink (lambda (role)
             (when (member role %theme-default-roles)
               (remove role (list (first %theme-default-roles)))))
   :name :theme-role))

(defun %theme-named-color-name (index)
  "Return the canonical color name for INDEX, or NIL."
  (cdr (assoc index %theme-named-color-by-index)))

(defun %theme-serialize-color (color)
  "Return the canonical token for COLOR (NIL, (:RGB R G B), or (:NAMED I))."
  (cond
    ((null color) "normal")
    ((eq (first color) :rgb)
     (destructuring-bind (r g b) (rest color)
       (format nil "#~2,'0x~2,'0x~2,'0x" r g b)))
    ((eq (first color) :named)
     (%theme-named-color-name (second color)))
    (t (error "Cannot serialize style color ~s" color))))

(defun %theme-serialize-style (style)
  "Return a canonical valid spec string for STYLE."
  (let ((tokens '()))
    (push (%theme-serialize-color
           (nshell.domain.configuration:text-style-foreground style))
          tokens)
    (when (nshell.domain.configuration:text-style-bold style) (push "--bold" tokens))
    (when (nshell.domain.configuration:text-style-dim style) (push "--dim" tokens))
    (when (nshell.domain.configuration:text-style-italic style) (push "--italic" tokens))
    (when (nshell.domain.configuration:text-style-underline style) (push "--underline" tokens))
    (when (nshell.domain.configuration:text-style-reverse style) (push "--reverse" tokens))
    (when (nshell.domain.configuration:text-style-background style)
      (push (format nil "--background=~a"
                    (%theme-serialize-color
                     (nshell.domain.configuration:text-style-background style)))
            tokens))
    (format nil "~{~a~^ ~}" (nreverse tokens))))

(defun %theme-style-equal (a b)
  "True when TEXT-STYLEs A and B agree on every field."
  (and (equal (nshell.domain.configuration:text-style-foreground a)
              (nshell.domain.configuration:text-style-foreground b))
       (equal (nshell.domain.configuration:text-style-background a)
              (nshell.domain.configuration:text-style-background b))
       (equal (nshell.domain.configuration:text-style-bold a)
              (nshell.domain.configuration:text-style-bold b))
       (equal (nshell.domain.configuration:text-style-dim a)
              (nshell.domain.configuration:text-style-dim b))
       (equal (nshell.domain.configuration:text-style-italic a)
              (nshell.domain.configuration:text-style-italic b))
       (equal (nshell.domain.configuration:text-style-underline a)
              (nshell.domain.configuration:text-style-underline b))
       (equal (nshell.domain.configuration:text-style-reverse a)
              (nshell.domain.configuration:text-style-reverse b))))

(defun %theme-color-well-formed-p (color)
  "True when COLOR is NIL, (:RGB R G B) with 0<=R,G,B<=255, or (:NAMED I) with 0<=I<=15."
  (or (null color)
      (and (consp color)
           (let ((tag (first color))
                 (rest (rest color)))
             (cond
               ((eq tag :rgb)
                (and (= (length rest) 3)
                     (every (lambda (n) (and (integerp n) (<= 0 n 255))) rest)))
               ((eq tag :named)
                (and (= (length rest) 1)
                     (let ((i (first rest)))
                       (and (integerp i) (<= 0 i 15)))))
               (t nil))))))

(defun %theme-style-well-formed-p (style)
  "True when STYLE's colors are well-formed and every flag is a boolean."
  (and (nshell.domain.configuration:text-style-p style)
       (%theme-color-well-formed-p (nshell.domain.configuration:text-style-foreground style))
       (%theme-color-well-formed-p (nshell.domain.configuration:text-style-background style))
       (every (lambda (flag) (typep flag 'boolean))
              (list (nshell.domain.configuration:text-style-bold style)
                    (nshell.domain.configuration:text-style-dim style)
                    (nshell.domain.configuration:text-style-italic style)
                    (nshell.domain.configuration:text-style-underline style)
                    (nshell.domain.configuration:text-style-reverse style)))))

(describe "theme-style-spec-tests"
  (it "style-spec-parses-hex-color-and-flags"
    (let ((style (nshell.domain.configuration:parse-style-spec "5fafff --bold")))
      (expect (nshell.domain.configuration:text-style-p style) :to-be-truthy)
      (expect '(:rgb 95 175 255)
              :to-equal
              (nshell.domain.configuration:text-style-foreground style))
      (expect (nshell.domain.configuration:text-style-bold style) :to-be-truthy)
      (expect (nshell.domain.configuration:text-style-underline style) :to-be-falsy)
      (expect (nshell.domain.configuration:text-style-background style) :to-be-null)))

  (it "style-spec-parses-short-hex-named-colors-and-background"
    (let ((style (nshell.domain.configuration:parse-style-spec
                  "#fff --underline --background=303030")))
      (expect '(:rgb 255 255 255)
              :to-equal
              (nshell.domain.configuration:text-style-foreground style))
      (expect '(:rgb 48 48 48)
              :to-equal
              (nshell.domain.configuration:text-style-background style))
      (expect (nshell.domain.configuration:text-style-underline style) :to-be-truthy))
    (let ((style (nshell.domain.configuration:parse-style-spec "brblue -i -r")))
      (expect '(:named 12)
              :to-equal
              (nshell.domain.configuration:text-style-foreground style))
      (expect (nshell.domain.configuration:text-style-italic style) :to-be-truthy)
      (expect (nshell.domain.configuration:text-style-reverse style) :to-be-truthy)))

  (it "style-spec-no-color-and-empty-fixed-inputs"
    "Fixed inputs kept from the replaced normal/empty example: a no-color word, an empty or whitespace-only spec, and a no-color word with --dim."
    (dolist (spec '("normal" "" "  "))
      (let ((style (nshell.domain.configuration:parse-style-spec spec)))
        (expect (nshell.domain.configuration:text-style-foreground style) :to-be-null)))
    (let ((style (nshell.domain.configuration:parse-style-spec "default --dim")))
      (expect (nshell.domain.configuration:text-style-foreground style) :to-be-null)
      (expect (nshell.domain.configuration:text-style-dim style) :to-be-truthy)))

  (it "style-spec-rejects-unknown-tokens-and-repeated-colors"
    (expect (lambda () (nshell.domain.configuration:parse-style-spec "bogus"))
            :to-throw 'nshell.domain.configuration:invalid-style-spec)
    (expect (lambda () (nshell.domain.configuration:parse-style-spec "red blue"))
            :to-throw 'nshell.domain.configuration:invalid-style-spec)
    (expect (lambda () (nshell.domain.configuration:parse-style-spec "--background=nope"))
            :to-throw 'nshell.domain.configuration:invalid-style-spec)
    (expect (nshell.domain.configuration:valid-style-spec-p "red --bold") :to-be-truthy)
    (expect (nshell.domain.configuration:valid-style-spec-p "12345") :to-be-falsy))

  (it "theme-set-color-rejects-an-invalid-spec"
    "Fixed input from the replaced theme-set-color example: an unparsable spec propagates invalid-style-spec through make-theme."
    (expect (lambda ()
              (nshell.domain.configuration:theme-set-color
               (nshell.domain.configuration:default-theme) :command "nope"))
            :to-throw 'nshell.domain.configuration:invalid-style-spec))

  (property "pbt-style-spec-round-trips"
      "A valid style spec parses to a well-formed text-style consistent with its tokens, re-serializes, and re-parses identically."
      ((parts (gen-theme-spec-parts)))
      (destructuring-bind (fg bg attrs) parts
        (let* ((spec (%theme-render-spec parts))
               (style (nshell.domain.configuration:parse-style-spec spec))
               (fg-color (nth-value 0 (nshell.domain.configuration:parse-style-color fg)))
               (bg-color (when bg
                           (nth-value 0 (nshell.domain.configuration:parse-style-color bg)))))
          (and (nshell.domain.configuration:valid-style-spec-p spec)
               (%theme-style-well-formed-p style)
               (equal fg-color (nshell.domain.configuration:text-style-foreground style))
               (equal bg-color (nshell.domain.configuration:text-style-background style))
               (eq (and (member :bold attrs) t)
                   (nshell.domain.configuration:text-style-bold style))
               (eq (and (member :dim attrs) t)
                   (nshell.domain.configuration:text-style-dim style))
               (eq (and (member :italic attrs) t)
                   (nshell.domain.configuration:text-style-italic style))
               (eq (and (member :underline attrs) t)
                   (nshell.domain.configuration:text-style-underline style))
               (eq (and (member :reverse attrs) t)
                   (nshell.domain.configuration:text-style-reverse style))
               (%theme-style-equal
                style
                (nshell.domain.configuration:parse-style-spec
                 (%theme-serialize-style style)))))))

  (property "pbt-style-spec-rejects-two-foreground-colors"
      "Two distinct color tokens in one spec signal invalid-style-spec."
      ((pair (gen-theme-distinct-color-pair)))
      (handler-case
          (progn (nshell.domain.configuration:parse-style-spec
                  (format nil "~a ~a" (first pair) (second pair)))
                 nil)
        (nshell.domain.configuration:invalid-style-spec () t)))

  (property "pbt-style-spec-rejects-an-unknown-token"
      "An invalid token is rejected alone and after a valid color: valid-style-spec-p is false and parse-style-spec signals invalid-style-spec in both forms."
      ((token (gen-theme-unknown-token)))
      (flet ((rejects-p (spec)
               (and (null (nshell.domain.configuration:valid-style-spec-p spec))
                    (handler-case
                        (progn (nshell.domain.configuration:parse-style-spec spec) nil)
                      (nshell.domain.configuration:invalid-style-spec () t)))))
        (and (rejects-p token)
             (rejects-p (format nil "red ~a" token)))))

  (property "pbt-theme-set-color-round-trips"
      "Setting a role's color keeps its spec string and parsed style, leaving other roles unchanged."
      ((spec (gen-theme-valid-spec))
       (role (gen-theme-role)))
      (let* ((base (nshell.domain.configuration:default-theme))
             (updated (nshell.domain.configuration:theme-set-color base role spec)))
        (and (string= spec (nshell.domain.configuration:theme-color updated role))
             (%theme-style-equal (nshell.domain.configuration:parse-style-spec spec)
                                 (nshell.domain.configuration:theme-style updated role))
             (every (lambda (other)
                      (string= (nshell.domain.configuration:theme-color base other)
                               (nshell.domain.configuration:theme-color updated other)))
                    (remove role %theme-default-roles)))))

  (property "pbt-theme-rename-changes-only-the-name"
      "Renaming a theme changes its name and preserves every role entry."
      ((name (gen-string :min-length 1 :max-length 12
                         :characters "abcdefghijklmnopqrstuvwxyz")))
      (let* ((base (nshell.domain.configuration:default-theme))
             (renamed (nshell.domain.configuration:theme-rename base name)))
        (and (string= name (nshell.domain.configuration:theme-name renamed))
             (equal (nshell.domain.configuration:theme-entries base)
                    (nshell.domain.configuration:theme-entries renamed))))))

(describe "theme-preset-tests"
  ;; Kept as an example: this asserts the default theme's declarative role set
  ;; and flags, a conformance table that is not an invariant over generated input.
  (it "default-theme-configures-editor-prompt-and-completion-roles"
    (let ((theme (nshell.domain.configuration:default-theme)))
      (expect "dracula" :to-equal (nshell.domain.configuration:theme-name theme))
      (dolist (role '(:command :builtin :keyword :option :quote :variable :path
                      :operator :comment :error :autosuggestion
                      :prompt-path :prompt-git :prompt-git-dirty :prompt-ok
                      :prompt-error :prompt-time :prompt-duration
                      :prompt-continuation
                      :completion-command :completion-directory
                      :completion-description :completion-selected))
        (expect (nshell.domain.configuration:text-style-p
                 (nshell.domain.configuration:theme-style theme role))
                :to-be-truthy))
      (expect (nshell.domain.configuration:text-style-bold
               (nshell.domain.configuration:theme-style theme :command))
              :to-be-truthy)
      (expect (nshell.domain.configuration:text-style-underline
               (nshell.domain.configuration:theme-style theme :path))
              :to-be-truthy)
      (expect (member :command (nshell.domain.configuration:theme-roles theme))
              :to-be-truthy)
      (expect (assoc :command (nshell.domain.configuration:theme-entries theme))
              :to-be-truthy)))

  ;; Kept as an example: this checks the declarative preset data (e.g. dracula's
  ;; (:rgb 139 233 253) command foreground), a conformance check rather than a property.
  (it "presets-resolve-by-name-and-share-the-role-set"
    (expect "nshell" :to-equal (first (nshell.domain.configuration:theme-preset-names)))
    (expect (member "dracula" (nshell.domain.configuration:theme-preset-names)
                    :test #'string=)
            :to-be-truthy)
    (let ((dracula (nshell.domain.configuration:find-theme-preset "Dracula"))
          (default (nshell.domain.configuration:default-theme)))
      (expect "dracula" :to-equal (nshell.domain.configuration:theme-name dracula))
      (expect (nshell.domain.configuration:theme-roles default)
              :to-equal
              (nshell.domain.configuration:theme-roles dracula))
      (expect '(:rgb 139 233 253)
              :to-equal
              (nshell.domain.configuration:text-style-foreground
               (nshell.domain.configuration:theme-style dracula :command))))
    (expect (nshell.domain.configuration:find-theme-preset "no-such-theme") :to-be-null)
    (let ((mono (nshell.domain.configuration:find-theme-preset "mono")))
      (expect (nshell.domain.configuration:text-style-foreground
               (nshell.domain.configuration:theme-style mono :command))
              :to-be-null)
      (expect (nshell.domain.configuration:text-style-bold
               (nshell.domain.configuration:theme-style mono :command))
              :to-be-truthy))))

(describe "ansi-style-sequence-tests"
  ;; Kept as an example: the expected value is the literal ANSI SGR escape string,
  ;; which cannot be written as a function of the input (T0 "output text itself").
  (it "style-sequence-emits-truecolor-256-and-16-color-forms"
    (expect (esc-sequence "[1;38;2;95;175;255m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground '(:rgb 95 175 255) :bold t :depth :truecolor))
    (expect (esc-sequence (format nil "[38;5;~dm" (cl-tty-kit:rgb-to-256 95 175 255)))
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground '(:rgb 95 175 255) :depth :256))
    (let ((sixteen (nshell.infrastructure.terminal:ansi-style-sequence
                    :foreground '(:rgb 255 0 0) :depth :16)))
      (expect (or (string= sixteen (esc-sequence "[31m"))
                  (string= sixteen (esc-sequence "[91m")))
              :to-be-truthy)))

  ;; Kept as an example: the expected value is the literal ANSI SGR escape string.
  (it "style-sequence-keeps-the-hue-of-pastel-colors-on-16-color-terminals"
    (expect (esc-sequence "[94m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground (quote (:rgb 95 175 255)) :depth :16))
    (expect (esc-sequence "[96m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground (quote (:rgb 95 215 215)) :depth :16))
    (expect (esc-sequence "[93m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground (quote (:rgb 215 175 95)) :depth :16))
    (expect (esc-sequence "[90m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground (quote (:rgb 128 128 128)) :depth :16))
    (expect (esc-sequence "[100m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :background (quote (:rgb 97 110 136)) :depth :16)))

  ;; Kept as an example: the expected value is the literal ANSI SGR escape string.
  (it "style-sequence-maps-named-colors-to-basic-codes"
    (expect (esc-sequence "[94m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground '(:named 12) :depth :truecolor))
    (expect (esc-sequence "[4;41m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :background '(:named 1) :underline t :depth :16)))

  ;; Kept as an example: the expected value is the literal ANSI SGR escape string.
  (it "style-sequence-drops-colors-without-color-support"
    (expect (esc-sequence "[1m")
            :to-equal
            (nshell.infrastructure.terminal:ansi-style-sequence
             :foreground '(:rgb 95 175 255) :bold t :depth :none))
    (expect "" :to-equal (nshell.infrastructure.terminal:ansi-style-sequence
                          :depth :truecolor)))

  ;; Kept as an example: this verifies a global-state binding, not an invariant.
  (it "color-depth-honours-an-explicit-binding"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :256))
      (expect :256 :to-be (nshell.infrastructure.terminal:terminal-color-depth)))
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* nil))
      (expect (member (nshell.infrastructure.terminal:terminal-color-depth)
                      '(:truecolor :256 :16 :none))
              :to-be-truthy)))

  ;; Kept as an example: the expected value is the literal ANSI SGR escape string.
  (it "theme-color-to-ansi-uses-the-theme-style-or-the-fallback-table"
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* :truecolor)
          (theme (nshell.domain.configuration:default-theme)))
      (expect (esc-sequence "[1;38;2;139;233;253m")
              :to-equal
              (nshell.presentation:theme-color->ansi theme :command))
      (expect (esc-sequence "[4;38;2;189;147;249m")
              :to-equal
              (nshell.presentation:theme-color->ansi theme :path))
      (expect (esc-sequence "[34;1m")
              :to-equal
              (nshell.presentation:theme-color->ansi
               (nshell.domain.configuration:make-theme :name "empty") :builtin)))))
