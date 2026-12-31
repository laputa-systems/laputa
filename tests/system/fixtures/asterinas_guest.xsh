##! Shared Asterinas consumer guest: the pinned PVH kernel and initramfs from
##! the environment or the local Asterinas bundle, and the initramfs the trust
##! and barrier tests stage from the checkout's trust modules. The guest mounts
##! its writable ext2 store disk at /var/lib/laputa/trust after boot, so the
##! root filesystem is read-only initramfs and a barrier snapshot carries no
##! disk state.

## The guest image the Asterinas consumer proofs boot through Firecracker.
export type GuestFiles = {kernel: Path, initramfs: Path}

## Sentinel the staged guest prints on its serial console.
export const GUEST_MARKER = "LAPUTA_ASTERINAS_TRUST"
## Readiness line a barrier guest prints once it takes serial commands.
export const BARRIER_READY_MARKER = "LAPUTA_ASTERINAS_TRUST BARRIER_READY"
## Line a restored witness guest prints before the host cuts its power.
export const CUT_WITNESS_MARKER = "LAPUTA_ASTERINAS_TRUST CUT witness"

## The kernel command line that makes the staged guest enter a trust mode, or
## its serial barrier when the mode is barrier.
export pure mode_boot_args(mode: Str) -> Str {
  f"console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init trust_mode={mode}"
}

## The kernel command line that makes the staged guest wait at its serial barrier.
export pure barrier_boot_args() -> Str {
  mode_boot_args("barrier")
}

## The Asterinas kernel and initramfs: LAPUTA_ASTERINAS_KERNEL and
## LAPUTA_ASTERINAS_INITRAMFS, or a LAPUTA_ASTERINAS_BUNDLE directory, or the
## checkout's Asterinas bundle, or the /files mount of the xvmm evaluation
## sandbox. Null when none is present.
export proc guest_files() [fs, env, error] -> Result[GuestFiles?, Error] {
  let kernel_set = (e"LAPUTA_ASTERINAS_KERNEL" ?? "").trim()
  let initramfs_set = (e"LAPUTA_ASTERINAS_INITRAMFS" ?? "").trim()
  let bundle = (e"LAPUTA_ASTERINAS_BUNDLE" ?? "").trim()
  var kernel = if kernel_set != "" {
    fp"{kernel_set}"
  } else if bundle != "" {
    fp"{bundle}/kernel.elf"
  } else {
    p".out/asterinas-firecracker/current/kernel.elf"
  }
  if kernel_set == "" and !kernel.exists() {
    let alternate = if bundle != "" { fp"{bundle}/asterinas.elf" } else { p".out/asterinas-firecracker/current/asterinas.elf" }
    if alternate.exists() {
      kernel = alternate
    } else if bundle == "" and p"/files/asterinas.elf".exists() {
      kernel = p"/files/asterinas.elf"
    }
  }
  var initramfs = if initramfs_set != "" {
    fp"{initramfs_set}"
  } else if bundle != "" {
    fp"{bundle}/laputa-initramfs.cpio.gz"
  } else {
    p".out/asterinas-firecracker/current/laputa-initramfs.cpio.gz"
  }
  if initramfs_set == "" and bundle == "" and !initramfs.exists() and p"/files/laputa-initramfs.cpio.gz".exists() {
    initramfs = p"/files/laputa-initramfs.cpio.gz"
  }
  guard kernel.exists() and initramfs.exists() else { return Ok(null) }
  Ok(GuestFiles(kernel: kernel, initramfs: initramfs))
}

## Which monitor the Firecracker trust proofs start.
export enum GuestBackend: Str {
  Qemu = "qemu",
  Firecracker = "firecracker",
  FirecrackerRestore = "firecracker-restore",
}

## An unknown LAPUTA_VM_BACKEND value.
export error GuestBackendError = InvalidBackend(value: Str)

## The monitor selected by LAPUTA_VM_BACKEND, qemu when unset.
export proc guest_backend() [env, error] -> Result[GuestBackend, Error] {
  let backend = (e"LAPUTA_VM_BACKEND" ?? "qemu").trim()
  match backend.require(GuestBackend) {
    Ok(found) => Ok(found),
    Err(_) => Err(GuestBackendError.InvalidBackend(value: backend)),
  }
}

