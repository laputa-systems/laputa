##! Run the roadmap G2 steps 1-6 on one installed x86_64/KVM VM.
##!   xsh tests/integration/g2_lifecycle.xsh [--xsh PATH] [--bundle DIR]
##!     [--oxish-keygen PATH] [--artifact-store DIR] [--keep]
##!
##! Step 1 provisions a fresh state disk, installs generation A from a built
##! bundle through the host activation record, and keeps the immutable image free
##! of operator keys.
##! Step 2 connects over XSH's verified native SSH client, inspects the running
##! generation, services, lease, resolver, clock service and redacted
##! diagnostics, then exercises a supervised logger restart, a DHCP daemon
##! restart, and a QMP link loss followed by reconnection.
##! Step 3 stages an operator-authorized generation B while A keeps running,
##! reconciles a lost reply and an SSH disconnect through the existing drills,
##! and records the pending operation.
##! Step 4 boots the admitted B twice into a kernel panic; the launcher then
##! selects the retained A after the bounded attempts and the state disk
##! survives.
##! Step 5 stages a repaired C, verifies its running receipt and declared
##! service health over SSH, confirms it, and inspects the activation history
##! across the following reboot.
##! Step 6 drives the R7 restore drill's backup and restore phases against the
##! same installed state disk, replaces it with the blank disk the repository
##! restored, boots the committed generation, and proves the host key,
##! operator-readable identity files, staged home sentinel, committed generation
##! and boot history match the pre-restore values over the same pinned SSH path.
##! No UID 0 administrator exists; /etc/shadow is compared as bytes in the state
##! image on the host before and after the restore, not read as root.
##!
##! The test consumes a bundle produced by the existing builder; it does not
##! rebuild it. Staging digests pin bytes and are not an authenticity claim. The
##! PM generation_sha256 is the publisher identity the guest reports back.
use maintained_guest
use restore_drill
use system.build_store
use vmlib.vm

const critical_services = ["dhcp-eth0", "logger", "oxish"]
const operator = "probe"
const profile = "qemu-maintained"
const rescue_package_names = ["baselayout", "e2fsprogs", "musl", "xinit", "xsh"]

type Options = {xsh: Path, bundle: Path, oxish_keygen: Path, artifact_store: Path, keep: Bool}
type Session = {options: Options, work: Path, port: Int, key: Path, pin: Str}
type Output = {status: Status, stdout: Str, stderr: Str}

type HostFailure = {id: Str, digest: Str, attempts: Int}

type HostRecord = {
  current: Str,
  fallback: Str,
  pending: Str?,
  attempts: Int,
  serial: Int,
  max_attempts: Int,
  last: Str?,
  failure: HostFailure?,
  policy_revision: Int,
  policy_ids: List[Str],
}

type HostImage = {id: Str, kernel: Str, disk: Str}
type ArgvReply = {argv: List[Str]}
type Service = {name: Str, state: Str}
type Inspection = {hostname: Str, generation: Any, health: Any, services: List[Service]}
type Generation = {profile: Str, generation_sha256: Str}
type Health = {generation_id: Str, boot_serial: Int, root_digest: Str}
type Info = {host_key: Str}
type Reply = {exit_code: Int, stdout: Str, stderr: Str}
type Staged = {outcome: Str, path: Str, sha256: Str}
type ServiceStatus = {state: Str, pid: Int, ready: Bool, restarts: Int}
type LogFile = {path: Str, readable: Bool, lines: List[Str]}
type Diagnosis = {logs: List[LogFile]}
type BootMarker = {generation_id: Str, boot_serial: Int, failed_generation: Str}
type LeaseState = {state: Str}

type Lease = {
  state: Str,
  address: Str?,
  prefix: Int?,
  server: Str?,
  renew_at: Int?,
  rebind_at: Int?,
  expire_at: Int?,
  resolver: Str,
  trouble: Str,
  counters: Map[Int],
  wall_ms: Int,
}

type Provisioned = {
  client_key: Path,
  operator_uid: Int,
  fingerprint: Str,
  state_image: Path,
  hostname: Str,
  shadow_body: Bytes,
}

type ArtifactRecord = {package_name: Str?}
type GenerationFile = {format: Str, profile: Str, target: Str, generation_sha256: Str}

proc note(message: Str) {
  print f"[g2] {message}"
  io.flush_stdout()
}

proc repository() -> Result[Path] {
  maintained_guest.maintained_guest_root()?
}

proc random_hex(length: Int) -> Result[Str] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  unix.read_fd(fd, 32)?.sha256().hex()[0..length]
}

proc sha256_file(file: Path) -> Result[Str] {
  hash.sha256(file)?.hex()
}

proc contains_bytes(file: Path, needle: Bytes) -> Result[Bool] {
  let size = file.metadata()?.size
  let overlap = needle.len() - 1
  let chunk_size = 4194304
  var tail = b""
  var offset = 0
  while offset < size {
    let length = if size - offset < chunk_size { size - offset } else { chunk_size }
    let chunk = bytes.read_at(file, offset, length)?
    offset += chunk.len()
    let window = bytes.concat([tail, chunk])
    return true when needle in window
    tail = if overlap > 0 and window.len() > overlap { window.slice(window.len() - overlap) } else { window }
  }
  false
}

proc environment(work: Path) -> Result[Map[Str]] {
  {XSH_MODULE_PATH: f"{repository()?}", LC_ALL: "C", TMPDIR: f"{work}/tmp"}
}

proc capture(argv: List[Str], overlay: Map[Str], seconds: Int) -> Result[Output] {
  let limit = time.seconds(seconds)
  let result = cd (repository()?) { env (overlay) { run.capture --text --timeout=limit @argv }? }?
  {status: result.status, stdout: result.stdout, stderr: result.stderr}
}

proc checked(argv: List[Str], overlay: Map[Str], seconds = 120) -> Result[Output] {
  let result = capture(argv, overlay, seconds)?
  if !result.status.ok {
    fail f"command failed ({result.status.shell_code()?}): {argv.join(" ")}\n{result.stdout}\n{result.stderr}"
  }
  result
}

proc last_line(text: Str) -> Result[Str] {
  let lines = text.trim().lines() |> where .trim() != ""
  if lines.is_empty() {
    fail "expected a JSON line, got no output"
  }
  lines[-1]
}

proc host_argv(options: Options, operation: Str, extra: List[Str]) -> Result[List[Str]] {
  [f"{options.xsh}", f"{repository()?}/tests/integration/fixtures/g2-host-driver.xsh", "--", operation, @extra]
}

proc host(options: Options, work: Path, operation: Str, extra: List[Str], seconds = 120) -> Result[Str] {
  last_line(checked(host_argv(options, operation, extra)?, environment(work)?, seconds)?.stdout)?
}

proc host_record(options: Options, work: Path, operation: Str, extra: List[Str], seconds = 120) -> Result[HostRecord] {
  json.decode(host(options, work, operation, extra, seconds)?)?.require()?
}

proc host_boot_argv(options: Options, work: Path, operation: Str, extra: List[Str]) -> Result[List[Str]] {
  json.decode(host(options, work, operation, extra)?)?.require(ArgvReply)?.argv
}

