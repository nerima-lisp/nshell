(in-package #:nshell.domain.completion)

(defparameter +builtin-command-catalog+
  (%command-catalog
   (list
   (list :command "echo"
         :synopsis "echo [argument ...]"
         :description "print arguments; use $NAME or ,EXPR for S-expression values")
   (list :command "printf"
         :synopsis "printf FORMAT [argument ...]"
         :description "format and print arguments")
   (list :command "pwd"
         :synopsis "pwd"
         :description "print working directory")
   (list :command "cd"
         :synopsis "cd [dir]"
         :description "change directory")
   (list :command "pushd"
         :synopsis "pushd dir"
         :description "push directory onto the stack and change to it")
   (list :command "popd"
         :synopsis "popd"
         :description "pop the directory stack and change to it")
   (list :command "dirs"
         :synopsis "dirs"
         :description "print the directory stack")
   (list :command "functions"
         :synopsis "functions [-e] [NAME]"
         :description "list, show, or erase functions"
         :flags '("-e" "--erase"))
   (list :command "builtin"
         :synopsis "builtin NAME [args...]"
         :description "run a builtin, bypassing functions and aliases")
   (list :command "exit"
         :synopsis "exit"
         :description "exit the shell")
   (list :command "fg"
         :synopsis "fg [job-id]"
         :description "bring job to foreground")
   (list :command "bg"
         :synopsis "bg [job-id]"
         :description "resume job in background")
   (list :command "jobs"
         :synopsis "jobs"
         :description "list jobs")
   (list :command "disown"
         :synopsis "disown [job-id]"
         :description "remove job from job list")
   (list :command "set"
         :synopsis
         "set [-x|--export] [-l|--local|-g|--global] name value... | set [-e|--erase] name... | set [-q|--query] name..."
         :description "manage variables"
         :flags '("-x" "--export" "-l" "--local" "-g" "--global"
                  "-e" "--erase" "-q" "--query"))
   (list :command "export"
         :synopsis "export name[=value] ..."
         :description "export variable to environment")
   (list :command "unset"
         :synopsis "unset [name ...]"
         :description "remove shell variables")
   (list :command "alias"
         :synopsis "alias [name expansion...] | alias -e name... | alias -q name..."
         :description "manage aliases"
         :flags '("-e" "-q"))
   (list :command "abbr"
         :synopsis
         "abbr [-a [-p command|anywhere] name expansion...] [-e name...] [-q name...] [-l] [-s]"
         :description "manage abbreviations"
         :flags '("-a" "--add" "-p" "--position" "command" "anywhere"
                  "-e" "--erase" "-q" "--query" "-l" "--list" "-s" "--show"))
   (list :command "agent"
         :synopsis "agent TASK"
         :description "run approved AI steps")
   (list :command "ai"
      :synopsis "ai status|check|reset|log [N]|set [KEY VALUE]|why|explain [COMMAND]"
      :description "inspect and configure AI"
      :subcommands (quote ("status" "check" "reset" "log" "set" "why" "explain")))
   (list :command "ai-provider"
         :synopsis "ai-provider PROVIDER [:model NAME] [:host URL]"
         :description "choose the AI provider")
   (list :command "theme"
         :synopsis "theme [show|list|use NAME|set ROLE SPEC|reset]"
         :description "pick or tune the color theme"
         :flags '("show" "list" "use" "set" "reset"))
   (list :command "prompt"
         :synopsis "prompt [show|left FORMAT|right FORMAT|reset|preview FORMAT]"
         :description "customize the prompt format"
         :flags '("show" "left" "right" "reset" "preview"))
   (list :command "bind"
         :synopsis "bind [-e KEY] [--reset] [KEY [ACTION|COMMAND]] | bind KEY --command COMMAND"
         :description "bind an editing action or command; editing actions take precedence"
         :flags '("-e" "--reset" "--command"))
   (list :command "complete"
         ;; Assembled: longer than 100 columns, and a string literal cannot be
         ;; split across source lines without changing its value.
         :synopsis (concatenate 'string
                                "complete -C LINE: print completion candidates for the supplied command line"
                                " in the current shell context, one candidate per line"
                                "")
         :description "print completion candidates"
         :flags '("-c" "--command" "-f" "--flag" "-l" "--long-option"
                  "-s" "--short-option" "-a" "--arguments" "-d" "--description"
                  "-e" "--erase" "-C" "--do-complete"))
   (list :command "type"
         :synopsis "type [OPTIONS] NAME [...]"
         :description "show command type"
         :flags '("-a" "--all" "-s" "--short" "-f" "--no-functions"
                  "--color" "-q" "--query" "--quiet" "-p" "--path" "-P" "--force-path"
                  "-t" "--type" "-h" "--help")
         :option-values '(("--color" "always" "auto")))
   (list :command "which"
         :synopsis "which NAME [...]"
         :description "show command path")
   (list :command "test"
         :synopsis "test expression"
         :description "evaluate conditional")
   (list :command "["
         :synopsis "[ expression ]"
         :description "evaluate conditional")
   (list :command "string"
         ;; Assembled: longer than 100 columns, and a string literal cannot be
         ;; split across source lines without changing its value.
         :synopsis (concatenate 'string
                                "string collect|length|lower|upper|join|split"
                                "|replace|match|repeat|sub|trim ...;"
                                " string replace|match|repeat|sub|trim ...")
         :description "manipulate strings"
         :flags '("collect" "length" "lower" "upper" "join" "split" "replace"
                  "match" "repeat" "sub" "trim" "-a" "--all" "-q" "--quiet"
                  "-i" "--ignore-case" "--allow-empty" "-N" "--no-newline"
                  "-n" "--count" "-m" "--max" "-s" "--start" "-l" "--length"
                  "--left" "-e" "--end" "-r" "--right" "--regex" "-c" "--chars"
                  "--"))
   (list :command "source"
         :synopsis "source file"
         :description "execute commands from file")
   (list :command "."
         :synopsis ". file"
         :description "execute commands from file")
   (list :command "read"
         :synopsis "read [-p prompt] variable"
         :description "read line of input"
         :flags '("-p"))
   (list :command "history"
         ;; Assembled: longer than 100 columns, and a string literal cannot be
         ;; split across source lines without changing its value.
         :synopsis (concatenate 'string
                                "history [search"
                                " [--prefix|--contains|--exact|--case-sensitive] query"
                                " | delete command | clear | size]")
         :description "show and manage command history"
         :flags '("search" "delete" "clear" "size" "--prefix" "--contains" "--exact"
                  "--case-sensitive"))
   (list :command "help"
         :synopsis "help [command]"
         :description "show help")
   (list :command "clip"
         :synopsis "clip < input"
         :description "copy input to the clipboard")
   (list :command "exec"
         :synopsis "exec command [args...]"
         :description "replace shell with command")
   (list :command "true"
         :synopsis "true"
         :description "return success")
   (list :command "false"
         :synopsis "false"
         :description "return failure"))))

(defparameter +external-command-catalog+
  (%command-catalog
   (list
   (list :command "git"
         :description "distributed version control"
         :subcommands '((:name "add" :description "stage changes")
                        (:name "am" :description "apply patches from a mailbox")
                        (:name "apply" :description "apply a patch")
                        (:name "archive" :description "create an archive of files")
                        (:name "bisect" :description "find the commit that introduced a bug")
                        (:name "blame" :description "show who last changed each line")
                        (:name "branch" :description "list, create or delete branches")
                        (:name "bundle" :description "move objects by archive")
                        (:name "checkout" :description "switch branches or restore paths")
                        (:name "cherry" :description "find commits not yet upstream")
                        (:name "cherry-pick" :description "apply existing commits")
                        (:name "clean" :description "remove untracked files")
                        (:name "clone" :description "copy a repository")
                        (:name "commit" :description "record changes")
                        (:name "config" :description "get and set options")
                        (:name "describe" :description "name a commit from a tag")
                        (:name "diff" :description "show changes")
                        (:name "difftool" :description "show changes with an external tool")
                        (:name "fetch" :description "download objects and refs")
                        (:name "format-patch" :description "prepare patches for mail")
                        (:name "fsck" :description "verify the object database")
                        (:name "gc" :description "clean up and compress the repository")
                        (:name "grep" :description "search tracked files")
                        (:name "help" :description "open the manual of a git command")
                        (:name "init" :description "create an empty repository")
                        (:name "log" :description "show commit history")
                        (:name "ls-files" :description "list files in the index")
                        (:name "ls-remote" :description "list references of a remote")
                        (:name "maintenance" :description "run repository upkeep tasks")
                        (:name "merge" :description "join histories")
                        (:name "merge-base" :description "find a common ancestor")
                        (:name "mergetool" :description "resolve merge conflicts")
                        (:name "mv" :description "move or rename a tracked file")
                        (:name "notes" :description "add or inspect commit notes")
                        (:name "pull" :description "fetch and integrate")
                        (:name "push" :description "update remote refs")
                        (:name "range-diff" :description "compare two commit ranges")
                        (:name "rebase" :description "reapply commits on another base")
                        (:name "reflog" :description "show the history of refs")
                        (:name "remote" :description "manage remote repositories")
                        (:name "reset" :description "move HEAD or unstage changes")
                        (:name "restore" :description "restore working tree files")
                        (:name "rev-parse" :description "resolve revision names")
                        (:name "revert" :description "commit the inverse of a commit")
                        (:name "rm" :description "stop tracking files")
                        (:name "shortlog" :description "summarize the log by author")
                        (:name "show" :description "show an object")
                        (:name "sparse-checkout" :description "check out part of the tree")
                        (:name "stash" :description "set changes aside")
                        (:name "status" :description "show working tree status")
                        (:name "submodule" :description "manage submodules")
                        (:name "switch" :description "switch branches")
                        (:name "tag" :description "list, create or delete tags")
                        (:name "worktree" :description "manage linked working trees"))
         :flags '("-C" "-c" "--help" "--version" "--no-pager" "--paginate"
                  "--no-replace-objects" "--no-lazy-fetch" "--no-optional-locks"
                  "--no-advice"))
   (list :command "docker"
         :description "manage containers and images"
         :subcommands '("build" "compose" "exec" "images" "logs" "ps" "pull"
                        "push" "run" "stop")
         :flags '("--config" "--context" "--debug" "--help" "--host" "--log-level"
                  "--tls" "--tlscacert" "--tlscert" "--tlskey" "--version")
         :option-values '(("--log-level" "debug" "info" "warn" "error" "fatal")))
   (list :command "kubectl"
         :description "control Kubernetes clusters"
         :subcommands '("apply" "config" "create" "delete" "describe" "exec" "get"
                        "logs" "patch" "port-forward" "rollout" "scale")
         :flags '("--all-namespaces" "--context" "--help" "--kubeconfig"
                  "--namespace" "-n" "--output" "-o")
         :option-values '(("--output" "json" "yaml" "wide" "name")
                          ("-o" "json" "yaml" "wide" "name"))
         :exclusive-options '(("--all-namespaces" "--namespace" "-n")))
   (list :command "nix"
         :description "Nix package manager"
         :subcommands '("build" "develop" "flake" "fmt" "profile" "repl" "run"
                        "search" "shell" "store")
         :flags '("--accept-flake-config" "--extra-experimental-features" "--help"
                  "--impure" "--print-build-logs" "-L" "--version"))
   (list :command "cargo"
         :description "Rust package manager"
         :subcommands '("build" "check" "clean" "clippy" "doc" "fmt" "run" "test"
                        "update")
         :flags '("--color" "--help" "--manifest-path" "--offline" "--quiet" "-q"
                  "--verbose" "-v" "--version")
         :option-values '(("--color" "auto" "always" "never"))
         :option-value-kinds '(("--manifest-path" :file))
         :exclusive-options '(("--quiet" "-q" "--verbose" "-v")))
   (list :command "npm"
         :description "JavaScript package manager"
         :subcommands '("ci" "install" "link" "publish" "run" "test" "update"
                        "version")
         :flags '("--help" "--global" "-g" "--prefix" "--silent" "--verbose"
                  "--version"))
   (list :command "gh"
         :description "GitHub command line interface"
         :subcommands '("api" "auth" "browse" "gist" "issue" "pr" "release"
                        "repo" "run" "secret" "workflow")
         :flags '("--help" "--hostname" "--repo" "-R" "--version"))
   (list :command "go"
         :description "Go toolchain"
         :subcommands '("build" "clean" "doc" "env" "fmt" "generate" "get"
                        "install" "list" "mod" "run" "test" "tool" "version"
                        "vet" "work")
         :flags '("-C" "-mod" "-modfile" "-overlay" "-p" "-race" "-tags"
                  "-v" "-x" "--help")
         :option-values '(("-mod" "mod" "readonly" "vendor")))
   (list :command "python"
         :description "Python interpreter"
         :flags '("-B" "-E" "-I" "-O" "-OO" "-S" "-V" "-W" "-c" "-m" "-q"
                  "--help" "--version"))
   (list :command "pip"
         :description "Python package installer"
         :subcommands '("cache" "check" "config" "download" "freeze" "install"
                        "list" "show" "uninstall" "wheel")
         :flags '("--help" "--isolated" "--no-cache-dir" "--proxy" "--quiet"
                  "-q" "--require-virtualenv" "--verbose" "-v" "--version"))
   (list :command "make" :description "build automation tool")
   (list :command "curl"
         :description "transfer data with URLs"
         :flags '("-d" "--data" "-f" "--fail" "-H" "--header" "-I" "--head"
                  "-L" "--location" "-o" "--output" "-O" "--remote-name"
                  "-s" "--silent" "-u" "--user" "-v" "--verbose" "-X"
                  "--request" "--compressed" "--connect-timeout" "--help")
         :option-values '(("--request" "GET" "POST" "PUT" "PATCH" "DELETE" "HEAD")
                          ("-X" "GET" "POST" "PUT" "PATCH" "DELETE" "HEAD")))
   (list :command "jq"
         :description "command-line JSON processor"
         :flags '("-c" "--compact-output" "-r" "--raw-output" "-e"
                  "--exit-status" "-n" "--null-input" "-s" "--slurp" "-C"
                  "--color-output" "-M" "--monochrome-output" "--arg"
                  "--argjson" "--help"))
   (list :command "rg"
         :description "ripgrep search tool"
         :flags '("-F" "--fixed-strings" "-g" "--glob" "-i" "--ignore-case"
                  "-n" "--line-number" "-S" "--smart-case" "-t" "--type"
                  "-T" "--type-not" "--color" "--files" "--hidden" "--json"
                  "--help")
         :option-values '(("--color" "auto" "always" "never" "ansi")))
   (list :command "grep"
         :description "search text by pattern"
         :flags '("-E" "-F" "-H" "-I" "-R" "-i" "-n" "-q" "-r" "-v" "--color"
                  "--exclude" "--exclude-dir" "--help")
         :option-values '(("--color" "auto" "always" "never"))
         :exclusive-options '(("-E" "-F")))
   (list :command "find"
         :description "walk files matching expressions"
         :flags '("-L" "-H" "-P" "-name" "-iname" "-type" "-maxdepth" "-mindepth"
                  "-print" "-exec" "-delete"))
   (list :command "tar"
         :description "archive files"
         :flags '("-c" "-x" "-t" "-f" "-v" "-z" "-j" "-J" "--create" "--extract"
                  "--file" "--gzip" "--help"))
   (list :command "ssh"
         :description "OpenSSH remote login"
         :flags '("-A" "-F" "-J" "-L" "-N" "-R" "-T" "-V" "-i" "-l" "-p" "-v"))))
)
