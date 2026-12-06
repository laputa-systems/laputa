#!/bin/sh
## Disposable TLS PKI for the trust-update test fixtures. Never production keys.
##
## Reference input, run by hand only when the test PKI must be rotated (the
## server and intermediate certificates expire on 2029-02-02, the test roots on
## 2036-10-28). No make target, test or CI job runs it. It uses the OpenSSL CLI
## because it issues X.509 certificates (P-256 ECDSA roots, servers, and a
## cross-signed intermediate pair sharing one SPKI); the owned Graviola fixture
## signer in mirror/fixture-signing produces Ed25519 keys and signatures only.
##
## Writes tls/ and tls/inter.spki-sha256, the SHA-256 of the cross-signed
## intermediate's DER SubjectPublicKeyInfo that release policies block. Release
## policies pin that hash and release bundles embed the test roots, so rerun
## generate-fixtures.sh after this script.

set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
TLS=$ROOT/tls

command -v openssl >/dev/null || { echo "need openssl on the fixture machine" >&2; exit 1; }

case $(uname -s) in
  Darwin) sha256() { shasum -a 256; } ;;
  *) sha256() { sha256sum; } ;;
esac
# sha256hex prints the hex SHA-256 of stdin; a failed digest fails the caller.
sha256hex() {
  digest=$(sha256) || return
  printf '%s' "${digest%% *}"
}

mkdir -p "$TLS"

# Test TLS PKI: roots A and B, servers, and a cross-signed intermediate pair.
mkca() {
  name=$1
  openssl req -x509 -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
    -keyout "$TLS/$name.key" -out "$TLS/$name.crt" -days 3650 -nodes \
    -subj "/CN=$2" \
    -addext "basicConstraints=critical,CA:TRUE" \
    -addext "keyUsage=critical,keyCertSign,cRLSign,digitalSignature" 2>/dev/null
}
mkserver() {
  name=$1
  ca=$2
  openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
    -keyout "$TLS/$name.key" -out "$TLS/$name.csr" -nodes \
    -subj "/CN=localhost" 2>/dev/null
  cat > "$TLS/.ext.cnf" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1
EOF
  openssl x509 -req -in "$TLS/$name.csr" -CA "$TLS/$ca.crt" -CAkey "$TLS/$ca.key" \
    -CAcreateserial -out "$TLS/$name.crt" -days 825 -extfile "$TLS/.ext.cnf" 2>/dev/null
  rm "$TLS/$name.csr" "$TLS/.ext.cnf"
}

mkca ca-a "Test Root A"
mkca ca-b "Test Root B"
mkca cross-r1 "Test Cross Root 1"
mkca cross-r2 "Test Cross Root 2"
mkserver server-a ca-a
mkserver server-b ca-b

## Guest-visible server: QEMU user-mode networking reaches the host loopback
## at 10.0.2.2, which must appear as an IP SAN for guest TLS validation.
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
  -keyout "$TLS/server-guest.key" -out "$TLS/server-guest.csr" -nodes \
  -subj "/CN=laputa-guest-fixture" 2>/dev/null
cat > "$TLS/.ext.cnf" <<EOF
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1,IP:10.0.2.2
EOF
openssl x509 -req -in "$TLS/server-guest.csr" -CA "$TLS/ca-a.crt" -CAkey "$TLS/ca-a.key" \
  -CAcreateserial -out "$TLS/server-guest.crt" -days 825 -extfile "$TLS/.ext.cnf" 2>/dev/null
rm "$TLS/server-guest.csr" "$TLS/.ext.cnf"

# Cross-signed intermediate pair sharing one SPKI under two issuers.
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$TLS/inter.key" 2>/dev/null
openssl req -new -key "$TLS/inter.key" -out "$TLS/inter.csr" -subj "/CN=Test Leaf Intermediate" 2>/dev/null
cat > "$TLS/.ca-ext.cnf" <<'EOF'
basicConstraints=critical,CA:TRUE
keyUsage=critical,keyCertSign,cRLSign,digitalSignature
EOF
openssl x509 -req -in "$TLS/inter.csr" -CA "$TLS/cross-r1.crt" -CAkey "$TLS/cross-r1.key" \
  -CAcreateserial -out "$TLS/inter-r1.crt" -days 825 -extfile "$TLS/.ca-ext.cnf" 2>/dev/null
openssl x509 -req -in "$TLS/inter.csr" -CA "$TLS/cross-r2.crt" -CAkey "$TLS/cross-r2.key" \
  -CAcreateserial -out "$TLS/inter-r2.crt" -days 825 -extfile "$TLS/.ca-ext.cnf" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
  -keyout "$TLS/ee-cross.key" -out "$TLS/ee-cross.csr" -nodes -subj "/CN=localhost" 2>/dev/null
cat > "$TLS/.ee-ext.cnf" <<'EOF'
basicConstraints=CA:FALSE
keyUsage=critical,digitalSignature
extendedKeyUsage=serverAuth
subjectAltName=DNS:localhost,IP:127.0.0.1
EOF
openssl x509 -req -in "$TLS/ee-cross.csr" -CA "$TLS/inter-r1.crt" -CAkey "$TLS/inter.key" \
  -CAcreateserial -out "$TLS/ee-cross.crt" -days 825 -extfile "$TLS/.ee-ext.cnf" 2>/dev/null
# Unblocked control pair with the same shape.
openssl genpkey -algorithm EC -pkeyopt ec_paramgen_curve:P-256 -out "$TLS/control-inter.key" 2>/dev/null
openssl req -new -key "$TLS/control-inter.key" -out "$TLS/control-inter.csr" -subj "/CN=Test Control Intermediate" 2>/dev/null
openssl x509 -req -in "$TLS/control-inter.csr" -CA "$TLS/cross-r1.crt" -CAkey "$TLS/cross-r1.key" \
  -CAcreateserial -out "$TLS/control-inter.crt" -days 825 -extfile "$TLS/.ca-ext.cnf" 2>/dev/null
openssl req -newkey ec -pkeyopt ec_paramgen_curve:P-256 \
  -keyout "$TLS/ee-control.key" -out "$TLS/ee-control.csr" -nodes -subj "/CN=localhost" 2>/dev/null
openssl x509 -req -in "$TLS/ee-control.csr" -CA "$TLS/control-inter.crt" -CAkey "$TLS/control-inter.key" \
  -CAcreateserial -out "$TLS/ee-control.crt" -days 825 -extfile "$TLS/.ee-ext.cnf" 2>/dev/null
rm -f "$TLS"/*.csr "$TLS"/*.srl "$TLS"/.ext.cnf "$TLS"/.ca-ext.cnf "$TLS"/.ee-ext.cnf
cat "$TLS/ee-cross.crt" "$TLS/inter-r1.crt" > "$TLS/chain-cross-r1.pem"
cat "$TLS/ee-cross.crt" "$TLS/inter-r2.crt" > "$TLS/chain-cross-r2.pem"
cat "$TLS/ee-control.crt" "$TLS/control-inter.crt" > "$TLS/chain-control.pem"

openssl pkey -in "$TLS/inter.key" -pubout -outform DER -out "$TLS/inter.spki.der" 2>/dev/null
BLOCKED_X=$(sha256hex < "$TLS/inter.spki.der")
rm "$TLS/inter.spki.der"
printf '%s' "$BLOCKED_X" > "$TLS/inter.spki-sha256"
echo "blocked test SPKI: $BLOCKED_X"
