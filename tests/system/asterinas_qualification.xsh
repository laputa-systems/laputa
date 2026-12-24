##! The XSH ports of run-guest-case, resources and qualify: argument contracts, result files, guest proof failures, resource sampling, qualification cohorts and cancellation against stubs.
const INFRA = "infra/asterinas"

type Ran = {code: Int, out: Str, err: Str}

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

proc run_script(ctx: TestContext, root: Path, script: Path, arguments: List[Str], extra: Map[Str, Str]) -> Result[Ran, Error] {
  let out = fp"{root}/test.stdout"
  let err = fp"{root}/test.stderr"
  let command = process.command_argv(
    f"{ctx.xsh_bin}",
    [f"{ctx.xsh_bin}", f"{script}", "--", @arguments],
    cwd: root,
    env: overlay(root, extra)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc copy_infra(root: Path, names: List[Str]) {
  fp"{root}/{INFRA}".mkdir()
  for name in names {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}")
  }
}

proc wait_for_file(path: Path) -> Result[Str, Error] {
  for _ in range(400) {
    if let Ok(text) = path.read_text() {
      let trimmed = text.trim()
      return trimmed when trimmed != ""
    }
    time.sleep(25ms)
  }
  test.fail(f"{path} never appeared")
  ""
}

proc wait_gone(pid: Str) -> Result[Bool, Error] {
  for _ in range(400) {
    guard fp"/proc/{pid}".exists() else { return true }
    time.sleep(25ms)
  }
  false
}

proc processes_under(root: Path) -> Result[List[Str], Error] {
  let needle = f"{root}"
  let out = run.capture --text ps -e -o args=
  [line for line in out.stdout.lines() if needle in line]
}

proc wait_clear(root: Path) -> Result[Bool, Error] {
  for _ in range(400) {
    let left = processes_under(root)?
    return true when left.is_empty()
    time.sleep(25ms)
  }
  false
}

proc write_script(path: Path, body: Str) [fs, error] {
  path.write(body, mode: 0o755)
}

const RUNNER_DOCKER = r"""#!/bin/sh
if [ -n "${FAKE_DOCKER_LOG:-}" ]; then
  for a in "$@"; do printf '%s\n' "$a"; done >> "$FAKE_DOCKER_LOG"
fi
case "$1" in
  image) printf 'sha256:fake\n' ;;
  rm)
    name=""
    prev=""
    for a in "$@"; do
      if [ "$prev" = -f ]; then name="$a"; fi
      prev="$a"
    done
    [ -n "$name" ] && [ -e "$FAKE_DOCKER_STATE/$name" ] || exit 1
    rm -f -- "$FAKE_DOCKER_STATE/$name"
    ;;
  run)
    name=""
    prev=""
    for a in "$@"; do
      if [ "$prev" = --name ]; then name="$a"; fi
      prev="$a"
    done
    if [ -n "$name" ]; then
      mkdir -p "$FAKE_DOCKER_STATE"
      : > "$FAKE_DOCKER_STATE/$name"
      if [ -n "${FAKE_DOCKER_RUN_PID:-}" ]; then printf '%s\n' "$$" > "$FAKE_DOCKER_RUN_PID"; exec sleep 300; fi
      exit 0
    fi
    mount=""
    out=""
    prev=""
    for a in "$@"; do
      case "$a" in
        type=bind,src=*,dst=/case) s=${a#type=bind,src=}; mount=${s%,dst=/case} ;;
      esac
      if [ "$prev" = "-o" ]; then p=${a#/case/}; out="$mount/$p"; fi
      prev="$a"
    done
    printf 'compiled\n' > "$out"
    ;;
esac
exit 0"""

const RUNNER_INJECT = r"""##! Fake inject-guest-file.
proc main() [fs, io, error] {
  if args.len() != 4 {
    io.write_stderr("usage: inject-guest-file.xsh ROOT_IMAGE HOST_FILE GUEST_PATH TOOLS_IMAGE\n")?
    io.flush_stderr()
    exit 2
  }
  let host = fp"{args[1]}"
  let size = match host.metadata() {
    Ok(entry) => entry.size,
    else => 0,
  }
  if size == 0 {
    io.write_stderr(f"inject-guest-file: file is empty: {host}\n")?
    io.flush_stderr()
    exit 1
  }
  let root = fp"{args[0]}"
  let before = match root.read_text() {
    Ok(text) => text,
    else => "",
  }
  root.write(f"{before}inject {args[2]} {size}\n")?
}

main()"""

const RUNNER_VM = r"""##! Fake Firecracker VM runner.
const GUEST = [
  "LAPUTA_ASTERINAS_INITRAMFS_START",
  "LAPUTA_ASTERINAS_SYSFS_MOUNT_OK",
  "LAPUTA_ASTERINAS_EXT2_MOUNT_OK",
  "LAPUTA_ASTERINAS_NEWROOT_LAYOUT_OK",
  "LAPUTA_ASTERINAS_PSEUDO_MOUNTS_MOVED_OK",
  "LAPUTA_ASTERINAS_SWITCH_ROOT_START",
  "LAPUTA_ASTERINAS_NEWROOT_CHDIR_OK",
  "LAPUTA_ASTERINAS_CHROOT_OK",
  "LAPUTA_ASTERINAS_ROOT_INIT_SCRIPT_START",
  "LAPUTA_ASTERINAS_BOOT_SETUP_START",
  "LAPUTA_ASTERINAS_COLDPLUG_OK",
  "LAPUTA_ASTERINAS_BOOT_SETUP_OK",
  "LAPUTA_ASTERINAS_XINIT_PID1_OK",
  "LAPUTA_ASTERINAS_ROOTFS_OK",
  "LAPUTA_ASTERINAS_LOOPBACK_OK",
  "LAPUTA_ASTERINAS_XSH_OK",
  "LAPUTA_ASTERINAS_TEST_OK",
]

proc main() [fs, process, env, io, time, error] {
  let mode = env.get_or("FAKE_VM_MODE", "success")?
  let pid_file = env.get_or("FAKE_VM_PID_FILE", "")?
  if pid_file != "" {
    fp"{pid_file}".write(f"{process.current_pid()?}\n")?
  }
  let stderr_text = env.get_or("FAKE_VM_STDERR", "")?
  if stderr_text != "" {
    io.write_stderr(stderr_text)?
    io.flush_stderr()
  }
  let console = fp"{args[2]}"
  let fclog = fp"{args[3]}"
  fclog.write("")?
  if mode == "stall" {
    while true {
      time.sleep(1s)?
    }
  }
  var lines: List[Str] = [
    "LAPUTA_ASTERINAS_CASE_START fake",
    "\x1b[32mCASE_ANSI\x1b[0m\r",
    "NET_line",
    "panic-line",
    "ignored-line",
  ]
  for n in range(1, 46) {
    lines += [f"CASE_{n}"]
  }
  if mode == "failure" {
    console.write(lines.join("\n") + "\n")?
    exit 1
  }
  for marker in GUEST {
    if mode == "bad-markers" and marker == "LAPUTA_ASTERINAS_COLDPLUG_OK" {
      continue
    }
    lines += [marker]
  }
  if mode != "missing-marker" {
    lines += ["LAPUTA_ASTERINAS_CASE_OK"]
  }
  console.write(lines.join("\n") + "\n")?
  if mode == "nonzero-after" {
    exit 3
  }
  exit 0
}

main()"""

const RUNNER_LINUX = r"""##! Fake Linux VM runner.
const GUEST = [
  "LAPUTA_ASTERINAS_INITRAMFS_START",
  "LAPUTA_ASTERINAS_SYSFS_MOUNT_OK",
  "LAPUTA_ASTERINAS_EXT2_MOUNT_OK",
  "LAPUTA_ASTERINAS_NEWROOT_LAYOUT_OK",
  "LAPUTA_ASTERINAS_PSEUDO_MOUNTS_MOVED_OK",
  "LAPUTA_ASTERINAS_SWITCH_ROOT_START",
  "LAPUTA_ASTERINAS_NEWROOT_CHDIR_OK",
  "LAPUTA_ASTERINAS_CHROOT_OK",
  "LAPUTA_ASTERINAS_ROOT_INIT_SCRIPT_START",
  "LAPUTA_ASTERINAS_BOOT_SETUP_START",
  "LAPUTA_ASTERINAS_COLDPLUG_OK",
  "LAPUTA_ASTERINAS_BOOT_SETUP_OK",
  "LAPUTA_ASTERINAS_XINIT_PID1_OK",
  "LAPUTA_ASTERINAS_ROOTFS_OK",
  "LAPUTA_ASTERINAS_LOOPBACK_OK",
  "LAPUTA_ASTERINAS_XSH_OK",
  "LAPUTA_ASTERINAS_TEST_OK",
]

proc main() [fs, process, env, io, time, error] {
  let mode = env.get_or("FAKE_VM_MODE", "success")?
  let pid_file = env.get_or("FAKE_VM_PID_FILE", "")?
  if pid_file != "" {
    fp"{pid_file}".write(f"{process.current_pid()?}\n")?
  }
  let console = fp"{args[3]}"
  let qemu_log = fp"{args[4]}"
  let selection = args[5]
  qemu_log.write("qemu-log\n")?
  if mode == "stall" {
    while true {
      time.sleep(1s)?
    }
  }
  var lines: List[Str] = ["LAPUTA_ASTERINAS_CASE_START fake", "NET_lx"]
  if selection != "" {
    lines += ["tests/xsh/stdlib/numeric.xsh::test_a ... ok", "tests/xsh/stdlib/numeric.xsh::test_b ... ok"]
  }
  for marker in GUEST {
    lines += [marker]
  }
  lines += ["LAPUTA_ASTERINAS_CASE_OK"]
  console.write(lines.join("\n") + "\n")?
  if mode == "nonzero-after" {
    exit 3
  }
  exit 0
}

main()"""

const LINUX_REFERENCE = r"""##! Fake Linux reference builder.
proc main() [fs, io, error] {
  if args.len() != 2 {
    io.write_stderr("usage: linux-reference.xsh LINUX_PACKAGE OUTPUT_DIR\n")?
    io.flush_stderr()
    exit 2
  }
  let package = fp"{args[0]}"
  if (package.kind()? ?? "") != "file" {
    io.write_stderr(f"qualification: Laputa Linux package is missing: {args[0]}\n")?
    io.flush_stderr()
    exit 1
  }
  let work = fp"{args[1]}"
  work.mkdir(parents: true)?
  fp"{work}/linux-kernel".write("linux-kernel-bytes\n")?
  fp"{work}/linux-initramfs.cpio.gz".write("linux-initramfs-bytes\n")?
}

main()"""

proc runner_root(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "run-guest-case")?
  copy_infra(root, ["run-guest-case.xsh", "cancellable.xsh", "cpu_budget.xsh", "guest_protocol.xsh", "check-guest-output.xsh"])
  fp"{root}/.out/host/x86_64".mkdir()
  fp"{root}/.out/host/x86_64/xsh".symlink(to: ctx.xsh_bin)
  fp"{root}/asterinas".mkdir()
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.19.0\n")
  let bundle = fp"{root}/.out/asterinas-firecracker/builds/fake"
  bundle.mkdir()
  fp"{root}/.out/asterinas-firecracker/current".symlink(to: p"builds/fake")
  fp"{bundle}/laputa-root.ext2".write("root-image\n")
  fp"{bundle}/firecracker.json".write("""{
  "drives": [{"drive_id": "laputa-root", "path_on_host": "old-root", "is_root_device": true, "is_read_only": false}],
  "machine-config": {"vcpu_count": 2, "mem_size_mib": 768}
}
""")
  fp"{root}/.out/asterinas-firecracker/linux-package.tar.gz".write("linux-package\n")
  fp"{root}/bin".mkdir()
  write_script(fp"{root}/bin/docker", RUNNER_DOCKER)
  write_script(fp"{root}/{INFRA}/inject-guest-file.xsh", RUNNER_INJECT)
  write_script(fp"{root}/{INFRA}/run-test-vm.xsh", RUNNER_VM)
  write_script(fp"{root}/{INFRA}/run-linux.xsh", RUNNER_LINUX)
  write_script(fp"{root}/{INFRA}/linux-reference.xsh", LINUX_REFERENCE)
  fp"{root}/shared".mkdir()
  fp"{root}/shared/source.txt".write("shared-data\n")
  let case_dir = fp"{root}/case"
  case_dir.mkdir()
  fp"{case_dir}/entry.xsh".write("print \"case\"\n")
  fp"{case_dir}/main.c".write("int main(void){return 0;}\n")
  fp"{case_dir}/helper.txt".write("helper\n")
  fp"{case_dir}/.hidden".write("hidden\n")
  fp"{case_dir}/shared-sources".write("shared/source.txt\n")
  write_script(fp"{case_dir}/data-disk.sh", "printf 'disk-data\\n' > \"$1\"\n")
  fp"{root}/no-entry".mkdir()
  root
}