## Build a gzipped cpio initramfs under a fresh temp directory named NAME.
## The initramfs carries the PID 1 trampoline as /init, the guest program as
## /guest/main.xsh, the host XSH runtime, the trust and PM modules its module
## path resolves, the signed release fixtures and empty mount points. The
## trampoline mounts the pseudo filesystems and starts the guest with
## XSH_MODULE_PATH, which the kernel does not give it; the guest mounts its
## separate ext2 store disk at /var/lib/laputa/trust, so a barrier snapshot
## never holds its directory state.
export proc build_initramfs(ctx: TestContext, name: Str) [fs, process, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name)?
  let rootfs = fp"{root}/rootfs"
  for directory in [
    "usr/bin", "usr/lib/xsh/core/trust", "usr/lib/xsh/core/pm", "etc/laputa", "etc/ssl/certs",
    "usr/share/laputa/trust/seed", "var/lib/laputa/trust", "releases/release-b", "releases/release-c",
    "guest", "dev", "proc", "sys", "run", "tmp",
  ] {
    fp"{rootfs}/{directory}".mkdir(parents: true)?
  }

  ctx.xsh_bin.copy(to: fp"{rootfs}/usr/bin/xsh", overwrite: true)?
  fp"{rootfs}/usr/bin/xsh".chmod(0o755)?
  for entry in fs.children(p"trust")? {
    if entry.name.ends_with(".xsh") {
      entry.path.copy(to: fp"{rootfs}/usr/lib/xsh/core/trust/{entry.name}", overwrite: true)?
    }
  }

  for entry in fs.children(p"pm")? {
    if entry.name.ends_with(".xsh") {
      entry.path.copy(to: fp"{rootfs}/usr/lib/xsh/core/pm/{entry.name}", overwrite: true)?
    }
  }

  let fixtures = p"tests/pm/fixtures/trust-update"
  for release in ["release-b", "release-c"] {
    for file in ["metadata", "metadata.sig", "ca-certificates.crt", "trust-policy"] {
      fp"{fixtures}/{release}/{file}".copy(to: fp"{rootfs}/releases/{release}/{file}", overwrite: true)?
    }
  }

  p"packages/ca-certificates/files/cacert.pem".copy(to: fp"{rootfs}/usr/share/laputa/trust/seed/ca-certificates.crt", overwrite: true)?
  p"packages/ca-certificates/files/trust-policy".copy(to: fp"{rootfs}/usr/share/laputa/trust/seed/trust-policy", overwrite: true)?
  let key_bytes = fp"{fixtures}/keys/signing-key.public.base64".read_text()?.trim().base64_decode()?
  fp"{rootfs}/etc/laputa/trust-update-key".write(key_bytes, mode: 0o444)?
  fp"{rootfs}/etc/ssl/certs/ca-certificates.crt".symlink(to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt")?
  fp"{rootfs}/etc/ssl/cert.pem".symlink(to: p"certs/ca-certificates.crt")?
  fp"{rootfs}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")?
  fp"{rootfs}/etc/os-release".write("NAME=\"Laputa Linux\"\nID=laputa\n")?
  fp"{rootfs}/init".write(TRAMPOLINE_SCRIPT)?
  fp"{rootfs}/init".chmod(0o755)?
  fp"{rootfs}/guest/main.xsh".write(GUEST_SCRIPT)?
  fp"{rootfs}/guest/main.xsh".chmod(0o755)?

  var relatives: List[Str] = []
  for entry in fs.walk(rootfs, hidden: true)? {
    let rel = entry.path.strip_prefix(rootfs)?.display()
    if rel != "" {
      relatives += [rel]
    }
  }

  let entries = ["."] + [f"./{rel}" for rel in relatives |> sort]
  let list_file = fp"{root}/initramfs.list"
  list_file.write_lines(entries)?
  let raw = fp"{root}/initramfs.cpio"
  let cpio = process.which("cpio") ?? p"/bin/cpio"
  let packed = process.run(process.command_argv(cpio, ["cpio", "-o", "-H", "newc"], rootfs, {PATH: "/usr/bin:/bin"}, stdin: list_file, stdout: raw))?
  guard packed.ok else { fail "cpio could not pack the Asterinas initramfs" }
  let image = fp"{root}/initramfs.cpio.gz"
  let gzip = process.which("gzip") ?? p"/bin/gzip"
  let compressed = process.run(process.command_argv(gzip, ["gzip", "-n", "-9", "-c"], rootfs, {PATH: "/usr/bin:/bin"}, stdin: raw, stdout: image))?
  guard compressed.ok else { fail "gzip could not compress the Asterinas initramfs" }
  fs.fsync(image)?
  Ok(image)
}

