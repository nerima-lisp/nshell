(in-package #:nshell/test)

(describe "background noninteractive handoff"
  (it "runs an external command without stopping or taking the terminal"
    (:tags (quote (:background-handoff)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches background nshell under a PTY"
      (let* ((program (%absolute-sbcl-executable))
             (python (%resolve-real-external-executable "python3"))
             (script (format nil "import os, signal, sys, time~%before = os.tcgetpgrp(0)~%pid = os.fork()~%if pid == 0:~% os.setpgid(0, 0)~% os.execv(sys.argv[1], sys.argv[1:])~%deadline = time.monotonic() + 45~%while time.monotonic() < deadline:~% child, status = os.waitpid(pid, os.WNOHANG | os.WUNTRACED)~% if child:~%  if os.WIFSTOPPED(status):~%   print('STOP_SIGNAL=%d' % os.WSTOPSIG(status), flush=True)~%   os.killpg(pid, signal.SIGKILL)~%   os.waitpid(pid, 0)~%  elif os.WIFEXITED(status):~%   print('EXIT=%d' % os.WEXITSTATUS(status), flush=True)~%  else:~%   print('SIGNAL=%d' % os.WTERMSIG(status), flush=True)~%  break~% time.sleep(0.05)~%else:~% print('TIMEOUT', flush=True)~% os.killpg(pid, signal.SIGKILL)~% os.waitpid(pid, 0)~%print('FOREGROUND_UNCHANGED=%s' % (before == os.tcgetpgrp(0)), flush=True)~%"))
             (args (append (list "-c" script program "--noinform" "--disable-debugger")
                           (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                           (list "--eval" (%nshell-main-form '("--no-config" "--no-history" "--command" "(^sleep 1)")))))
             (pty nil))
        (unless (and program python)
          (error "The PTY background test requires SBCL and python3"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn (namestring python) args :rows 24 :cols 100))
               (let ((output (%e2e-pty-read-until (nshell.infrastructure.acl:pty-process-master-fd pty)
                                                   "FOREGROUND_UNCHANGED=True" :timeout 50.0)))
                 (format t "~&Background handoff: ~A~%" output)
                 (expect (search "EXIT=0" output) :to-be-truthy)
                 (expect (search "FOREGROUND_UNCHANGED=True" output) :to-be-truthy))
               (%assert-pty-child-exit pty))
          (%terminate-pty-process pty))))))

(describe "foreground noninteractive handoff"
  (it "restores the terminal after a foreground external command"
    (:tags (quote (:foreground-handoff)))
    #-(or darwin linux)
    (skip "PTY tests are only supported on Darwin and Linux")
    #+(or darwin linux)
    (skip-when-pty-unavailable "launches foreground nshell under a PTY"
      (let* ((program (%absolute-sbcl-executable))
             (python (%resolve-real-external-executable "python3"))
             (script (format nil "import os, signal, sys, time~%ready_r, ready_w = os.pipe()~%go_r, go_w = os.pipe()~%pid = os.fork()~%if pid == 0:~% os.close(ready_r); os.close(go_w)~% os.setpgid(0, 0)~% os.write(ready_w, b'R'); os.close(ready_w)~% os.read(go_r, 1); os.close(go_r)~% os.execv(sys.argv[1], sys.argv[1:])~%os.close(ready_w); os.close(go_r)~%os.read(ready_r, 1); os.close(ready_r)~%os.tcsetpgrp(0, pid)~%os.write(go_w, b'G'); os.close(go_w)~%saw_handoff = False~%deadline = time.monotonic() + 45~%while time.monotonic() < deadline:~% foreground = os.tcgetpgrp(0)~% if foreground > 0 and foreground != pid:~%  saw_handoff = True~% child, status = os.waitpid(pid, os.WNOHANG | os.WUNTRACED)~% if child:~%  if os.WIFSTOPPED(status):~%   print('STOP_SIGNAL=%d' % os.WSTOPSIG(status), flush=True)~%   os.killpg(pid, signal.SIGKILL)~%   os.waitpid(pid, 0)~%  elif os.WIFEXITED(status):~%   print('EXIT=%d' % os.WEXITSTATUS(status), flush=True)~%  else:~%   print('SIGNAL=%d' % os.WTERMSIG(status), flush=True)~%  break~% time.sleep(0.05)~%else:~% print('TIMEOUT', flush=True)~% os.killpg(pid, signal.SIGKILL)~% os.waitpid(pid, 0)~%print('HANDOFF_OBSERVED=%s' % saw_handoff, flush=True)~%print('FOREGROUND_RESTORED=%s' % (os.tcgetpgrp(0) == pid), flush=True)~%print('RESULT_END', flush=True)~%"))
             (args (append (list "-c" script program "--noinform" "--disable-debugger")
                           (%asdf-bootstrap-forms (namestring (asdf:system-source-directory :nshell)))
                           (list "--eval" (%nshell-main-form '("--no-config" "--no-history" "--command" "(^sleep 1)")))))
             (pty nil))
        (unless (and program python)
          (error "The PTY foreground test requires SBCL and python3"))
        (unwind-protect
             (progn
               (setf pty (%e2e-pty-spawn (namestring python) args :rows 24 :cols 100))
               (let ((output (%e2e-pty-read-until (nshell.infrastructure.acl:pty-process-master-fd pty)
                                                   "RESULT_END" :timeout 50.0)))
                 (format t "~&Foreground handoff: ~A~%" output)
                 (expect (search "EXIT=0" output) :to-be-truthy)
                 (expect (search "HANDOFF_OBSERVED=True" output) :to-be-truthy)
                 (expect (search "FOREGROUND_RESTORED=True" output) :to-be-truthy))
               (%assert-pty-child-exit pty))
          (%terminate-pty-process pty))))))
