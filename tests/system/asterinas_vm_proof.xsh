##! The XSH ports of the Asterinas guest-file injector, Linux reference builder, Firecracker VM runner and witness runner: argument contracts, failure classification, tails, cancellation and the witness acceptance rules against stubs.

const INFRA = "infra/asterinas"
const GUEST_MARKERS = [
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

type Ran = {code: Int, out: Str, err: Str}
type VmRun = {ran: Ran, console: Path, fclog: Path, pid: Path}

pure tail_text(output: Str, count: Int) -> Str {
  let ended = output.ends_with("\n")
  let lines = output.split("\n")
  let kept = if ended { lines[0..lines.len() - 1] } else { lines }
  let last = if kept.len() > count { kept[kept.len() - count..] } else { kept }
  last.join("\n") + (if ended { "\n" } else { "" })
}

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
  let out = fp"{root}/stdout"
  let err = fp"{root}/stderr"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin, f"{script}", "--", @arguments],
    cwd: root,
    env: overlay(root, extra)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc copy_scripts(root: Path, names: List[Str]) {
  fp"{root}/{INFRA}".mkdir()
  for name in names {
    fp"{INFRA}/{name}".copy(to: fp"{root}/{INFRA}/{name}", overwrite: true)
  }
}

proc wait_for_file(path: Path) -> Result[Bool, Error] {
  for _ in range(200) {
    return true when path.exists() and path.metadata()?.size > 0
    time.sleep(25ms)
  }
  false
}

proc wait_gone(pid: Str) -> Result[Bool, Error] {
  for _ in range(200) {
    guard fp"/proc/{pid}".exists() else { return true }
    time.sleep(25ms)
  }
  false
}

const DEBUGFS_DOCKER = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DOCKER_CALLS"
imgdir=""; injected=""; cmds=""; write_mode=0; read_mode=0; guest=""; prev=""; last=""
for a in "$@"; do
  case "$a" in
    type=bind,src=*,dst=/image) s=${a#type=bind,src=}; imgdir=${s%,dst=/image} ;;
    type=bind,src=*,dst=/injected,readonly) s=${a#type=bind,src=}; injected=${s%,dst=/injected,readonly} ;;
    type=bind,src=*,dst=/commands,readonly) s=${a#type=bind,src=}; cmds=${s%,dst=/commands,readonly} ;;
    -w) write_mode=1 ;;
    -R) read_mode=1 ;;
  esac
  if [ "$prev" = "-R" ]; then guest=${a#cat }; fi
  prev="$a"
  last="$a"
done
img=${last##*/}
if [ "$write_mode" = 1 ]; then
  base="$imgdir/.guest/$img"
  mkdir -p "$base"
  dir=.
  while IFS= read -r line; do
    case "$line" in
      "mkdir "*) mkdir -p "$base/${line#mkdir }" ;;
      "cd "*) dir=${line#cd } ;;
      "write /injected "*) cp "$injected" "$base/$dir/${line#write /injected }" ;;
    esac
  done < "$cmds/write"
  exit 0
fi
if [ "$read_mode" = 1 ]; then
  [ -z "${FAKE_DEBUGFS_MISMATCH:-}" ] || exit 1
  cat "$imgdir/.guest/$img/$guest" 2>/dev/null || exit 1
  exit 0