## Write an empty writable ext2 store disk at PATH, the size the barrier tests
## give every run their guest mounts after a restore.
export proc make_store_disk(path_value: Path) [fs, process, error] -> Result[Unit, Error] {
  let formatter = process.which("mke2fs") ?? p"/sbin/mke2fs"
  let status = process.run(process.command_argv(
    formatter,
    ["mke2fs", "-q", "-F", "-t", "ext2", "-b", "4096", "-I", "256", path_value.display(), "64M"],
    p"/",
    {PATH: "/usr/bin:/bin:/sbin"},
  ))?
  guard status.ok else { fail "mke2fs could not format the Asterinas store disk" }
  fs.fsync(path_value)?
  Ok(())
}

## Repack INITRAMFS with one extra file, so a barrier key names a different
## guest while the boot still reaches the staged guest.
export proc variant_initramfs(initramfs: Path, output: Path) [fs, process, error] -> Result[Unit, Error] {
  let dir = fp"{output}.root"
  dir.remove(missing_ok: true)
  dir.mkdir(parents: true)
  let unpacked = process.run(process.command_argv(
    "sh",
    ["sh", "-c", "gzip -dc \"$1\" | cpio -id -m", "sh", initramfs.display()],
    dir,
    {PATH: "/usr/bin:/bin:/sbin"},
  ))?
  guard unpacked.ok else { fail f"cannot unpack the Asterinas initramfs {initramfs}" }
  fp"{dir}/laputa-asterinas-variant".write("a different guest\n")?
  var relatives: List[Str] = []
  for entry in fs.walk(dir, hidden: true)? {
    let rel = entry.path.strip_prefix(dir)?.display()
    if rel != "" {
      relatives += [rel]
    }
  }

  let entries = ["."] + [f"./{rel}" for rel in relatives |> sort]
  let list_file = fp"{output}.list"
  list_file.write_lines(entries)?
  let packed = process.run(process.command_argv(
    "sh",
    ["sh", "-c", "cpio -o -H newc < \"$1\" | gzip -n > \"$2\"", "sh", list_file.display(), output.display()],
    dir,
    {PATH: "/usr/bin:/bin:/sbin"},
  ))?
  guard packed.ok else { fail f"cannot pack the Asterinas initramfs {output}" }
  fs.fsync(output)?
  Ok(())
}

## Whether process PID is still alive.
export proc guest_alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? |> where .pid == pid {
    return entry.status != "Z"
  }

  false
}

## Kill guest process PID; safe on an exited guest.
export proc stop_guest(pid: Int) [process, error] {
  match process.kill(pid, signal: "KILL") {
    Ok(_) | Err(_) => {},
  }
}

## Wait until the serial log carries MARKER, failing when the guest reports a
## failed phase first. Returns the log text at that moment.
export proc wait_marker(log: Path, marker: Str, limit_ms: Int) -> Result[Str, Error] {
  let started = time.monotonic()?
  while (time.monotonic()? - started) / 1000000 < limit_ms {
    if log.exists() {
      let text = log.read_text()?
      if "LAPUTA_ASTERINAS_TRUST FAIL" in text {
        assert false, f"guest reported failure before {marker}: {text}"
      }
      if marker in text {
        return Ok(text)
      }
    }
    time.sleep(25ms)
  }

  let tail = if log.exists() { log.read_text()? } else { "<no serial log>" }
  assert false, f"guest never printed {marker}; serial tail: {tail}"
  Ok("")
}

