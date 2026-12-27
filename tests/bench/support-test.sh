set -eu
repo=$PWD
mkdir -p .work/tmp
# xsht test succeeds when its filter matches no file.
[[ -f tests/bench/scenario-test.xsh ]]
"${BENCH_XSHT:-xsht}" test tests/bench/scenario-test.xsh
fixture="$repo/.work/tmp/bench-test-$$"
child=
cleanup() {
  if [[ -n $child ]]; then kill -- -"$child" 2>/dev/null || kill "$child" 2>/dev/null || true; wait "$child" 2>/dev/null || true; fi
  rm -rf "$fixture"
}
trap cleanup EXIT
mkdir -p "$fixture/repo/infra/asterinas" "$fixture/repo/.work/bench" "$fixture/seed" "$fixture/xsh"
git -C "$fixture/xsh" init -q
git -C "$fixture/xsh" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m pin
pin=$(git -C "$fixture/xsh" rev-parse HEAD)
printf 'XSH_COMMIT=%s\n' "$pin" > "$fixture/repo/infra/asterinas/inputs.lock"
for name in xsh xsht core.tar.xz; do printf '%s\n' "$name" > "$fixture/seed/$name"; done
jaq -n --arg commit "$pin" --arg xsh "$(sha256sum "$fixture/seed/xsh" | cut -d' ' -f1)" --arg xsht "$(sha256sum "$fixture/seed/xsht" | cut -d' ' -f1)" --arg core "$(sha256sum "$fixture/seed/core.tar.xz" | cut -d' ' -f1)" '{xsh_commit:$commit,xsh_dirty:false,files:{xsh:$xsh,xsht:$xsht,"core.tar.xz":$core}}' > "$fixture/seed/manifest.json"
export BENCH_XSH_ROOT="$fixture/xsh" BENCH_SEED="$fixture/seed"
cd "$fixture/repo"
support="$repo/bench/support.sh"
# The checks list this host's benchmark containers; the fixture has none.
mkdir -p "$fixture/idle"
printf '#!/bin/sh\n[ "$1" = ps ]\n' > "$fixture/idle/docker"
chmod +x "$fixture/idle/docker"
export PATH="$fixture/idle:$PATH"
[[ $(bash "$support" verdict 0 105 100 5) == 'within budget' ]]
[[ $(bash "$support" verdict 0 106 100 5) == regression ]]
[[ $(bash "$support" verdict 0 106 - 0) == 'inconclusive: no anchor' ]]
[[ $(bash "$support" verdict 75 106 100 5) == 'inconclusive: host busy' ]]
[[ $(bash "$support" verdict 0 106 100 5 2) == 'inconclusive: spread' ]]
[[ $(bash "$support" verdict 0 108 100 5 2) == regression ]]
[[ $(bash "$support" verdict 0 103 100 5 2) == 'within budget' ]]
printf 'baselayout\nxsh\n' > "$fixture/expected"
printf '%s\n' '{"nodes":[{"name":"baselayout","artifact_key":"a"},{"name":"xsh","artifact_key":"b"}]}' > "$fixture/journey-plan"
digest=$(bash "$support" plan-oracle "$fixture/journey-plan" "$fixture/expected")
bash "$support" plan-oracle "$fixture/journey-plan" "$fixture/expected" "$digest" >/dev/null
if bash "$support" plan-oracle "$fixture/journey-plan" "$fixture/expected" wrong >/dev/null; then exit 1; fi
printf 'missing\n' >> "$fixture/expected"
if bash "$support" plan-oracle "$fixture/journey-plan" "$fixture/expected" >/dev/null; then exit 1; fi
printf 'repo build %064d 2 artifacts\n' 0 > "$fixture/build-log"
bash "$support" build-oracle "$fixture/journey-plan" "$fixture/build-log"
printf 'repo build start xsh\n' >> "$fixture/build-log"
if bash "$support" build-oracle "$fixture/journey-plan" "$fixture/build-log"; then exit 1; fi
printf '%s\n' '{"artifacts":[{"package_name":"baselayout","artifact_key":"a","payload":true},{"package_name":"xsh","artifact_key":"b","payload":true}],"entries":[{}]}' > "$fixture/receipt"
bash "$support" root-oracle "$fixture/journey-plan" "$fixture/receipt"
jaq '.artifacts |= .[0:1]' "$fixture/receipt" > "$fixture/missing-receipt"
if bash "$support" root-oracle "$fixture/journey-plan" "$fixture/missing-receipt"; then exit 1; fi
printf '%s\n' '{"nodes":[{"name":"baselayout"}]}' > "$fixture/plan"
bash "$support" oracle 100 "$fixture/plan"
if bash "$support" oracle 0 "$fixture/plan"; then exit 1; fi
printf '%s\n' '{"nodes":[]}' > "$fixture/plan"
if bash "$support" oracle 100 "$fixture/plan"; then exit 1; fi
bash "$support" check tree-memory
mkdir -p "$fixture/bin" "$fixture/core/core" "$fixture/repo/bench" "$fixture/repo/packages" "$fixture/repo/.work/bench/world" "$fixture/repo/.work/bench/mutated"
tar -cJf "$fixture/seed/core.tar.xz" -C "$fixture/core" core
cp "$support" "$fixture/repo/bench/support.sh"
printf 'baselayout\nxsh\n' > "$fixture/repo/bench/catalog-x86_64-musl.txt"
cat > "$fixture/bin/xsh" <<'EOF'
#!/bin/sh
printf '%s\n' fake-image
EOF
cat > "$fixture/bin/perf-gate-ready" <<'EOF'
#!/bin/sh
exit 0
EOF
cat > "$fixture/bin/docker" <<'EOF'
#!/bin/sh
set -eu
printf 'run\n' >> "$MOCK_DOCKER_LOG"
output=
while [ "$#" -gt 0 ]; do
  case $1 in
    --mount)
      case $2 in
        *dst=/artifacts,*) [ "${MOCK_NO_STORE:-0}" != 1 ] || exit 1 ;;
        *dst=/output) output=${2#type=bind,src=}; output=${output%,dst=/output} ;;
      esac
      shift 2 ;;
    --output) file=${2#/output/}; shift 2 ;;
    *) shift ;;
  esac
