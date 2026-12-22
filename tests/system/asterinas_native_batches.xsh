##! The XSH native batch runner: argument contracts, Firecracker and Linux batches, completion markers, retry and interruption accounting, budgets and malformed console records.
const INFRA = "infra/asterinas"
const SCRIPT = "infra/asterinas/native-batches.xsh"
const SCRIPTS = ["native-batches.xsh", "setup_inputs.xsh", "cancellable.xsh"]

type Ran = {code: Int, out: Str, err: Str}
type Fixture = {root: Path, output: Path, bundle: Path, runtime_root: Path, tools_log: Path, result: Path, modules: Path}

proc overlay(root: Path, extra: Map[Str, Str]) -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {
    PATH: bytes.from_text(f"{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}"),
    XSH_MODULE_PATH: bytes.from_text(f"{root}"),
  }
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc write_script(path: Path, body: Str) [fs, error] {
  path.write(body, mode: 0o755)
}

const FAKE_XSH = r"""#!/bin/sh
set -eu
script="$1"; shift || true
[ -z "${FAKE_TOOL_LOG:-}" ] || {
  printf '%s' "$(basename "$script")" >> "$FAKE_TOOL_LOG"
  for a in "$@"; do printf ' [%s]' "$a" >> "$FAKE_TOOL_LOG"; done
  printf ' XSH_MODULE_PATH=%s\n' "${XSH_MODULE_PATH-<unset>}" >> "$FAKE_TOOL_LOG"
}
case "$(basename "$script")" in
  inject-guest-file.xsh) exit 0 ;;
  linux-reference.xsh)
    [ "${1:-}" = "--" ] && shift
    work="$2"
    mkdir -p "$work"
    printf 'linux-kernel\n' > "$work/linux-kernel"
    printf 'linux-initramfs\n' > "$work/linux-initramfs.cpio.gz"
    exit 0
    ;;
  run-test-vm.xsh)
    [ "${1:-}" = "--" ] && shift
    exec "$FAKE_BATCH_RUNNER" "$@"
    ;;
  run-linux.xsh)
    [ "${1:-}" = "--" ] && shift
    exec "$FAKE_LINUX_RUNNER" "$@"
    ;;
  *) exit 9 ;;
esac
"""

const FAKE_RUNNER = r"""#!/bin/sh
set -eu
console="$3"; selection="$5"
[ -z "${FAKE_BATCH_SLEEP:-}" ] || sleep "$FAKE_BATCH_SLEEP"
mode="${FAKE_BATCH_MODE:-pass}"
if [ -n "${FAKE_BATCH_COUNTER:-}" ]; then
  count="$(cat "$FAKE_BATCH_COUNTER" 2>/dev/null || printf '0')"
  count=$((count + 1))
  printf '%s\n' "$count" > "$FAKE_BATCH_COUNTER"
  if [ "$count" -gt 1 ]; then mode=pass; fi
fi
case "$mode" in
  pass)
    for module in $selection; do printf 'LAPUTA_ASTERINAS_XSH_TEST_START %s\n' "$module"; done >> "$console"
    printf 'LAPUTA_ASTERINAS_XSH_TEST_OK\nLAPUTA_ASTERINAS_TEST_OK\n' >> "$console"
    exit 0
    ;;
  fail)
    for module in $selection; do printf 'LAPUTA_ASTERINAS_XSH_TEST_START %s\n' "$module"; done >> "$console"
    printf 'LAPUTA_ASTERINAS_TEST_FAILED xsh-test fixture\n' >> "$console"
    exit 1
    ;;
  abort)
    for module in $selection; do printf 'LAPUTA_ASTERINAS_XSH_TEST_START %s\n' "$module"; done >> "$console"
    printf 'malformed continuation without completion marker\n' >> "$console"
    exit 1
    ;;
  ansi)
    for module in $selection; do printf '\033[32mLAPUTA_ASTERINAS_XSH_TEST_START %s\033[0m\r\n' "$module"; done >> "$console"
    printf '\033[32mLAPUTA_ASTERINAS_TEST_OK\033[0m\r\n' >> "$console"
    exit 0
    ;;
  no-start)
    : > "$console"
    exit 1
    ;;
  *) exit 2 ;;
esac
"""

