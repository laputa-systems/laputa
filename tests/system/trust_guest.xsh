##! Guest proof: trust activation across reboot, replay, and power-cut.
##! Each test boots a real KVM guest from the host kernel with a staged
##! initramfs (static xsh, trust modules, seeds, fixture key, release B) and
##! a dedicated ext4 store disk. The host serves release C over fixture TLS
##! on 10.0.2.2; the guest reaches it through QEMU user-mode networking. The
##! serial console carries the verdict: every assertion below reads markers
##! the guest printed, including the exact bundle and policy digests the host
##! recomputes from fixtures. Missing KVM, kernel, modules, or image tools
##! skip the test instead of faking the proof. Set LAPUTA_VM_BACKEND=firecracker
##! to boot the same guest under the pinned Firecracker binary without a network
##! device; assertions are unchanged and QEMU remains the default.

use system.firecracker

const GUEST_KERNEL_CANDIDATES = ["/boot/vmlinuz-stable", "/boot/vmlinuz-lts"]
const GUEST_QEMU_NAME = "qemu-system-x86_64"
const GUEST_MODULES = [
  "virtio_ring",
  "virtio",
  "virtio_pci_modern_dev",
  "virtio_pci_legacy_dev",
  "virtio_pci",
  "virtio_blk",
  "failover",
  "net_failover",
  "virtio_net",
  "crc16",
  "mbcache",
  "jbd2",
  "ext4",
]
const TRUST_CUT_GUEST = """
use trust.release as trust_release
use trust.store as trust_store
use trust.update as trust_update

error CutGuestError = Failed(phase: Str, message: Str)

const GUEST_STORE_DEV = "/dev/vda"
const GUEST_STORE_MNT = "/store"
const GUEST_MARKER = "LAPUTA_TRUST_CUT"

type CutRelease = {metadata: Bytes, signature: Bytes, bundle: Bytes, policy: Bytes}

proc say(message: Str) [fs, error] {
  p"/dev/console".write(bytes.from_text(f"{GUEST_MARKER} {message}\\n"))?
}

proc fail_phase(phase: Str, message: Str) [fs, error] {
  say(f"FAIL {phase} {message}")?
  return Err(CutGuestError.Failed(phase:, message:))
}

proc wait_for_dev_vda(phase: Str) [fs, time, error] {
  var elapsed = 0
  while ! p"/dev/vda".exists()? {
    guard elapsed < 30 else {
      return fail_phase(phase, "missing /dev/vda after 30s")
    }

    time.sleep(1s)?
    elapsed += 1
  }
}

proc insmod_one(name: Str, phase: Str) [fs, process, error] {
  match linux.insmod(fp"/lib/modules/{name}.ko") {
    Ok(_) => {},
    Err(problem) => return fail_phase(phase, f"insmod {name}: {problem.message}"),
  }
}

proc load_drivers(phase: Str) [fs, process, error] {
  for name in [
    "virtio_ring",
    "virtio",
    "virtio_pci_modern_dev",
    "virtio_pci_legacy_dev",
    "virtio_pci",
    "virtio_blk",
    "failover",
    "net_failover",
    "virtio_net",
    "crc16",
    "mbcache",
    "jbd2",
    "ext4",
  ] {
    insmod_one(name, phase)?
  }
}

proc mount_store(phase: Str) [fs, process, time, error] {
  wait_for_dev_vda(phase)?
  fp"{GUEST_STORE_MNT}".mkdir(parents: true)
  match linux.mount(bytes.from_text(GUEST_STORE_DEV), fp"{GUEST_STORE_MNT}", fstype: "ext4") {
    Ok(_) => {},
    Err(problem) => return fail_phase(phase, f"mount store: {problem.message}"),
  }
}

proc cmdline_value(key: Str) [fs, error] -> Result[Str, Error] {
  for field in p"/proc/cmdline".read_text()?.split(" ") {
    guard field.starts_with(f"{key}=") else {
      continue
    }

    return field.byte_slice(key.byte_len() + 1, field.byte_len()).trim()
  }

  Err(CutGuestError.Failed(phase: "cmdline", message: f"missing {key} on the kernel command line"))
}

proc release_c() [fs, error] -> Result[CutRelease, Error] {
  {
    metadata: p"/releases/release-c/metadata".read_bytes()?,
    signature: p"/releases/release-c/metadata.sig".read_bytes()?,
    bundle: p"/releases/release-c/ca-certificates.crt".read_bytes()?,
    policy: p"/releases/release-c/trust-policy".read_bytes()?,
  }
}

proc cut_here(phase: Str) [fs, time, error] {
  say(f"CUT {phase}")?
  while true {
    time.sleep(1s)?
  }
}

proc exit_guest() [fs, process, error] {
  let requested = match cmdline_value("trust_exit") {
    Ok(value) => value,
    Err(_) => "poweroff",
  }
  if requested == "reboot" {
    linux.reboot()?
  } else {
    linux.poweroff()?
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
  exit_guest()?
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
  fail_phase(phase, "cut phase did not stop the guest")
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
  exit_guest()?
}

proc main() [fs, process, time, error, io] {
  p"/proc".mkdir(parents: true)
  p"/sys".mkdir(parents: true)
  linux.mount(bytes.from_text("devtmpfs"), p"/dev", fstype: "devtmpfs")?
  linux.mount(bytes.from_text("proc"), p"/proc", fstype: "proc")?
  linux.mount(bytes.from_text("sysfs"), p"/sys", fstype: "sysfs")?
  load_drivers("boot")?
  mount_store("boot")?
  fp"/store/trust".mkdir(parents: true)?
  let mode = cmdline_value("trust_mode")?
  let paths = trust_store.trust_store_paths(p"/")
  let key = p"/etc/laputa/trust-update-key".read_bytes()?
  say(f"BOOT mode={mode}")?
  if mode == "prepare" {
    prepare(paths)?
    return
  }
  if mode == "recover" {
    recover(paths)?
    return
  }
  cut_at(paths, key, mode)?
}

main()?
"""

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc guest_tool_or_skip(name: Str) [fs, process, error] -> Result[Path, Error] {
  if let Ok(found) = process.which(name) {
    found
  } else {
    test.skip(f"guest proof needs {name}")
    p"/nonexistent"
  }
}