test test_run_guest_case_validates_arguments_and_inputs [fs, process, env, error] { |ctx|
  let root = runner_root(ctx)?
  let script = fp"{root}/{INFRA}/run-guest-case.xsh"
  let case_dir = fp"{root}/case"
  let result = fp"{root}/result-bad"
  let usage = run_script(ctx, root, script, [], {})?
  assert usage.code == 2
  assert usage.err == "usage: run-guest-case.xsh asterinas|linux CASE_DIR MODE RESULT_DIR\n"
  let backend = run_script(ctx, root, script, ["bogus", f"{case_dir}", "smoke", f"{result}"], {})?
  assert backend.code == 2
  assert backend.err == "run-guest-case: unknown backend: bogus\n"
  let entry = run_script(ctx, root, script, ["asterinas", f"{root}/no-entry", "smoke", f"{result}"], {})?
  assert entry.code == 2
  assert f"run-guest-case: {root}/no-entry has no entry.xsh\n" == entry.err
  let mode = run_script(ctx, root, script, ["asterinas", f"{case_dir}", "BAD", f"{result}"], {})?
  assert mode.code == 2
  assert mode.err == "run-guest-case: invalid mode: BAD\n"
  let missing = run_script(ctx, root, script, ["asterinas", f"{root}/missing", "smoke", f"{result}"], {})?
  assert missing.code == 2
  assert f"run-guest-case: {root}/missing has no entry.xsh\n" == missing.err
}