const LINUX_RUNNER = r"""#!/bin/sh
set -eu
console="$4"; selection="$6"
[ -z "${FAKE_BATCH_SLEEP:-}" ] || sleep "$FAKE_BATCH_SLEEP"
for module in $selection; do printf 'LAPUTA_ASTERINAS_XSH_TEST_START %s\n' "$module"; done >> "$console"
printf 'LAPUTA_ASTERINAS_XSH_TEST_OK\nLAPUTA_ASTERINAS_TEST_OK\n' >> "$console"
exit 0
"""

proc fixture(root: Path) [fs, process, env, error] -> Result[Fixture, Error] {
  fp"{root}/{INFRA}".mkdir(parents: true)?
  for name in SCRIPTS {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}", overwrite: true)
  }
  fp"{root}/bin".mkdir(parents: true)?
  write_script(fp"{root}/bin/fake-xsh", FAKE_XSH)?
  write_script(fp"{root}/bin/fake-runner", FAKE_RUNNER)?
  write_script(fp"{root}/bin/fake-linux-runner", LINUX_RUNNER)?
  write_script(fp"{root}/bin/docker", "#!/bin/sh\nprintf 'sha256:dev\\n'\n")?
  fp"{root}/asterinas".mkdir()?
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.19.0\n")
  let output = fp"{root}/.out/asterinas-firecracker"
  let bundle = output / "builds/fake"
  let runtime_root = output / "runtime/fake/root.ext2"
  fp"{bundle}".mkdir(parents: true)?
  fp"{root}/.out/host/x86_64".mkdir(parents: true)?
  fp"{root}/bin/fake-xsh".copy(to: fp"{root}/.out/host/x86_64/xsh", overwrite: true)?
  fp"{root}/.out/host/x86_64/xsh".chmod(0o755)?
  fp"{bundle}/manifest.json".write("{\"guest_tests\":{\"xsh_corpus\":{\"source_sha256\":\"aaaa\"}}}\n")
  fp"{bundle}/firecracker.json".write(
    f"{{\"drives\":[{{\"path_on_host\":\"{runtime_root}\"}}],\"machine-config\":{{\"mem_size_mib\":4096}}}}\n",
  )
  fp"{bundle}/laputa-root.ext2".write(f"root-image")
  fp"{output}/current".symlink(to: p"builds/fake")?
  let tools_log = fp"{root}/tools.log"
  let result = fp"{root}/result"
  let modules = fp"{root}/modules.txt"
  modules.write("core/tests/a.xsh\ncore/tests/b.xsh\ncore/tests/c.xsh\n")
  Ok(Fixture(root:, output:, bundle:, runtime_root:, tools_log:, result:, modules:))
}

proc run_batches(ctx: TestContext, fx: Fixture, backend: Str, modules: Path, batch_size: Str, budget: Str, result: Path, extra: Map[Str, Str]) -> Result[Ran, Error] {
  let out = fp"{fx.root}/run.stdout"
  let err = fp"{fx.root}/run.stderr"
  var environment: Map[Str, Str] = {
    FAKE_TOOL_LOG: f"{fx.tools_log}",
    FAKE_BATCH_RUNNER: f"{fx.root}/bin/fake-runner",
    FAKE_LINUX_RUNNER: f"{fx.root}/bin/fake-linux-runner",
  }
  for {key, value} in extra { environment[key] = value }
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{fx.root}/{SCRIPT}", "--", backend, f"{modules}", batch_size, budget, f"{result}"],
    cwd: fx.root,
    env: overlay(fx.root, environment)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

test test_native_batches_validates_arguments_and_inputs [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "native-batches-args")?
  let fx = fixture(root)?
  let script = f"{fx.root}/{SCRIPT}"
  let run_batches_result = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", fx.result, {})?
  assert run_batches_result.code == 0, run_batches_result.err
  let bad_usage = process.command_argv(ctx.xsh_bin, [ctx.xsh_bin.display(), script], cwd: fx.root, env: overlay(fx.root, {})?, stdout: fp"{fx.root}/u.out", stderr: fp"{fx.root}/u.err")
  let usage_status = process.run(bad_usage)?
  assert usage_status.shell_code()? == 2
  assert fp"{fx.root}/u.err".read_text()? == "usage: native-batches.xsh asterinas|linux MODULES_FILE BATCH_SIZE BUDGET_SECONDS RESULT_DIR\n"
  fp"{fx.root}/result".remove()
  let unknown = run_batches(ctx, fx, "unknown", fx.modules, "2", "60", fp"{fx.root}/result2", {})?
  assert unknown.code == 2 and unknown.err == "native-batches: unknown backend: unknown\n"
  let missing = run_batches(ctx, fx, "asterinas", fp"{fx.root}/missing.txt", "2", "60", fp"{fx.root}/result3", {})?
  assert missing.code == 2 and missing.err == f"native-batches: module list is missing or empty: {fx.root}/missing.txt\n"
  let empty = fp"{fx.root}/empty.txt"
  empty.write("")
  let empty_run = run_batches(ctx, fx, "asterinas", empty, "2", "60", fp"{fx.root}/result4", {})?
  assert empty_run.code == 2 and empty_run.err == f"native-batches: module list is missing or empty: {empty}\n"
  let bad_int = run_batches(ctx, fx, "asterinas", fx.modules, "0", "60", fp"{fx.root}/result5", {})?
  assert bad_int.code == 2 and bad_int.err == "native-batches: batch size and budget must be positive integers\n"
  let bad_budget = run_batches(ctx, fx, "asterinas", fx.modules, "2", "later", fp"{fx.root}/result6", {})?
  assert bad_budget.code == 2 and bad_budget.err == "native-batches: batch size and budget must be positive integers\n"
  let existing = fp"{fx.root}/existing"
  existing.mkdir(parents: true)?
  (existing / "batches.tsv").write("")
  let reused = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", existing, {})?
  assert reused.code == 2 and reused.err == f"native-batches: result directory already holds a run: {existing}\n"
}

