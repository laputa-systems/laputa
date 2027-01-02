#!/bin/sh
## Disposable trust-update test fixtures. Never production keys.
##
## Generates the signing keys and signed releases under
## tests/pm/fixtures/trust-update/ with the Graviola fixture signer in
## tests/pm/fixtures/trust-server/fixture-signing: disposable Ed25519 signing keys, signed releases B
## (generation 2) and C (generation 3), a wrong-signer variant, a stale
## generation-1 re-statement, a rotated-key generation 4, and validity-interval
## variants. Private signing seeds are NOT committed: only public keys and
## signatures land in the repository. Each run makes fresh keys.
##
## Releases embed the committed test roots from tls/ and block the SPKI hash in
## tls/inter.spki-sha256. Releases expire
## 80 days after NOW, the wall-clock time observed here; set TRUST_FIXTURE_NOW
## to a Unix time to reproduce earlier metadata byte for byte.
##
## The Laputa runtime never runs this script; fixtures are inputs only.

set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPOSITORY=$(CDPATH='' cd -- "$ROOT/../../../.." && pwd)
OUT=$ROOT
mkdir -p "$REPOSITORY/.work/tmp"
SCRATCH=$(mktemp -d "$REPOSITORY/.work/tmp/trust-fixtures.XXXXXXXX")
trap 'rm -rf "$SCRATCH"' EXIT HUP INT TERM
KEYS=$OUT/keys
REL_B=$OUT/release-b
REL_C=$OUT/release-c
REL_WRONG=$OUT/release-b-wrongsigned
REL_A=$OUT/release-a-stale
REL_D=$OUT/release-d
TLS=$OUT/tls

for file in ca-a.crt ca-b.crt inter.spki-sha256; do
  [ -f "$TLS/$file" ] || { echo "missing tls/$file; run cargo test --manifest-path tests/pm/fixtures/trust-server/Cargo.toml -p trust-fixture-pki --test trust_fixture_pki generate_trust_fixture_pki -- --ignored --exact first" >&2; exit 1; }
done
BLOCKED_X=$(cat "$TLS/inter.spki-sha256")
case $BLOCKED_X in
  *[!0-9a-f]*) echo "tls/inter.spki-sha256 is not lowercase hex" >&2; exit 1 ;;
esac
[ ${#BLOCKED_X} -eq 64 ] || { echo "tls/inter.spki-sha256 is not a SHA-256 digest" >&2; exit 1; }

SIGNER_TARGET="$REPOSITORY/.work/tmp/repo-snapshot-fixture-signer-target"
(cd "$REPOSITORY/tests/pm/fixtures/trust-server" && cargo build --locked --quiet -p repo-snapshot-fixture-signer --target-dir "$SIGNER_TARGET")
SIGNER="$SIGNER_TARGET/debug/repo-snapshot-fixture-signer"

case $(uname -s) in
  Darwin) sha256() { shasum -a 256; } ;;
  *) sha256() { sha256sum; } ;;
esac
# sha256hex prints the hex SHA-256 of stdin; a failed digest fails the caller.
sha256hex() {
  digest=$(sha256) || return
  printf '%s' "${digest%% *}"
}

mkdir -p "$KEYS" "$REL_B" "$REL_C" "$REL_WRONG" "$REL_A" "$REL_D"

# Disposable Ed25519 signing keys Q (release signer), R (wrong signer), and
# S (rotated package key for the LAP-41 rotation proof), each from a fresh
# 32-byte seed. The signer prints the public key followed by the signature.
newkey() {
  head -c 32 /dev/urandom > "$SCRATCH/$1.seed"
  "$SIGNER" < "$SCRATCH/$1.seed" > "$SCRATCH/signed"
  head -c 32 "$SCRATCH/signed" > "$SCRATCH/public"
  public=$(base64 < "$SCRATCH/public")
  printf '%s' "$public" > "$KEYS/$2.public.base64"
}
# sign SEED METADATA writes the raw 64-byte signature of METADATA.
sign() {
  cat "$SCRATCH/$1.seed" "$2" > "$SCRATCH/signing-input"
  "$SIGNER" < "$SCRATCH/signing-input" > "$SCRATCH/signed"
  tail -c 64 "$SCRATCH/signed" > "$2.sig"
  length=$(wc -c < "$2.sig")
  [ "$length" -eq 64 ] || { echo "bad signature length" >&2; exit 1; }
}
newkey q signing-key
newkey r wrong-key
newkey s rotation-key
echo "fixture signing keys ready (private seeds are NOT committed)"