done
[ -n "$output" ] && [ -n "${file:-}" ]
printf '%s\n' '{"nodes":[{"name":"baselayout","artifact_key":"a"},{"name":"xsh","artifact_key":"b"}]}' > "$output/$file"
EOF
chmod +x "$fixture/bin/xsh" "$fixture/bin/perf-gate-ready" "$fixture/bin/docker"
export PATH="$fixture/bin:$PATH" BENCH_XSH="$fixture/bin/xsh" BENCH_STORE="$fixture/no-store/artifacts" MOCK_NO_STORE=1 MOCK_DOCKER_LOG="$fixture/docker-log"
bash "$support" workload world-plan .work/bench/world > "$fixture/world-log"
[[ $(grep -c 'oracle=passed' "$fixture/world-log") == 5 ]]
printf 'baselayout\nmissing\n' > "$fixture/repo/bench/catalog-x86_64-musl.txt"
if bash "$support" workload world-plan .work/bench/mutated > "$fixture/world-mutated" 2>&1; then exit 1; fi
if bash "$support" workload warm-rebuild .work/bench/world > "$fixture/warm-no-store" 2>&1; then exit 1; fi
if bash "$support" workload root-compose .work/bench/world > "$fixture/root-no-store" 2>&1; then exit 1; fi
export BENCH_STORE="$fixture/store" MOCK_NO_STORE=0
mkdir -p "$fixture/store/v2/sha256/a" "$fixture/repo/.work/bench/warm-stale" "$fixture/repo/.work/bench/root-stale"
printf '%s\n' '{"payload_sha256":"wrong"}' > "$fixture/store/v2/sha256/a/artifact.json"
printf 'payload\n' > "$fixture/store/v2/sha256/a/payload.tar.gz"
: > "$MOCK_DOCKER_LOG"
if bash "$support" workload warm-rebuild .work/bench/warm-stale > "$fixture/warm-stale" 2>&1; then exit 1; fi
[[ $(grep -c '^run$' "$MOCK_DOCKER_LOG") == 1 ]]
: > "$MOCK_DOCKER_LOG"
if bash "$support" workload root-compose .work/bench/root-stale > "$fixture/root-stale" 2>&1; then exit 1; fi
[[ $(grep -c '^run$' "$MOCK_DOCKER_LOG") == 1 ]]
PATH=${PATH#*:}; export PATH
unset BENCH_XSH BENCH_STORE MOCK_NO_STORE MOCK_DOCKER_LOG
printf 'core.tar.xz\n' > "$fixture/seed/core.tar.xz"
for id in baselayout-1-1 musl-1.2.6-1 linux-headers-7.2.9-1; do
  dir="$fixture/repo/.out/artifacts/x86_64/v2/sha256/$(printf '%s' "$id" | sha256sum | cut -d' ' -f1)"
  mkdir -p "$dir"
  printf '%s' "$id" > "$dir/payload.tar.gz"
  hash=$(sha256sum "$dir/payload.tar.gz"); hash=${hash%% *}
  jaq -n --arg hash "$hash" --arg id "$id" '{package_id:$id,payload_sha256:$hash}' > "$dir/artifact.json"
done
bash "$support" check artifact-sizes
printf changed >> "$dir/payload.tar.gz"
if bash "$support" check artifact-sizes > "$fixture/package-stale"; then exit 1; fi
rg -q 'stale package' "$fixture/package-stale"
printf 'changed' >> "$fixture/seed/xsh"
if bash "$support" check tree-memory > "$fixture/stale"; then exit 1; fi
rg -q 'stale seed product xsh' "$fixture/stale"
if bash "$support" check world-plan > "$fixture/world-stale"; then exit 1; fi
rg -q 'stale seed product xsh' "$fixture/world-stale"
printf 'xsh\n' > "$fixture/seed/xsh"
jaq '.xsh_dirty = true' "$fixture/seed/manifest.json" > "$fixture/m"
mv "$fixture/m" "$fixture/seed/manifest.json"
if bash "$support" check tree-memory > "$fixture/dirty" 2>&1; then exit 1; fi
rg -q 'stale seed commit' "$fixture/dirty"
jaq '.xsh_dirty = false' "$fixture/seed/manifest.json" > "$fixture/m"
mv "$fixture/m" "$fixture/seed/manifest.json"
jaq '.xsh_commit = "0000000000000000000000000000000000000000"' "$fixture/seed/manifest.json" > "$fixture/m"
mv "$fixture/m" "$fixture/seed/manifest.json"
if bash "$support" check tree-memory > "$fixture/stale-commit" 2>&1; then exit 1; fi
rg -q 'stale seed commit' "$fixture/stale-commit"
jaq --arg commit "$pin" '.xsh_commit = $commit' "$fixture/seed/manifest.json" > "$fixture/m"
mv "$fixture/m" "$fixture/seed/manifest.json"
printf '%s' "$id" > "$dir/payload.tar.gz"
bash "$support" check artifact-sizes
git -C "$fixture/xsh" -c user.name=test -c user.email=test@example.invalid commit -q --allow-empty -m candidate
if bash "$support" check artifact-sizes > "$fixture/old-seed" 2>&1; then exit 1; fi
rg -q "is not the intended candidate $(git -C "$fixture/xsh" rev-parse HEAD)" "$fixture/old-seed"
BENCH_XSH_COMMIT=$pin bash "$support" check artifact-sizes
setsid sleep 300 & child=$!
# The group exists only once setsid has run.
for _ in {1..200}; do kill -0 -- -"$child" 2>/dev/null && break; sleep 0.05; done
printf '%s\n' "$child" > .work/bench/test.pid
if bash "$support" check selection > "$fixture/child"; then exit 1; fi
rg -q 'surviving child process group' "$fixture/child"
rg -q 'nothing ran' "$fixture/child"