proc guest_file_or_skip(path_value: Path, label: Str) {
  guard path_value.exists() else {
    test.skip(f"guest proof needs {label} at {path_value}")
    return
  }
}

proc guest_kernel() -> Result[Path, Error] {
  for candidate in GUEST_KERNEL_CANDIDATES {
    return fp"{candidate}" when fp"{candidate}".exists()
  }

  test.skip("guest proof needs a host kernel at /boot/vmlinuz-stable or /boot/vmlinuz-lts")
  p"/nonexistent"
}

proc guest_modules_dir() -> Result[Path, Error] {
  var found = p"/nonexistent"
  for entry in fs.children(p"/lib/modules")? {
    if entry.kind == "dir" {
      found = entry.path
    }
  }

  guard found != p"/nonexistent" else {
    test.skip("guest proof needs host kernel modules under /lib/modules")
    return p"/nonexistent"
  }

  for name in GUEST_MODULES {
    guest_file_or_skip(fp"{found}/kernel/{guest_module_path(name)}.ko.gz", f"module {name}")
  }

  found
}

pure guest_module_path(name: Str) -> Str {
  return "drivers/virtio/virtio" when name == "virtio"
  return "drivers/virtio/virtio_ring" when name == "virtio_ring"
  return "drivers/virtio/virtio_pci_modern_dev" when name == "virtio_pci_modern_dev"
  return "drivers/virtio/virtio_pci_legacy_dev" when name == "virtio_pci_legacy_dev"
  return "drivers/virtio/virtio_pci" when name == "virtio_pci"
  return "drivers/block/virtio_blk" when name == "virtio_blk"
  return "net/core/failover" when name == "failover"
  return "drivers/net/net_failover" when name == "net_failover"
  return "drivers/net/virtio_net" when name == "virtio_net"
  return "lib/crc/crc16" when name == "crc16"
  return "fs/mbcache" when name == "mbcache"
  return "fs/jbd2/jbd2" when name == "jbd2"
  "fs/ext4/ext4"
}

