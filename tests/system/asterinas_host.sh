#!/usr/bin/env bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd -P)"
source "$repo_root/infra/asterinas/inputs.lock"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/laputa-asterinas-host.XXXXXX")"
trap 'chmod -R u+w "$scratch"; rm -rf -- "$scratch"' EXIT

sha256_file() {
    sha256sum "$1" | awk '{print $1}'
}

capture_lines() {
    captured_lines=()
    local line
    "$@" > "$scratch/captured-lines" || return
    while IFS= read -r line; do
        captured_lines+=("$line")
    done < "$scratch/captured-lines"
}


prepare_root="$scratch/prepare-xsh-fixture"
prepare_source="$scratch/prepare-xsh-source"
mkdir -p "$prepare_root/infra/asterinas" \
    "$prepare_source/tests/xsh" "$prepare_source/docs" \
    "$prepare_source/core/tests/fixtures/util-linux/paths/bind/target"
cp "$repo_root/infra/asterinas/prepare-xsh.xsh" "$repo_root/infra/asterinas/xsh_source.xsh" "$prepare_root/infra/asterinas/"
printf 'target\n' > "$prepare_source/.gitignore"
printf 'test xsh_fixture { assert true }\n' > "$prepare_source/tests/xsh/test.xsh"
printf 'XSH specification fixture\n' > "$prepare_source/docs/SPEC.md"
printf 'module_path = .\ntest_roots = core/tests\n  dev/tests\n  tests\n  showcase/tests\n' > "$prepare_source/xsht-config.ini"
printf 'keep\n' > "$prepare_source/core/tests/fixtures/util-linux/paths/bind/target/sentinel"
git -C "$prepare_source" init -q
git -C "$prepare_source" config user.email asterinas-test@example.invalid
git -C "$prepare_source" config user.name Asterinas
git -C "$prepare_source" add --force --all
git -C "$prepare_source" commit -qm 'pinned fixture source'
prepare_commit="$(git -C "$prepare_source" rev-parse HEAD)"
cat > "$prepare_root/infra/asterinas/inputs.lock" <<LOCK
XSH_REPOSITORY=https://github.com/laputa-systems/xsh.git
XSH_COMMIT=$prepare_commit
LOCK
mkdir -p "$prepare_root/.cache/asterinas"
git init --bare -q "$prepare_root/.cache/asterinas/xsh.git"
git --git-dir="$prepare_root/.cache/asterinas/xsh.git" \
    fetch --quiet --no-tags --depth=1 "$prepare_source" "$prepare_commit"
capture_lines xsh "$prepare_root/infra/asterinas/prepare-xsh.xsh"
prepared_xsh=("${captured_lines[@]}")
[[ ${#prepared_xsh[@]} == 2 ]]
prepared_source="${prepared_xsh[0]}"
[[ "$(git -C "$prepared_source" rev-parse HEAD)" == "$prepare_commit" ]] || {
    printf 'XSH snapshot HEAD is not the locked XSH commit\n' >&2
    exit 1
}
prepared_tree="$(git -C "$prepared_source" rev-parse 'HEAD^{tree}')"
source_tree="$(git -C "$prepare_source" rev-parse 'HEAD^{tree}')"
[[ "$prepared_tree" == "$source_tree" ]] || {
    printf 'XSH snapshot dropped tracked archive inputs\n' >&2
    exit 1
}

vm_test_root="$scratch/vm-fixture"
fake_firecracker="$vm_test_root/firecracker"
mkdir -p "$vm_test_root"
cat > "$fake_firecracker" <<'FIRECRACKER'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$FAKE_FIRECRACKER_PID_FILE"
case "$FAKE_FIRECRACKER_MODE" in
    base|success|stalls|fails-after|late-failure|late-panic)
        printf '%s\n' \
            LAPUTA_ASTERINAS_EXT2_MOUNT_OK \
            LAPUTA_ASTERINAS_SWITCH_ROOT_START \
            LAPUTA_ASTERINAS_COLDPLUG_OK \
            LAPUTA_ASTERINAS_BOOT_SETUP_OK \
            LAPUTA_ASTERINAS_XINIT_PID1_OK \
            LAPUTA_ASTERINAS_ROOTFS_OK \
            LAPUTA_ASTERINAS_LOOPBACK_OK \
            LAPUTA_ASTERINAS_XSH_OK
        if [[ "$FAKE_FIRECRACKER_MODE" == success ]]; then
            printf '%s\n' \
                'LAPUTA_ASTERINAS_XSH_TEST_START tests/xsh/stdlib/numeric.xsh' \
                LAPUTA_ASTERINAS_XSH_TEST_OK
        fi
        printf '%s\n' LAPUTA_ASTERINAS_TEST_OK
        case "$FAKE_FIRECRACKER_MODE" in
            stalls) exec /bin/sleep 30 ;;
            fails-after) exit 3 ;;
            late-failure) sleep 1; printf '%s\n' 'LAPUTA_ASTERINAS_TEST_FAILED late' ;;
            late-panic) sleep 1; printf '%s\n' 'Kernel panic: late' ;;
        esac
        exit 0
        ;;
    full-success)
        printf '%s\n' \
            'LAPUTA_ASTERINAS_XSH_TEST_START all' \
            LAPUTA_ASTERINAS_XSH_TEST_OK \
            LAPUTA_ASTERINAS_TEST_OK
        exit 0
        ;;
    exact-success)
        printf '%s\n' \
            'LAPUTA_ASTERINAS_XSH_TEST_START core/tests/test-core.xsh::core_suite_fixture' \
            LAPUTA_ASTERINAS_XSH_TEST_OK \
            LAPUTA_ASTERINAS_TEST_OK
        exit 0
        ;;
    batch-success)
        printf '%s\n' \
            'LAPUTA_ASTERINAS_XSH_TEST_START core/tests/test-core.xsh' \
            'LAPUTA_ASTERINAS_XSH_TEST_START tests/xsh/stdlib/fs.xsh' \
            LAPUTA_ASTERINAS_XSH_TEST_OK \
            LAPUTA_ASTERINAS_TEST_OK
        exit 0
        ;;
    failed)
        printf '%s\n' 'LAPUTA_ASTERINAS_TEST_FAILED proof: expected failure'
        exec /bin/sleep 30
        ;;
    panic)
        printf '%s\n' 'Kernel panic: expected failure'
        exec /bin/sleep 30
        ;;
    early)
        exit 0
        ;;
    timeout)
        exec /bin/sleep 30
        ;;
    *) exit 2 ;;
