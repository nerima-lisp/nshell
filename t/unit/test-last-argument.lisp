(in-package #:nshell/test)

(describe "last-argument-domain-tests"
  ;; quoted-probability 0: GEN-SHELL-WORD-LIST's quoted words can emit a
  ;; single-quoted word ending in '\' (e.g. "'\\'"), which scan-input reads as an
  ;; unterminated string (backslash escapes the closing quote), while the
  ;; tokenizer treats '\' inside single quotes as literal (bash's behavior).
  ;; Plain words keep the last-word model exact; double- and backslash-quoted
  ;; source spelling is pinned by the fixed input below, and the single-quote/
  ;; backslash difference is left to the parsing lane.
  (it "p1-command-line-last-argument-matches-the-last-word-model"
      "The last word of a plain word list is the last argument; fewer than two words yield nil."
    (check-property (:trials 100)
        ((words (gen-shell-word-list :min-words 0 :max-words 4 :quoted-probability 0)))
      (let ((line (format nil "~{~a~^ ~}" words)))
        (if (>= (length words) 2)
            (string= (nshell.domain.history:command-line-last-argument line)
                     (car (last words)))
            (null (nshell.domain.history:command-line-last-argument line))))))

  (it "p2-history-last-argument-at-matches-a-newest-first-model"
      "Walking newest-first and skipping entries without arguments matches the index lookup."
    (check-property (:trials 100)
        ((lines (gen-shell-command-list :min-lines 0 :max-lines 6))
         (index (gen-in-range -1 6)))
      (let* ((history (apply #'history-with-lines
                             (reverse (mapcar (lambda (words)
                                                (format nil "~{~a~^ ~}" words))
                                              lines))))
             ;; Independent model: the insertable last argument of a line is its
             ;; last word when the line has at least two words, and nil otherwise
             ;; (one word is only a command, with no argument).
             (model (and (not (minusp index))
                         (nth index
                              (remove nil
                                      (mapcar (lambda (words)
                                                (and (>= (length words) 2)
                                                     (car (last words))))
                                              lines))))))
        (equal (nshell.domain.history:history-last-argument-at history index)
               model))))

  ;; 回帰の固定入力: 二重引用とバックスラッシュ引用の末尾引数を押さえる回帰例。
  (it "history-command-line-last-argument-extracts-final-argument"
      "The last-argument helper ignores the command word and keeps source quoting."
    (expect "\"hello world\"" :to-equal
            (nshell.domain.history:command-line-last-argument
             "git commit -m \"hello world\""))
    (expect "my\\ file" :to-equal
            (nshell.domain.history:command-line-last-argument
             "echo my\\ file")))

  ;; 固定入力のまま: 演算子・リダイレクト・fd 接頭辞・代入・プロセス置換・隣接引用符の合体は、
  ;; 生成器が到達しない分岐を押さえる回帰例。
  (it-each (("echo before <(cat file)" "<(cat file)")
            ("echo >(cat file)" ">(cat file)")
            ("echo <(cat file) after" "after"))
      "history-command-line-last-argument-preserves-process-substitution-span ~S"
      (line expected)
    (expect expected :to-equal
            (nshell.domain.history:command-line-last-argument line)))

  (it-each (("printf kept > \"out\"file" "kept")
            ("printf kept > out\\ file next" "next"))
      "history-command-line-last-argument-skips-logical-redirection-targets ~S"
      (line expected)
    (expect expected :to-equal
            (nshell.domain.history:command-line-last-argument line)))

  (it-each (("echo hi 2>out.txt" "hi")
            ("echo hi 2>out.txt next" "next")
            ("grep error log 2>&1" "log")
            ("echo hi 2>&1 next" "next")
            ("echo kept > out && grep next 2>&1 final" "final"))
      "history-command-line-last-argument-skips-file-descriptor-redirection-prefixes ~S"
      (line expected)
    (expect expected :to-equal
            (nshell.domain.history:command-line-last-argument line)))

  (it "history-command-line-last-argument-skips-leading-assignments"
    (expect "--short" :to-equal
            (nshell.domain.history:command-line-last-argument "A=1 B=2 git status --short"))
    (expect (nshell.domain.history:command-line-last-argument "A=1 B=2") :to-be-null))

  (it-each (("echo ignored && git" nil)
            ("echo ignored || git status --short" "--short")
            ("echo ignored ; git" nil)
            ("echo ignored & git status --short" "--short"))
      "history-command-line-last-argument-respects-command-separators ~S"
      (line expected)
    (if expected
        (expect expected :to-equal
                (nshell.domain.history:command-line-last-argument line))
        (expect (nshell.domain.history:command-line-last-argument line) :to-be-null)))

  (it-each (("echo one | grep two" "two")
            ("echo one | grep \"two\"words" "\"two\"words")
            ("echo hi > out" "hi")
            ("echo \"hello\"world" "\"hello\"world"))
      "history-command-line-last-argument-preserves-pipes-coalescing-and-redirections ~S"
      (line expected)
    (expect expected :to-equal
            (nshell.domain.history:command-line-last-argument line)))

  ;; 例のまま: value-struct のコピー関数不在と内部カーソル構造の検査で、生成入力の関数として書けない
  (it "history-last-argument-scan-cursor-projects-token-and-word-boundaries"
    "Last-argument scanning uses scanner token spans for raw logical words."
    (let* ((line "echo \"hello\"world > out")
           (tokens
             (nshell.domain.parsing:scan-result-tokens
              (nshell.domain.parsing:scan-input
               line :reader-context :bare-line)))
           (command-token
             (find :command-head tokens
                   :key #'nshell.domain.parsing:scan-token-kind))
           (word-token
             (find :string tokens
                   :key #'nshell.domain.parsing:scan-token-kind))
           (window
             (nshell.domain.history::%history-token-window-from-remaining
              (member word-token tokens :test #'eq)))
           (cursor
             (nshell.domain.history::%make-history-logical-word-cursor
              (nshell.domain.history::%history-logical-words tokens)))
           (command-word nil)
           (argument-word nil))
      (multiple-value-setq
       (command-word cursor)
       (nshell.domain.history::%history-logical-word-cursor-consume-matching-token
        cursor command-token))
      (multiple-value-setq
       (argument-word cursor)
       (nshell.domain.history::%history-logical-word-cursor-consume-matching-token
        cursor word-token))
      (expect (fboundp 'nshell.domain.history::copy-%history-token-window) :to-be-falsy)
      (expect (fboundp 'nshell.domain.history::copy-%history-logical-word-cursor) :to-be-falsy)
      (expect (fboundp 'nshell.domain.history::copy-%history-last-argument-scan-state) :to-be-falsy)
      (expect word-token :to-be (nshell.domain.history::%history-token-window-current window))
      (expect :whitespace :to-be
              (nshell.domain.parsing:scan-token-kind
               (nshell.domain.history::%history-token-window-next window)))
      (expect "echo" :to-equal
              (nshell.domain.history::%history-word-source line command-word))
      (expect "\"hello\"world" :to-equal
              (nshell.domain.history::%history-word-source line argument-word)))))