proc guest_xsh() [fs, process, env, error] -> Result[Path, Error] {
  let configured = (e"XSH_HOST" ?? "").trim()
  return fp"{configured}" when configured != ""

  if let Ok(found) = process.which("xsh") {
    found
  } else {
    test.skip("guest proof needs the host xsh binary")
    p"/nonexistent"
  }
}

proc stage_initramfs(
  ctx: TestContext,
  name: Str,
  xsh: Path,
  modules_dir: Path,
  main_script = "",
) [fs, process, env, error] -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name:)?
  let key_bytes = fixture("keys/signing-key.public.base64").read_text()?.trim().base64_decode()?
  guard key_bytes.len() == 32 else {
    test.skip("guest proof needs the fixture verification key")
    return root
  }

  for dir in ["bin", "guest", "lib/trust", "lib/guest", "lib/pm", "lib/modules", "etc/laputa", "etc/ssl/certs", "var/lib/laputa", "usr/share/laputa/trust/seed", "releases/release-b", "store", "proc", "sys", "dev", "tmp"] {
    fp"{root}/{dir}".mkdir()
  }

  xsh.copy(to: fp"{root}/bin/xsh", overwrite: true)
  fp"{root}/bin/xsh".chmod(0o755)
  p"guest/bootstrap.xsh".copy(to: fp"{root}/lib/guest/bootstrap.xsh", overwrite: true)
  p"guest/trust-guest-init.xsh".copy(to: fp"{root}/init", overwrite: true)
  fp"{root}/init".chmod(0o755)
  if main_script == "" {
    p"guest/trust-guest.xsh".copy(to: fp"{root}/guest/main.xsh", overwrite: true)
  } else {
    fp"{root}/guest/main.xsh".write(bytes.from_text(main_script))
  }
  fp"{root}/guest/main.xsh".chmod(0o755)
  for entry in fs.children(p"trust")? {
    if entry.name.ends_with(".xsh") {
      entry.path.copy(to: fp"{root}/lib/trust/{entry.name}", overwrite: true)
    }
  }

  for entry in fs.children(p"pm")? {
    if entry.name.ends_with(".xsh") {
      entry.path.copy(to: fp"{root}/lib/pm/{entry.name}", overwrite: true)
    }
  }

  fp"packages/ca-certificates/files/cacert.pem".copy(to: fp"{root}/usr/share/laputa/trust/seed/ca-certificates.crt", overwrite: true)
  fp"packages/ca-certificates/files/trust-policy".copy(to: fp"{root}/usr/share/laputa/trust/seed/trust-policy", overwrite: true)

  fp"{root}/etc/laputa/trust-update-key".write(key_bytes, mode: 0o444)
  fp"{root}/etc/ssl/certs/ca-certificates.crt".symlink(to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt")
  fp"{root}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  fp"{root}/etc/ssl/cert.pem".symlink(to: p"certs/ca-certificates.crt")
  fp"{root}/var/lib/laputa/trust".symlink(to: p"/store/trust")
  for file in ["metadata", "metadata.sig", "ca-certificates.crt", "trust-policy"] {
    fp"{fixture("release-b")}/{file}".copy(to: fp"{root}/releases/release-b/{file}", overwrite: true)
  }
  fp"{root}/releases/release-c".mkdir()
  for file in ["metadata", "metadata.sig", "ca-certificates.crt", "trust-policy"] {
    fp"{fixture("release-c")}/{file}".copy(to: fp"{root}/releases/release-c/{file}", overwrite: true)
  }

  for kmod in GUEST_MODULES {
    let command = process.command_argv(
      "gzip",
      ["gzip", "-dc", fp"{modules_dir}/kernel/{guest_module_path(kmod)}.ko.gz"],
      root,
      {PATH: "/usr/bin:/bin"},
      stdout: fp"{root}/lib/modules/{kmod}.ko",
    )
    let status = process.run(command)?
    guard status.ok else {
      test.skip(f"guest proof cannot decompress module {kmod}")
      return root
    }
  }

  root
}