SEED_BUNDLE=$REPOSITORY/packages/ca-certificates/files/cacert.pem
SEED_POLICY=$REPOSITORY/packages/ca-certificates/files/trust-policy
NOW=${TRUST_FIXTURE_NOW:-$(date -u +%s)}
EXPIRES=$((NOW + 80 * 86400))

# Release B (generation 2): seed bundle plus test root A; policy keeps the six
# pinned hashes and blocks the cross-signed test intermediate SPKI.
cp "$SEED_BUNDLE" "$REL_B/ca-certificates.crt"
cat "$TLS/ca-a.crt" >> "$REL_B/ca-certificates.crt"
{
  echo "laputa-trust-policy-v1"
  echo "generation 2"
  rg "^blocked-spki-sha256" "$SEED_POLICY"
  echo "blocked-spki-sha256 $BLOCKED_X"
} > "$REL_B/trust-policy"
BUNDLE_B_HEX=$(sha256hex < "$REL_B/ca-certificates.crt")
POLICY_B_HEX=$(sha256hex < "$REL_B/trust-policy")
{
  echo "laputa-trust-release-v2"
  echo "generation 2"
  echo "issued-at $NOW"
  echo "expires-at $EXPIRES"
  echo "root-bundle-sha256 $BUNDLE_B_HEX"
  echo "trust-policy-sha256 $POLICY_B_HEX"
} > "$REL_B/metadata"
sign q "$REL_B/metadata"

# Release C (generation 3): seed bundle plus test root B (root A removed).
cp "$SEED_BUNDLE" "$REL_C/ca-certificates.crt"
cat "$TLS/ca-b.crt" >> "$REL_C/ca-certificates.crt"
{
  echo "laputa-trust-policy-v1"
  echo "generation 3"
  rg "^blocked-spki-sha256" "$SEED_POLICY"
  echo "blocked-spki-sha256 $BLOCKED_X"
} > "$REL_C/trust-policy"
BUNDLE_C_HEX=$(sha256hex < "$REL_C/ca-certificates.crt")
POLICY_C_HEX=$(sha256hex < "$REL_C/trust-policy")
{
  echo "laputa-trust-release-v2"
  echo "generation 3"
  echo "issued-at $NOW"
  echo "expires-at $EXPIRES"
  echo "root-bundle-sha256 $BUNDLE_C_HEX"
  echo "trust-policy-sha256 $POLICY_C_HEX"
} > "$REL_C/metadata"
sign q "$REL_C/metadata"

# Stale generation-1 re-statement (same bytes as the pinned seeds).
cp "$SEED_BUNDLE" "$REL_A/ca-certificates.crt"
cp "$SEED_POLICY" "$REL_A/trust-policy"
BUNDLE_A_HEX=$(sha256hex < "$REL_A/ca-certificates.crt")
POLICY_A_HEX=$(sha256hex < "$REL_A/trust-policy")
{
  echo "laputa-trust-release-v2"
  echo "generation 1"
  echo "issued-at $NOW"
  echo "expires-at $EXPIRES"
  echo "root-bundle-sha256 $BUNDLE_A_HEX"
  echo "trust-policy-sha256 $POLICY_A_HEX"
} > "$REL_A/metadata"
sign q "$REL_A/metadata"

