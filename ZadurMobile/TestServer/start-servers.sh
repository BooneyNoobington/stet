#!/bin/bash
# Throwaway git servers on this Mac for the Zadur mobile spike, all on 127.0.0.1 only
# (the iOS simulator reaches the Mac's localhost):
#   git://localhost:9418/<name>             git daemon (push allowed)
#   http://localhost:8080/<name>            smart HTTP (git http-backend, push allowed)
#   https://localhost:8443/<name>           smart HTTP over TLS with a login, as Gitea:
#                                           name "schreiber", token "test-token-123"; only if
#                                           make-certificate.sh <dir>/../tls has been run
#
#   start-servers.sh <dir with bare repos>     (stop: kill the PIDs it prints)
set -euo pipefail
REPOS="$(cd "$1" && pwd)"
HERE="$(cd "$(dirname "$0")" && pwd)"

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

wait