test test_run_guest_case_accepts_a_complete_proof_and_reports_filtered_summary [fs, process, env, error] { |ctx|
  test.skip("needs bash") when process.which("bash") is Err(_)
  let root = runner_root(ctx)?
  let case_dir = fp"{root}/case"
  let result = fp"{root}/result"
  let docker_log = fp"{root}/docker.log"
  let ran = run_script(ctx, root, fp"{root}/{INFRA}/run-guest-case.xsh", ["asterinas", f"{case_dir}", "smoke", f"{result}"], {
    FAKE_DOCKER_LOG: f"{docker_log}",
    FAKE_VM_MODE: "success",
    FAKE_VM_STDERR: "vm-stderr",
    CPU_SLOT_CPUS: "4,5",
  })?
  assert ran.code == 0, ran.err
  assert ran.err == ""
  let lines = ran.out.lines()
  assert lines[-1] == "run-guest-case: case smoke passed on asterinas", ran.out
  assert "CASE_36" in lines
  assert !("CASE_37" in lines)
  assert !("\x1b" in ran.out) and !("\r" in ran.out)
  assert "ignored-line" not in ran.out
  assert fp"{result}/case/name".read_text()? == "case\n"
  assert fp"{result}/case/mode".read_text()? == "smoke\n"
  assert fp"{result}/case/main".read_text()? == "compiled\n"
  assert !fp"{result}/case/main.c".exists()?
  assert fp"{result}/case/.hidden".exists()?
  assert fp"{result}/case/source.txt".read_text()? == "shared-data\n"
  assert fp"{result}/data.img".read_text()? == "disk-data\n"
  let root_text = fp"{result}/root.ext2".read_text()?
  assert "inject usr/lib/asterinas/case/name" in root_text
  assert "inject usr/lib/asterinas/case/mode" in root_text
  assert "inject usr/lib/asterinas/case/main" in root_text
  assert !("hidden" in root_text)
  assert fp"{result}/command.log".read_text()? == "vm-stderr"
  assert "Guest serial log contains every required Asterinas proof marker." in fp"{result}/check.log".read_text()?
  let config = json.read(fp"{result}/firecracker.json")?.require(Record)?
  assert json.get(config, ["drives", 0, "path_on_host"], "").require(Str)? == f"{result}/root.ext2"
  assert json.get(config, ["drives", 1, "drive_id"], "").require(Str)? == "laputa-data"
  let calls = docker_log.read_text()?
  assert "--cpuset-cpus=4,5" in calls, calls
  assert "/usr/bin/gcc" in calls and "/case/main.c" in calls
}