# Wrong-signer variant: B metadata signed by the wrong key.
cp "$REL_B/metadata" "$REL_WRONG/metadata"
cp "$REL_B/ca-certificates.crt" "$REL_WRONG/ca-certificates.crt"
cp "$REL_B/trust-policy" "$REL_WRONG/trust-policy"
sign r "$REL_WRONG/metadata"

# Rotation generation 4: seed bundle plus both test roots, signed by the
# rotated package key S. The package update ships S plus these bytes as new
# seeds; releases still carry no keys (exact four files).
cp "$SEED_BUNDLE" "$REL_D/ca-certificates.crt"
cat "$TLS/ca-a.crt" >> "$REL_D/ca-certificates.crt"
cat "$TLS/ca-b.crt" >> "$REL_D/ca-certificates.crt"
{
  echo "laputa-trust-policy-v1"
  echo "generation 4"
  rg "^blocked-spki-sha256" "$SEED_POLICY"
  echo "blocked-spki-sha256 $BLOCKED_X"
} > "$REL_D/trust-policy"
BUNDLE_D_HEX=$(sha256hex < "$REL_D/ca-certificates.crt")
POLICY_D_HEX=$(sha256hex < "$REL_D/trust-policy")
{
  echo "laputa-trust-release-v2"
  echo "generation 4"
  echo "issued-at $NOW"
  echo "expires-at $EXPIRES"
  echo "root-bundle-sha256 $BUNDLE_D_HEX"
  echo "trust-policy-sha256 $POLICY_D_HEX"
} > "$REL_D/metadata"
sign s "$REL_D/metadata"

# Expiry boundary variants over release B bytes (signed by Q).
REL_EXP=$OUT/release-expired
REL_FAR=$OUT/release-too-far
mkdir -p "$REL_EXP" "$REL_FAR"
BUNDLE_HEX=$(sha256hex < "$REL_B/ca-certificates.crt")
POLICY_HEX=$(sha256hex < "$REL_B/trust-policy")
{
  echo "laputa-trust-release-v2"
  echo "generation 2"
  echo "issued-at $((NOW - 2 * 86400))"
  echo "expires-at $((NOW - 86400))"
  echo "root-bundle-sha256 $BUNDLE_HEX"
  echo "trust-policy-sha256 $POLICY_HEX"
} > "$REL_EXP/metadata"
cp "$REL_B/ca-certificates.crt" "$REL_EXP/ca-certificates.crt"
cp "$REL_B/trust-policy" "$REL_EXP/trust-policy"
sign q "$REL_EXP/metadata"
{
  echo "laputa-trust-release-v2"
  echo "generation 2"
  echo "issued-at $NOW"
  echo "expires-at $((NOW + 91 * 86400))"
  echo "root-bundle-sha256 $BUNDLE_HEX"
  echo "trust-policy-sha256 $POLICY_HEX"
} > "$REL_FAR/metadata"
cp "$REL_B/ca-certificates.crt" "$REL_FAR/ca-certificates.crt"
cp "$REL_B/trust-policy" "$REL_FAR/trust-policy"
sign q "$REL_FAR/metadata"

REL_FUTURE=$OUT/release-future
REL_BOUNDARY=$OUT/release-boundary
mkdir -p "$REL_FUTURE" "$REL_BOUNDARY"
for variant in future boundary; do
  if [ "$variant" = future ]; then
    issue=$((NOW + 365 * 86400))
    expires=$((NOW + 366 * 86400))
    target=$REL_FUTURE
  else
    issue=$NOW
    expires=$((NOW + 90 * 86400))
    target=$REL_BOUNDARY
  fi
  {
    echo "laputa-trust-release-v2"
    echo "generation 2"
    echo "issued-at $issue"
    echo "expires-at $expires"
    echo "root-bundle-sha256 $BUNDLE_HEX"
    echo "trust-policy-sha256 $POLICY_HEX"
  } > "$target/metadata"
  sign q "$target/metadata"
done

echo "fixtures generated under tests/pm/fixtures/trust-update; private seeds were not committed"
