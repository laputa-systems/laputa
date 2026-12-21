#!/bin/sh
# Two concurrent restore suites that start on an empty persistent barrier store
# must both pass and leave exactly one published entry. A third suite must reuse
# that entry without changing a byte of it. Run it inside an admitted bench leaf
# of at least 6G; an interrupt stops both suites and removes the scratch store.
set -eu

repo_root=$(cd "$(dirname "$0")/../.." && pwd -P)
cd "$repo_root"
mkdir -p "$repo_root/.work/tmp"
work=$(mktemp -d "$repo_root/.work/tmp/fc-persistent.XXXXXX")
first=
second=
cleanup() {
  rm -rf "$work"
}
interrupted() {
  [ -z "$first" ] || kill "$first" 2>/dev/null || :
  [ -z "$second" ] || kill "$second" 2>/dev/null || :
  cleanup
  trap - "$1"
  kill -s "$1" "$$"
}
trap cleanup EXIT
trap 'interrupted INT' INT
trap 'interrupted TERM' TERM
store=$work/store
LAPUTA_FC_BARRIER_STORE=$store
export LAPUTA_FC_BARRIER_STORE

fail() {
  printf 'firecracker_persistent: %s\n' "$*" >&2
  exit 1
}

suite() {
  make test-firecracker-restore >"$work/$1.log" 2>&1
}

suite a &
first=$!
suite b &
second=$!
status=0
wait "$first" || { status=1; tail -n 30 "$work/a.log" >&2; }
wait "$second" || { status=1; tail -n 30 "$work/b.log" >&2; }
first=
second=
[ "$status" -eq 0 ] || fail 'a concurrent suite failed'

set -- "$store"/*
[ "$#" -eq 1 ] && [ -d "$1" ] || fail "expected one published entry, found $#"
entry=$1
key=${entry##*/}
for leftover in "$store"/.stage-* "$store"/.trash-*; do
  [ ! -e "$leftover" ] || fail "left behind: $leftover"
done
for name in state memory inputs.txt; do
  found=$(find "$entry/$name" -perm 444)
  [ -n "$found" ] || fail "$name is not mode 444"
done
for lease in "$store/.meta/$key/leases"/*; do
  [ ! -e "$lease" ] || fail "a finished suite left its lease: $lease"
done

digest() {
  sha256sum "$entry/state" "$entry/memory" "$entry/inputs.txt"
}
before=$(digest)
used_before=$(cat "$store/.meta/$key/used")
sleep 1
suite c || { tail -n 30 "$work/c.log" >&2; fail 'the third suite failed'; }
after=$(digest)
[ "$before" = "$after" ] || fail 'a suite changed the published snapshot'
used_after=$(cat "$store/.meta/$key/used")
[ "$used_before" != "$used_after" ] || fail 'the third suite did not use the stored snapshot'
set -- "$store"/*
[ "$#" -eq 1 ] || fail "the third suite published another entry: $#"
printf 'firecracker_persistent: two concurrent suites shared %s; a third reused it unchanged\n' "$key"