fi
exit 2"""

proc inject_root(ctx: TestContext, docker: Str) [fs, process, env, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "inject")?
  copy_scripts(root, ["inject-guest-file.xsh", "cancellable.xsh"])
  fp"{root}/bin".mkdir()
  fp"{root}/tmp".mkdir()
  fp"{root}/logs".mkdir()
  fp"{root}/bin/docker".write(docker, mode: 0o755)
  root
}

proc inject_call(ctx: TestContext, root: Path, image: Path, host: Path, guest: Str, extra: Map[Str, Str]) -> Result[Ran, Error] {
  var merged: Map[Str, Str] = {
    TMPDIR: f"{root}/tmp",
    FAKE_DOCKER_CALLS: f"{root}/logs/calls",
  }
  for {key, value} in extra { merged[key] = value }
  run_script(ctx, root, fp"{root}/{INFRA}/inject-guest-file.xsh", [f"{image}", f"{host}", guest, "tools-image"], merged)
}

test test_inject_guest_file_writes_reads_back_and_rejects_bad_inputs [fs, process, env, time, error] { |ctx|
  let root = inject_root(ctx, DEBUGFS_DOCKER)?
  let image = fp"{root}/root.img"
  image.write("image-bytes")
  let host = fp"{root}/host-file"
  host.write(b"payload\0bytes\n")

  let usage = run_script(ctx, root, fp"{root}/{INFRA}/inject-guest-file.xsh", [], {TMPDIR: f"{root}/tmp"})?
  assert usage.code == 2
  assert usage.err == "usage: inject-guest-file.xsh ROOT_IMAGE HOST_FILE GUEST_PATH TOOLS_IMAGE\n"

  let passed = inject_call(ctx, root, image, host, "usr/lib/asterinas/probe", {})?
  assert passed.code == 0, passed.err
  assert passed.out == "" and passed.err == ""
  let stored = fp"{root}/.guest/root.img/usr/lib/asterinas/probe"
  assert stored.read_bytes()? == host.read_bytes()?
  let calls = fp"{root}/logs/calls".read_text()?
  for marker in ["--entrypoint /sbin/debugfs", "--pull never", "--platform linux/amd64", "--network none", "dst=/commands,readonly"] {
    assert marker in calls, calls
  }
  assert (root / "tmp").glob(".*")?.is_empty() == true, "inject left its temporary commands directory"
  fp"{root}/logs/calls".remove()

  let empty = fp"{root}/empty"
  empty.write("")
  let failed_empty = inject_call(ctx, root, image, empty, "usr/lib/asterinas/probe", {})?
  assert failed_empty.code == 1
  assert f"inject-guest-file: file is empty: {empty}" in failed_empty.err, failed_empty.err
  assert !fp"{root}/logs/calls".exists()?

  let mismatch = inject_call(ctx, root, image, host, "usr/lib/asterinas/other", {FAKE_DEBUGFS_MISMATCH: "1"})?
  assert mismatch.code == 1
  assert "inject-guest-file: usr/lib/asterinas/other did not reach the root image" in mismatch.err, mismatch.err

  let slashed = inject_call(ctx, root, image, host, "/usr/lib/asterinas/slashed", {})?
  assert slashed.code == 0, slashed.err
  assert fp"{root}/.guest/root.img/usr/lib/asterinas/slashed".read_bytes()? == host.read_bytes()?

  let missing = inject_call(ctx, root, fp"{root}/missing.img", host, "usr/lib/asterinas/probe", {})?
  assert missing.code == 1
  assert f"inject-guest-file: root image is not writable: {root}/missing.img" in missing.err, missing.err

  if unix.id()?.euid != 0 {
    image.chmod(0o444)
    let unwritable = inject_call(ctx, root, image, host, "usr/lib/asterinas/probe", {})?
    image.chmod(0o644)
    assert unwritable.code == 1
    assert f"inject-guest-file: root image is not writable: {image}" in unwritable.err, unwritable.err
  }
}

const SLEEP_DOCKER = r"""#!/bin/sh
printf '%s\n' "$$" > "$FAKE_DEBUGFS_PID"
exec sleep 30"""

test test_inject_guest_file_stops_debugfs_on_term_and_int [fs, process, env, time, error] { |ctx|
  let root = inject_root(ctx, SLEEP_DOCKER)?
  let image = fp"{root}/root.img"
  image.write("image")
  let host = fp"{root}/host-file"
  host.write("data")
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let pid_file = fp"{root}/debugfs.pid"
    pid_file.remove()
    let tmp_dir = fp"{root}/tmp-{signal}"
    tmp_dir.mkdir()
    let command = process.command_argv(
      ctx.xsh_bin,
      [ctx.xsh_bin, f"{root}/{INFRA}/inject-guest-file.xsh", "--", f"{image}", f"{host}", "usr/lib/asterinas/x", "tools"],
      cwd: root,
      env: overlay(root, {TMPDIR: f"{tmp_dir}", FAKE_DEBUGFS_PID: f"{pid_file}"})?,
      stdout: fp"{root}/stdout",
      stderr: fp"{root}/stderr",
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    assert wait_for_file(pid_file)?
    let child_pid = pid_file.read_text()?.trim()
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the injector did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
    assert tmp_dir.glob(".*")?.is_empty() == true, "an interrupted injector left its temporary commands directory"
  }
}

test test_linux_reference_extracts_kernel_and_packs_ordered_initramfs [fs, process, env, time, error] { |ctx|
  for tool in ["cc", "cpio", "gzip", "tar"] {
    test.skip(f"needs {tool}") when process.which(tool) is Err(_)
  }
  let root = test.temp_dir(ctx, name: "linux-reference")?
  fp"{root}/{INFRA}".mkdir()
  fp"{root}/guest/asterinas/initramfs".mkdir()
  fp"{INFRA}/linux-reference.xsh".copy(to: fp"{root}/{INFRA}/linux-reference.xsh")
  p"guest/asterinas/initramfs/init.c".copy(to: fp"{root}/guest/asterinas/initramfs/init.c")
  let package_root = fp"{root}/package"
  fp"{package_root}/boot".mkdir()
  let kernel_bytes = b"kernel-bytes-1234567890"
  fp"{package_root}/boot/vmlinuz".write(kernel_bytes)
  let package = fp"{root}/linux-package.tar.gz"
  archive.create(package, package_root, [p"boot"], .Tar, compression: .Gzip)
  let work = fp"{root}/work"

  let ran = run_script(ctx, root, fp"{root}/{INFRA}/linux-reference.xsh", [f"{package}", f"{work}"], {})?
  assert ran.code == 0, ran.err
  assert ran.out == "" and ran.err == "", f"{ran.out}{ran.err}"
  assert fp"{work}/linux-kernel".read_bytes()? == kernel_bytes
  let initramfs = fp"{work}/linux-initramfs.cpio.gz"
  assert initramfs.exists()? and initramfs.metadata()?.size > 0
  let entries = archive.list(initramfs, .Cpio, compression: .Gzip)?.collect()?
  assert [entry.path.display() for entry in entries] == [".", "dev", "newroot", "proc", "sys", "init"]
  assert compression.gzip_name(initramfs)? == null
  assert fp"{work}/initramfs/init".metadata()?.executable == true

  let missing = run_script(ctx, root, fp"{root}/{INFRA}/linux-reference.xsh", [f"{root}/missing.tar.gz", f"{root}/out"], {})?
  assert missing.code == 1
  assert f"qualification: Laputa Linux package is missing: {root}/missing.tar.gz" in missing.err, missing.err
  let usage = run_script(ctx, root, fp"{root}/{INFRA}/linux-reference.xsh", [], {})?
  assert usage.code == 2
  assert usage.err == "usage: linux-reference.xsh LINUX_PACKAGE OUTPUT_DIR\n"
}

const VM_STUB = r"""#!/bin/sh
[ -z "${STUB_PID:-}" ] || printf '%s\n' "$$" > "$STUB_PID"
[ -z "${STUB_ARGV:-}" ] || { : > "$STUB_ARGV"; for a in "$@"; do printf '%s\n' "$a" >> "$STUB_ARGV"; done; }
[ -z "${STUB_CONSOLE:-}" ] || cat "$STUB_CONSOLE"
[ -z "${STUB_STDERR:-}" ] || cat "$STUB_STDERR" >&2
case "${STUB_MODE:-exit0}" in
  sleep) exec sleep 30 ;;
  exit3) exit 3 ;;