esac
FIRECRACKER
chmod 755 "$fake_firecracker"

assert_vm_case() {
    local mode="$1"
    local selected_module="$2"
    local max_polls="$3"
    local expected_status="$4"
    local pid_file="$vm_test_root/$mode.pid"
    local console_log="$vm_test_root/$mode-console.log"
    local firecracker_log="$vm_test_root/$mode-firecracker.log"
    local status=0

    if FAKE_FIRECRACKER_MODE="$mode" \
        FAKE_FIRECRACKER_PID_FILE="$pid_file" \
        xsh "$repo_root/infra/asterinas/run-test-vm.xsh" -- \
            "$fake_firecracker" "$vm_test_root/config.json" "$console_log" "$firecracker_log" \
            "$selected_module" "$max_polls" > "$vm_test_root/$mode-run.log" 2>&1; then
        status=0
    else
        status=$?
    fi
    [[ "$status" == "$expected_status" ]] || {
        cat "$vm_test_root/$mode-run.log" >&2
        printf 'VM runner %s case returned %s, expected %s\n' "$mode" "$status" "$expected_status" >&2
        exit 1
    }
    if [[ -f "$pid_file" ]]; then
        local pid
        pid="$(cat "$pid_file")"
        if kill -0 "$pid" 2>/dev/null; then
            printf 'VM runner left fake Firecracker running in %s case (pid %s)\n' "$mode" "$pid" >&2
            exit 1
        fi
    fi
}

assert_vm_case base '' 2 0
assert_vm_case success tests/xsh/stdlib/numeric.xsh 2 0
assert_vm_case full-success all 2 0
assert_vm_case exact-success core/tests/test-core.xsh::core_suite_fixture 2 0
assert_vm_case batch-success 'core/tests/test-core.xsh tests/xsh/stdlib/fs.xsh' 2 0
assert_vm_case batch-success 'core/tests/test-core.xsh tests/xsh/stdlib/numeric.xsh' 2 1
assert_vm_case base tests/xsh/stdlib/numeric.xsh 2 1
assert_vm_case base all 2 1
assert_vm_case failed '' 2 1
assert_vm_case panic '' 2 1
assert_vm_case early '' 2 1
LAPUTA_POWEROFF_POLLS=3 assert_vm_case stalls '' 2 1
grep -Fq 'did not power off' "$vm_test_root/stalls-run.log"
assert_vm_case fails-after '' 2 1
grep -Fq 'exited with status 3 after the guest completion marker' "$vm_test_root/fails-after-run.log"
assert_vm_case late-failure '' 2 1
assert_vm_case late-panic '' 2 1
assert_vm_case timeout '' 3 1
FAKE_FIRECRACKER_MODE=timeout \
FAKE_FIRECRACKER_PID_FILE="$vm_test_root/cancel.pid" \
    xsh "$repo_root/infra/asterinas/run-test-vm.xsh" -- \
        "$fake_firecracker" "$vm_test_root/config.json" "$vm_test_root/cancel-console.log" \
        "$vm_test_root/cancel-firecracker.log" '' 1500 > "$vm_test_root/cancel-run.log" 2>&1 &
runner_pid=$!
for (( attempt = 0; attempt < 600; attempt++ )); do
    [[ -s "$vm_test_root/cancel.pid" ]] && break
    sleep 0.05
