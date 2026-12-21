# The Developer guest's second stage: clone Laputa, Buildlib and usr with the packaged git, build laputa-mirror with
# the packaged cargo, and run each repository's own XSH test entry point with installed tools only.
# Run as: xsh tests/integration/developer_guest.xsh -- --tests NONE --script tests/integration/developer_laputa.sh
exec 2>&1
# No set -e: every suite runs and reports its own status, so one failing suite must not end the stage.
set -u
cd /work || exit 1
export XSH_ROOT=/work/xsh
export XSH_HOST="$XSH_PRODUCTS/xsh"
export XSH_MODULE_PATH=/work/laputa:/work/xsh/core
export PATH="$PATH:/usr/lib/xsh/core"
export LAPUTA_MIRROR_BIN=/work/target/x86_64-unknown-linux-musl/release/laputa-mirror
mkdir -p /work/logs

fetch_repo() {
  name=$1
  url=$2
  [ -d "$name/.git" ] || git init -q "$name"
  if git -C "$name" fetch -q --depth 1 --no-tags "$url" HEAD && git -C "$name" checkout -q --detach FETCH_HEAD; then
    echo "LAPUTA_STAGE clone $name $(git -C "$name" rev-parse HEAD)"
  else
    echo "LAPUTA_STAGE clone $name FAILED"
  fi
}

# run NAME COMMAND...: log the command's output, then report its exit status, its xsht totals and its first failures.
run() {
  name=$1
  shift
  log=/work/logs/$name.log
  "$@" > "$log" 2>&1
  rc=$?
  totals=""
  failed=0
  while IFS= read -r line; do
    case $line in
      "test result:"*) totals="$totals [${line#test result: }]";;
      *' ... FAILED'*) failed=$((failed + 1)); [ $failed -le 25 ] && echo "LAPUTA_STAGE   failed ${line%% ... FAILED*}";;
    esac
  done < "$log"
  echo "LAPUTA_STAGE result $name rc=$rc failed_tests=$failed$totals"
  if [ $rc -ne 0 ] && [ $failed -eq 0 ]; then
    n=0
    while IFS= read -r line; do
      n=$((n + 1))
      [ $n -le 12 ] && echo "LAPUTA_STAGE   output $line"
    done < "$log"
  fi
}

fetch_repo laputa https://github.com/laputa-systems/laputa
fetch_repo buildlib https://github.com/laputa-systems/buildlib
fetch_repo usr https://github.com/joshuarli/usr

cd /work/laputa || exit 1
mkdir -p vmlib .out/host/x86_64
cp /usr/lib/buildlib/vm.xsh vmlib/vm.xsh
for tool in xsh xshi xsht; do ln -sf "$XSH_PRODUCTS/$tool" ".out/host/x86_64/$tool"; done
if ! (cd mirror && cargo build --locked --release -j 2 --target x86_64-unknown-linux-musl --bin laputa-mirror > /work/logs/mirror.log 2>&1); then
  echo "LAPUTA_STAGE mirror build FAILED"
fi
ln -sf $LAPUTA_MIRROR_BIN .out/host/x86_64/laputa-mirror
mirror_bytes=$(wc -c < "$LAPUTA_MIRROR_BIN")
echo "LAPUTA_STAGE mirror bytes=$mirror_bytes"

umask 022
run laputa-test-pm make test-pm MIRROR_BIN_DEPS=
run laputa-test-system make test-system MIRROR_BIN_DEPS=
run laputa-test-xinit make test-xinit
run laputa-test-linux make test-linux

cd /work/buildlib || exit 1
run buildlib-test-vm make test-vm XSHT="$XSH_PRODUCTS/xsht"
run buildlib-test-ci-filter make test-ci-filter XSHT="$XSH_PRODUCTS/xsht"
run buildlib-test-release-gate make test-release-gate XSHT="$XSH_PRODUCTS/xsht"

# usr runs its sync modules on a pinned runtime; tools/sync/run-xsh.sh does the same with SYNC_LINKS_XSH and its
# buildlib module directory named, so run the module directly on the guest's own xsh.
cd /work/usr || exit 1
for module in test_json_text test_links test_xsh_lock; do
  XSH_MODULE_PATH=/work/buildlib/src/buildlib/xsh TMPDIR=/work/tmp timeout 900 "$XSH_PRODUCTS/xsh" "tools/sync/$module.xsh" > "/work/logs/usr-$module.log" 2>&1
  rc=$?
  last=""
  passed=0
  while IFS= read -r line; do
    last=$line
    case $line in "PASS "*) passed=$((passed + 1));; "FAIL "*) echo "LAPUTA_STAGE   failed ${line#FAIL }";; esac
  done < "/work/logs/usr-$module.log"
  echo "LAPUTA_STAGE result usr-$module rc=$rc pass_lines=$passed last=$last"
done
echo "LAPUTA_STAGE done"
exit 0