proc build_initramfs(root: Path, output: Path) {
  var entries = ["."]
  for entry in fs.walk(root, hidden: true)? {
    let rel = entry.path.strip_prefix(root)?
    guard rel.display() != "" else {
      continue
    }

    entries += [f"./{rel.display()}"]
  }

  let list_file = fp"{root}.list"
  list_file.write(bytes.from_text(entries.join("\n") + "\n"))
  let command = process.command_argv(
    "cpio",
    ["cpio", "--format=newc", "--owner=0:0", "-o"],
    root,
    {PATH: "/usr/bin:/bin"},
    stdin: list_file,
    stdout: output,
  )
  let status = process.run(command)?
  assert status.ok, "cpio could not pack the guest initramfs"
}

proc build_store_disk(path_value: Path, size_mb: Int) [fs, process, error] {
  let command = process.command_argv(
    "mke2fs",
    ["mke2fs", "-F", "-q", "-t", "ext4", "-L", "LAPUTA_TRUST_STORE", path_value, f"{size_mb}M"],
    p"/",
    {PATH: "/usr/bin:/bin:/sbin"},
  )
  let status = process.run(command)?
  assert status.ok, "mke2fs could not format the guest store disk"
}

proc wait_for_marker(log: Path, marker: Str, attempts: Int) -> Result[Str, Error] {
  var tries = 0
  while tries < attempts {
    if log.exists() {
      let text = log.read_text()?
      return text when marker in text

      if "LAPUTA_TRUST_GUEST FAIL" in text or "LAPUTA_TRUST_CUT FAIL" in text {
        assert false, f"guest reported failure before {marker}: {text}"
      }
    }

    time.sleep(2s)
    tries += 1
  }

  let tail = if log.exists() { log.read_text()? } else { "<no serial log>" }
  assert false, f"guest never printed {marker}; serial tail: {tail}"
  
}

proc guest_alive(pid: Int) -> Result[Bool, Error] {
  for entry in process.list()? |> where .pid == pid {
    return entry.status != "Z"
  }

  false
}

proc wait_for_exit(pid: Int, attempts: Int) {
  var tries = 0
  while tries < attempts {
    guard guest_alive(pid) else {
      return
    }

    time.sleep(2s)
    tries += 1
  }

  assert false, "guest did not power off"
}

proc stop_guest(pid: Int) [process, error] {
  match process.kill(pid, signal: "KILL") {
    Ok(_) | Err(_) => {},
  }
}

type GuestTlsServer = {port: Int, pid: Int, handle: ProcessHandle}

proc wait_for_port(port_file: Path, attempts: Int) -> Result[Int, Error] {
  var tries = 0
  while tries < attempts {
    if port_file.exists() {
      let text = port_file.read_text()?.trim()
      return text.parse_int_decimal() when text != ""
    }

    time.sleep(100ms)
    tries += 1
  }

  test.skip("fixture TLS server did not publish its port")
  0
}

proc serve_release_c(
  ctx: TestContext,
  name: Str,
  drip: Str,
  delay_ms: Str,
) [fs, process, env, time, error] -> Result[GuestTlsServer, Error] {
  let dir = test.temp_dir(ctx, name:)?
  let port_file = fp"{dir}/port"
  let port_text = port_file.display()
  let chain = fixture("tls/server-guest.crt").display()
  let key = fixture("tls/server-guest.key").display()
  let docroot = fixture("release-c").display()
  let script = fp"tests/pm/fixtures/trust-update/tls_server.py"
  let python = process.which("python3")?.display()
  if drip != "" {
    let child = spawn run $python $script $chain $key $port_text $docroot --drip $drip --delay-ms $delay_ms ?
    return {port: wait_for_port(port_file, 100)?, pid: child.pid, handle: child}
  }

  let child = spawn run $python $script $chain $key $port_text $docroot ?
  {port: wait_for_port(port_file, 100)?, pid: child.pid, handle: child}
}

proc stop_server(server: GuestTlsServer) [process, error] {
  match process.kill(server.pid, signal: "KILL") {
    Ok(_) | Err(_) => {},
  }

  match process.wait_any([server.handle]) {
    Ok(_) | Err(_) => {},
  }
}