done
[[ -s "$vm_test_root/cancel.pid" ]] || { kill "$runner_pid" 2>/dev/null || true; wait "$runner_pid" || true; exit 1; }
guest_pid="$(cat "$vm_test_root/cancel.pid")"
kill -TERM "$runner_pid"
status=0
wait "$runner_pid" || status=$?
[[ "$status" == 143 ]] || { printf 'cancelled VM runner returned %s\n' "$status" >&2; exit 1; }
if kill -0 "$guest_pid" 2>/dev/null; then
    printf 'cancelled VM runner left its Firecracker running\n' >&2
    exit 1
fi
cat > "$vm_test_root/qemu-cancel" <<'QEMU'
#!/usr/bin/env bash
printf '%s\n' "$$" > "$QEMU_CANCEL_PID"
exec sleep 30
QEMU
chmod 755 "$vm_test_root/qemu-cancel"
QEMU_SYSTEM_X86_64="$vm_test_root/qemu-cancel" QEMU_CANCEL_PID="$vm_test_root/qemu-cancel.pid" \
XSH_MODULE_PATH="$repo_root" xsh "$repo_root/infra/asterinas/run-linux.xsh" -- \
    "$vm_test_root/kernel" "$vm_test_root/initramfs" "$vm_test_root/root" \
    "$vm_test_root/qemu-cancel-console" "$vm_test_root/qemu-cancel-log" '' 60 1024 \
    > "$vm_test_root/qemu-cancel-run.log" 2>&1 &
runner_pid=$!
for (( attempt = 0; attempt < 600; attempt++ )); do
    [[ -s "$vm_test_root/qemu-cancel.pid" ]] && break
    sleep 0.05
done
[[ -s "$vm_test_root/qemu-cancel.pid" ]] || { kill "$runner_pid" 2>/dev/null || true; wait "$runner_pid" || true; exit 1; }
guest_pid="$(cat "$vm_test_root/qemu-cancel.pid")"
kill -TERM "$runner_pid"
wait "$runner_pid" || true
if kill -0 "$guest_pid" 2>/dev/null; then
    kill -TERM "$guest_pid" 2>/dev/null || true
    printf 'cancelled Linux runner left its QEMU child running\n' >&2
    exit 1
fi
if xsh "$repo_root/infra/asterinas/run-test-vm.xsh" -- \
    "$vm_test_root/missing-firecracker" "$vm_test_root/config.json" \
    "$vm_test_root/missing-console.log" "$vm_test_root/missing-firecracker.log" '' 2 \
    > "$vm_test_root/missing-firecracker-run.log" 2>&1; then
    printf 'VM runner unexpectedly accepted a missing Firecracker executable\n' >&2
    exit 1
fi
grep -Fq 'Firecracker is not executable' "$vm_test_root/missing-firecracker-run.log"
if xsh "$repo_root/infra/asterinas/qualify.xsh" -- baseline --backend both --case unknown > "$scratch/unknown-case.log" 2>&1; then
    printf 'qualification unexpectedly accepted an unknown case\n' >&2
    exit 1
fi
rg -q 'unknown baseline case' "$scratch/unknown-case.log"
if xsh "$repo_root/infra/asterinas/qualify.xsh" -- baseline --backend unknown > "$scratch/unknown-backend.log" 2>&1; then
    printf 'qualification unexpectedly accepted an unknown backend\n' >&2
    exit 1
fi
rg -q 'select --backend' "$scratch/unknown-backend.log"
if xsh "$repo_root/infra/asterinas/qualify.xsh" -- published-inputs --backend both > "$scratch/published-backend.log" 2>&1; then
    printf 'qualification accepted published-inputs for a backend it does not use\n' >&2
    exit 1
fi
rg -q 'published-inputs takes --backend asterinas' "$scratch/published-backend.log"
bash "$repo_root/tests/system/asterinas_native_accounting.sh"
printf 'core/tests/a.xsh\n' > "$scratch/native-modules.txt"
if bash "$repo_root/infra/asterinas/native-batches.sh" unknown "$scratch/native-modules.txt" 5 60 "$scratch/native-result" > /dev/null 2>&1; then
    printf 'native batches accepted an unknown backend\n' >&2
    exit 1
fi
: > "$scratch/native-empty.txt"
if bash "$repo_root/infra/asterinas/native-batches.sh" asterinas "$scratch/native-empty.txt" 5 60 "$scratch/native-result" > /dev/null 2>&1; then
    printf 'native batches accepted an empty module list\n' >&2
    exit 1
fi
if xsh "$repo_root/infra/asterinas/run-witness.xsh" -- unknown "$repo_root/infra/asterinas/inputs.lock" "$scratch/witness" > /dev/null 2>&1; then
    printf 'witness runner accepted an unknown backend\n' >&2
    exit 1
fi
if xsh "$repo_root/infra/asterinas/run-witness.xsh" -- asterinas "$repo_root/infra/asterinas/run-witness.xsh" "$scratch/witness" > /dev/null 2>&1; then
    printf 'witness runner accepted a source outside the regression tree\n' >&2
    exit 1
fi
printf 'Asterinas host checks passed.\n'
