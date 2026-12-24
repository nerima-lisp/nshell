(in-package #:nshell/test)

(defparameter *completion-screen-widths* '(54 100))

(defparameter *completion-screen-colors* '(:truecolor :none))

(defparameter *completion-screen-views*
  '((:tab-list :tab :down :down)
    (:tab-scrolled :tab :up)
    (:search :tab :ctrl-s #\a)
    (:search-no-match :tab :ctrl-s #\q #\q)
    (:file-picker :file-picker :down)
    (:file-picker-query :file-picker #\s #\r #\c)))

(defun %completion-screen-candidates ()
  (loop for index from 1 to 30
        for kind = (nth (mod index 3) '(:command :directory :file))
        collect (nshell.domain.completion:make-candidate
                 (format nil "candidate-~2,'0d" index)
                 :kind kind
                 :description (if (eq kind :command) "runs a thing" ""))))

(defun %completion-screen-paths ()
  (loop for index from 1 to 30
        collect (format nil "src/record/file-~2,'0d.lisp" index)))

(defun %completion-screen-apply-keys (keys)
  (dolist (key keys)
    (setf nshell.presentation::*input-state*
          (nth-value 0 (if (characterp key)
                           (reduce-once nshell.presentation::*input-state* :char key)
                           (reduce-once nshell.presentation::*input-state* key))))))

(defun %completion-screen-open (source)
  (let ((base (input-state :buffer "cat " :cursor-pos 4)))
    (setf nshell.presentation::*input-state* base)
    (ecase source
      (:tab
       (with-temporary-functions
           (('nshell.presentation::%completion-session-valid-p
             (lambda (state)
               (declare (ignore state))
               nil))
            ('nshell.presentation::%refresh-completion-session-state
             (lambda (state)
               (values state (%completion-screen-candidates)))))
         (capture-standard-output
           (nshell.presentation::%process-complete-output-event))))
      (:file-picker
       (setf nshell.presentation::*input-state*
             (nshell.presentation::start-file-picker
              base (%completion-screen-paths)))))))

(defun %completion-screen-output (width color source keys)
  "What the completion renderer writes after SOURCE is opened and KEYS are typed."
  (with-repl-test-state
    (let ((nshell.infrastructure.terminal:*terminal-color-depth* color)
          (nshell.domain.prompting:*git-status-resolver*
            (lambda (directory)
              (declare (ignore directory))
              (values nil nil)))
          (nshell.presentation::*file-picker-worker* nil)
          (nshell.presentation::*completion-start-search-p* nil)
          (nshell.presentation::*completion-rendered-lines* 0)
          (nshell.presentation::*completion-search-focus-restore* nil)
          (nshell.presentation::*completion-preview-image* nil)
          (nshell.presentation::*status-line-rendered-p* nil)
          (nshell.presentation::*terminal-capabilities* nil))
      (with-temporary-functions
          (('nshell.infrastructure.acl:get-terminal-size
            (lambda () (values 8 width)))
           ('nshell.presentation::%cached-preview-image
            (lambda (path)
              (declare (ignore path))
              nil))
           ('nshell.infrastructure.acl:read-regular-file-bytes
            (lambda (path limit)
              (declare (ignore path limit))
              (sb-ext:string-to-octets (format nil "first line~%second line")
                                       :external-format :utf-8))))
        (%completion-screen-open source)
        (%completion-screen-apply-keys keys)
        (let ((nshell.presentation::*interactive-terminal-installed-p* t)
              (nshell.presentation::*prompt-rendered-lines* 1)
              (nshell.presentation::*prompt-rendered-cursor-row* 0)
              (nshell.presentation::*prompt-rendered-prompt-width* 2)
              (nshell.presentation::*prompt-rendered-terminal-width* width))
          (capture-standard-output
            (nshell.presentation::%render-current-completion-results)))))))

(defun %encode-screen-output (output)
  "OUTPUT as printable lines: control characters and braces become {HEX}."
  (let ((lines '())
        (line (make-string-output-stream)))
    (loop for character across output
          for code = (char-code character)
          do (if (or (< code 32) (= code 127) (find character "{}"))
                 (format line "{~2,'0X}" code)
                 (write-char character line))
             (when (char= character #\Newline)
               (push (get-output-stream-string line) lines)))
    (push (get-output-stream-string line) lines)
    (nreverse lines)))

(defun %completion-screen-records ()
  (loop for width in *completion-screen-widths*
        append (loop for color in *completion-screen-colors*
                     append (loop for (view source . keys) in *completion-screen-views*
                                  collect (list (list width color view)
                                                (%encode-screen-output
                                                 (%completion-screen-output
                                                  width color source keys)))))))

(describe "completion-screen-record"
  (it "writes the bytes recorded from c8ab351535fe"
    (let ((records (%completion-screen-records)))
      (expect (mapcar #'first *completion-screen-record*)
              :to-equal (mapcar #'first records))
      (loop for (name lines) in *completion-screen-record*
            for (nil actual) in records
            do (expect (list name actual) :to-equal (list name lines))))))