type GuestBoot = {pid: Int, log: Path}

error GuestBackendError = InvalidBackend(value: Str)

proc guest_backend() [env, error] -> Result[Str, Error] {
  let backend = (e"LAPUTA_VM_BACKEND" ?? "qemu").trim()
  guard backend == "qemu" or backend == "firecracker" else {
    return Err(GuestBackendError.InvalidBackend(value: backend))
  }
  Ok(backend)
}

proc launch_guest(
  ctx: TestContext,
  name: Str,
  kernel: Path,
  initramfs: Path,
  store: Path,
  url: Str,
  mode: Str,
) -> Result[GuestBoot, Error] {
  let dir = test.temp_dir(ctx, name:)?
  let log = fp"{dir}/serial.log"
  if guest_backend()? == "firecracker" {
    let boot = firecracker.firecracker_launch({
      kernel: kernel,
      initramfs: initramfs,
      disk: store,
      boot_args: f"console=ttyS0 earlyprintk=serial devtmpfs.mount=1 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 trust_url={url} trust_mode={mode} trust_exit=reboot reboot=k panic=1 i8042.noaux i8042.nomux i8042.dumbkbd swiotlb=noforce pci",
      run_dir: dir,
      vcpu_count: 2,
      memory_mib: 1024,
    })?
    return {pid: boot.pid, log: boot.serial_log}
  }

  let qemu = guest_tool_or_skip(GUEST_QEMU_NAME)?
  let argv = [
    qemu.display(),
    "-M", "q35,accel=kvm",
    "-cpu", "host",
    "-smp", "2",
    "-m", "1024M",
    "-kernel", kernel.display(),
    "-initrd", initramfs.display(),
    "-append", f"console=ttyS0 earlyprintk=serial devtmpfs.mount=1 init=/init XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 trust_url={url} trust_mode={mode}",
    "-drive", f"if=none,id=store,format=raw,file={store}",
    "-device", "virtio-blk-pci,drive=store",
    "-netdev", "user,id=net0",
    "-device", "virtio-net-pci,netdev=net0",
    "-display", "none",
    "-serial", f"file:{log}",
  ]
  let spawned = process.spawn(process.command_argv(qemu, argv, dir))?
  {pid: spawned.pid, log}
}

type GuestDigests = {b_bundle: Str, b_policy: Str, c_bundle: Str, c_policy: Str}

proc expected_digests() -> Result[GuestDigests, Error] {
  {
    b_bundle: fixture("release-b/ca-certificates.crt").read_bytes()?.sha256().hex(),
    b_policy: fixture("release-b/trust-policy").read_bytes()?.sha256().hex(),
    c_bundle: fixture("release-c/ca-certificates.crt").read_bytes()?.sha256().hex(),
    c_policy: fixture("release-c/trust-policy").read_bytes()?.sha256().hex(),
  }
}

proc assert_clean_markers(text: Str, digests: GuestDigests, phase0: Bool) {
  assert "LAPUTA_TRUST_GUEST FAIL" not in text
  if phase0 {
    assert f"PHASE0_OK generation=2 bundle={digests.b_bundle} policy={digests.b_policy}" in text
  }
}

proc release_issued(name: Str) -> Result[Int, Error] {
  let metadata = fixture(f"{name}/metadata").read_text()?
  metadata.split("\n")[2].split(" ")[1].parse_int_decimal()
}

proc marker_boot(
  ctx: TestContext,
  name: Str,
  kernel: Path,
  initramfs: Path,
  store: Path,
  mode: Str,
  marker: Str,
) -> Result[GuestBoot, Error] {
  let boot = launch_guest(ctx, name, kernel, initramfs, store, "https://unused.invalid/", mode)?
  let _ = wait_for_marker(boot.log, marker, 50)?
  boot
}