proc remote_capture(session: Session, operation: Str, extra: List[Str], seconds = 30) -> Result[Output] {
  let argv = [
    f"{session.options.xsh}", f"{repository()?}/tests/integration/fixtures/g2-remote-driver.xsh", "--",
    f"{repository()?}", f"{session.port}", f"{session.key}", session.pin, operator, operation, f"{seconds * 1000}",
    @extra,
  ]
  capture(argv, environment(session.work)?, seconds + 30)?
}

proc remote(session: Session, operation: Str, extra: List[Str] = [], seconds = 30) -> Result[Str] {
  let result = remote_capture(session, operation, extra, seconds)?
  if !result.status.ok {
    fail f"remote {operation} failed ({result.status.shell_code()?}): {result.stdout}\n{result.stderr}"
  }
  last_line(result.stdout)?
}

proc remote_info(session: Session) -> Result[Info] {
  json.decode(remote(session, "info")?)?.require()?
}

proc inspect(session: Session, seconds = 30) -> Result[Inspection] {
  json.decode(remote(session, "inspect", seconds:)?)?.require()?
}

proc read_guest(session: Session, file: Str) -> Result[Reply] {
  json.decode(remote(session, "read", [file])?)?.require()?
}

proc run_guest(session: Session, command: List[Str]) -> Result[Reply] {
  json.decode(remote(session, "run", [json.encode(command)?])?)?.require()?
}

pure service_states(items: List[Service]) -> Map[Str] {
  var states = {item.name: item.state for item in items}
  states
}

proc require_critical_running(items: List[Service]) {
  let states = service_states(items)
  for name in critical_services {
    assert (states.get(name) ?? "") == "running", f"({name}, {json.encode(states)?})"
  }
}

proc free_port() -> Result[Int] {
  let fd = linux.socket(2, 1)?
  defer unix.close_fd(fd)
  linux.bind(fd, {family: "inet", address: "127.0.0.1", port: 0})
  linux.getsockname(fd)?.port
}

# Linux socket option numbers: SOL_SOCKET 1, SO_RCVTIMEO 20, SO_SNDTIMEO 21.
proc ssh_banner(port: Int, connect_ms: Int, read_ms: Int) -> Result[Bytes] {
  let fd = linux.socket(2, 1)?
  defer unix.close_fd(fd)
  linux.set_socket_timeout(fd, 21, connect_ms)
  linux.connect(fd, {family: "inet", address: "127.0.0.1", port: port})
  linux.set_socket_timeout(fd, 20, read_ms)
  let _ = linux.sendto(fd, b"SSH-2.0-laputa-probe\r\n")?
  linux.recvfrom(fd, 64)?.data
}

# A stat read leaves the child's exit status for its owner to collect.
proc alive(pid: Int) -> Result[Bool] {
  if let Ok(text) = fp"/proc/{pid}/stat".read_text() {
    let fields = text.split(") ")
    ! fields[-1].starts_with("Z")
  } else {
    false
  }
}

proc console_text(console: Path) -> Result[Bytes] {
  if console.exists() { console.read_bytes()? } else { b"" }
}

pure panicked(output: Bytes) -> Bool {
  b"Kernel panic" in output or b"not syncing" in output
}

proc wait_ssh(guest: ProcessHandle, console: Path, port: Int) {
  let deadline = time.monotonic()? + 240000000000
  while time.monotonic()? < deadline {
    guard alive(guest.pid) else {
      fail f"QEMU exited before SSH; inspect {console}"
    }
    if panicked(console_text(console)?) {
      fail f"guest panicked before SSH; inspect {console}"
    }
    if let Ok(banner) = ssh_banner(port, 2000, 2000) {
      return when banner.starts_with(b"SSH-2.0-")
    }
    time.sleep(1s)
  }
  fail f"guest SSH did not come up; inspect {console}"
}

proc health_report(session: Session) -> Result[Any] {
  let health = inspect(session, seconds: 10)?.health
  if health == null {
    fail "no health report yet"
  }
  health
}

proc wait_health(session: Session) -> Result[Any] {
  let deadline = time.monotonic()? + 180000000000
  var last = ""
  while time.monotonic()? < deadline {
    match health_report(session) {
      Ok(health) => return health
      Err(problem) => { last = problem.message }
    }
    time.sleep(2s)
  }
  fail f"timed out waiting for guest health: {last}"
}

proc wait_boot_failure(guest: ProcessHandle, console: Path) -> Result[Bytes] {
  let deadline = time.monotonic()? + 180000000000
  var observed = false
  while time.monotonic()? < deadline {
    let output = console_text(console)?
    return output when panicked(output)
    if b"Waiting for root device" in output {
      observed = true
      break
    }
    return output when !alive(guest.pid)
    time.sleep(1s)
  }
  if !observed {
    fail f"generation B stayed silent; inspect {console}"
  }
  time.sleep(5s)
  console_text(console)?
}

proc qmp_socket(work: Path) -> Path {
  fp"{work}/outputs/qmp.sock"
}

proc set_link(work: Path, up: Bool) {
  vm.qmp_run(qmp_socket(work), [.QmpExecute("set_link", json.encode({name: "nic0", up: up})?, vm.QmpMutation)], 30000)
}

proc qmp_quit(work: Path) {
  let _ = vm.qmp_run(qmp_socket(work), [.QmpExecute("quit", "{}", vm.QmpMutation)], 30000)
}

proc service_state(session: Session, name: Str) -> Result[ServiceStatus?] {
  let result = read_guest(session, f"/run/xinit/{name}.json")?
  return null when result.exit_code != 0
  json.decode(result.stdout)?.require(ServiceStatus)?
}

proc running_service(session: Session, name: Str) -> Result[ServiceStatus] {
  let status = service_state(session, name)?
  if status == null {
    fail f"{name} has no status file"
  }
  status
}

proc restarted_service(session: Session, name: Str, previous_pid: Int) -> Result[ServiceStatus] {
  let status = running_service(session, name)?
  if !(status.state == "running" and status.pid > 0 and status.pid != previous_pid) {
    fail f"{name} is {status.state} with pid {status.pid}"
  }
  status
}

proc wait_restart(session: Session, name: Str, previous_pid: Int) -> Result[ServiceStatus] {
  let deadline = time.monotonic()? + 45000000000
  var last = ""
  while time.monotonic()? < deadline {
    match restarted_service(session, name, previous_pid) {
      Ok(status) => return status
      Err(problem) => { last = problem.message }
    }
    time.sleep(500ms)
  }
  fail f"timed out waiting for {name} restarted with a new pid: {last}"
}

proc lease_reply(session: Session) -> Result[Str] {
  let result = read_guest(session, "/run/dhcpc/eth0.status")?
  assert result.exit_code == 0, json.encode(result)?
  result.stdout
}

proc lease_status(session: Session) -> Result[Lease] {
  json.decode(lease_reply(session)?)?.require()?
}

proc lease_state(session: Session) -> Result[Str] {
  json.decode(lease_reply(session)?)?.require(LeaseState)?.state
}