test test_run_guest_case_rejects_incomplete_guest_runs [fs, process, env, error] { |ctx|
  test.skip("needs bash") when process.which("bash") is Err(_)
  let root = runner_root(ctx)?
  let script = fp"{root}/{INFRA}/run-guest-case.xsh"
  let case_dir = fp"{root}/case"
  for expected_mode in ["failure", "missing-marker", "bad-markers", "nonzero-after"] {
    let result = fp"{root}/result-{expected_mode}"
    let ran = run_script(ctx, root, script, ["asterinas", f"{case_dir}", "smoke", f"{result}"], {FAKE_VM_MODE: expected_mode})?
    assert ran.code == 1, f"{expected_mode}: {ran.err}"
    assert f"run-guest-case: case smoke failed on asterinas; see {result}/command.log and {result}/check.log" in ran.err, ran.err
    if expected_mode == "bad-markers" {
      assert "LAPUTA_ASTERINAS_COLDPLUG_OK" in fp"{result}/check.log".read_text()?
    } else {
      assert !fp"{result}/check.log".exists()?
    }
  }
}

test test_run_guest_case_accepts_the_linux_backend [fs, process, env, error] { |ctx|
  test.skip("needs bash") when process.which("bash") is Err(_)
  let root = runner_root(ctx)?
  let result = fp"{root}/result-linux"
  let ran = run_script(ctx, root, fp"{root}/{INFRA}/run-guest-case.xsh", ["linux", f"{root}/case", "smoke", f"{result}"], {FAKE_VM_MODE: "success"})?
  assert ran.code == 0, ran.err
  assert fp"{result}/linux-reference/linux-kernel".read_text()? == "linux-kernel-bytes\n"
  assert "inject usr/lib/asterinas/case/name" in fp"{result}/root.ext2".read_text()?
  assert fp"{result}/console.log.qemu".read_text()? == "qemu-log\n"
  assert fp"{result}/command.log".exists()?
}

test test_run_guest_case_tap_container_is_named_and_removed_on_term [fs, process, env, time, error] { |ctx|
  test.skip("needs bash") when process.which("bash") is Err(_)
  let root = runner_root(ctx)?
  let state = fp"{root}/docker-state"
  state.mkdir()?
  let client = fp"{root}/client.pid"
  let result = fp"{root}/result-tapped"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin, f"{root}/{INFRA}/run-guest-case.xsh", "--", "asterinas", f"{root}/case", "tapped", f"{result}"],
    cwd: root,
    env: overlay(root, {
      LAPUTA_GUEST_NETWORK: "tap",
      FAKE_DOCKER_STATE: f"{state}",
      FAKE_DOCKER_RUN_PID: f"{client}",
    })?,
    stdout: fp"{root}/stdout-tapped",
    stderr: fp"{root}/stderr-tapped",
  )
  let runner = spawn command?
  defer runner.cancel(signal: "KILL", kill_after: 1s)
  assert wait_for_file(client)? != ""
  let container = f"laputa-asterinas-case-{runner.pid}"
  for _ in range(400) {
    break when (state / container).exists()?
    time.sleep(25ms)
  }
  assert (state / container).exists()?, "the TAP case runner did not name its container laputa-asterinas-case-PID"
  process.kill(runner.pid, "TERM")?
  let done = process.wait_timeout([runner], timeout: 30s)?
  assert done != null, "the TAP case runner did not stop"
  assert done.status.shell_code()? == 143
  assert wait_gone(client.read_text()?.trim())?, "the container client of the TAP case runner survived"
  assert !(state / container).exists()?, "the TAP case runner left its container"
}

test test_run_guest_case_stops_its_vm_on_term_and_int [fs, process, env, time, error] { |ctx|
  test.skip("needs bash") when process.which("bash") is Err(_)
  let root = runner_root(ctx)?
  let script = fp"{root}/{INFRA}/run-guest-case.xsh"
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let result = fp"{root}/result-{signal}"
    let pid_file = fp"{root}/vm-{signal}.pid"
    let out = fp"{root}/stdout-{signal}"
    let err = fp"{root}/stderr-{signal}"
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{script}", "--", "asterinas", f"{root}/case", "smoke", f"{result}"],
      cwd: root,
      env: overlay(root, {FAKE_VM_MODE: "stall", FAKE_VM_PID_FILE: f"{pid_file}"})?,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    let child_pid = wait_for_file(pid_file)?
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the case runner did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
    assert out.read_text()? == "" and err.read_text()? == ""
  }
}