test trust_guest_power_cut_at_every_journal_fsync_recovers_forward [fs, process, env, net, io, time, error] { |ctx|
  guest_file_or_skip(p"/dev/kvm", "KVM")
  let kernel = guest_kernel()?
  let modules_dir = guest_modules_dir()?
  let xsh = guest_xsh()?
  let _ = guest_tool_or_skip("cpio")?
  let _ = guest_tool_or_skip("mke2fs")?
  let _ = guest_tool_or_skip("gzip")?
  let digests = expected_digests()?
  let issued = release_issued("release-c")?
  let work = test.temp_dir(ctx, name: "trust-cut-work")?
  let staging = stage_initramfs(ctx, "trust-cut-root", xsh, modules_dir, main_script: TRUST_CUT_GUEST)?
  let initramfs = fp"{work}/initramfs.cpio"
  build_initramfs(staging, initramfs)
  let base = fp"{work}/base.ext4"
  build_store_disk(base, 64)

  let prepared = marker_boot(ctx, "trust-cut-prepare", kernel, initramfs, base, "prepare", "PREPARE_OK generation=2")?
  wait_for_exit(prepared.pid, 50)
  stop_guest(prepared.pid)
  assert "LAPUTA_TRUST_CUT FAIL" not in prepared.log.read_text()?

  for phase in ["staged", "committed", "activated", "persisted"] {
    let store = fp"{work}/cut-{phase}.ext4"
    base.copy(to: store, overwrite: true)

    let cut = marker_boot(ctx, f"trust-cut-{phase}", kernel, initramfs, store, phase, f"CUT {phase}")?
    assert f"CUT {phase}" in cut.log.read_text()?
    stop_guest(cut.pid)
    wait_for_exit(cut.pid, 30)
    assert "LAPUTA_TRUST_CUT FAIL" not in cut.log.read_text()?

    let recovered = marker_boot(ctx, f"trust-recover-{phase}", kernel, initramfs, store, "recover", "RECOVER_OK")?
    wait_for_exit(recovered.pid, 50)
    stop_guest(recovered.pid)
    let final = recovered.log.read_text()?
    assert f"RECOVER_OK before=" in final
    assert f"generation=3 bundle={digests.c_bundle} policy={digests.c_policy} floor={issued}" in final
    assert "LAPUTA_TRUST_CUT FAIL" not in final
  }
}

test trust_guest_reboot_replays_clean_generation [fs, process, env, net, io, time, error] { |ctx|
  guest_file_or_skip(p"/dev/kvm", "KVM")
  let kernel = guest_kernel()?
  let modules_dir = guest_modules_dir()?
  let xsh = guest_xsh()?
  let _ = guest_tool_or_skip("cpio")?
  let _ = guest_tool_or_skip("mke2fs")?
  let _ = guest_tool_or_skip("gzip")?
  let _ = guest_tool_or_skip("python3")?
  let digests = expected_digests()?
  let server = serve_release_c(ctx, "trust-guest-https", "", "")?
  defer stop_server(server)

  let url = f"https://10.0.2.2:{server.port}/"
  let work = test.temp_dir(ctx, name: "trust-guest-replay-work")?
  let staging = stage_initramfs(ctx, "trust-guest-replay-root", xsh, modules_dir)?
  let initramfs = fp"{work}/initramfs.cpio"
  build_initramfs(staging, initramfs)
  let store = fp"{work}/store.ext4"
  build_store_disk(store, 64)

  let boot = launch_guest(ctx, "trust-guest-replay", kernel, initramfs, store, url, "replay")?
  defer stop_guest(boot.pid)
  var text = wait_for_marker(boot.log, "PHASE0_OK", 50)?
  assert_clean_markers(text, digests, true)
  text = wait_for_marker(boot.log, "BOOT phase=1", 50)?
  text = wait_for_marker(boot.log, "PHASE1_OK", 50)?
  assert f"PHASE1_OK generation=3 bundle={digests.c_bundle} policy={digests.c_policy}" in text
  text = wait_for_marker(boot.log, "BOOT phase=2", 50)?
  text = wait_for_marker(boot.log, "REPLAY_OK", 50)?
  assert f"REPLAY_OK generation=3 bundle={digests.c_bundle} policy={digests.c_policy}" in text
  wait_for_exit(boot.pid, 50)
  let final = boot.log.read_text()?
  assert "LAPUTA_TRUST_GUEST FAIL" not in final
  assert "ENTRY phase=1 active=2 journal=false" in final
  assert "ENTRY phase=2 active=3 journal=false" in final
}