esac
exit 0"""

proc vm_root(ctx: TestContext) [fs, process, env, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "vm")?
  copy_scripts(root, ["run-test-vm.xsh", "cancellable.xsh"])
  fp"{root}/bin".mkdir()
  fp"{root}/fc".write(VM_STUB, mode: 0o755)
  fp"{root}/config.json".write("{}\n")
  root
}

proc write_console(path: Path, lines: List[Str]) {
  path.write_lines(lines)
}

proc run_vm(ctx: TestContext, root: Path, name: Str, selection: Str, max_polls: Str, proof: Str, console_file: Path, extra: Map[Str, Str]) -> Result[VmRun, Error] {
  let dir = fp"{root}/{name}"
  dir.mkdir()
  let console = fp"{dir}/console.log"
  let fclog = fp"{dir}/firecracker.log"
  let pid = fp"{dir}/fc.pid"
  var merged: Map[Str, Str] = {
    STUB_PID: f"{pid}",
    STUB_CONSOLE: f"{console_file}",
  }
  for {key, value} in extra { merged[key] = value }
  var arguments = [f"{root}/fc", f"{root}/config.json", f"{console}", f"{fclog}", selection, max_polls]
  if proof != "" { arguments += [proof] }
  let ran = run_script(ctx, root, fp"{root}/{INFRA}/run-test-vm.xsh", arguments, merged)?
  {ran, console, fclog, pid}
}

proc assert_child_gone(pid: Path) {
  if pid.exists() {
    let value = pid.read_text()?.trim()
    assert value != "" and wait_gone(value)?, f"child {value} is still running"
  }
}

test test_run_test_vm_validates_arguments [fs, process, env, error] { |ctx|
  let root = vm_root(ctx)?
  let console_file = fp"{root}/ok.console"
  write_console(console_file, ["LAPUTA_ASTERINAS_TEST_OK"])
  let usage = run_script(ctx, root, fp"{root}/{INFRA}/run-test-vm.xsh", [], {STUB_CONSOLE: f"{console_file}"})?
  assert usage.code == 2
  assert usage.err.starts_with("usage: run-test-vm.xsh FIRECRACKER CONFIG CONSOLE_LOG FIRECRACKER_LOG XSH_TEST_SELECTION MAX_POLLS [maintained|native-xsh]\n"), usage.err
  let unknown = run_vm(ctx, root, "unknown-proof", "", "2", "bogus", console_file, {STUB_MODE: "exit0"})?
  assert unknown.ran.code == 2
  assert unknown.ran.err == "asterinas-test: unknown proof contract: bogus\n"
  let max_zero = run_vm(ctx, root, "max-zero", "", "0", "", console_file, {STUB_MODE: "exit0"})?
  assert max_zero.ran.code == 2
  assert max_zero.ran.err == "asterinas-test: invalid guest completion poll count: 0\n"
  let max_text = run_vm(ctx, root, "max-text", "", "abc", "", console_file, {STUB_MODE: "exit0"})?
  assert max_text.ran.code == 2
  assert max_text.ran.err == "asterinas-test: invalid guest completion poll count: abc\n"
  let bad_poweroff = run_vm(ctx, root, "bad-poweroff", "", "2", "", console_file, {STUB_MODE: "exit0", LAPUTA_POWEROFF_POLLS: "0"})?
  assert bad_poweroff.ran.code == 2
  assert bad_poweroff.ran.err == "asterinas-test: invalid guest poweroff poll count: 0\n"
  let missing = run_script(ctx, root, fp"{root}/{INFRA}/run-test-vm.xsh", [f"{root}/missing-firecracker", f"{root}/config.json", f"{root}/c.log", f"{root}/f.log", "", "2"], {})?
  assert missing.code == 1
  assert f"asterinas-test: Firecracker is not executable: {root}/missing-firecracker" in missing.err, missing.err
}

test test_run_test_vm_checks_markers_polls_tails_and_contracts [fs, process, env, time, error] { |ctx|
  let root = vm_root(ctx)?
  let ok = fp"{root}/ok.console"
  write_console(ok, ["LAPUTA_ASTERINAS_TEST_OK"])

  let argv_file = fp"{root}/argv"
  let passed = run_vm(ctx, root, "passed", "", "2", "", ok, {STUB_MODE: "exit0", STUB_ARGV: f"{argv_file}"})?
  assert passed.ran.code == 0, passed.ran.err
  assert passed.ran.out == "" and passed.ran.err == ""
  let argv = argv_file.read_lines()?
  assert argv == ["--no-api", "--config-file", f"{root}/config.json"], argv.join(",")
  assert_child_gone(passed.pid)
  let controlled = run_vm(ctx, root, "controlled", "", "2", "", ok, {STUB_MODE: "exit0", STUB_ARGV: f"{argv_file}", LAPUTA_VMM_CONTROL: "/tmp/vmm.sock"})?
  assert controlled.ran.code == 0, controlled.ran.err
  assert argv_file.read_lines()? == ["--api-sock", "/tmp/vmm.sock", "--config-file", f"{root}/config.json"]

  let selected_console = fp"{root}/selected.console"
  write_console(selected_console, [
    "LAPUTA_ASTERINAS_XSH_TEST_START core/tests/a.xsh",
    "LAPUTA_ASTERINAS_XSH_TEST_START tests/xsh/fs.xsh",
    "LAPUTA_ASTERINAS_XSH_TEST_OK",
    "LAPUTA_ASTERINAS_TEST_OK",
  ])
  let selected = run_vm(ctx, root, "selected", "core/tests/a.xsh tests/xsh/fs.xsh", "2", "", selected_console, {STUB_MODE: "exit0"})?
  assert selected.ran.code == 0, selected.ran.err
  assert_child_gone(selected.pid)
  let wrong_selection = run_vm(ctx, root, "wrong-selection", "core/tests/b.xsh", "2", "", selected_console, {STUB_MODE: "exit0"})?
  assert wrong_selection.ran.code == 1
  assert "guest did not start the requested XSH test selection: core/tests/b.xsh" in wrong_selection.ran.err, wrong_selection.ran.err
  assert_child_gone(wrong_selection.pid)
  let no_tests_console = fp"{root}/no-tests.console"
  write_console(no_tests_console, [
    "LAPUTA_ASTERINAS_XSH_TEST_START core/tests/a.xsh",
    "LAPUTA_ASTERINAS_TEST_OK",
  ])
  let no_tests_marker = run_vm(ctx, root, "no-tests-marker", "core/tests/a.xsh", "2", "", no_tests_console, {STUB_MODE: "exit0"})?
  assert no_tests_marker.ran.code == 1
  assert "guest did not report the selected XSH test module passing" in no_tests_marker.ran.err, no_tests_marker.ran.err
  assert_child_gone(no_tests_marker.pid)

  let console_text = [f"console-{n:03}" for n in range(1, 101)].join("\n") + "\nLAPUTA_ASTERINAS_TEST_FAILED proof: expected\n"
  let fc_text = [f"fc-{n:03}" for n in range(1, 81)].join("\n") + "\n"
  let fail_console = fp"{root}/fail.console"
  fail_console.write(console_text)
  let fail_stderr = fp"{root}/fail.stderr"
  fail_stderr.write(fc_text)
  let failed = run_vm(ctx, root, "failed", "", "2", "", fail_console, {STUB_MODE: "sleep", STUB_STDERR: f"{fail_stderr}"})?
  assert failed.ran.code == 1
  assert failed.ran.err.starts_with("asterinas-test: guest reported a failed Laputa proof\n"), failed.ran.err
  assert "\n--- Asterinas guest console ---\n" in failed.ran.err
  assert tail_text(console_text, 80) in failed.ran.err
  assert "\n--- Firecracker diagnostics ---\n" in failed.ran.err
  assert tail_text(fc_text, 60) in failed.ran.err
  assert_child_gone(failed.pid)

  for panic_text in ["Kernel panic: expected", "panicked at", "Uncaught panic", "failed to run the init process", "Heap allocation error"] {
    let panic_console = fp"{root}/panic.console"
    write_console(panic_console, [panic_text])
    let panicked = run_vm(ctx, root, "panic", "", "2", "", panic_console, {STUB_MODE: "sleep"})?
    assert panicked.ran.code == 1
    assert "asterinas-test: Asterinas reported a kernel or init failure" in panicked.ran.err, panicked.ran.err
    assert_child_gone(panicked.pid)
  }

  let empty = fp"{root}/empty.console"
  empty.write("")
  let early = run_vm(ctx, root, "early", "", "2", "", empty, {STUB_MODE: "exit0"})?
  assert early.ran.code == 1
  assert "asterinas-test: Firecracker exited with status 0 before the guest completion marker" in early.ran.err, early.ran.err
  let early_three = run_vm(ctx, root, "early-three", "", "2", "", empty, {STUB_MODE: "exit3"})?
  assert early_three.ran.code == 1
  assert "asterinas-test: Firecracker exited with status 3 before the guest completion marker" in early_three.ran.err, early_three.ran.err
  let timeout = run_vm(ctx, root, "timeout", "", "2", "", empty, {STUB_MODE: "sleep"})?
  assert timeout.ran.code == 1
  assert "asterinas-test: timed out waiting for the Laputa guest completion marker" in timeout.ran.err, timeout.ran.err
  assert_child_gone(timeout.pid)
  let after = run_vm(ctx, root, "after", "", "2", "", ok, {STUB_MODE: "exit3"})?
  assert after.ran.code == 1
  assert "asterinas-test: Firecracker exited with status 3 after the guest completion marker" in after.ran.err, after.ran.err
  let no_poweroff = run_vm(ctx, root, "no-poweroff", "", "2", "", ok, {STUB_MODE: "sleep", LAPUTA_POWEROFF_POLLS: "2"})?
  assert no_poweroff.ran.code == 1
  assert "asterinas-test: the guest did not power off after its completion marker" in no_poweroff.ran.err, no_poweroff.ran.err
  assert_child_gone(no_poweroff.pid)
  let empty_poweroff = run_vm(ctx, root, "empty-poweroff", "", "2", "", ok, {STUB_MODE: "exit0", LAPUTA_POWEROFF_POLLS: ""})?
  assert empty_poweroff.ran.code == 0, empty_poweroff.ran.err

  let native_console = fp"{root}/native.console"
  write_console(native_console, [
    "XSH_NATIVE_CONTEXT uid=1000 gid=1000 jobs=1",
    "XSH_NATIVE_START core/tests/native.xsh::case",
    "XSH_NATIVE_RESULT pass",
  ])
  let native = run_vm(ctx, root, "native", "core/tests/native.xsh::case", "2", "native-xsh", native_console, {STUB_MODE: "exit0"})?
  assert native.ran.code == 0, native.ran.err
  let native_failed_console = fp"{root}/native-failed.console"
  write_console(native_failed_console, ["XSH_NATIVE_RESULT fail status=1", "XSH_NATIVE_CONTEXT uid=1000 gid=1000 jobs=1"])
  let native_failed = run_vm(ctx, root, "native-failed", "core/tests/native.xsh::case", "2", "native-xsh", native_failed_console, {STUB_MODE: "sleep"})?
  assert native_failed.ran.code == 1
  assert "asterinas-test: guest reported a failed Laputa proof" in native_failed.ran.err, native_failed.ran.err
  assert_child_gone(native_failed.pid)
  let native_abort_console = fp"{root}/native-abort.console"
  write_console(native_abort_console, [
    "XSH_NATIVE_CONTEXT uid=1000 gid=1000 jobs=1",
    "XSH_NATIVE_START core/tests/native.xsh::case",
    "xsht: native test thread remains running after 6s of cancellation; process shutdown is required",
  ])
  let native_abort = run_vm(ctx, root, "native-abort", "core/tests/native.xsh::case", "1500", "native-xsh", native_abort_console, {STUB_MODE: "sleep"})?
  assert native_abort.ran.code == 1
  assert "asterinas-test: native test process requires shutdown after failed cancellation" in native_abort.ran.err, native_abort.ran.err
  assert_child_gone(native_abort.pid)
  let native_maintained = run_vm(ctx, root, "native-maintained", "core/tests/native.xsh::case", "2", "", native_console, {STUB_MODE: "exit0"})?
  assert native_maintained.ran.code == 1
  assert "asterinas-test: Firecracker exited with status 0 before the guest completion marker" in native_maintained.ran.err, native_maintained.ran.err
  let native_root_console = fp"{root}/native-root.console"
  write_console(native_root_console, [
    "XSH_NATIVE_CONTEXT uid=0 gid=0 jobs=1",
    "XSH_NATIVE_START core/tests/native.xsh::case",
    "XSH_NATIVE_RESULT pass",
  ])
  let native_root = run_vm(ctx, root, "native-root", "core/tests/native.xsh::case", "20", "native-xsh", native_root_console, {STUB_MODE: "exit0"})?
  assert native_root.ran.code == 1
  assert "guest did not report the selected XSH test module passing" in native_root.ran.err, native_root.ran.err
  let native_wrong = run_vm(ctx, root, "native-wrong", "core/tests/native.xsh::case", "20", "native-xsh", ok, {STUB_MODE: "exit0"})?
  assert native_wrong.ran.code == 1
  assert "asterinas-test: Firecracker exited with status 0 before the guest completion marker" in native_wrong.ran.err, native_wrong.ran.err
}

test test_run_test_vm_stops_firecracker_on_term_and_int [fs, process, env, time, error] { |ctx|
  let root = vm_root(ctx)?
  let empty = fp"{root}/empty.console"
  empty.write("")
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let dir = fp"{root}/signal-{signal}"
    dir.mkdir()
    let pid_file = fp"{dir}/fc.pid"
    let command = process.command_argv(
      ctx.xsh_bin,
      [ctx.xsh_bin, f"{root}/{INFRA}/run-test-vm.xsh", "--", f"{root}/fc", f"{root}/config.json", f"{dir}/console.log", f"{dir}/firecracker.log", "", "1500"],
      cwd: root,
      env: overlay(root, {STUB_MODE: "sleep", STUB_PID: f"{pid_file}", STUB_CONSOLE: f"{empty}"})?,
      stdout: fp"{dir}/stdout",
      stderr: fp"{dir}/stderr",
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    assert wait_for_file(pid_file)?
    let child_pid = pid_file.read_text()?.trim()
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the VM runner did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
    assert fp"{dir}/console.log".exists()?
    assert fp"{dir}/firecracker.log".exists()?
  }
}

const FAKE_COMPILE_DOCKER = r"""#!/bin/sh
printf '%s\n' "$*" >> "$FAKE_DOCKER_CALLS"
case "$1" in
  image) printf 'sha256:fake\n' ;;
  run)
    out=""
    for a in "$@"; do
      case "$a" in
        type=bind,src=*,dst=/out) s=${a#type=bind,src=}; out=${s%,dst=/out} ;;
      esac
    done
    [ -z "$out" ] || printf 'witness-binary\n' > "$out/witness"
    ;;
  *) exit 2 ;;