proc resources_root(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "resources")?
  copy_infra(root, ["resources.xsh", "cancellable.xsh", "resource_sampler.xsh"])
  fp"{root}/.out/host/x86_64".mkdir()
  fp"{root}/.out/host/x86_64/xsh".symlink(to: ctx.xsh_bin)
  let bundle = fp"{root}/.out/asterinas-firecracker/builds/fake"
  bundle.mkdir()
  fp"{root}/.out/asterinas-firecracker/current".symlink(to: p"builds/fake")
  fp"{bundle}/firecracker.json".write("""{"machine-config":{"vcpu_count":2,"mem_size_mib":768}}""")
  fp"{bundle}/kernel.elf".write(bytes.zero(4096)?)
  fp"{bundle}/laputa-initramfs.cpio.gz".write(bytes.zero(100)?)
  fp"{bundle}/laputa-root.ext2".write(bytes.zero(8192)?)
  fp"{root}/.out/asterinas-firecracker/linux-package.tar.gz".write("linux\n")
  fp"{root}/bin".mkdir()
  fp"{root}/perf-bin".mkdir()
  write_script(fp"{root}/perf-bin/perf-gate-ready", r"""#!/bin/sh
exit "${PERF_GATE_STATUS:-0}"
""")
  let vmm = fp"{root}/fakevmm/firecracker"
  vmm.parent().mkdir()
  write_script(vmm, f"""#!/bin/sh
printf '%s\\n' "$$" > "{root}/vmm.pid"
sleep "${{VMM_SLEEP:-0.3}}"
""")
  fp"{root}/vmm.pid".write("")
  write_script(fp"{root}/{INFRA}/linux-reference.xsh", LINUX_REFERENCE)
  write_script(fp"{root}/{INFRA}/qualify.xsh", r"""use cancellable

proc main() [process, env, time, error] {
  cancellable.install()
  let vmm = env.get_or("FAKE_VMM", "")?
  let config = env.get_or("FAKE_FC_CONFIG", "")?
  let status = cancellable.run_container("", [vmm, "--config-file", config])?
  exit status
}

main()""")
  root
}

proc resources_env(root: Path, extra: Map[Str, Str]) -> Result[Map[Str, Str], Error] {
  var merged: Map[Str, Str] = {
    PATH: f"{root}/perf-bin:{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}",
    FAKE_VMM: f"{root}/fakevmm/firecracker",
    FAKE_FC_CONFIG: f"{root}/.out/asterinas-firecracker/current/firecracker.json",
    VMM_SLEEP: "0.3",
    PERF_GATE_STATUS: "0",
  }
  for {key, value} in extra { merged[key] = value }
  merged
}

test test_resources_validates_arguments_and_host_commands [fs, process, env, error] { |ctx|
  let root = resources_root(ctx)?
  let script = fp"{root}/{INFRA}/resources.xsh"
  let base = resources_env(root, {})?
  let usage = run_script(ctx, root, script, [], base)?
  assert usage.code == 2
  assert usage.err == "usage: resources.xsh linux|asterinas|both [boot|numeric]\n"
  let backend = run_script(ctx, root, script, ["unknown"], base)?
  assert backend.code == 2
  assert backend.err == "resources: unsupported backend: unknown\n"
  let case_name = run_script(ctx, root, script, ["asterinas", "unknown"], base)?
  assert case_name.code == 2
  assert case_name.err == "resources: unknown case: unknown\n"
  let empty = test.temp_dir(ctx, name: "empty-bin")?
  var missing_env = base
  missing_env["PATH"] = f"{empty}"
  let missing = run_script(ctx, root, script, ["asterinas"], missing_env)?
  assert missing.code == 1
  assert missing.err == "resources: missing host command: awk\n"
}

test test_resources_records_sizes_memory_cpu_and_the_deferred_gate [fs, process, env, error] { |ctx|
  test.skip("needs getconf") when process.which("getconf") is Err(_)
  let root = resources_root(ctx)?
  let script = fp"{root}/{INFRA}/resources.xsh"
  let quiet = run_script(ctx, root, script, ["asterinas", "boot"], resources_env(root, {})?)?
  assert quiet.code == 0, quiet.err
  let lines = quiet.out.lines()
  assert lines.len() == 2, quiet.out
  assert "resources: backend=asterinas case=boot vmm=firecracker kernel_bytes=4096 initramfs_bytes=100 root_bytes=8192 root_allocated_bytes=" in lines[0], lines[0]
  assert "memory_mib=768 peak_rss_kib=" in lines[0]
  assert "cpu_user_ms=" in lines[0] and "cpu_sys_ms=" in lines[0]
  assert lines[1] == "resources: measured 1 runs for asterinas"
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  let busy = run_script(ctx, root, script, ["asterinas", "boot"], resources_env(root, {PERF_GATE_STATUS: "75"})?)?
  assert busy.code == 0, busy.err
  assert "cpu=deferred" in busy.out, busy.out
  assert "resources: perf gate deferred: host busy (asterinas/boot)" in busy.out, busy.out
  assert !("cpu_user_ms" in busy.out)
  let both = run_script(ctx, root, script, ["both", "boot"], resources_env(root, {})?)?
  assert both.code == 0, both.err
  assert "resources: backend=linux case=boot vmm=firecracker" in both.out, both.out
  assert "resources: backend=asterinas case=boot vmm=firecracker" in both.out, both.out
  assert both.out.ends_with("resources: measured 2 runs for both\n")
}

test test_resources_stops_its_sampler_and_vmm_on_term_and_int [fs, process, env, time, error] { |ctx|
  test.skip("needs getconf") when process.which("getconf") is Err(_)
  let root = resources_root(ctx)?
  let script = fp"{root}/{INFRA}/resources.xsh"
  let base = resources_env(root, {VMM_SLEEP: "10"})?
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let out = fp"{root}/stdout-{signal}"
    let err = fp"{root}/stderr-{signal}"
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{script}", "--", "asterinas", "boot"],
      cwd: root,
      env: overlay(root, base)?,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    fp"{root}/vmm.pid".remove()
    let child_pid = wait_for_file(fp"{root}/vmm.pid")?
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the resources runner did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
    assert wait_clear(root)?, "a resources child outlived the runner"
    assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  }
}