test test_native_batches_runs_asterinas_batches_with_passing_failing_and_ansi_records [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "native-batches-asterinas")?
  let fx = fixture(root)?
  let passed = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", fx.result, {FAKE_BATCH_MODE: "pass"})?
  assert passed.code == 0, passed.err
  assert passed.out == "" and passed.err == ""
  assert (fx.result / "1.modules").read_text()? == "core/tests/a.xsh\ncore/tests/b.xsh\n"
  assert (fx.result / "2.modules").read_text()? == "core/tests/c.xsh\n"
  assert (fx.result / "1.started").read_text()? == "core/tests/a.xsh\ncore/tests/b.xsh\n"
  assert (fx.result / "2.started").read_text()? == "core/tests/c.xsh\n"
  assert (fx.result / "interrupted.txt").read_text()? == ""
  assert (fx.result / "unstarted.txt").read_text()? == "\n"
  let tsv = (fx.result / "batches.tsv").read_text()?.lines()
  assert tsv.len() == 2
  assert tsv[0].starts_with("1\t2\t0\t") and tsv[1].starts_with("2\t1\t0\t")
  assert (fs.children(fx.result)? |> where .name.ends_with(".plain") |> count()) == 0
  let tools = fx.tools_log.read_text()?
  assert "inject-guest-file.xsh" in tools and "run-test-vm.xsh" in tools
  assert f"{fx.result}/1.modules" in tools and "usr/lib/asterinas/xsh-test.selection" in tools
  assert f"{fx.runtime_root}" in tools and "sha256:dev" in tools
  assert "run-test-vm.xsh [--] [" in tools

  let failed_dir = fp"{fx.root}/failed"
  let failed = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", failed_dir, {FAKE_BATCH_MODE: "fail"})?
  assert failed.code == 0, failed.err
  let failed_tsv = (failed_dir / "batches.tsv").read_text()?.lines()
  assert failed_tsv.len() == 2 and failed_tsv[0].starts_with("1\t2\t1\t")
  assert (failed_dir / "unstarted.txt").read_text()? == "\n"

  let ansi_dir = fp"{fx.root}/ansi"
  let ansi = run_batches(ctx, fx, "asterinas", fx.modules, "3", "60", ansi_dir, {FAKE_BATCH_MODE: "ansi"})?
  assert ansi.code == 0, ansi.err
  assert (ansi_dir / "1.started").read_text()? == "core/tests/a.xsh\ncore/tests/b.xsh\ncore/tests/c.xsh\n"
  assert ansi.err == ""
}