proc wait_bound(session: Session) {
  let deadline = time.monotonic()? + 60000000000
  var last = ""
  while time.monotonic()? < deadline {
    match lease_state(session) {
      Ok(state) => {
        return when state == "bound"
        last = state
      }
      Err(problem) => { last = problem.message }
    }
    time.sleep(500ms)
  }
  fail f"timed out waiting for lease after dhcp restart: {last}"
}

proc boot_markers(session: Session) -> Result[List[Any]] {
  let diagnosis = json.decode(remote(session, "diagnose")?)?.require(Diagnosis)?
  let logs = diagnosis.logs |> where .path == "/var/log/boot-markers.log"
  assert !logs.is_empty(), "diagnostics name no boot marker log"
  assert logs[0].readable, "boot marker log is not readable over SSH"
  [json.decode(line)? for line in logs[0].lines if line.trim() != ""]
}

# One "generation:serial:failed" word per marker.
proc history(markers: List[Any]) -> Result[Str] {
  let words: List[Str] = collect {
    for item in markers {
      let marker = item.require(BootMarker)?
      yield f"{marker.generation_id}:{marker.boot_serial}:{marker.failed_generation}"
    }
  }
  words.join(" ")
}

proc poweroff_guest(session: Session, guest: ProcessHandle, label: Str) {
  let flushed = run_guest(session, ["/usr/bin/xsh", "/usr/lib/xsh/core/sync"])?
  assert flushed.exit_code == 0, json.encode(flushed)?
  qmp_quit(session.work)
  let status = maintained_guest.maintained_guest_wait_status(guest, 120s)?
  if status == null {
    guest.cancel(signal: "KILL")
    fail f"guest {label} did not stop after QMP quit"
  }
  assert status.ok, f"guest {label} QEMU failed"
  note(f"poweroff {label}: operator flushed guest filesystems, QEMU quit 0")
}

proc patch_argv(raw: List[Str], port: Int, console: Path, socket: Path) -> List[Str] {
  var argv = raw
  for index in range(argv.len() - 1) {
    if argv[index] == "-netdev" and argv[index + 1].starts_with("user,id=net0") {
      argv[index + 1] = f"user,id=net0,hostfwd=tcp:127.0.0.1:{port}-:22"
    } else if argv[index] == "-device" and argv[index + 1] == "virtio-net-pci,netdev=net0" {
      argv[index + 1] = "virtio-net-pci,netdev=net0,id=nic0"
    } else if argv[index] == "-serial" and argv[index + 1] == "stdio" {
      argv[index + 1] = f"file:{console}"
    } else if argv[index] == "-qmp" {
      argv[index + 1] = f"unix:{socket},server,nowait"
    } else if argv[index] == "-append" {
      var tokens = argv[index + 1].split(" ") |> where { |token| token != "LAPUTA_MAINTAINED_PROOF_FLAG=1" }
      tokens += ["LAPUTA_ACTIVATION_SSH_FIXTURE=1"]
      argv[index + 1] = tokens.join(" ")
    }
  }
  argv
}

proc launch(raw: List[Str], work: Path, port: Int, console: Path, qemu_log: Path) -> Result[ProcessHandle] {
  let argv = qmp_socket(work) |> patch_argv(raw, port, console, _)
  let guest = maintained_guest.maintained_guest_launch(argv, console, qemu_log)?
  guest
}

proc artifact_names(store: Path) -> Result[List[Str]] {
  let names: List[Str] = collect {
    if store.exists() {
      for entry in fs.children(store, ordered: true)? {
        let metadata = fp"{entry.path}/artifact.json"
        if metadata.exists() {
          yield json.read(metadata)?.require(ArtifactRecord)?.package_name ?? ""
        }
      }
    }
  }
  names
}

proc find_oxish_keygen(options: Options, work: Path) -> Result[Path] {
  return options.oxish_keygen when options.oxish_keygen.exists()
  let store = options.artifact_store
  if store.exists() {
    for entry in fs.children(store, ordered: true)? {
      let metadata = fp"{entry.path}/artifact.json"
      let payload = fp"{entry.path}/payload.tar.gz"
      continue when !metadata.exists() or !payload.exists()
      continue when (json.read(metadata)?.require(ArtifactRecord)?.package_name ?? "") != "oxish-keygen"
      let tools = fp"{work}/tools"
      tools.mkdir()
      archive.extract(payload, tools, .Tar, compression: .Gzip, members: [p"usr/bin/oxish-keygen"])
      let binary = fp"{tools}/usr/bin/oxish-keygen"
      binary.chmod(0o755)
      return binary
    }
  }
  options.oxish_keygen
}

proc missing_prerequisites(options: Options) -> Result[List[Str]] {
  let root = repository()?
  var missing = []
  let files = [
    {label: "xsh", file: options.xsh},
    {label: "bundle", file: options.bundle},
    {label: "kernel", file: fp"{options.bundle}/vmlinuz"},
    {label: "disk", file: fp"{options.bundle}/disk.img"},
    {label: "generation", file: fp"{options.bundle}/generation.json"},
    {label: "state formatter", file: fp"{root}/packages/laputa-fs/files/mkfs.ext4.xsh"},
    {label: "activation recovery", file: fp"{root}/tests/integration/activation_recovery.xsh"},
    {label: "activation ssh", file: fp"{root}/tests/integration/activation_ssh.xsh"},
    {label: "restore drill", file: fp"{root}/tests/integration/restore_drill.xsh"},
  ]
  for {label, file} in files {
    if !file.exists() {
      missing += [f"{label}: {file}"]
    }
  }
  for name in ["ssh-keygen", "mkfs.ext4", "qemu-system-x86_64", "strace", "unshare", "mount"] {
    if process.which(name) is Err(_) {
      missing += [f"{name}: /nonexistent"]
    }
  }
  if !p"/dev/kvm".exists() {
    missing += ["kvm: /dev/kvm"]
  }
  let machine = system.uname()?.machine
  if machine != "x86_64" {
    missing += [f"host architecture {machine} is not x86_64"]
  }
  if !options.oxish_keygen.exists() {
    missing += [f"oxish-keygen: {options.oxish_keygen} (pass --oxish-keygen or set LAPUTA_ARTIFACT_STORE)"]
  }
  let available = artifact_names(options.artifact_store)?
  for package in ["rustic", "gnu-stubs"] {
    if package not in available {
      missing += [f"{package} artifact: {options.artifact_store}"]
    }
  }
  missing
}

proc install_strace_tools(staging: Path) {
  let tools = fp"{staging}/home/{operator}/g2-tools"
  tools.mkdir()
  for item in [
    p"/usr/bin/strace",
    p"/usr/lib/libdw.so.1",
    p"/usr/lib/libelf.so.1",
    p"/usr/lib/libz.so.1",
    p"/usr/lib/libfts.so.0",
    p"/usr/lib/libzstd.so.1",
    p"/usr/lib/liblzma.so.5",
    p"/usr/lib/libbz2.so.1",
  ] {
    let copied = fp"{tools}/{item.name()}"
    copied.write(item.read_bytes()?)
    copied.chmod(fs.stat(item, follow_symlinks: true)?.mode.bit_and(0o7777))
  }
  tools.chmod(0o755)
}

proc account_lines(file: Path, name: Str) -> Result[List[Str]] {
  file.read_lines()? |> where .starts_with(f"{name}:")
}