proc qualify_root(ctx: TestContext) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "qualify")?
  copy_infra(root, ["qualify.xsh", "cancellable.xsh"])
  fp"{root}/.out/host/x86_64".mkdir()
  fp"{root}/.out/host/x86_64/xsh".symlink(to: ctx.xsh_bin)
  fp"{root}/.work/tmp".mkdir()
  fp"{root}/asterinas".mkdir()
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.19.0\n")
  let bundle = fp"{root}/.out/asterinas-firecracker/builds/fake"
  bundle.mkdir()
  fp"{root}/.out/asterinas-firecracker/current".symlink(to: p"builds/fake")
  fp"{bundle}/kernel.elf".write(bytes.zero(4096)?)
  fp"{bundle}/laputa-root.ext2".write(bytes.zero(8192)?)
  fp"{bundle}/laputa-initramfs.cpio.gz".write(bytes.zero(100)?)
  let sums: List[Str] = collect {
    for name in ["kernel.elf", "laputa-root.ext2", "laputa-initramfs.cpio.gz"] {
      let digest = hash.digest_file(fp"{bundle}/{name}", "sha256")?.hex()
      yield f"{digest}  {name}"
    }
  }
  fp"{bundle}/SHA256SUMS".write_lines(sums)
  fp"{root}/.out/asterinas-firecracker/linux-package.tar.gz".write("linux-package\n")
  fp"{root}/bin".mkdir()
  write_script(fp"{root}/bin/docker", "#!/bin/sh\nprintf 'sha256:fake\\n'\n")
  write_script(fp"{root}/bin/make", r"""#!/bin/sh
if [ -n "${FAKE_MAKE_LOG:-}" ]; then
  printf '%s\n' "$*" >> "$FAKE_MAKE_LOG"
  printf 'XSH_TEST=%s\n' "${XSH_TEST-}" >> "$FAKE_MAKE_LOG"
fi
if [ -n "${FAKE_MAKE_EXIT:-}" ] && [ "$FAKE_MAKE_EXIT" != 0 ]; then
  printf 'make: fake failure\n' >&2
  exit "$FAKE_MAKE_EXIT"
fi
target="${3:-}"
root="$2"
out="$root/.out/asterinas-firecracker"
case "$target" in
  asterinas-build)
    if [ -n "${XSH_TEST:-}" ]; then printf '%s\n' "$XSH_TEST" > "$out/xsh-test.selection"; fi
    ;;
  asterinas-test)
    if [ -n "${XSH_TEST:-}" ]; then
      if [ -n "${FAKE_EMPTY_SELECTION:-}" ]; then
        printf 'running 0 tests\n' > "$out/test-console.log"
      else
        printf 'running 2 tests\n' > "$out/test-console.log"
        printf 'tests/xsh/stdlib/numeric.xsh::test_a ... ok\n' >> "$out/test-console.log"
        printf 'tests/xsh/stdlib/numeric.xsh::test_b ... ok\n' >> "$out/test-console.log"
      fi
      printf '%s\n' "$XSH_TEST" > "$out/xsh-test.selection"
    else
      printf 'running 1 tests\n' > "$out/test-console.log"
      printf 'core/tests/boot.xsh::test_boot ... ok\n' >> "$out/test-console.log"
    fi
    ;;
esac
exit 0
""")
  write_script(fp"{root}/{INFRA}/linux-reference.xsh", LINUX_REFERENCE)
  write_script(fp"{root}/{INFRA}/inject-guest-file.xsh", RUNNER_INJECT)
  write_script(fp"{root}/{INFRA}/run-linux.xsh", r"""##! Fake Linux VM runner for qualification.
proc main() [fs, process, env, io, time, error] {
  let mode = env.get_or("FAKE_VM_MODE", "success")?
  let pid_file = env.get_or("FAKE_VM_PID_FILE", "")?
  if pid_file != "" {
    fp"{pid_file}".write(f"{process.current_pid()?}\n")?
  }
  let console = fp"{args[3]}"
  let qemu_log = fp"{args[4]}"
  let selection = args[5]
  qemu_log.write("qemu-log\n")?
  if mode == "stall" {
    while true {
      time.sleep(1s)?
    }
  }
  var lines: List[Str] = ["LAPUTA_ASTERINAS_CASE_START fake"]
  if selection != "" {
    lines += ["tests/xsh/stdlib/numeric.xsh::test_a ... ok", "tests/xsh/stdlib/numeric.xsh::test_b ... ok"]
  }
  console.write(lines.join("\n") + "\n")?
  if mode == "nonzero-after" {
    exit 3
  }
  exit 0
}

main()""")
  write_script(fp"{root}/{INFRA}/qualify-cohort.xsh", r"""proc main() [env, io, error] {
  let extra = env.get_or("ASTERINAS_EXTRA_PACKAGES", "")?
  let third = if args.len() > 2 { args[2] } else { "" }
  print f"cohort {args[0]} {args[1]} {third} extra={extra}"
  let code = (env.get_or("FAKE_COHORT_EXIT", "0")?).parse_int() ?? 0
  exit code
}

main()
""")
  write_script(fp"{root}/{INFRA}/published-inputs.xsh", r"""proc main() [env, io, error] {
  let extra = env.get_or("ASTERINAS_EXTRA_PACKAGES", "")?
  print f"published-inputs extra={extra}"
  let code = (env.get_or("FAKE_PUBLISHED_EXIT", "0")?).parse_int() ?? 0
  exit code
}

main()
""")
  write_script(fp"{root}/{INFRA}/resources.sh", r"""#!/bin/sh
printf 'resources %s %s extra=%s\n' "$1" "${2-}" "${ASTERINAS_EXTRA_PACKAGES-}"
exit "${FAKE_RESOURCES_EXIT:-0}"
""")
  write_script(fp"{root}/{INFRA}/resources.xsh", r"""proc main() [env, io, error] {
  let extra = env.get_or("ASTERINAS_EXTRA_PACKAGES", "")?
  let second = if args.len() > 1 { args[1] } else { "" }
  print f"resources {args[0]} {second} extra={extra}"
  let code = (env.get_or("FAKE_RESOURCES_EXIT", "0")?).parse_int() ?? 0
  exit code
}

main()""")
  root
}