test trust_guest_power_cut_recovers_forward [fs, process, env, net, io, time, error] { |ctx|
  guest_file_or_skip(p"/dev/kvm", "KVM")
  let kernel = guest_kernel()?
  let modules_dir = guest_modules_dir()?
  let xsh = guest_xsh()?
  let _ = guest_tool_or_skip("cpio")?
  let _ = guest_tool_or_skip("mke2fs")?
  let _ = guest_tool_or_skip("gzip")?
  let _ = guest_tool_or_skip("python3")?
  let digests = expected_digests()?
  let server = serve_release_c(ctx, "trust-guest-cut-https", "1024", "250")?
  defer stop_server(server)

  let url = f"https://10.0.2.2:{server.port}/"
  let work = test.temp_dir(ctx, name: "trust-guest-cut-work")?
  let staging = stage_initramfs(ctx, "trust-guest-cut-root", xsh, modules_dir)?
  let initramfs = fp"{work}/initramfs.cpio"
  build_initramfs(staging, initramfs)
  let store = fp"{work}/store.ext4"
  build_store_disk(store, 64)

  let first = launch_guest(ctx, "trust-guest-cut-first", kernel, initramfs, store, url, "once")?
  var text = wait_for_marker(first.log, "PHASE0_OK", 50)?
  assert_clean_markers(text, digests, true)
  text = wait_for_marker(first.log, "FETCH_START", 50)?
  time.sleep(2s)
  stop_guest(first.pid)
  wait_for_exit(first.pid, 30)
  let cut = first.log.read_text()?
  assert "LAPUTA_TRUST_GUEST FAIL" not in cut
  assert "ENTRY phase=1 active=2 journal=false" in cut

  let second = launch_guest(ctx, "trust-guest-cut-second", kernel, initramfs, store, url, "once")?
  defer stop_guest(second.pid)
  text = wait_for_marker(second.log, "PHASE1_OK", 50)?
  assert f"PHASE1_OK generation=3 bundle={digests.c_bundle} policy={digests.c_policy}" in text
  wait_for_exit(second.pid, 50)
  let final = second.log.read_text()?
  assert "LAPUTA_TRUST_GUEST FAIL" not in final
  assert "ENTRY phase=1 active=2 journal=" in final or "ENTRY phase=1 active=3 journal=" in final, final

  assert "active=1" not in final
}

test trust_guest_rejects_stale_journal_without_mutation [fs, process, env, net, io, time, error] { |ctx|
  guest_file_or_skip(p"/dev/kvm", "KVM")
  let kernel = guest_kernel()?
  let modules_dir = guest_modules_dir()?
  let xsh = guest_xsh()?
  let _ = guest_tool_or_skip("cpio")?
  let _ = guest_tool_or_skip("mke2fs")?
  let _ = guest_tool_or_skip("gzip")?
  let digests = expected_digests()?

  let work = test.temp_dir(ctx, name: "trust-guest-stale-work")?
  let staging = stage_initramfs(ctx, "trust-guest-stale-root", xsh, modules_dir)?
  let initramfs = fp"{work}/initramfs.cpio"
  build_initramfs(staging, initramfs)
  let store = fp"{work}/store.ext4"
  build_store_disk(store, 64)

  let boot = launch_guest(ctx, "trust-guest-stale", kernel, initramfs, store, "https://10.0.2.2:1/", "stale")?
  defer stop_guest(boot.pid)
  var text = wait_for_marker(boot.log, "PHASE0_OK", 50)?
  assert_clean_markers(text, digests, true)
  text = wait_for_marker(boot.log, "BOOT phase=1", 50)?
  text = wait_for_marker(boot.log, "STALE_OK", 50)?
  assert f"STALE_OK generation=2 bundle={digests.b_bundle} policy={digests.b_policy}" in text
  wait_for_exit(boot.pid, 50)
  let final = boot.log.read_text()?
  assert "LAPUTA_TRUST_GUEST FAIL" not in final
  assert "ENTRY phase=1 active=2 journal=false" in final
}