proc provision(options: Options, work: Path) -> Result[Provisioned] {
  let root = repository()?
  let overlay = environment(work)?
  let client_key = fp"{work}/client"
  let _ = checked(["ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-C", "g2-lifecycle", "-f", f"{client_key}"], overlay, seconds: 30)?
  let staging = fp"{work}/state-staging"
  maintained_guest.maintained_guest_seed_etc(staging)
  fp"{root}/packages/crabtables/nftables.conf".copy(to: fp"{staging}/etc/nftables.conf", overwrite: true)
  fp"{staging}/etc/network".mkdir()
  fp"{root}/packages/laputa-net/interfaces".copy(to: fp"{staging}/etc/network/interfaces", overwrite: true)
  for {directory, mode} in [{directory: "var/lib/dhcpc", mode: 0o700}, {directory: "var/lib/laputa", mode: 0o755}, {directory: "var/log", mode: 0o755}] {
    let made = fp"{staging}/{directory}"
    made.mkdir()
    made.chmod(mode)
  }
  fp"{staging}/format".write("laputa-maintained-state-1\n")
  maintained_guest.maintained_guest_seed_trust_store(staging)

  let host_key = fp"{staging}/etc/oxish/host_ed25519_key"
  host_key.parent().mkdir()
  let _ = checked([f"{options.oxish_keygen}", "-f", f"{host_key}", "-C", "laputa-host"], overlay, seconds: 60)?
  assert host_key.metadata()?.mode.bit_and(0o077) == 0, "the host key is not private"
  let fingerprint = checked([f"{options.oxish_keygen}", "-l", "-f", f"{host_key}"], overlay, seconds: 60)?.stdout.words()[1]
  assert fingerprint.starts_with("SHA256:"), fingerprint
  let public = client_key.with_ext("pub").read_text()?.trim()

  let hostname = f"laputa-g2-{random_hex(6)?}"
  let provision_driver = fp"{root}/tests/integration/fixtures/g2-provision-driver.xsh"
  let _ = checked([f"{options.xsh}", f"{provision_driver}", "--", f"{staging}", operator, hostname, public], overlay, seconds: 60)?

  let shadow = fp"{staging}/etc/shadow"
  let shadow_mode = shadow.metadata()?.mode.bit_and(0o777)
  assert shadow_mode == 0o600, f"first boot left /etc/shadow at mode {shadow_mode}"

  install_strace_tools(staging)

  let shadow_body = shadow.read_bytes()?
  let operator_shadow = account_lines(shadow, operator)?
  assert operator_shadow.len() == 1 and operator_shadow[0].split(":")[1] == "*", "operator password is not locked"
  let operator_passwd = account_lines(fp"{staging}/etc/passwd", operator)?
  assert operator_passwd.len() == 1, "operator account is not unique"
  assert operator_passwd[0].split(":")[5] == f"/home/{operator}", "operator home differs"
  let operator_uid = operator_passwd[0].split(":")[2] as Int
  let xinit_admin = account_lines(fp"{staging}/etc/group", "xinit-admin")?
  assert xinit_admin.len() == 1, "the image has no single xinit-admin group"
  assert operator in xinit_admin[0].split(":")[3].split(","), "the operator is not an xinit-admin member"
  let accounts = fp"{staging}/etc/oxish/accounts".read_lines()?
  assert f"{operator} {public}" in accounts, "the accounts file does not carry the authorized key"

  let state_image = fp"{work}/outputs/state.ext4"
  state_image.parent().mkdir()
  let _ = checked(
    [
      f"{options.xsh}", f"{root}/system/maintained_state_image.xsh", "--",
      f"{staging}", f"{state_image}", "268435456",
      f"{root}/packages/laputa-fs/files/mkfs.ext4.xsh", f"{options.xsh}",
    ],
    overlay,
    seconds: 300,
  )?
  assert state_image.metadata()?.mode.bit_and(0o077) == 0, "state image is not private"
  staging.remove()

  let disk = fp"{options.bundle}/disk.img"
  if contains_bytes(disk, bytes.from_text(public.words()[1])) {
    fail "the immutable generation disk contains the operator public key"
  }
  let body = [line for line in client_key.read_lines()? if !line.starts_with("-----")].join("")
  if contains_bytes(disk, bytes.from_text(body.byte_slice(80, length: 64))) {
    fail "the immutable generation disk contains the operator private key"
  }
  Provisioned(client_key:, operator_uid:, fingerprint:, state_image:, hostname:, shadow_body:)
}

# The restore drill looks for a cached restic beside this checkout and its parents.
proc restic_search(options: Options) -> Result[List[Path]] {
  var roots = []
  var current = repository()?
  loop {
    roots += [current]
    break when current.parent() == current
    current = current.parent()
  }
  var store_root = options.artifact_store
  var depth = 0
  while depth < 5 and store_root.parent() != store_root {
    store_root = store_root.parent()
    depth += 1
  }
  if depth == 5 {
    roots += [store_root]
  }
  let found: List[Path] = collect {
    for candidate in roots {
      let cache = fp"{candidate}/.cache/restore-tools"
      yield cache when cache.is_dir() ?? false
    }
  }
  found
}

proc restore_identity(session: Session) -> Result[List[Str]] {
  let files: List[Str] = collect {
    for file in ["/etc/passwd", "/etc/group", "/etc/hostname", "/etc/laputa/first-boot/applied", "/etc/oxish/accounts"] {
      let result = read_guest(session, file)?
      assert result.exit_code == 0, f"({file}, {json.encode(result)?})"
      yield result.stdout
    }
  }
  files
}

proc assert_shadow_preserved(image: Path, shadow_body: Bytes, label: Str) {
  assert contains_bytes(image, shadow_body)?, f"the {label} state image does not carry the provisioned /etc/shadow bytes; the no-root model compares shadow in the image, never as a root reader"
}

type Committed = {
  host: Info,
  inspection: Inspection,
  markers: List[Any],
  sentinel: Str,
  identity: List[Str],
}

proc verify_restored(session: Session, guest: ProcessHandle, console: Path, reference: Committed, digest: Str, hostname: Str) {
  wait_ssh(guest, console, session.port)
  let health = wait_health(session)?.require(Health)?
  assert health.generation_id == "c" and health.boot_serial == 3, json.encode(health)?
  assert health.root_digest == digest, json.encode(health)?
  let info = remote_info(session)?
  assert info.host_key == session.pin, info.host_key
  let inspection = inspect(session)?
  assert inspection.hostname == hostname, inspection.hostname
  assert inspection.generation == reference.inspection.generation, json.encode(inspection.generation)?
  require_critical_running(inspection.services)
  let sentinel_now = read_guest(session, f"/home/{operator}/g2-state-sentinel")?
  assert sentinel_now.stdout == reference.sentinel, json.encode(sentinel_now)?
  let shadow_mode = run_guest(session, ["/usr/bin/stat", "-c", "%a:%U", "/etc/shadow"])?
  assert shadow_mode.exit_code == 0, json.encode(shadow_mode)?
  assert shadow_mode.stdout.trim() == "600:root", json.encode(shadow_mode)?
  assert restore_identity(session)? == reference.identity, "the restored identity files changed"
  let markers = boot_markers(session)?
  let before = reference.markers
  assert markers.len() >= before.len() and markers[0..before.len()] == before, "the restored boot history lost its pre-restore entries"
  assert markers.len() == before.len() + 1, f"({json.encode(before)?}, {json.encode(markers)?})"
  assert history([markers[-1]])? == "c:3:", json.encode(markers[-1])?
}