## Wait up to SECONDS for guest process PID to exit.
export proc wait_for_exit(pid: Int, seconds: Int) {
  var tries = 0
  while tries < seconds * 40 {
    guard guest_alive(pid)? else { return }
    time.sleep(25ms)
    tries += 1
  }

  assert false, "guest did not power off"
}

## Read COUNT random bytes from the host.
export proc host_entropy(count: Int) [net, process, error] -> Result[Bytes, Error] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  unix.read_fd(fd, count)
}

## The KEY=VALUE field of the last line in TEXT that carries MARKER.
export proc line_field(text: Str, marker: Str, key: Str) -> Str {
  for line in text.split("\n") {
    guard marker in line else { continue }

    for field in line.trim().split(" ") {
      if field.starts_with(f"{key}=") {
        return field.byte_slice(key.byte_len() + 1, field.byte_len())
      }
    }
  }

  ""
}

## The SHA-256 hex digest of PATH.
export proc file_sha256(path_value: Path) -> Result[Str, Error] {
  hash.digest_file(path_value, "sha256")?.hex()
}

const TRAMPOLINE_SCRIPT = """#!/usr/bin/xsh --
## PID 1 trampoline: the kernel starts /init without XSH_MODULE_PATH, and XSH
## resolves non-standard modules only through it. Mount the pseudo filesystems,
## then run the guest with the serial console as its stdin so barrier commands
## reach it; the guest powers the machine off itself.
proc main() [fs, process, time, error] {
  for directory in [p"/proc", p"/sys", p"/dev", p"/run", p"/tmp"] {
    directory.mkdir(parents: true)?
  }
  linux.mount(bytes.from_text("devtmpfs"), p"/dev", fstype: "devtmpfs")?
  linux.mount(bytes.from_text("proc"), p"/proc", fstype: "proc")?
  linux.mount(bytes.from_text("sysfs"), p"/sys", fstype: "sysfs")?
  linux.mount(bytes.from_text("run"), p"/run", fstype: "tmpfs", options: ["mode=0755", "nosuid", "nodev"])?
  let status = process.run(process.command_argv(
    "/usr/bin/xsh",
    ["xsh", "/guest/main.xsh"],
    "/",
    {XSH_MODULE_PATH: "/usr/lib/xsh/core"},
    stdin: p"/dev/console",
    stderr: p"/dev/console",
  ))?
  if !status.ok {
    let _ = p"/dev/console".write(bytes.from_text("LAPUTA_ASTERINAS_TRUST FAIL trampoline child failed\\n"))
  }
  linux.poweroff()?
}
main()?
"""