esac"""

const WITNESS_FIRECRACKER = r"""#!/bin/sh
[ -z "${FAKE_PID_FILE:-}" ] || printf '%s\n' "$$" > "$FAKE_PID_FILE"
[ -z "${FAKE_CONSOLE:-}" ] || cat "$FAKE_CONSOLE"
[ -z "${FAKE_STALLS:-}" ] || exec sleep 30
exit ${FAKE_STATUS:-0}"""

const INJECT_STUB = r"""##! Fixture stub for inject-guest-file.
proc main() [fs, env, io, error] {
  exit 2 unless args.len() == 4
  let host = fp"{args[1]}"
  let size = match host.metadata() {
    Ok(entry) => entry.size,
    else => 0,
  }
  exit 1 unless size > 0
  let directory = env.get_or("INJECT_DIR", "")?
  let destination = fp"{directory}/{args[2]}"
  destination.parent().mkdir(parents: true)
  host.copy(to: destination, overwrite: true)?
}

main()"""

proc witness_root(ctx: TestContext, console_text: Str) [fs, process, env, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name: "witness")?
  copy_scripts(root, ["run-witness.xsh", "run-test-vm.xsh", "cancellable.xsh", "check-guest-output.xsh", "guest_protocol.xsh"])
  fp"{root}/{INFRA}/inject-guest-file.xsh".write(INJECT_STUB)
  fp"{root}/bin".mkdir()
  fp"{root}/bin/docker".write(FAKE_COMPILE_DOCKER, mode: 0o755)
  fp"{root}/asterinas/test/initramfs/src/regression/fake".mkdir()
  fp"{root}/asterinas/DOCKER_IMAGE_VERSION".write("0.0.0\n")
  fp"{root}/asterinas/test/initramfs/src/regression/fake/witness.c".write("int main(void) { return 0; }\n")
  let bundle = fp"{root}/.out/asterinas-firecracker/builds/fake"
  fp"{bundle}/laputa-root.ext2".parent().mkdir()
  fp"{bundle}/laputa-root.ext2".write("root-image")
  fp"{root}/.out/asterinas-firecracker/current".symlink(to: p"builds/fake")
  fp"{root}/.out/asterinas-firecracker/bin".mkdir()
  fp"{root}/.out/asterinas-firecracker/bin/firecracker".write(WITNESS_FIRECRACKER, mode: 0o755)
  fp"{root}/.out/host/x86_64".mkdir()
  fp"{root}/.out/host/x86_64/xsh".symlink(to: ctx.xsh_bin)
  let config = """{"machine-config":{"mem_size_mib":1024},"drives":[{"path_on_host":"__ROOT__"}]}""".replace("__ROOT__", with: f"{root}/runtime/root.ext2")
  fp"{bundle}/firecracker.json".write(config)
  fp"{root}/console.txt".write(console_text)
  root
}

proc run_witness(ctx: TestContext, root: Path, backend: Str, source: Path, result: Path, extra: Map[Str, Str]) -> Result[Ran, Error] {
  var merged: Map[Str, Str] = {
    INJECT_DIR: f"{root}/injected",
    FAKE_DOCKER_CALLS: f"{root}/docker-calls",
    FAKE_CONSOLE: f"{root}/console.txt",
  }
  for {key, value} in extra { merged[key] = value }
  run_script(ctx, root, fp"{root}/{INFRA}/run-witness.xsh", [backend, f"{source}", f"{result}"], merged)
}

proc witness_console(extra_markers: List[Str], skip: Str) -> Str {
  var lines: List[Str] = [
    "LAPUTA_ASTERINAS_WITNESS_START fake/witness.c",
    "WITNESS summary passed",
  ]
  for marker in GUEST_MARKERS {
    if marker != skip { lines += [marker] }
  }
  for marker in extra_markers { lines += [marker] }
  lines.join("\n") + "\n"
}

test test_run_witness_accepts_only_complete_passing_runs [fs, process, env, time, error] { |ctx|
  let full = witness_console(["LAPUTA_ASTERINAS_WITNESS_OK"], "")
  let root = witness_root(ctx, full)?
  let source = fp"{root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let result = fp"{root}/result-pass"
  let passed = run_witness(ctx, root, "asterinas", source, result, {})?
  assert passed.code == 0, passed.err
  assert "WITNESS summary passed" in passed.out, passed.out
  assert "run-witness: witness passed on asterinas" in passed.out, passed.out
  assert passed.err == ""
  assert fp"{result}/witness.name".read_text()? == "witness\n"
  assert fp"{root}/injected/usr/lib/asterinas/witness".read_text()? == "witness-binary\n"
  assert fp"{root}/injected/usr/lib/asterinas/witness.name".read_text()? == "witness\n"
  assert fp"{result}/command.log".exists()? and fp"{result}/command.log".metadata()?.size == 0
  assert "Guest serial log contains every required Asterinas proof marker." in fp"{result}/check.log".read_text()?

  let status_failed = run_witness(ctx, root, "asterinas", source, fp"{root}/result-status", {FAKE_STATUS: "3"})?
  assert status_failed.code == 1
  assert "run-witness: witness failed on asterinas; see" in status_failed.err, status_failed.err
  assert !fp"{root}/result-status/check.log".exists()?

  let missing_root = witness_console([], "") |> witness_root(ctx, _)?
  let missing_source = fp"{missing_root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let missing_marker = run_witness(ctx, missing_root, "asterinas", missing_source, fp"{missing_root}/result-witness", {})?
  assert missing_marker.code == 1
  assert "run-witness: witness failed on asterinas; see" in missing_marker.err, missing_marker.err
  assert !fp"{missing_root}/result-witness/check.log".exists()?

  let boot_root = witness_console(["LAPUTA_ASTERINAS_WITNESS_OK"], "LAPUTA_ASTERINAS_COLDPLUG_OK") |> witness_root(ctx, _)?
  let boot_source = fp"{boot_root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let boot_result = fp"{boot_root}/result-boot"
  let missing_boot = run_witness(ctx, boot_root, "asterinas", boot_source, boot_result, {})?
  assert missing_boot.code == 1
  assert "run-witness: witness failed on asterinas; see" in missing_boot.err
  assert "LAPUTA_ASTERINAS_COLDPLUG_OK" in fp"{boot_result}/check.log".read_text()?

  let failure_console = full + "LAPUTA_ASTERINAS_TEST_FAILED proof: expected\n"
  let failure_root = witness_root(ctx, failure_console)?
  let failure_source = fp"{failure_root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let reported_failure = run_witness(ctx, failure_root, "asterinas", failure_source, fp"{failure_root}/result-failure", {})?
  assert reported_failure.code == 1
  assert "run-witness: witness failed on asterinas; see" in reported_failure.err

  let silent_root = witness_root(ctx, "")?
  let silent_source = fp"{silent_root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let silent = run_witness(ctx, silent_root, "asterinas", silent_source, fp"{silent_root}/result-silent", {})?
  assert silent.code == 1
  assert "run-witness: witness failed on asterinas; see" in silent.err

  let stall_root = witness_root(ctx, full)?
  let stall_source = fp"{stall_root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  let stalled = run_witness(ctx, stall_root, "asterinas", stall_source, fp"{stall_root}/result-stall", {FAKE_STALLS: "1", LAPUTA_POWEROFF_POLLS: "3"})?
  assert stalled.code == 1
  let stall_log = fp"{stall_root}/result-stall/command.log".read_text()?
  assert "guest did not power off after its completion marker" in stall_log, stall_log

  let unknown_backend = run_witness(ctx, root, "unknown", source, fp"{root}/result-unknown", {})?
  assert unknown_backend.code == 2
  assert unknown_backend.err == "run-witness: unknown backend: unknown\n"
  let outside = run_witness(ctx, root, "asterinas", fp"{root}/{INFRA}/run-witness.xsh", fp"{root}/result-outside", {})?
  assert outside.code == 2
  assert f"run-witness: the witness must be a C file under {root}/asterinas/test/initramfs/src/regression\n" == outside.err
  let usage = run_script(ctx, root, fp"{root}/{INFRA}/run-witness.xsh", [], {})?
  assert usage.code == 2
  assert usage.err == "usage: run-witness.xsh asterinas|linux WITNESS_SOURCE RESULT_DIR\n"
}

test test_run_linux_stops_its_qemu_child_on_term_and_int [fs, process, env, time, error] { |ctx|
  let repo_root = fs.cwd()?
  let root = test.temp_dir(ctx, name: "run-linux-cancel")?
  let qemu = fp"{root}/qemu-cancel"
  qemu.write("#!/bin/sh\nprintf '%s\\n' \"$$\" > \"$QEMU_CANCEL_PID\"\nexec sleep 30\n", mode: 0o755)?
  for signal in ["TERM", "INT"] {
    let pid_file = fp"{root}/qemu-{signal}.pid"
    pid_file.remove()
    let command = process.command_argv(
      ctx.xsh_bin,
      [
        ctx.xsh_bin, f"{repo_root}/infra/asterinas/run-linux.xsh", "--",
        f"{root}/kernel", f"{root}/initramfs", f"{root}/root",
        f"{root}/console-{signal}", f"{root}/qemu-{signal}.log", "", "60", "1024",
      ],
      cwd: root,
      env: overlay(root, {
        QEMU_SYSTEM_X86_64: f"{qemu}",
        QEMU_CANCEL_PID: f"{pid_file}",
        XSH_MODULE_PATH: f"{repo_root}",
      })?,
      stdout: fp"{root}/stdout-{signal}",
      stderr: fp"{root}/stderr-{signal}",
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    assert wait_for_file(pid_file)?, "the fake QEMU did not start"
    let child_pid = pid_file.read_text()?.trim()
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the Linux runner did not stop"
    assert wait_gone(child_pid)?, "the Linux runner left its QEMU child running"
  }
}

test test_run_witness_stops_nested_vm_on_term_and_int [fs, process, env, time, error] { |ctx|
  let root = witness_root(ctx, "")?
  let source = fp"{root}/asterinas/test/initramfs/src/regression/fake/witness.c"
  for signal in ["TERM", "INT"] {
    let expected = if signal == "TERM" { 143 } else { 130 }
    let result = fp"{root}/result-{signal}"
    let pid_file = fp"{root}/vm-{signal}.pid"
    let command = process.command_argv(
      ctx.xsh_bin,
      [ctx.xsh_bin, f"{root}/{INFRA}/run-witness.xsh", "--", "asterinas", f"{source}", f"{result}"],
      cwd: root,
      env: overlay(root, {
        INJECT_DIR: f"{root}/injected-{signal}",
        FAKE_DOCKER_CALLS: f"{root}/docker-calls",
        FAKE_CONSOLE: f"{root}/console.txt",
        FAKE_PID_FILE: f"{pid_file}",
        FAKE_STALLS: "1",
      })?,
      stdout: fp"{root}/stdout-{signal}",
      stderr: fp"{root}/stderr-{signal}",
    )
    let runner = spawn command?
    defer runner.cancel(signal: "KILL", kill_after: 1s)
    assert wait_for_file(pid_file)?
    let child_pid = pid_file.read_text()?.trim()
    process.kill(runner.pid, signal)
    let done = process.wait_timeout([runner], timeout: 30s)?
    assert done != null, "the witness runner did not stop"
    assert done.status.shell_code()? == expected
    assert wait_gone(child_pid)?
  }
}