proc clean_qualify(root: Path) {
  let output = fp"{root}/.out/asterinas-firecracker"
  for name in ["test-console.log", "xsh-test.selection"] {
    fp"{output}/{name}".remove()
  }
  for child in fs.children(output)? {
    if child.name.starts_with("qualification-") {
      child.path.remove()
    }
  }
  for child in fs.children(fp"{root}/.work/tmp")? {
    child.path.remove()
  }
}

test test_qualify_validates_cohorts_arguments_and_cases [fs, process, env, error] { |ctx|
  let root = qualify_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify.xsh"
  let none = run_script(ctx, root, script, [], {})?
  assert none.code == 2 and none.err == "qualification: unsupported cohort\n"
  let cohort = run_script(ctx, root, script, ["bogus", "--backend", "linux"], {})?
  assert cohort.code == 2 and cohort.err == "qualification: unsupported cohort\n"
  let missing = run_script(ctx, root, script, ["baseline"], {})?
  assert missing.code == 2 and missing.err == "qualification: select --backend linux, asterinas, or both\n"
  let duplicate = run_script(ctx, root, script, ["baseline", "--backend", "linux", "--backend", "both"], {})?
  assert duplicate.code == 2 and duplicate.err == ""
  let argument = run_script(ctx, root, script, ["baseline", "--backend", "linux", "--bogus"], {})?
  assert argument.code == 2 and argument.err == "qualification: unknown argument: --bogus\n"
  let backend = run_script(ctx, root, script, ["baseline", "--backend", "unknown"], {})?
  assert backend.code == 2 and backend.err == "qualification: select --backend linux, asterinas, or both\n"
  let baseline_case = run_script(ctx, root, script, ["baseline", "--backend", "linux", "--case", "unknown"], {})?
  assert baseline_case.code == 2 and baseline_case.err == "qualification: unknown baseline case: unknown\n"
  let published_backend = run_script(ctx, root, script, ["published-inputs", "--backend", "both"], {})?
  assert published_backend.code == 2 and published_backend.err == "qualification: published-inputs takes --backend asterinas and no --case\n"
  let published_case = run_script(ctx, root, script, ["published-inputs", "--backend", "asterinas", "--case", "boot"], {})?
  assert published_case.code == 2 and published_case.err == "qualification: published-inputs takes --backend asterinas and no --case\n"
  let recovery_case = run_script(ctx, root, script, ["recovery", "--backend", "linux", "--case", "boot"], {})?
  assert recovery_case.code == 2 and recovery_case.err == "qualification: recovery takes no --case\n"
  let repeats = run_script(ctx, root, script, ["recovery", "--backend", "linux"], {LAPUTA_RECOVERY_REPEATS: "0"})?
  assert repeats.code == 2 and repeats.err == "qualification: invalid LAPUTA_RECOVERY_REPEATS: 0\n"
}

test test_qualify_baseline_runs_both_backends_and_writes_logs [fs, process, env, error] { |ctx|
  let root = qualify_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify.xsh"
  let make_log = fp"{root}/make.log"
  let asterinas = run_script(ctx, root, script, ["baseline", "--backend", "asterinas"], {FAKE_MAKE_LOG: f"{make_log}"})?
  assert asterinas.code == 0, asterinas.err
  assert asterinas.out == "qualification: baseline boot passed for asterinas\nqualification: baseline numeric passed for asterinas\n"
  let output = fp"{root}/.out/asterinas-firecracker"
  assert fp"{output}/qualification-asterinas-boot.log".read_text()? == "running 1 tests\ncore/tests/boot.xsh::test_boot ... ok\n"
  assert "tests/xsh/stdlib/numeric.xsh::test_a ... ok" in fp"{output}/qualification-asterinas-numeric.log".read_text()?
  assert fp"{output}/xsh-test.selection".read_text()? == "tests/xsh/stdlib/numeric.xsh\n"
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  assert "asterinas-test" in make_log.read_text()?
  clean_qualify(root)
  let both = run_script(ctx, root, script, ["baseline", "--backend", "both", "--case", "numeric"], {})?
  assert both.code == 0, both.err
  for name in ["kernel.elf", "laputa-root.ext2", "laputa-initramfs.cpio.gz"] {
    assert f"{name}: OK" in both.out, both.out
  }
  assert both.out.ends_with("qualification: baseline numeric passed for both\n")
  assert "tests/xsh/stdlib/numeric.xsh::test_a ... ok" in fp"{output}/qualification-linux-numeric.log".read_text()?
  assert fp"{output}/qualification-linux-numeric-qemu.log".read_text()? == "qemu-log\n"
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
}

