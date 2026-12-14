#!/bin/bash
# Throwaway git servers on this Mac for the Zadur mobile spike, all on 127.0.0.1 only
# (the iOS simulator reaches the Mac's localhost):
#   git://localhost:9418/<name>             git daemon (push allowed)
#   http://localhost:8080/<name>            smart HTTP (git http-backend, push allowed)
#   ssh://$USER@localhost:2222<dir>/<name>  a user-level sshd with its own host keys; only
#                                           the keys in <dir>/../ssh/authorized_keys, git only
#   https://localhost:8443/<name>           smart HTTP over TLS with a login, as Gitea:
#                                           name "schreiber", token "test-token-123"; only if
#                                           make-certificate.sh <dir>/../tls has been run
#
#   start-servers.sh <dir with bare repos>     (stop: kill the PIDs it prints)
set -euo pipefail
REPOS="$(cd "$1" && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"
STATE="$(dirname "$REPOS")/ssh"
mkdir -p "$STATE"

git daemon --reuseaddr --listen=127.0.0.1 --port=9418 --base-path="$REPOS" --export-all \
  --enable=receive-pack --informative-errors "$REPOS" &
echo "git daemon: PID $!"

python3 -I "$HERE/http_backend.py" "$REPOS" 8080 &
echo "smart HTTP: PID $!"

TLS="$(dirname "$REPOS")/tls"
if [ -f "$TLS/server.pem" ]; then
  python3 -I "$HERE/http_backend.py" "$REPOS" 8443 --login schreiber:test-token-123 --tls "$TLS/server.pem" "$TLS/server-key.pem" &
  echo "HTTPS with login: PID $!"
fi

# SSH: throwaway host keys; the user's own keys and settings are never used.
[ -f "$STATE/host_ecdsa" ] || ssh-keygen -q -t ecdsa -b 256 -N "" -f "$STATE/host_ecdsa"
[ -f "$STATE/host_ed25519" ] || ssh-keygen -q -t ed25519 -N "" -f "$STATE/host_ed25519"
touch "$STATE/authorized_keys"
cat > "$STATE/sshd_config" <<CONF
ListenAddress 127.0.0.1
Port 2222
HostKey $STATE/host_ecdsa
HostKey $STATE/host_ed25519
AuthorizedKeysFile $STATE/authorized_keys
PidFile $STATE/sshd.pid
PasswordAuthentication no
KbdInteractiveAuthentication no
UsePAM no
StrictModes no
AllowUsers $USER
ForceCommand git-shell -c "\$SSH_ORIGINAL_COMMAND"
DisableForwarding yes
PermitTTY no
LogLevel VERBOSE
CONF
/usr/sbin/sshd -D -e -f "$STATE/sshd_config" 2>>"$STATE/sshd.log" &
echo "sshd: PID $! (log: $STATE/sshd.log; authorize a key: append it to $STATE/authorized_keys)"
wait
