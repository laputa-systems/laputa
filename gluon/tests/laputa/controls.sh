#!/bin/sh
# Harness controls for run.sh: runs a copy of it against stub reference and
# gluon tools in a scratch Laputa layout, and requires every reference failure,
# an empty comparison set and a differing tree to fail the run.
set -u
HERE=$(cd "$(dirname "$0")" && pwd)
LAPUTA=$(cd "$HERE/../../.." && pwd)
SCRATCH=$LAPUTA/.work/tmp/gluon-parity-controls
rm -rf "$SCRATCH"
mkdir -p "$SCRATCH/gluon/tests/laputa" "$SCRATCH/gluon/target/release" "$SCRATCH/ref" "$SCRATCH/.cache/sources/sha256"
cp "$HERE/run.sh" "$SCRATCH/gluon/tests/laputa/run.sh"

stub_meson() {
  cat > "$1" <<EOF
#!/bin/sh
role=$2
EOF
  cat >> "$1" <<'EOF'
case "$1" in
  --version) echo 1.12.1; exit 0 ;;
  setup) [ "${CONTROL_FAIL:-}" = "$role-setup" ] && exit 11
    for last; do :; done; build=
    for arg; do [ "$arg" = "$last" ] || build=$arg; done
    mkdir -p "$build"; exit 0 ;;
  install) [ "${CONTROL_FAIL:-}" = "$role-install" ] && exit 13
    mkdir -p "$DESTDIR/usr/share/fixture"
    if [ "$role" = glu ]; then printf '%s\n' "${CONTROL_GLU_CONTENT:-same}"; else echo same; fi > "$DESTDIR/usr/share/fixture/data"
    exit 0 ;;
esac
exit 64
EOF
  chmod +x "$1"
}

stub_ninja() {
  printf '#!/bin/sh\n[ "${CONTROL_FAIL:-}" = "%s-build" ] && exit 12\nexit 0\n' "$2" > "$1"
  chmod +x "$1"
}

stub_meson "$SCRATCH/ref/meson" ref
stub_ninja "$SCRATCH/ref/samu" ref
stub_meson "$SCRATCH/gluon/target/release/meson" glu
stub_ninja "$SCRATCH/gluon/target/release/ninja" glu

for pkg in alpha beta; do
  mkdir -p "$SCRATCH/src/$pkg-1" "$SCRATCH/packages/$pkg"
  echo "$pkg" > "$SCRATCH/src/$pkg-1/meson.build"
  tar -cf "$SCRATCH/$pkg.tar" -C "$SCRATCH/src" "$pkg-1"
  sha=$(sha256sum < "$SCRATCH/$pkg.tar" | cut -d' ' -f1)
  mv "$SCRATCH/$pkg.tar" "$SCRATCH/.cache/sources/sha256/$sha"
  printf 'sources: [{sha256: "%s"}]\n' "$sha" > "$SCRATCH/packages/$pkg/PKGBUILD.xsh"
done
printf '# PACKAGE MESON-OPTIONS...\nalpha\nbeta\n' > "$SCRATCH/gluon/tests/laputa/packages"

failures=0
check() {
  name=$1 want=$2 pattern=$3 ledger=$4; shift 4
  printf '%s' "$ledger" > "$SCRATCH/gluon/tests/laputa/expected-fail"
  output=$(env "$@" REF_MESON="$SCRATCH/ref/meson" REF_NINJA="$SCRATCH/ref/samu" \
    sh "$SCRATCH/gluon/tests/laputa/run.sh" alpha 2>&1)
  got=$?
  if { [ "$want" = pass ] && [ "$got" -ne 0 ]; } || { [ "$want" = fail ] && [ "$got" -eq 0 ]; } \
    || ! printf '%s\n' "$output" | rg -q -- "$pattern"; then
    echo "FAIL control $name: status $got"; printf '%s\n' "$output"; failures=$((failures + 1))
  else
    echo "ok $name"
  fi
}

check matching-trees pass '^PASS alpha$' ''
check differing-trees fail '^FAIL alpha: installed trees differ' '' CONTROL_GLU_CONTENT=other
check reference-setup fail '^FAIL alpha: reference setup failed with status 11' '' CONTROL_FAIL=ref-setup
check reference-build fail '^FAIL alpha: reference build failed with status 12' '' CONTROL_FAIL=ref-build
check reference-install fail '^FAIL alpha: reference install failed with status 13' '' CONTROL_FAIL=ref-install
check listed-divergence-with-reference-failure fail '^FAIL alpha: reference build failed' 'alpha known divergence
' CONTROL_FAIL=ref-build
check listed-divergence pass '^XFAIL alpha: installed trees differ' 'alpha known divergence
' CONTROL_GLU_CONTENT=other

printf '' > "$SCRATCH/gluon/tests/laputa/expected-fail"
output=$(CONTROL_FAIL=ref-setup REF_MESON="$SCRATCH/ref/meson" REF_NINJA="$SCRATCH/ref/samu" \
  sh "$SCRATCH/gluon/tests/laputa/run.sh" 2>&1)
got=$?
if [ "$got" -ne 0 ] && printf '%s\n' "$output" | rg -q '^compared 0 of 2 selected packages$' \
  && printf '%s\n' "$output" | rg -q '^FAIL no package was compared$'; then
  echo "ok every-reference-fails"
else
  echo "FAIL control every-reference-fails: status $got"; printf '%s\n' "$output"; failures=$((failures + 1))
fi

[ "$failures" -eq 0 ] || exit 1
rm -rf "$SCRATCH"