proc step_restore(session: Session, state_dir: Path, outputs: Path, provisioned: Provisioned, digest: Str, sentinel: Str, guest: ProcessHandle) {
  let {options, work, ..} = session
  let root = repository()?
  note("step 6: R7 blank-disk restore of the committed generation")
  let reference = Committed(
    host: remote_info(session)?,
    inspection: inspect(session)?,
    markers: boot_markers(session)?,
    sentinel: read_guest(session, f"/home/{operator}/g2-state-sentinel")?.stdout,
    identity: restore_identity(session)?,
  )
  assert reference.host.host_key == session.pin, reference.host.host_key
  assert reference.inspection.hostname == provisioned.hostname, reference.inspection.hostname
  assert reference.inspection.generation.require(Generation)?.generation_sha256 == digest, json.encode(reference.inspection.generation)?
  assert reference.sentinel == sentinel, reference.sentinel
  let status_before = host_record(options, work, "status", [f"{state_dir}"])?
  assert status_before.current == "c" and status_before.fallback == "a", json.encode(status_before)?
  assert status_before.pending == null and status_before.last == "confirmed", json.encode(status_before)?
  note(f"step 6: captured {reference.markers.len()} boot markers, operator-readable identity files, host key, sentinel and generation c")
  poweroff_guest(session, guest, "c-to-restore")

  let media = fp"{work}/restore"
  media.mkdir()
  let password1 = f"test-only-restore1-{random_hex(16)?}\n"
  let password2 = f"test-only-restore2-{random_hex(16)?}\n"
  let _ = restore_drill.restore_drill_build_restore_tools(
    media,
    password1,
    password2,
    store: options.artifact_store,
    cache_dir: fp"{work}/restic-cache",
    search: restic_search(options)?,
  )?
  let skeleton_image = fp"{media}/skeleton.ext4"
  restore_drill.restore_drill_build_skeleton_state(skeleton_image, media, drill_hook: false)
  let backup_image = fp"{media}/backup.ext4"
  let blank_image = fp"{media}/blank.ext4"
  let {state_image, shadow_body, ..} = provisioned
  assert_shadow_preserved(state_image, shadow_body, "committed")
  assert !contains_bytes(skeleton_image, shadow_body)?, "the blank skeleton already carried the provisioned shadow"
  let state_before = sha256_file(state_image)?
  let blank_before = sha256_file(blank_image)?
  assert !contains_bytes(blank_image, bytes.from_text(sentinel))?, "the restore target already carried the sentinel"
  let plain_argv = host_boot_argv(options, work, "argv-plain", [f"{state_dir}", f"{outputs}"])?
  assert "LAPUTA_GENERATION_ID=" not in plain_argv.join(" "), plain_argv.join(" ")

  restore_drill.restore_drill_backup_state(
    plain_argv,
    state_image,
    state_image,
    backup_image,
    fp"{work}/restore-backup.log",
    fp"{work}/restore-backup.qemu.log",
    cwd: root,
  )
  note("step 6: the committed state's identity, home and boot history were snapshotted with the first repository key removed")

  restore_drill.restore_drill_restore_state(
    plain_argv,
    skeleton_image,
    state_image,
    backup_image,
    blank_image,
    fp"{work}/restore-restore.log",
    fp"{work}/restore-restore.qemu.log",
    cwd: root,
  )
  let blank_after = sha256_file(blank_image)?
  assert blank_after != blank_before, "the restore left the blank disk untouched"
  assert contains_bytes(blank_image, bytes.from_text(sentinel))?, "the restored disk does not carry the staged home sentinel"
  assert_shadow_preserved(blank_image, shadow_body, "restored")
  restore_drill.restore_drill_install_state(blank_image, state_image)
  assert sha256_file(state_image)? == blank_after, "the state disk was not replaced by the restored blank"
  assert sha256_file(state_image)? != state_before, "the state disk still carries the pre-restore image"
  note("step 6: the state disk was replaced by a blank disk restored through the R7 repository")

  let raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
  assert "LAPUTA_GENERATION_ID=c LAPUTA_BOOT_SERIAL=3" in raw.join(" "), raw.join(" ")
  let console = fp"{work}/console-restored.log"
  let port = free_port()?
  let restored = launch(raw, work, port, console, fp"{work}/qemu-restored.log")?
  let outcome = try {
    verify_restored({...session, port: port}, restored, console, reference, digest, provisioned.hostname)
    let status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status == status_before, json.encode(status)?
    note("step 6: the restored VM boots committed c with the same identity, host key, sentinel, generation and boot history")?
  }
  restored.cancel(signal: "KILL")
  outcome?
}

proc wait_control_log(console: Path, service: Str, uid: Int) {
  let marker = f"xinit-control accepted service={service} uid={uid} verb=restart"
  let deadline = time.monotonic()? + 20000000000
  while time.monotonic()? < deadline {
    return when bytes.from_text(marker) in console_text(console)?
    time.sleep(250ms)
  }
  fail f"timed out waiting for {marker}"
}

