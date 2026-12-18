#!/bin/bash
# A TLS certificate for the HTTPS test server, for localhost and 127.0.0.1 only, valid 30 days,
# signed by a throwaway authority whose private key is deleted right away: trusting the
# authority in a simulator lets it trust this one certificate and nothing else.
#
#   make-certificate.sh <folder>    → <folder>/server.pem, server-key.pem, authority.pem
#   xcrun simctl keychain <simulator> add-root-cert <folder>/authority.pem   (to trust it)
#
# With --self-signed, one the server made out itself, as most private servers have: nothing to
# trust in the simulator, Zadur asks about it. Run again for another key; --renew keeps the key.
#
#   make-certificate.sh --self-signed [--renew] <folder>    → <folder>/server.pem, server-key.pem
set -euo pipefail
SELF_SIGNED= RENEW=
while [[ "${1:-}" == --* ]]; do
  case "$1" in
    --self-signed) SELF_SIGNED=1 ;;
    --renew) RENEW=1 ;;
    *) echo "unknown option $1" >&2; exit 1 ;;
  esac
  shift
done
DIR="$(mkdir -p "$1" && cd "$1" && pwd)"
cd "$DIR"
if [ -n "$SELF_SIGNED" ]; then
  [ -n "$RENEW" ] || openssl ecparam -name prime256v1 -genkey -noout -out server-key.pem
  openssl req -x509 -new -key server-key.pem -days 30 -subj "/CN=localhost" -out server.pem \
    -addext "subjectAltName=DNS:localhost,IP:127.0.0.1"
  openssl x509 -in server.pem -noout -fingerprint -sha256
  exit
fi
openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -days 30 \
  -subj "/CN=Zadur test authority (throwaway)" -keyout authority-key.pem -out authority.pem \
  -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:prime256v1 -nodes -subj "/CN=localhost" \
  -keyout server-key.pem -out server.csr 2>/dev/null
cat > server.ext <<EXT
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1
EXT
openssl x509 -req -in server.csr -CA authority.pem -CAkey authority-key.pem -CAcreateserial \
  -days 30 -extfile server.ext -out server.pem 2>/dev/null
rm -f authority-key.pem server.csr server.ext authority.srl
echo "$DIR/server.pem (authority: $DIR/authority.pem; its private key is gone)"