test test_qualify_reports_make_vm_selection_and_package_failures [fs, process, env, error] { |ctx|
  let root = qualify_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify.xsh"
  clean_qualify(root)
  let make_failure = run_script(ctx, root, script, ["baseline", "--backend", "asterinas", "--case", "boot"], {FAKE_MAKE_EXIT: "5"})?
  assert make_failure.code == 5, make_failure.err
  assert "make: fake failure" in make_failure.err, make_failure.err
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  clean_qualify(root)
  let empty_selection = run_script(ctx, root, script, ["baseline", "--backend", "asterinas", "--case", "numeric"], {FAKE_EMPTY_SELECTION: "1"})?
  assert empty_selection.code == 1, empty_selection.err
  assert empty_selection.err == "qualification: empty XSH selection\n"
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  clean_qualify(root)
  let vm_failure = run_script(ctx, root, script, ["baseline", "--backend", "linux", "--case", "boot"], {FAKE_VM_MODE: "nonzero-after"})?
  assert vm_failure.code == 3, vm_failure.err
  assert fp"{root}/.out/asterinas-firecracker/qualification-linux-boot.log".exists()?
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  clean_qualify(root)
  let missing_package = fp"{root}/missing-linux-package.tar.gz"
  let package_failure = run_script(ctx, root, script, ["baseline", "--backend", "linux", "--case", "boot"], {LAPUTA_LINUX_KERNEL_PACKAGE: f"{missing_package}"})?
  assert package_failure.code == 1, package_failure.err
  assert f"qualification: Laputa Linux package is missing: {missing_package}" in package_failure.err, package_failure.err
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
}

test test_qualify_dispatches_cohorts_and_exports_packages [fs, process, env, error] { |ctx|
  let root = qualify_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify.xsh"
  let device = run_script(ctx, root, script, ["device", "--backend", "asterinas", "--case", "boot"], {})?
  assert device.code == 0, device.err
  assert device.out == "qualification: baseline boot passed for asterinas\n"
  clean_qualify(root)
  let device_case = run_script(ctx, root, script, ["device", "--backend", "linux", "--case", "sysfs"], {})?
  assert device_case.code == 0, device_case.err
  assert device_case.out == "cohort device linux sysfs extra=ntpd-rs oxish oxish-client\n"
  let clock = run_script(ctx, root, script, ["clock-abi", "--backend", "both"], {})?
  assert clock.code == 0, clock.err
  assert clock.out == "cohort clock-abi both  extra=ntpd-rs oxish oxish-client\n"
  let resources = run_script(ctx, root, script, ["resources", "--backend", "both", "--case", "boot"], {})?
  assert resources.code == 0, resources.err
  assert resources.out == "resources both boot extra=ntpd-rs oxish oxish-client\n"
  let custom = run_script(ctx, root, script, ["resources", "--backend", "asterinas"], {ASTERINAS_EXTRA_PACKAGES: "custom"})?
  assert custom.code == 0, custom.err
  assert custom.out == "resources asterinas  extra=custom\n"
  let resource_failure = run_script(ctx, root, script, ["resources", "--backend", "asterinas"], {FAKE_RESOURCES_EXIT: "6"})?
  assert resource_failure.code == 6
  let published = run_script(ctx, root, script, ["published-inputs", "--backend", "asterinas"], {})?
  assert published.code == 0, published.err
  assert published.out == "published-inputs extra=ntpd-rs oxish oxish-client\n"
  let published_failure = run_script(ctx, root, script, ["published-inputs", "--backend", "asterinas"], {FAKE_PUBLISHED_EXIT: "3"})?
  assert published_failure.code == 3
  clean_qualify(root)
  let recovery = run_script(ctx, root, script, ["recovery", "--backend", "linux"], {LAPUTA_RECOVERY_REPEATS: "2"})?
  assert recovery.code == 0, recovery.err
  assert "qualification: recovery round 1 of 2\n" in recovery.out
  assert "qualification: recovery round 2 of 2\n" in recovery.out
  assert recovery.out.ends_with("qualification: recovery passed for linux\n")
  clean_qualify(root)
  let recovery_failure = run_script(ctx, root, script, ["recovery", "--backend", "linux"], {LAPUTA_RECOVERY_REPEATS: "1", FAKE_COHORT_EXIT: "1"})?
  assert recovery_failure.code == 1, recovery_failure.err
  assert "qualification: recovery failed: recovery-1-restart recovery-1-carrier" in recovery_failure.err, recovery_failure.err
  assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
}

test test_qualify_stops_its_nested_vm_on_term_and_int [fs, process, env, time, error] { |ctx|
  let root = qualify_root(ctx)?
  let script = fp"{root}/{INFRA}/qualify.xsh"
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    clean_qualify(root)
    let pid_file = fp"{root}/vm-{signal}.pid"
    let out = fp"{root}/stdout-{signal}"
    let err = fp"{root}/stderr-{signal}"
    let command = process.command_argv(
      f"{ctx.xsh_bin}",
      [f"{ctx.xsh_bin}", f"{script}", "--", "baseline", "--backend", "linux", "--case", "boot"],
      cwd: root,
      env: overlay(root, {FAKE_VM_MODE: "stall", FAKE_VM_PID_FILE: f"{pid_file}"})?,
      stdout: out,
      stderr: err,
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    let child_pid = wait_for_file(pid_file)?
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the qualification runner did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
    assert wait_clear(root)?, "a qualification child outlived the runner"
    assert fp"{root}/.work/tmp".glob("*")?.is_empty() == true
  }
}