proc step_remote(session: Session, hostname: Str, digest: Str, console: Path, operator_uid: Int) {
  note("step 2: verified SSH inspection and lifecycle exercise")
  let info = remote_info(session)?
  assert info.host_key == session.pin, info.host_key
  let wrong = remote_capture(session, "wrong-key", [])?
  assert !wrong.status.ok or "refused" in wrong.stdout, f"({wrong.status.shell_code()?}, {wrong.stdout}, {wrong.stderr})"
  let wrong_text = wrong.stdout + wrong.stderr
  assert "wrong host key" in wrong_text or "refused" in wrong_text, wrong_text

  let inspection = inspect(session)?
  assert inspection.hostname == hostname, inspection.hostname
  let generation = inspection.generation.require(Generation)?
  assert generation.profile == profile, generation.profile
  assert generation.generation_sha256 == digest, generation.generation_sha256
  let health = inspection.health.require(Health)?
  assert health.generation_id == "a", health.generation_id
  assert health.boot_serial == 0, f"{health.boot_serial}"
  assert health.root_digest == digest, health.root_digest
  require_critical_running(inspection.services)

  let inbox_mode = run_guest(session, ["/usr/bin/stat", "-c", "%U:%G:%a", "/run/xinit/inbox"])?
  assert inbox_mode.exit_code == 0, json.encode(inbox_mode)?
  assert inbox_mode.stdout.trim() == "root:xinit-admin:770", json.encode(inbox_mode)?
  note("control inbox: root:xinit-admin mode 0770")

  let shadow_mode = run_guest(session, ["/usr/bin/stat", "-c", "%a:%U", "/etc/shadow"])?
  assert shadow_mode.exit_code == 0, json.encode(shadow_mode)?
  assert shadow_mode.stdout.trim() == "600:root", json.encode(shadow_mode)?
  note("identity: /etc/shadow is root-only at mode 0600")

  let lease = lease_status(session)?
  assert lease.state == "bound", json.encode(lease)?
  assert lease.address == "10.0.2.15" and lease.prefix == 24, json.encode(lease)?
  assert lease.server == "10.0.2.2" and lease.resolver == "published", json.encode(lease)?
  assert (lease.renew_at ?? 0) > 0 and (lease.rebind_at ?? 0) > (lease.renew_at ?? 0) and (lease.expire_at ?? 0) > (lease.rebind_at ?? 0), json.encode(lease)?
  let resolv = read_guest(session, "/etc/resolv.conf")?
  assert resolv.exit_code == 0 and "# Managed by dhcpc" in resolv.stdout, json.encode(resolv)?
  assert "nameserver 10.0.2.3" in resolv.stdout, json.encode(resolv)?

  let clock = service_state(session, "ntpd-rs")?
  if clock == null {
    fail "the maintained profile installs ntpd-rs"
  }
  assert clock.state == "running" and clock.ready, json.encode(clock)?
  assert clock.restarts == 0, json.encode(clock)?
  note(f"clock status: ntpd-rs state={clock.state} ready={clock.ready} restarts={clock.restarts}")

  let diagnosis = json.decode(remote(session, "diagnose")?)?.require(Diagnosis)?
  let marker_logs = diagnosis.logs |> where .path == "/var/log/boot-markers.log"
  assert !marker_logs.is_empty(), "diagnostics name no boot marker log"
  let marker_log = marker_logs[0]
  assert marker_log.readable, json.encode(marker_log)?
  assert !marker_log.lines.is_empty(), "boot marker log is empty"
  for line in marker_log.lines {
    assert "PRIVATE KEY" not in line, "diagnostics leaked a private key"
  }
  for item in diagnosis.logs {
    if !item.readable {
      assert item.lines.is_empty(), json.encode(item)?
    }
  }
  let readable = [f"{item.path}={item.readable}" for item in diagnosis.logs].join(", ")
  note(f"redacted diagnostics: {readable}")

  var logger = running_service(session, "logger")?
  assert logger.state == "running" and logger.ready, json.encode(logger)?
  var restarted = run_guest(session, ["/usr/bin/xinit", "restart", "logger"])?
  assert restarted.exit_code == 0, json.encode(restarted)?
  logger = wait_restart(session, "logger", logger.pid)?
  assert logger.ready, json.encode(logger)?
  wait_control_log(console, "logger", operator_uid)
  note(f"supervised restart as uid {operator_uid}: logger pid={logger.pid} restarts={logger.restarts}")

  var dhcp = running_service(session, "dhcp-eth0")?
  restarted = run_guest(session, ["/usr/bin/xinit", "restart", "dhcp-eth0"])?
  assert restarted.exit_code == 0, json.encode(restarted)?
  dhcp = wait_restart(session, "dhcp-eth0", dhcp.pid)?
  wait_bound(session)
  let after_restart = lease_status(session)?
  assert after_restart.address == "10.0.2.15", json.encode(after_restart)?
  assert after_restart.wall_ms > lease.wall_ms, json.encode(after_restart)?
  wait_control_log(console, "dhcp-eth0", operator_uid)
  note(f"supervised restart as uid {operator_uid}: dhcp-eth0 pid={dhcp.pid} lease={after_restart.state} {after_restart.address ?? ""}")

  set_link(session.work, false)
  let down = remote_capture(session, "inspect", [], seconds: 5)?
  assert !down.status.ok, "inspection succeeded while the guest link was down"
  let banner = ssh_banner(session.port, 3000, 5000) ?? b""
  assert banner.is_empty(), f"SSH banner appeared while the link was down: {banner.utf8() ?? banner.base64()}"
  set_link(session.work, true)
  let deadline = time.monotonic()? + 120000000000
  var recovered_inspection: Inspection? = null
  while time.monotonic()? < deadline {
    if let Ok(value) = inspect(session, seconds: 10) {
      recovered_inspection = value
      break
    } else {
      time.sleep(2s)
    }
  }
  if recovered_inspection == null {
    fail "SSH did not recover after the link returned"
  }
  assert recovered_inspection.generation.require(Generation)?.generation_sha256 == digest, json.encode(recovered_inspection.generation)?
  let recovered = lease_status(session)?
  assert recovered.state == "bound" and recovered.address == "10.0.2.15", json.encode(recovered)?
  assert recovered.trouble == "none", json.encode(recovered)?
  var changed = [
    key
    for {key, value} in recovered.counters
    if key not in after_restart.counters or (after_restart.counters.get(key) ?? 0) != value
  ]
  assert !changed.is_empty(), f"({json.encode(after_restart.counters)?}, {json.encode(recovered.counters)?})"
  note(f"temporary link loss: SSH dropped, reconnected, lease {recovered.state} with counters changed {json.encode(changed)?}")
}

proc run_drill(script: Str, argv: List[Str], overlay: Map[Str], seconds: Int) {
  let interpreter = p"/proc/self/exe".readlink()?
  let result = capture([f"{interpreter}", f"{repository()?}/tests/integration/{script}", "--", @argv], overlay, seconds)?
  io.write_stdout(result.stdout)
  io.flush_stdout()
  if !result.status.ok {
    fail f"{script} failed\n{result.stdout}\n{result.stderr}"
  }
}

