##! Firecracker parent-death and isolation witness.
##! Boots a tiny guest through system/firecracker.xsh, kills the harness that
##! launched it, and proves no Firecracker process from that run survives.

const KERNEL_CANDIDATES = ["/boot/vmlinuz-stable", "/boot/vmlinuz-lts"]
const FIRECRACKER_BINARY = ".out/asterinas-firecracker/bin/firecracker"

proc need_path(path_value: Path, label: Str) {
  guard path_value.exists() else {
    test.skip(f"Firecracker witness needs {label} at {path_value}")
    return
  }
}

proc kernel_path() -> Result[Path, Error] {
  for candidate in KERNEL_CANDIDATES {
    return fp"{candidate}" when fp"{candidate}".exists()
  }

  test.skip("Firecracker witness needs a host kernel at /boot/vmlinuz-stable or /boot/vmlinuz-lts")
  p"/nonexistent"
}

proc build_mini_initramfs(root: Path, output: Path) {
  for dir in ["bin", "lib", "dev", "proc", "sys"] {
    fp"{root}/{dir}".mkdir()
  }
  p"/bin/busybox".copy(to: fp"{root}/bin/busybox", overwrite: true)
  fp"{root}/bin/busybox".chmod(0o755)
  p"/lib/ld-musl-x86_64.so.1".copy(to: fp"{root}/lib/ld-musl-x86_64.so.1", overwrite: true)
  fp"{root}/lib/ld-musl-x86_64.so.1".chmod(0o755)
  fp"{root}/init".write(bytes.from_text("#!/bin/busybox sh\n/bin/busybox mount -t proc proc /proc 2>/dev/null\necho MINI_GUEST_BOOTED\nwhile true; do /bin/busybox sleep 60; done\n"), mode: 0o755)
  let list_file = fp"{root}.list"
  list_file.write(bytes.from_text(".\n./init\n./bin\n./bin/busybox\n./lib\n./lib/ld-musl-x86_64.so.1\n./dev\n./proc\n./sys\n"))
  let status = process.run(process.command_argv(
    "cpio",
    ["cpio", "--format=newc", "--owner=0:0", "-o"],
    root,
    {PATH: "/usr/bin:/bin"},
    stdin: list_file,
    stdout: output,
  ))?
  assert status.ok, "cpio could not pack the Firecracker witness initramfs"
}

test firecracker_guest_dies_when_harness_is_killed [fs, process, env, time, error] { |ctx|
  let fixture = p"/dev/kvm"
  need_path(fixture, "KVM")
  guard fixture.exists() else {
    return
  }
  let kernel = kernel_path()?
  for required in [p"/bin/busybox", p"/lib/ld-musl-x86_64.so.1", fp"{FIRECRACKER_BINARY}"] {
    need_path(required, required.display())
    guard required.exists() else {
      return
    }
  }

  let root = test.temp_dir(ctx, name: "firecracker-parent-death-root")?
  let initramfs = fp"{root}/initramfs.cpio"
  build_mini_initramfs(root, initramfs)
  let disk = fp"{root}/disk.raw"
  disk.write(bytes.zero(1024)?)
  let harness_dir = test.temp_dir(ctx, name: "firecracker-parent-death-harness")?
  let run_dir = fp"{harness_dir}/run"
  let pid_file = fp"{harness_dir}/firecracker.pid"
  let harness_log = fp"{harness_dir}/harness.log"
  let harness_err = fp"{harness_dir}/harness.err"
  let script = p"tests/system/fixtures/firecracker-parent-death-harness.xsh".resolve()?
  let argv = [
    ctx.xsh_bin.display(),
    script.display(),
    kernel.display(),
    initramfs.display(),
    disk.display(),
    run_dir.display(),
    pid_file.display(),
  ]
  let harness = process.spawn(process.command_argv(
    ctx.xsh_bin,
    argv,
    harness_dir,
    stdout: harness_log,
    stderr: harness_err,
  ))?

  var fc_pid = 0
  var waited = 0
  while waited < 10000 {
    if pid_file.exists() {
      fc_pid = pid_file.read_text()?.trim() as Int
      break
    }
    time.sleep(20ms)
    waited += 20
  }
  assert fc_pid > 0, f"harness did not boot Firecracker: {harness_err.read_text()?}"
  var serial = ""
  while waited < 15000 {
    if fp"{run_dir}/serial.log".exists() {
      serial = fp"{run_dir}/serial.log".read_text()?
      guard "Linux version" not in serial else {
        break
      }
    }
    time.sleep(10ms)
    waited += 10
  }
  assert "Linux version" in serial, f"Firecracker guest did not start booting: {serial}"
  var firecracker_alive = false
  for entry in process.list()? {
    if entry.pid == fc_pid and entry.status != "Z" {
      firecracker_alive = true
    }
  }
  assert firecracker_alive, f"expected Firecracker process {fc_pid} before harness kill"

  process.kill(harness.pid, "KILL")
  var gone = false
  var elapsed = 0
  while elapsed < 5000 {
    var survivor = false
    for entry in process.list()? {
      continue when entry.status == "Z"
      if entry.pid == fc_pid or (run_dir.display() in entry.argv and entry.pid != process.current_pid()?) {
        survivor = true
      }
    }
    if !survivor {
      gone = true
      break
    }
    time.sleep(20ms)
    elapsed += 20
  }
  assert gone, f"Firecracker process {fc_pid} survived the harness kill"
}
