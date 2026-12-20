#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 || $1 != /* || ! -x $1 || $(id -u) -ne 0 ]]; then
  echo "usage: sudo bash scripts/test-ssh-login.sh /absolute/path/to/nshell" >&2
  exit 2
fi
if id nshelltest >/dev/null 2>&1; then
  echo "nshelltest already exists" >&2
  exit 2
fi

binary=$(readlink -f "$1")
scratch=$(mktemp -d /run/nshell-ssh.XXXXXXXX)
created_user=0
server_pid=
cleanup() {
  result=$?
  trap - EXIT
  if (( result != 0 )) && [[ -f $scratch/sshd.log ]]; then
    cat "$scratch/sshd.log" >&2
  fi
  if [[ -n $server_pid ]]; then
    kill "$server_pid" 2>/dev/null || true
    wait "$server_pid" 2>/dev/null || true
  fi
  if (( created_user )); then
    userdel nshelltest || result=1
  fi
  python3 -c 'import shutil, sys; shutil.rmtree(sys.argv[1])' "$scratch" || result=1
  exit "$result"
}
trap cleanup EXIT

chmod 755 "$scratch"
useradd -m -d "$scratch/home" -s "$binary" nshelltest
created_user=1
passwd -d nshelltest >/dev/null
ssh-keygen -q -t ed25519 -N '' -f "$scratch/host_key"
ssh-keygen -q -t ed25519 -N '' -f "$scratch/client_key"
cp "$scratch/client_key.pub" "$scratch/authorized_keys"
chmod 644 "$scratch/authorized_keys"
port=$(python3 -c 'import socket; s = socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1]); s.close()')
cat > "$scratch/sshd_config" <<EOF
ListenAddress 127.0.0.1
Port $port
HostKey $scratch/host_key
PidFile $scratch/sshd.pid
AuthorizedKeysFile $scratch/authorized_keys
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitRootLogin no
UsePAM no
AllowUsers nshelltest
Subsystem sftp /usr/lib/openssh/sftp-server
EOF
/usr/sbin/sshd -t -f "$scratch/sshd_config"
/usr/sbin/sshd -D -e -f "$scratch/sshd_config" >"$scratch/sshd.log" 2>&1 &
server_pid=$!
python3 - "$port" "$server_pid" <<'PY'
import os
import socket
import sys
import time

port, pid = map(int, sys.argv[1:])
for _ in range(50):
    os.kill(pid, 0)
    try:
        with socket.create_connection(("127.0.0.1", port), timeout=0.1):
            break
    except OSError:
        time.sleep(0.1)
else:
    raise SystemExit("sshd did not start")
PY

ssh_options=(-F /dev/null -o BatchMode=yes -o StrictHostKeyChecking=no
  -o UserKnownHostsFile=/dev/null -o LogLevel=ERROR -i "$scratch/client_key")
target=nshelltest@127.0.0.1
timeout 120 ssh "${ssh_options[@]}" -p "$port" "$target" 'printf A07_REMOTE_OK' >"$scratch/stdout" 2>"$scratch/stderr"
printf A07_REMOTE_OK > "$scratch/expected"
cmp "$scratch/expected" "$scratch/stdout"
[[ ! -s $scratch/stderr ]]
printf 'ssh stdout=A07_REMOTE_OK exit=0\n'
set +e
timeout 120 ssh "${ssh_options[@]}" -p "$port" "$target" 'printf A07_STATUS; exit 37' >"$scratch/stdout" 2>"$scratch/stderr"
remote_status=$?
set -e
printf A07_STATUS > "$scratch/expected"
cmp "$scratch/expected" "$scratch/stdout"
[[ ! -s $scratch/stderr && $remote_status -eq 37 ]]
printf 'ssh stdout=A07_STATUS exit=%s\n' "$remote_status"

printf 'nshell transfer\nline two\n\000binary\377\n' > "$scratch/source"
timeout 120 scp "${ssh_options[@]}" -P "$port" "$scratch/source" "$target:scp-copy"
timeout 120 scp "${ssh_options[@]}" -P "$port" "$target:scp-copy" "$scratch/scp-result"
cmp "$scratch/source" "$scratch/scp-result"
printf 'scp round trip: content matches\n'

timeout 120 scp -O "${ssh_options[@]}" -P "$port" "$scratch/source" "$target:scp-legacy-copy"
timeout 120 scp -O "${ssh_options[@]}" -P "$port" "$target:scp-legacy-copy" "$scratch/scp-legacy-result"
cmp "$scratch/source" "$scratch/scp-legacy-result"
printf 'scp -O round trip: content matches\n'

printf -v ssh_transport '%q ' timeout 120 ssh "${ssh_options[@]}" -p "$port"
timeout 120 rsync -e "$ssh_transport" "$scratch/source" "$target:rsync-copy"
timeout 120 rsync -e "$ssh_transport" "$target:rsync-copy" "$scratch/rsync-result"
cmp "$scratch/source" "$scratch/rsync-result"
printf 'rsync round trip: content matches\n'