test test_native_batches_retries_interrupted_batches_and_records_single_interruptions [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "native-batches-retry")?
  let fx = fixture(root)?
  let counter = fp"{fx.root}/counter"
  let retry_dir = fp"{fx.root}/retry"
  let retried = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", retry_dir, {
    FAKE_BATCH_MODE: "abort",
    FAKE_BATCH_COUNTER: f"{counter}",
  })?
  assert retried.code == 0, retried.err
  assert (retry_dir / "1.started").read_text()? == "core/tests/a.xsh\ncore/tests/b.xsh\n"
  assert (retry_dir / "2.started").read_text()? == "core/tests/b.xsh\ncore/tests/c.xsh\n"
  assert (retry_dir / "unstarted.txt").read_text()? == "\n"
  assert (retry_dir / "interrupted.txt").read_text()? == ""
  let tsv = (retry_dir / "batches.tsv").read_text()?.lines()
  assert tsv.len() == 2 and tsv[0].starts_with("1\t2\t1\t") and tsv[1].starts_with("2\t2\t0\t")

  let single = fp"{fx.root}/single.txt"
  single.write("core/tests/a.xsh\n")
  let single_dir = fp"{fx.root}/single-result"
  let interrupted = run_batches(ctx, fx, "asterinas", single, "2", "60", single_dir, {FAKE_BATCH_MODE: "abort"})?
  assert interrupted.code == 0, interrupted.err
  assert (single_dir / "interrupted.txt").read_text()? == "core/tests/a.xsh\n"
  assert (single_dir / "unstarted.txt").read_text()? == "\n"
  let single_tsv = (single_dir / "batches.tsv").read_text()?.lines()
  assert single_tsv.len() == 1 and single_tsv[0].starts_with("1\t1\t1\t")
}

test test_native_batches_reports_missing_start_markers_and_budget_exhaustion [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "native-batches-errors")?
  let fx = fixture(root)?
  let no_start_dir = fp"{fx.root}/no-start"
  let no_start = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", no_start_dir, {FAKE_BATCH_MODE: "no-start"})?
  assert no_start.code == 1
  assert no_start.err == f"native-batches: batch 1 started no module; see {no_start_dir}/1.console.log.command\n"
  assert (no_start_dir / "1.console.log.plain").exists()?

  let budget_dir = fp"{fx.root}/budget"
  let budget = run_batches(ctx, fx, "asterinas", fx.modules, "1", "1", budget_dir, {FAKE_BATCH_MODE: "pass", FAKE_BATCH_SLEEP: "1.1"})?
  assert budget.code == 0, budget.err
  assert "native-batches: budget reached with 2 modules unstarted\n" in budget.err, budget.err
  assert (budget_dir / "unstarted.txt").read_text()? == "core/tests/b.xsh\ncore/tests/c.xsh\n"
  assert (budget_dir / "batches.tsv").read_text()?.lines().len() == 1
}

test test_native_batches_runs_the_linux_backend_and_rejects_a_bundle_without_a_corpus [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "native-batches-linux")?
  let fx = fixture(root)?
  let linux_result = fp"{fx.root}/linux-result"
  let linux = run_batches(ctx, fx, "linux", fx.modules, "2", "60", linux_result, {
    LAPUTA_LINUX_KERNEL_PACKAGE: f"{fx.root}/linux-package.tar.gz",
  })?
  assert linux.code == 0, linux.err
  assert (linux_result / "linux-reference/linux-kernel").read_text()? == "linux-kernel\n"
  assert (linux_result / "linux-reference/linux-initramfs.cpio.gz").read_text()? == "linux-initramfs\n"
  let tools = fx.tools_log.read_text()?
  assert "linux-reference.xsh [--] [" in tools
  assert f"{fx.root}/linux-package.tar.gz" in tools
  assert "run-linux.xsh [--] [" in tools

  fp"{fx.bundle}/manifest.json".write("{\"guest_tests\":{\"xsh_corpus\":null}}\n")
  let no_corpus = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", fp"{fx.root}/no-corpus", {})?
  assert no_corpus.code == 1
  assert no_corpus.err == "native-batches: the current bundle has no XSH test corpus; run XSH_TEST=MODULE make asterinas-build first\n"
  fp"{fx.bundle}/manifest.json".write("{malformed\n")
  let malformed = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", fp"{fx.root}/malformed", {})?
  assert malformed.code == 1
  assert malformed.err == "native-batches: the current bundle has no XSH test corpus; run XSH_TEST=MODULE make asterinas-build first\n"
  fp"{fx.bundle}/manifest.json".write("{\"guest_tests\":{\"xsh_corpus\":{\"source_sha256\":\"aaaa\"}}}\n")
  fp"{fx.bundle}/firecracker.json".write("{malformed\n")
  let bad_config = run_batches(ctx, fx, "asterinas", fx.modules, "2", "60", fp"{fx.root}/bad-config", {})?
  assert bad_config.code != 0
}