const GUEST_SCRIPT = """#!/usr/bin/xsh --
use trust.store as trust_store
use trust.release as trust_release
use trust.update as trust_update

error AsterinasTrustError = Failed(phase: Str, message: Str)

const MARKER = "LAPUTA_ASTERINAS_TRUST"
const STORE = "/var/lib/laputa/trust"

proc say(message: Str) [fs, error] {
  p"/dev/console".write(bytes.from_text(f"{MARKER} {message}\\n"))?
}

proc fail_phase(phase: Str, message: Str) [fs, error] {
  say(f"FAIL {phase} {message}")?
  return Err(AsterinasTrustError.Failed(phase: phase, message: message))
}

proc cmdline_value(key: Str) [fs, error] -> Result[Str?, Error] {
  for field in p"/proc/cmdline".read_text()?.split(" ") {
    if field.starts_with(f"{key}=") {
      return Ok(field.replace(f"{key}=", with: "").trim())
    }
  }

  Ok(null)
}

proc exit_guest() [time, error, process] {
  linux.poweroff()?
  while true {
    time.sleep(3600s)?
  }
}

proc urandom_bytes(count: Int) [net, process, error] -> Result[Bytes, Error] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  unix.read_fd(fd, count)
}

proc store_mount() [fs, process, time, error] {
  var waited = 0
  while ! p"/dev/vda".exists()? {
    guard waited < 30000 else {
      return fail_phase("mount", "missing /dev/vda after 30s")
    }
    time.sleep(10ms)?
    waited += 10
  }
  match linux.mount(bytes.from_text("/dev/vda"), fp"{STORE}", fstype: "ext2") {
    Ok(_) => {},
    Err(problem) => return fail_phase("mount", f"mount store: {problem.message}"),
  }
}

proc release_c() [fs, error] -> Result[trust_update.TrustReleaseBytes, Error] {
  {
    metadata: p"/releases/release-c/metadata".read_bytes()?,
    signature: p"/releases/release-c/metadata.sig".read_bytes()?,
    bundle: p"/releases/release-c/ca-certificates.crt".read_bytes()?,
    policy: p"/releases/release-c/trust-policy".read_bytes()?,
  }
}

proc cut_here(phase: Str) [fs, time, error] {
  fs.sync()?
  say(f"CUT {phase}")?
  while true {
    time.sleep(1s)?
  }
}

proc prepare(paths: trust_store.TrustStorePaths) [fs, process, time, error] {
  let before = trust_update.trust_status(p"/")?
  guard before.initialized.require(Bool)? == false else {
    return fail_phase("prepare", "expected an uninitialized store")
  }
  let applied = trust_update.trust_update_from_dir(p"/", p"/releases/release-b")?
  guard applied.generation.require(Str)? == "2" else {
    return fail_phase("prepare", "offline release B did not reach generation 2")
  }
  guard trust_store.trust_store_read_active(paths)? == "2" else {
    return fail_phase("prepare", "generation 2 is not active after preparation")
  }
  say("PREPARE_OK generation=2")?
}

proc cut_at(paths: trust_store.TrustStorePaths, key: Bytes, phase: Str) [fs, process, time, error] {
  guard trust_store.trust_store_read_active(paths)? == "2" else {
    return fail_phase(phase, "expected active generation 2 before the cut")
  }
  guard trust_store.trust_store_read_accepted(paths)? == "2" else {
    return fail_phase(phase, "expected accepted generation 2 before the cut")
  }
  let release = release_c()?
  let installed = trust_store.canonical_policy_path(p"/").read_bytes()?
  let verified = trust_release.release_verify({
    metadata: release.metadata,
    signature: release.signature,
    provisioned_public_key: key,
    root_bundle: release.bundle,
    next_policy: release.policy,
    installed_policy_snapshot: installed,
    now_epoch_seconds: time.now() / 1000,
  })?
  let staged = trust_store.trust_store_stage_candidate(
    paths,
    "3",
    verified.root_bundle,
    verified.trust_policy,
    release.metadata,
    release.signature,
    time.now() / 1000,
  )?
  trust_store.trust_store_write_journal(paths, "staged", "3", staged.path, staged.token)?
  if phase == "staged" {
    cut_here(phase)?
  }
  trust_store.trust_store_commit_generation(paths, staged.path, "3")?
  trust_store.trust_store_write_journal(paths, "committed", "3", staged.path, staged.token)?
  if phase == "committed" {
    cut_here(phase)?
  }
  trust_store.trust_store_flip_active(paths, "3")?
  trust_store.trust_store_write_journal(paths, "activated", "3", "", staged.token)?
  if phase == "activated" {
    cut_here(phase)?
  }
  trust_store.trust_store_persist_accepted(paths, "3")?
  trust_store.trust_store_persist_signed_floor(paths, verified.issued_at)?
  trust_store.trust_store_write_journal(paths, "persisted", "3", "", staged.token)?
  if phase == "persisted" {
    cut_here(phase)?
  }
  fail_phase(phase, "cut phase did not stop the guest")?
}

proc recover(paths: trust_store.TrustStorePaths) [fs, process, time, error] {
  let before = match trust_store.trust_store_read_active(paths) {
    Ok(found) => found,
    Err(_) => "none",
  }
  let applied = trust_update.trust_update_from_dir(p"/", p"/releases/release-c")?
  guard applied.generation.require(Str)? == "3" else {
    return fail_phase("recover", "recovery did not reach generation 3")
  }
  let status = trust_update.trust_status(p"/")?
  guard status.generation.require(Str)? == "3" and status.accepted.require(Str)? == "3" and status.pending.require(Str)? == "none" and status.policy_generation.require(Str)? == "3" else {
    return fail_phase("recover", "status is not a clean generation 3")
  }
  let bundle = trust_store.canonical_bundle_path(p"/").read_bytes()?
  let policy = trust_store.canonical_policy_path(p"/").read_bytes()?
  let floor = trust_store.trust_store_read_signed_floor(paths)?
  let issued = trust_release.release_parse_metadata(p"/releases/release-c/metadata".read_bytes()?)?.issued_at
  guard floor == issued else {
    return fail_phase("recover", "recovery did not persist the signed publication floor")
  }
  say(f"RECOVER_OK before={before} generation=3 bundle={bundle.sha256().hex()} policy={policy.sha256().hex()} floor={floor}")?
}

proc establish_identity(seed: Bytes) [fs, net, process, time, error] {
  let fd = unix.open_fd(p"/dev/urandom", write: true)?
  let _ = unix.write_fd(fd, seed)?
  unix.close_fd(fd)
  let fresh = urandom_bytes(16)?
  let machine_id = hash.sha256(bytes.concat([bytes.from_text("laputa-machine-id:"), seed, fresh])).hex().byte_slice(0, 32)
  let rng = hash.sha256(bytes.concat([seed, fresh])).base64()
  p"/etc/machine-id".write(bytes.from_text(f"{machine_id}\\n"))?
  let boot_id = if p"/proc/sys/kernel/random/boot_id".exists() { p"/proc/sys/kernel/random/boot_id".read_text()?.trim() } else { "none" }
  say(f"IDENT machine_id={machine_id} boot_id={boot_id} rng={rng}")?
}

proc witness(seed: Bytes) [fs, process, time, error] {
  let token = hash.sha256(seed).hex()
  fp"{STORE}/witness".mkdir(parents: true)?
  fp"{STORE}/witness/{token}".write(bytes.from_text(token))?
  fp"/run/run-token-{token}".write(bytes.from_text(token))?
  fs.sync()?
  var store_names = []
  for entry in fs.children(fp"{STORE}/witness")? {
    store_names += [entry.name]
  }
  var memory_names = []
  for entry in fs.children(p"/run")? {
    if entry.name.starts_with("run-token-") {
      memory_names += [entry.name]
    }
  }
  say(f"WITNESS store={store_names.join(",")} memory={memory_names.join(",")}")?
  cut_here("witness")?
}

proc run_mode(mode: Str, seed: Bytes) [fs, process, time, net, error] {
  store_mount()?
  let key = p"/etc/laputa/trust-update-key".read_bytes()?
  let paths = trust_store.trust_store_paths(p"/")
  if mode == "prepare" {
    prepare(paths)?
    exit_guest()?
    return
  }
  if mode == "recover" {
    recover(paths)?
    exit_guest()?
    return
  }
  if mode == "witness" {
    witness(seed)?
    return
  }
  cut_at(paths, key, mode)?
}

proc stdin_command() [io, error] -> Result[Str, Error] {
  loop {
    let line = io.stdin_line()?.trim()
    if line != "" {
      return Ok(line)
    }
  }
}

proc barrier() [fs, process, time, net, io, error] {
  say("BARRIER_READY")?
  loop {
    let fields = stdin_command()?.split(" ")
    if fields[0] == "PING" and fields.len() == 2 {
      let boot_id = if p"/proc/sys/kernel/random/boot_id".exists() { p"/proc/sys/kernel/random/boot_id".read_text()?.trim() } else { "none" }
      say(f"PONG {fields[1]} boot_id={boot_id} rng={urandom_bytes(16)?.base64()}")?
    } else if fields[0] == "RUN" and fields.len() == 3 {
      let seed = fields[2].base64_decode()?
      establish_identity(seed)?
      run_mode(fields[1], seed)?
    } else {
      fail_phase("barrier", f"unknown command {fields[0]}")?
    }
  }
}

proc main() [fs, process, time, net, io, error] {
  let mode = cmdline_value("trust_mode")? ?? "barrier"
  if mode == "barrier" {
    barrier()?
    return
  }
  run_mode(mode, b"")?
}

main()?
"""