proc scenario(options: Options, work: Path) {
  let root = repository()?
  let lease = build_store.lease_bundle(options.bundle)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let provisioned = provision(options, work)?
  let {fingerprint, client_key, hostname, ..} = provisioned
  note(f"step 1: provisioned {operator} with locked password and host key {fingerprint}")

  let generation_file = json.read(fp"{options.bundle}/generation.json")?.require(GenerationFile)?
  assert generation_file.format == "laputa-generation-1", generation_file.format
  assert generation_file.profile == profile and generation_file.target == "x86_64-linux-musl", f"{generation_file.profile} {generation_file.target}"
  let digest = generation_file.generation_sha256
  assert digest.byte_len() == 64, digest
  let kernel = fp"{options.bundle}/vmlinuz"
  let disk = fp"{options.bundle}/disk.img"
  note(f"generation identity: {digest} kernel_sha256={sha256_file(kernel)?[0..16]}... disk_sha256={sha256_file(disk)?[0..16]}...")

  let outputs = fp"{work}/outputs"
  outputs.mkdir()
  let bundle = options.bundle.resolve()?
  fp"{outputs}/current".symlink(to: bundle)
  let state_dir = fp"{outputs}/generations"
  let installed = host_record(options, work, "install", [f"{state_dir}", digest, f"{kernel}", f"{disk}"], seconds: 600)?
  assert installed.current == "a" and installed.pending == null and installed.policy_revision == 1, json.encode(installed)?
  note("step 1: installed generation a with fallback a and policy revision 1")

  let available = artifact_names(options.artifact_store)?
  let lacking = [name for name in rescue_package_names if name not in available]
  if lacking.is_empty() {
    let launcher = fp"{root}/.out/host/x86_64/xsh"
    launcher.parent().mkdir()
    if !launcher.exists() {
      let interpreter = options.xsh.resolve()?
      launcher.symlink(to: interpreter)
    }
    let overlay = {...environment(work)?, ["LAPUTA_ARTIFACT_STORE"]: f"{options.artifact_store}", ["LAPUTA_RESCUE_KERNEL"]: f"{kernel}"}
    run_drill("rescue_guest.xsh", [], overlay, 900)
    note("step 1: the independent rescue root booted clean, repaired, and unrecoverable disks")
  } else {
    print f"UNVERIFIED independent rescue (artifact store lacks {json.encode(lacking)?})"
  }

  var launched = []
  let outcome = try {
    let console_a = fp"{work}/console-a.log"
    var raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    assert "LAPUTA_GENERATION_ID=a" in raw.join(" ") and "LAPUTA_BOOT_SERIAL=0" in raw.join(" "), raw.join(" ")
    var port = free_port()?
    var session = Session(options:, work:, port:, key: client_key, pin: fingerprint)
    let guest_a = launch(raw, work, port, console_a, fp"{work}/qemu-a.log")?
    launched += [guest_a]
    wait_ssh(guest_a, console_a, port)
    var health_value = wait_health(session)?
    var health = health_value.require(Health)?
    assert health.generation_id == "a" and health.boot_serial == 0 and health.root_digest == digest, json.encode(health_value)?
    note("step 1: generation a boots with a matching running receipt and health report")

    let sentinel = f"g2-{random_hex(16)?}\n"
    let sentinel_source = fp"{work}/sentinel"
    sentinel_source.write(sentinel)
    let staged = json.decode(remote(session, "stage", [f"{sentinel_source}", "g2-sentinel"])?)?.require(Staged)?
    assert staged.outcome == "staged" and staged.sha256 == bytes.from_text(sentinel).sha256().hex(), json.encode(staged)?
    let copied = run_guest(session, ["/usr/bin/cp", staged.path, "/home/probe/g2-state-sentinel"])?
    assert copied.exit_code == 0, json.encode(copied)?
    note("step 2: a verified staged file is placed in persistent home state")

    step_remote(session, hostname, digest, console_a, provisioned.operator_uid)

    run_drill("activation_recovery.xsh", [], {...environment(work)?, ["LAPUTA_XSH"]: f"{options.xsh}"}, 600)
    note("step 3: the existing host recovery drill passed (fsync death, ENOSPC, concurrency, lost replies)")

    let _ = run_guest(session, ["/usr/bin/mkdir", "-p", "/home/probe/ssh-proof"])?
    let _ = run_guest(session, ["/usr/bin/rm", "-f", "/home/probe/ssh-proof/tools"])?
    let linked = run_guest(session, ["/usr/bin/ln", "-s", "/home/probe/g2-tools", "/home/probe/ssh-proof/tools"])?
    assert linked.exit_code == 0, json.encode(linked)?
    run_drill("activation_ssh.xsh", [f"{options.xsh}", f"{port}", f"{client_key}", fingerprint], environment(work)?, 600)
    note("step 3: the existing SSH disconnect drill passed against the same guest")

    let broken = fp"{work}/b-disk.img"
    broken.write(b"")
    broken.truncate(33554432)
    let staged_b = host_record(options, work, "stage", [f"{state_dir}", "b", digest, f"{kernel}", f"{broken}"], seconds: 600)?
    assert staged_b.pending == "b" and staged_b.current == "a" and staged_b.fallback == "a", json.encode(staged_b)?
    assert staged_b.policy_revision == 2 and staged_b.policy_ids == ["a", "b"], json.encode(staged_b)?
    let verify_b = json.decode(host(options, work, "verify", [f"{state_dir}", "b", digest])?)?.require(HostImage)?
    assert sha256_file(fp"{verify_b.kernel}")? == sha256_file(kernel)?, "published b kernel differs"
    assert sha256_file(fp"{verify_b.disk}")? == sha256_file(broken)?, "published b disk differs"
    let duplicate = capture(host_argv(options, "restage", [f"{state_dir}", "b", digest])?, environment(work)?, 120)?
    assert !duplicate.status.ok and "already pending" in duplicate.stderr, duplicate.stderr
    assert host_record(options, work, "status", [f"{state_dir}"])? == staged_b, "a refused replay changed the record"
    assert inspect(session)?.generation.require(Generation)?.generation_sha256 == digest, "the running generation changed"
    note("step 3: generation b is operator-authorized, byte-pinned, staged, and pending; A still serves")
    poweroff_guest(session, guest_a, "a-to-b")
    var status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.pending == "b" and status.current == "a" and status.attempts == 0, json.encode(status)?

    raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    assert "LAPUTA_GENERATION_ID=b LAPUTA_BOOT_SERIAL=1" in raw.join(" "), raw.join(" ")
    let console_b1 = fp"{work}/console-b1.log"
    let guest_b1 = launch(raw, work, free_port()?, console_b1, fp"{work}/qemu-b1.log")?
    launched += [guest_b1]
    var output = wait_boot_failure(guest_b1, console_b1)?
    assert panicked(output) or b"Waiting for root device" in output, f"inspect {console_b1}"
    guest_b1.cancel(signal: "KILL")
    note("step 4: admitted generation b never reached userspace on its first boot attempt")

    status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.pending == "b" and status.attempts == 1 and status.last == "pending-boot", json.encode(status)?

    raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    assert "LAPUTA_GENERATION_ID=b LAPUTA_BOOT_SERIAL=2" in raw.join(" "), raw.join(" ")
    let console_b2 = fp"{work}/console-b2.log"
    let guest_b2 = launch(raw, work, free_port()?, console_b2, fp"{work}/qemu-b2.log")?
    launched += [guest_b2]
    output = wait_boot_failure(guest_b2, console_b2)?
    assert panicked(output) or b"Waiting for root device" in output, f"inspect {console_b2}"
    guest_b2.cancel(signal: "KILL")
    status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.pending == "b" and status.attempts == 2, json.encode(status)?
    assert status.failure == null, json.encode(status)?
    note("step 4: the second startup failure exhausted the bound; the pending generation stays recorded")

    raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    let command_line = raw.join(" ")
    assert "LAPUTA_GENERATION_ID=a" in command_line and "LAPUTA_FAILED_GENERATION=b" in command_line, command_line
    let console_fallback = fp"{work}/console-fallback.log"
    port = free_port()?
    session = {...session, port: port}
    let guest_fallback = launch(raw, work, port, console_fallback, fp"{work}/qemu-fallback.log")?
    launched += [guest_fallback]
    wait_ssh(guest_fallback, console_fallback, port)
    health = wait_health(session)?.require(Health)?
    assert health.generation_id == "a" and health.boot_serial == 2, json.encode(health)?
    status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.current == "a" and status.pending == null and status.attempts == 2 and status.last == "fell-back", json.encode(status)?
    assert status.failure == HostFailure(id: "b", digest:, attempts: 2), json.encode(status)?
    var info = remote_info(session)?
    assert info.host_key == fingerprint, info.host_key
    var sentinel_now = read_guest(session, "/home/probe/g2-state-sentinel")?
    assert sentinel_now.stdout == sentinel, json.encode(sentinel_now)?
    var markers = boot_markers(session)?
    assert history(markers)? == "a:0: a:2:b", json.encode(markers)?
    note("step 4: the launcher selected retained a, identity and mutable state survived, and history names failed b")

    let staged_c = host_record(options, work, "stage", [f"{state_dir}", "c", digest, f"{kernel}", f"{disk}"], seconds: 600)?
    assert staged_c.pending == "c" and staged_c.current == "a" and staged_c.fallback == "a", json.encode(staged_c)?
    assert staged_c.policy_revision == 3 and staged_c.policy_ids == ["a", "b", "c"], json.encode(staged_c)?
    assert staged_c.failure == null, json.encode(staged_c)?
    note("step 5: repaired generation c is staged with a retained fallback and no commit")
    poweroff_guest(session, guest_fallback, "a-to-c")

    raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    assert "LAPUTA_GENERATION_ID=c LAPUTA_BOOT_SERIAL=3" in raw.join(" "), raw.join(" ")
    let console_c = fp"{work}/console-c.log"
    port = free_port()?
    session = {...session, port: port}
    let guest_c = launch(raw, work, port, console_c, fp"{work}/qemu-c.log")?
    launched += [guest_c]
    wait_ssh(guest_c, console_c, port)
    health_value = wait_health(session)?
    health = health_value.require(Health)?
    assert health.generation_id == "c" and health.boot_serial == 3 and health.root_digest == digest, json.encode(health_value)?
    let inspection = inspect(session)?
    let running = inspection.generation.require(Generation)?
    assert running.generation_sha256 == digest, running.generation_sha256
    assert running.profile == profile, running.profile
    require_critical_running(inspection.services)
    status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.pending == "c" and status.last == "pending-boot" and status.current == "a", json.encode(status)?
    note("step 5: c reports its running receipt and live critical services before any commit")

    let health_path = fp"{work}/health-c.json"
    health_path.write(json.encode(health_value)? + "\n")
    let confirmed = host_record(options, work, "confirm", [f"{state_dir}", f"{health_path}", critical_services.join(","), profile])?
    assert confirmed.current == "c" and confirmed.fallback == "a" and confirmed.pending == null, json.encode(confirmed)?
    assert confirmed.last == "confirmed" and confirmed.policy_revision == 3, json.encode(confirmed)?
    markers = boot_markers(session)?
    assert history(markers)? == "a:0: a:2:b c:3:", json.encode(markers)?
    note("step 5: health-confirmed c committed with a retained, still-admitted a")
    poweroff_guest(session, guest_c, "c-reboot")

    raw = host_boot_argv(options, work, "argv", [f"{state_dir}", f"{outputs}"])?
    assert "LAPUTA_GENERATION_ID=c LAPUTA_BOOT_SERIAL=3" in raw.join(" "), raw.join(" ")
    let console_c2 = fp"{work}/console-c2.log"
    port = free_port()?
    session = {...session, port: port}
    let guest_c2 = launch(raw, work, port, console_c2, fp"{work}/qemu-c2.log")?
    launched += [guest_c2]
    wait_ssh(guest_c2, console_c2, port)
    let _ = wait_health(session)?
    status = host_record(options, work, "status", [f"{state_dir}"])?
    assert status.current == "c" and status.fallback == "a" and status.pending == null and status.last == "confirmed", json.encode(status)?
    markers = boot_markers(session)?
    assert history(markers)? == "a:0: a:2:b c:3: c:3:", json.encode(markers)?
    sentinel_now = read_guest(session, "/home/probe/g2-state-sentinel")?
    assert sentinel_now.stdout == sentinel, json.encode(sentinel_now)?
    info = remote_info(session)?
    assert info.host_key == fingerprint, info.host_key
    note("step 5: c rebooted as current with the same identity and state; failure/activation history persisted")

    step_restore(session, state_dir, outputs, provisioned, digest, sentinel, guest_c2)?
  }
  for guest in launched {
    guest.cancel(signal: "KILL")
  }
  for guest in launched {
    assert !alive(guest.pid)?, "a QEMU child was left running"
  }
  outcome?

  print "UNVERIFIED natural T1/T2 lease renewal (the run exercises persisted-lease reacquisition, supervised non-root restarts, and rebind after link loss)"
  print "UNVERIFIED physical power loss or host filesystem reordering (process death and ENOSPC only)"
  print "UNVERIFIED aarch64 guest, Asterinas/Firecracker backend, and macOS administration client"
  print "UNVERIFIED clean PID 1 poweroff (no UID 0 administrator is provisioned, the operator flushes filesystems and quits QEMU)"
  print "UNVERIFIED signed release authenticity (generation_sha256 is PM publisher identity; byte pins are operator authorization)"
  print "UNVERIFIED rebuild by this test (the prebuilt --bundle was consumed)"
  print "PASS: G2 steps 1-6 on one installed x86_64/KVM VM"
}

