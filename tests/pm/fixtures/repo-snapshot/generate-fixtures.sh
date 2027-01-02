#!/bin/sh
set -eu

ROOT=$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)
REPOSITORY=$(CDPATH='' cd -- "$ROOT/../../../.." && pwd)
EXCLUDE=$(git -C "$REPOSITORY" rev-parse --path-format=absolute --git-path info/exclude)
rg -q '^\.work/$' "$EXCLUDE" || printf '\n.work/\n' >> "$EXCLUDE"
mkdir -p "$REPOSITORY/.work/tmp"
WORK=$(mktemp -d "$REPOSITORY/.work/tmp/repo-snapshot.XXXXXX")
trap 'rm -r "$WORK"' EXIT HUP INT TERM
mkdir -p "$ROOT/keys"
SIGNER_TARGET="$REPOSITORY/.work/tmp/repo-snapshot-fixture-signer-target"
(cd "$REPOSITORY/tests/pm/fixtures/trust-server" && cargo build --locked --quiet -p repo-snapshot-fixture-signer --target-dir "$SIGNER_TARGET")
SIGNER="$SIGNER_TARGET/debug/repo-snapshot-fixture-signer"

case $(uname -s) in
  Darwin) sha256() { shasum -a 256 "$1"; } ;;
  *) sha256() { sha256sum "$1"; } ;;
esac

sign() {
  cat "$WORK/$1.seed" "$2" > "$WORK/signing-input"
  "$SIGNER" < "$WORK/signing-input" > "$WORK/signed"
  tail -c 64 "$WORK/signed"
}

for key in signing-key next-key wrong-key; do
  head -c 32 /dev/urandom > "$WORK/$key.seed"
  "$SIGNER" < "$WORK/$key.seed" > "$WORK/signed"
  head -c 32 "$WORK/signed" > "$WORK/public"
  public=$(base64 < "$WORK/public")
  printf '%s' "$public" > "$ROOT/keys/$key.public.base64"
done

jaq -cn '[{arch:"aarch64",artifact_key:("a" * 64),deps:[],executor_sha256:("b" * 64),metadata:"aarch64/fixture-metadata.json",metadata_sha256:("c" * 64),metapackage:false,mkdeps_host:[],mkdeps_target:[],name:"fixture",proof:"aarch64/fixture-proof.json",proof_key:("d" * 64),proof_receipt_sha256:("e" * 64),proof_sha256:("f" * 64),recipe_sha256:("a" * 64),rel:"1",runtime_only_deps:[],sha256:("b" * 64),size:42,source_sha256:"",tarball:"aarch64/fixture-payload.tar.gz",ver:"1"}]' > "$ROOT/index.json"
jaq -c '.[0].tarball |= sub("fixture-payload"; "rotated-payload")' "$ROOT/index.json" > "$ROOT/index2.json"

sign_snapshot() {
  directory=$1
  generation=$2
  index=$3
  key=$4
  issued=$5
  expires=$6
  mkdir -p "$ROOT/$directory"
  digest=$(sha256 "$ROOT/$index")
  digest=${digest%% *}
  printf 'laputa-repo-snapshot-v2\ngeneration %s\nissued-at %s\nexpires-at %s\nindex-sha256 %s\n' "$generation" "$issued" "$expires" "$digest" > "$ROOT/$directory/metadata"
  sign "$key" "$ROOT/$directory/metadata" > "$ROOT/$directory/metadata.sig"
}

sign_snapshot snapshot-gen1 1 index.json signing-key 1994999000 2000000000
sign_snapshot snapshot-gen2 2 index.json next-key 1994999500 2000000000
sign_snapshot snapshot-gen2b 2 index2.json next-key 1994999500 2000000000
sign_snapshot snapshot-gen1-wrongsigned 1 index.json wrong-key 1994999000 2000000000
sign_snapshot snapshot-overlong 3 index.json signing-key 1994999000 2002775001
sign_snapshot snapshot-extreme 18446744073709551615 index.json signing-key 1994999000 2000000000
sign_snapshot snapshot-gen3-backdated 3 index.json next-key 1994998000 2000000000
mkdir -p "$ROOT/snapshot-v1"
cp "$ROOT/keys/signing-key.public.base64" "$ROOT/keys/legacy-key.public.base64"
digest=$(sha256 "$ROOT/index.json")
digest=${digest%% *}
printf 'laputa-repo-snapshot-v1\ngeneration 1\nexpires-at 2000000000\nindex-sha256 %s\n' "$digest" > "$ROOT/snapshot-v1/metadata"
sign signing-key "$ROOT/snapshot-v1/metadata" > "$ROOT/snapshot-v1/metadata.sig"