proc default_path(variable: Str, relative: Str) -> Path {
  if let Ok(value) = env.get(variable) {
    fp"{value}"
  } else {
    let root = maintained_guest.maintained_guest_root() ?? p"."
    fp"{root}/{relative}"
  }
}

proc attempt_drill(options: Options, work: Path) -> Result[List[Str]] {
  let keygen = find_oxish_keygen(options, work)?
  var resolved = options
  resolved.oxish_keygen = keygen
  let missing = missing_prerequisites(resolved)?
  return missing unless missing.is_empty()
  scenario(resolved, work)
  if resolved.keep {
    note(f"artifacts kept at {work}")
  }
  []
}

proc run_lifecycle(options: Options) {
  let scratch = maintained_guest.maintained_guest_scratch()?
  let work = fp"{scratch}/g2-lifecycle.{random_hex(8)?}"
  work.mkdir()
  work.chmod(0o700)
  fp"{work}/tmp".mkdir()
  let outcome = attempt_drill(options, work)
  if !options.keep {
    let _ = work.remove()
  }
  let missing = outcome?
  if !missing.is_empty() {
    eprint ("SKIP: missing prerequisites:\n  " + missing.join("\n  "))
    exit 77
  }
}

proc main(...argv: List[Str]) {
  let parsed = cli.parse(argv, {
    xsh: {form: "--xsh PATH", kind: "Path", default: default_path("LAPUTA_XSH", ".out/seed/x86_64/xsh")},
    bundle: {form: "--bundle PATH", kind: "Path", default: default_path("LAPUTA_QEMU_BUNDLE", "target/laputa/qemu-maintained/current")},
    oxish_keygen: {form: "--oxish-keygen PATH", kind: "Path", default: p"/nonexistent"},
    artifact_store: {form: "--artifact-store PATH", kind: "Path", default: default_path("LAPUTA_ARTIFACT_STORE", ".out/artifacts/x86_64/v2/sha256")},
    keep: {form: "--keep", default: false},
  }, command: "g2_lifecycle.xsh")?
  let options = Options(
    xsh: parsed.xsh.require()?,
    bundle: parsed.bundle.require()?,
    oxish_keygen: parsed.oxish_keygen.require()?,
    artifact_store: parsed.artifact_store.require()?,
    keep: parsed.keep.require()?,
  )
  if let Err(problem) = try { run_lifecycle(options)? } {
    eprint $problem.message
    exit 1
  }
}
