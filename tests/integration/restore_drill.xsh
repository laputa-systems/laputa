##! Blank-disk restore drill on the maintained guest.
##!   xsh tests/integration/restore_drill.xsh [--reuse] [backup] [restore] [verify]
##! Other host drills import its disk, tooling and phase procs.
use maintained_guest

const backup_ok = "RESTORE_BACKUP_OK"
const restore_ok = "RESTORE_RESTORE_OK"
const boot_identity = "LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1"

## Console marker of a completed restore verification.
export const restore_drill_verify_ok = "RESTORE_VERIFY_OK"

## Console marker of the maintained identity proof.
export const restore_drill_proof_ok = "LAPUTA_MAINTAINED_PROOF_OK"

## Console marker of a failed maintained identity proof.
export const restore_drill_proof_failed = "LAPUTA_MAINTAINED_PROOF_FAILED"

## Console line prefix that counts the accumulated boot markers.
export const restore_drill_marker_count = "LAPUTA_BOOT_MARKER_COUNT"

const verify_markers = [
  "RESTORE_CHECK_OK",
  "RESTORE_RESTIC_OK",
  "RESTORE_REBACKUP_OK",
  "RESTORE_KEYLOSS_OK",
  "RESTORE_SECOND_KEY_OK",
  "RESTORE_MASTERKEY_OK",
  restore_drill_verify_ok,
]

const restic_version = "0.18.1"
const restic_url = "https://github.com/restic/restic/releases/download/v0.18.1/restic_0.18.1_linux_amd64.bz2"
const restic_bz2_sha256 = "680838f19d67151adba227e1570cdd8af12c19cf1735783ed1ba928bc41f363d"
const restic_bin_sha256 = "01143daba61a1dc8afb0cb3d03ba83e6b118f55b6b146b27473a09efc3df13d6"

## One raw disk attached to a drill guest under a virtio drive id.
export type RestoreDrive = {id: Str, image: Path}
type ArtifactKey = {key: Str}
type PackageIdentity = {package_id: Str}

enum RestorePhase { BackupDisk, RestoreBlank, VerifyRestored }

const all_phases: List[RestorePhase] = [BackupDisk, RestoreBlank, VerifyRestored]

type ArgvReply = {argv: List[Str]}
type ArtifactRecord = {package_name: Str?}

proc drill_home() -> Result[Path] {
  fp"{maintained_guest.maintained_guest_outputs()?}/restore-drill"
}

## The state disk every drill guest boots.
export proc restore_drill_state_image() -> Result[Path, Error] {
  fp"{maintained_guest.maintained_guest_outputs()?}/state.ext4"
}

proc artifact_store() -> Result[Path] {
  if let Ok(value) = e"LAPUTA_ARTIFACT_STORE" {
    fp"{value}"
  } else {
    fp"{maintained_guest.maintained_guest_root()?}/.out/artifacts/x86_64/v2/sha256"
  }
}

proc run_xsh(args: List[Str], xsh: Path? = null) -> Result[Str] {
  let root = maintained_guest.maintained_guest_root()?
  let binary = xsh ?? fp"{root}/.out/host/x86_64/xsh"
  let scratch = maintained_guest.maintained_guest_scratch()?
  let argv = [f"{binary}", @args]
  let result = cd (root) { env ({XSH_MODULE_PATH: f"{root}", TMPDIR: f"{scratch}"}) { run.capture --text --timeout=60s @argv }? }?
  if !result.status.ok { fail result.stderr }
  result.stdout
}

proc apply_fixture(staging: Path) {
  let fixture = fp"{maintained_guest.maintained_guest_root()?}/tests/integration/fixtures/maintained-state-apply.xsh"
  run_xsh([f"{fixture}", "--", f"{staging}"])?
}

proc stage_base(staging: Path, drill_hook: Bool) {
  let root = maintained_guest.maintained_guest_root()?
  maintained_guest.maintained_guest_seed_etc(staging)
  if drill_hook {
    let inittab = fp"{staging}/etc/inittab"
    inittab.write(inittab.read_text()? + "::once:/usr/bin/xsh /etc/laputa/drill/drill.xsh\n")
  }
  fp"{root}/packages/crabtables/nftables.conf".copy(to: fp"{staging}/etc/nftables.conf", overwrite: true)
  fp"{staging}/etc/network".mkdir()
  fp"{root}/packages/laputa-net/interfaces".copy(to: fp"{staging}/etc/network/interfaces", overwrite: true)
  fp"{staging}/var/lib/dhcpc".mkdir()
  fp"{staging}/var/lib/dhcpc".chmod(0o700)
  fp"{staging}/var/lib/laputa".mkdir()
  fp"{staging}/var/log".mkdir()
  fp"{staging}/format".write("laputa-maintained-state-1\n")
}

proc stage_drill_files(staging: Path) {
  let drill_dir = fp"{staging}/etc/laputa/drill"
  drill_dir.mkdir()
  fp"{drill_dir}/.no-backup".write("exclude drill scaffolding from the backup\n")
}

proc make_state_image(staging: Path, image: Path, size = "256M") {
  run /sbin/mkfs.ext4 "-q" "-F" "-d" $staging $image $size
  image.chmod(0o600)
}

proc artifact_entries(store: Path) -> Result[List[Path]] {
  [entry.path for entry in fs.children(store, ordered: true)?]
}

proc artifact_name(entry: Path) -> Result[Str] {
  let metadata = fp"{entry}/artifact.json"
  return "" unless metadata.exists()
  json.read(metadata)?.require(ArtifactRecord)?.package_name ?? ""
}

proc extract_members(payload: Path, members: List[Path], destination: Path) {
  destination.mkdir()
  archive.extract(payload, destination, .Tar, compression: .Gzip, members:)
}

proc stage_backup_disk(
  tools_dir: Path,
  image: Path,
  pw1: Str,
  pw2: Str,
  staging: Path,
  store: Path,
  size = "512M",
) {
  staging.remove()
  fp"{staging}/tools".mkdir()
  for tool in ["rustic", "restic"] {
    fp"{staging}/tools/{tool}".write(fp"{tools_dir}/{tool}".read_bytes()?, mode: 0o755)
  }
  let lib = fp"{staging}/tools/lib"
  lib.mkdir()
  var gnu_stubs = null
  for entry in artifact_entries(store)? {
    if artifact_name(entry)? == "gnu-stubs" {
      gnu_stubs = entry
      break
    }
  }
  if gnu_stubs == null {
    fail f"no gnu-stubs artifact in {store}; the restore tools need its libgcc_s"
  }
  let unpacked = fp"{staging}.libgcc"
  unpacked.remove()
  extract_members(fp"{gnu_stubs}/payload.tar.gz", [p"usr/lib/libgcc_s.so", p"usr/lib/libgcc_s.so.1"], unpacked)
  for name in ["libgcc_s.so", "libgcc_s.so.1"] {
    fp"{lib}/{name}".write(fp"{unpacked}/usr/lib/{name}".read_bytes()?)
  }
  unpacked.remove()
  let keys = fp"{staging}/keys"
  keys.mkdir()
  keys.chmod(0o700)
  fp"{keys}/password1".write(pw1, mode: 0o600)
  fp"{keys}/password2".write(pw2, mode: 0o600)
  run /sbin/mkfs.ext4 "-q" "-F" "-d" $staging $image $size
  image.chmod(0o600)
  staging.remove()
}

proc file_sha256(file: Path) -> Result[Str] {
  hash.sha256(file)?.hex()
}

proc checked_restic(candidate: Path) {
  let digest = file_sha256(candidate)?
  if digest != restic_bin_sha256 {
    fail f"cached restic has unexpected sha256 {digest}"
  }
}

proc provision_restic(cache: Path, search: List[Path]) -> Result[Path] {
  cache.mkdir()
  let target = fp"{cache}/restic_{restic_version}_linux_amd64"
  if target.exists() {
    checked_restic(target)
    return target
  }
  for directory in search {
    let candidate = fp"{directory}/restic_{restic_version}_linux_amd64"
    if candidate.exists() {
      checked_restic(candidate)
      candidate.copy(to: target)
      return target
    }
  }
  let downloaded = fp"{cache}/restic.bz2"
  let _ = net.download({url: restic_url, dest: downloaded, overwrite: true})?
  let digest = file_sha256(downloaded)?
  if digest != restic_bz2_sha256 {
    fail f"downloaded restic has unexpected sha256 {digest}"
  }
  let candidate = fp"{cache}/restic"
  archive.decompress(downloaded, candidate, format: .Bzip2)
  if !candidate.exists() {
    fail "restic decompression produced no binary"
  }
  candidate.rename(to: target)
  target
}

proc provision_rustic(tools_dir: Path, store: Path) {
  var found = null
  for entry in artifact_entries(store)? {
    if artifact_name(entry)? == "rustic" {
      found = entry
      break
    }
  }
  if found == null {
    fail f"no rustic artifact in {store}; build it first"
  }
  let key = json.read(fp"{found}/artifact.json")?.require(ArtifactKey)?.key
  let package_id = json.read(fp"{store}/{key}/artifact.json")?.require(PackageIdentity)?.package_id
  let parts = package_id.split("-")
  let version = parts[-2]
  if version != "0.11.4" {
    fail f"unexpected rustic version: {package_id}"
  }
  print f"PASS tooling: packaged rustic {version}, artifact {key}"
  let unpacked = fp"{tools_dir}/unpacked"
  unpacked.remove()
  extract_members(fp"{store}/{key}/payload.tar.gz", [p"usr/bin/rustic"], unpacked)
  fp"{tools_dir}/rustic".write(fp"{unpacked}/usr/bin/rustic".read_bytes()?)
  unpacked.remove()
  fp"{tools_dir}/rustic".chmod(0o755)
}

proc prepare_tools(tools_dir: Path, cache: Path, store: Path, search: List[Path]) {
  tools_dir.mkdir()
  provision_rustic(tools_dir, store)
  let restic = provision_restic(cache, search)?
  fp"{tools_dir}/restic".write(restic.read_bytes()?)
}

## Provision the pinned backup tools and the backup and blank disks in `home`.
export proc restore_drill_build_restore_tools(
  home: Path,
  pw1: Str,
  pw2: Str,
  store: Path? = null,
  cache_dir: Path? = null,
  search: List[Path]? = null,
) -> Result[Path, Error] {
  let root = maintained_guest.maintained_guest_root()?
  let tools_dir = fp"{home}/tools"
  let artifacts = store ?? artifact_store()?
  let cache = cache_dir ?? fp"{root}/.cache/restore-tools"
  prepare_tools(tools_dir, cache, artifacts, search ?? [fp"{root}/.work/tmp/restore-tools"])
  stage_backup_disk(tools_dir, fp"{home}/backup.ext4", pw1, pw2, fp"{home}/backup-staging", artifacts)
  let staging = fp"{home}/blank-staging"
  staging.remove()
  staging.mkdir()
  make_state_image(staging, fp"{home}/blank.ext4")
  staging.remove()
  tools_dir
}

## Format a skeleton state disk that carries no operator identity.
export proc restore_drill_build_skeleton_state(image: Path, home: Path, drill_hook = true) {
  let staging = fp"{home}/skeleton-staging"
  staging.remove()
  stage_base(staging, drill_hook)
  if drill_hook {
    stage_drill_files(staging)
  }
  make_state_image(staging, image)
  staging.remove()
}

## Start a drill guest with extra disks, optionally without the identity proof
## flag. The returned handle owns the guest.
export proc restore_drill_launch(
  argv: List[Str],
  console: Path,
  errlog: Path,
  extra_cmdline = "",
  extra_drives: List[RestoreDrive] = [],
  strip_proof_flag = false,
  cwd: Path? = null,
) -> Result[ProcessHandle, Error] {
  var fixed = argv
  var append = -1
  for index in range(fixed.len()) {
    if fixed[index] == "-append" {
      append = index
      break
    }
  }
  if append < 0 {
    fail "QEMU argv has no -append"
  }
  if extra_cmdline != "" {
    fixed[append + 1] += extra_cmdline
  }
  if strip_proof_flag {
    let tokens = fixed[append + 1].split(" ") |> where { |token| token != "LAPUTA_MAINTAINED_PROOF_FLAG=1" }
    fixed[append + 1] = tokens.join(" ")
  }
  for drive in extra_drives {
    let devices = fixed |> where .starts_with("virtio") and "drive=" in .
    assert !devices.is_empty(), "QEMU argv has no virtio drive device"
    let kind = devices[0].split(",")[0]
    fixed += ["-drive", f"if=none,id={drive.id},format=raw,file={drive.image}", "-device", f"{kind},drive={drive.id}"]
  }
  let guest = maintained_guest.maintained_guest_launch(fixed, console, errlog, cwd:)?
  guest
}

## Kill a drill guest and wait for it to leave.
export proc restore_drill_stop_guest(guest: ProcessHandle) {
  let _ = process.kill(guest.pid, "KILL")
  guard maintained_guest.maintained_guest_wait_status(guest, 60s)? != null else {
    guest.cancel(signal: "KILL")
    fail "QEMU did not exit in time"
  }
}

## Fail when the console reports a panic, a failed proof or a failed restore.
export proc restore_drill_fail_if_bad(console: Path) {
  let output = console.read_bytes()?
  for marker in ["Kernel panic", "not syncing", restore_drill_proof_failed, "RESTORE_FAILED"] {
    if maintained_guest.maintained_guest_saw(output, marker) {
      fail f"guest proof failed with {marker}; inspect {console}"
    }
  }
}

## Assert that a verification console carries every restore marker and no failure.
export pure restore_drill_validate_verify_output(output: Bytes, marker_count: Int? = 2, require_proof = true) -> Result[Unit, Error] {
  for marker in ["Kernel panic", "not syncing", restore_drill_proof_failed, "RESTORE_FAILED"] {
    assert !maintained_guest.maintained_guest_saw(output, marker), f"guest proof failed with {marker}"
  }
  var required = verify_markers
  if require_proof {
    required += [restore_drill_proof_ok]
  }
  if marker_count != null {
    required += [f"{restore_drill_marker_count} {marker_count}"]
  }
  for marker in required {
    assert maintained_guest.maintained_guest_saw(output, marker), f"missing {marker} after restore"
  }
}

## QEMU argv of one maintained boot without an activation record.
export proc restore_drill_boot_base_argv(xsh: Path? = null) -> Result[List[Str], Error] {
  let fixture = fp"{maintained_guest.maintained_guest_root()?}/tests/integration/fixtures/maintained-fallback.xsh"
  json.decode(run_xsh([f"{fixture}", "--", "argv-plain"], xsh)?)?.require(ArgvReply)?.argv
}

## Copy a disk over the drill state disk.
export proc restore_drill_install_state(source: Path, dest: Path) {
  if !dest.exists() or source.resolve()? != dest.resolve()? {
    source.copy(to: dest, overwrite: true)
  }
}

proc start_phase(
  argv: List[Str],
  console: Path,
  qemu_log: Path,
  token: Str,
  drives: List[RestoreDrive],
  extra: Str,
  strip_proof_flag: Bool,
  cwd: Path?,
) -> Result[ProcessHandle] {
  let extra_cmdline = if extra.trim() != "" { f" {extra.trim()} {token}" } else { f" {token}" }
  let guest = restore_drill_launch(argv, console, qemu_log, extra_cmdline:, extra_drives: drives, strip_proof_flag:, cwd:)?
  guest
}

proc run_phase(
  argv: List[Str],
  console: Path,
  qemu_log: Path,
  token: Str,
  drives: List[RestoreDrive],
  extra: Str,
  expect: Str,
  cwd: Path?,
  seconds: Int,
) {
  let guest = start_phase(argv, console, qemu_log, token, drives, extra, true, cwd)?
  let outcome = try {
    maintained_guest.maintained_guest_wait_for(console, expect, seconds)
    restore_drill_fail_if_bad(console)?
  }
  restore_drill_stop_guest(guest)
  outcome?
}

## Boot the source disk and snapshot its state into the backup disk.
export proc restore_drill_backup_state(
  argv: List[Str],
  state_source: Path,
  state_dest: Path,
  backup_image: Path,
  console: Path,
  qemu_log: Path,
  extra = "",
  cwd: Path? = null,
  seconds = 420,
) {
  restore_drill_install_state(state_source, state_dest)
  run_phase(argv, console, qemu_log, "LAPUTA_RESTORE_BACKUP=1", [{id: "backup", image: backup_image}], extra, backup_ok, cwd, seconds)
}

## Boot a skeleton disk and restore the backup onto the blank disk.
export proc restore_drill_restore_state(
  argv: List[Str],
  state_source: Path,
  state_dest: Path,
  backup_image: Path,
  blank_image: Path,
  console: Path,
  qemu_log: Path,
  extra = "",
  cwd: Path? = null,
  seconds = 420,
) {
  restore_drill_install_state(state_source, state_dest)
  run_phase(
    argv,
    console,
    qemu_log,
    "LAPUTA_RESTORE_RESTORE=1",
    [{id: "backup", image: backup_image}, {id: "blank", image: blank_image}],
    extra,
    restore_ok,
    cwd,
    seconds,
  )
}

proc random_token() -> Result[Str] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  unix.read_fd(fd, 32)?.sha256().hex()[0..16]
}

proc setup() {
  let home = drill_home()?
  for target in [restore_drill_state_image()?, home] {
    target.remove()
  }
  home.mkdir()
  let pw1 = f"test-only-restore1-{random_token()?}\n"
  let pw2 = f"test-only-restore2-{random_token()?}\n"
  let staging = fp"{home}/boot1-staging"
  staging.remove()
  stage_base(staging, true)
  let _ = apply_fixture(staging)?
  stage_drill_files(staging)
  make_state_image(staging, fp"{home}/boot1-state.ext4")
  staging.remove()
  restore_drill_build_skeleton_state(fp"{home}/skeleton-state.ext4", home)
  restore_drill_build_restore_tools(home, pw1, pw2)?
}

proc phase_backup() {
  let home = drill_home()?
  restore_drill_backup_state(
    restore_drill_boot_base_argv()?,
    fp"{home}/boot1-state.ext4",
    restore_drill_state_image()?,
    fp"{home}/backup.ext4",
    fp"{home}/backup.log",
    fp"{home}/backup.qemu.log",
    extra: boot_identity,
  )
  print "PASS backup: state dirs snapshotted with no generation in the set"
}

proc phase_restore() {
  let home = drill_home()?
  restore_drill_restore_state(
    restore_drill_boot_base_argv()?,
    fp"{home}/skeleton-state.ext4",
    restore_drill_state_image()?,
    fp"{home}/backup.ext4",
    fp"{home}/blank.ext4",
    fp"{home}/restore.log",
    fp"{home}/restore.qemu.log",
    extra: boot_identity,
  )
  print "PASS restore: blank disk carries byte-identical identity files"
}

proc phase_verify() {
  let home = drill_home()?
  restore_drill_install_state(fp"{home}/blank.ext4", restore_drill_state_image()?)
  let console = fp"{home}/verify.log"
  let guest = start_phase(
    restore_drill_boot_base_argv()?,
    console,
    fp"{home}/verify.qemu.log",
    "LAPUTA_RESTORE_VERIFY=1",
    [{id: "backup", image: fp"{home}/backup.ext4"}],
    boot_identity,
    false,
    null,
  )?
  let outcome = try {
    maintained_guest.maintained_guest_wait_for(console, restore_drill_proof_ok, 420)
    maintained_guest.maintained_guest_wait_for(console, restore_drill_verify_ok, 120)
    restore_drill_fail_if_bad(console)
    restore_drill_validate_verify_output(console.read_bytes()?)
    print "PASS verify: identity survived the restore with logger and dhcp supervised"
  }
  restore_drill_stop_guest(guest)
  outcome?
}

pure phase_named(name: Str) -> RestorePhase? {
  match name {
    "backup" => BackupDisk
    "restore" => RestoreBlank
    "verify" => VerifyRestored
    else => null
  }
}

proc drill(raw: List[Str]) {
  let reuse = "--reuse" in raw
  if "--help" in raw or "-h" in raw {
    print "usage: restore_drill.xsh [--reuse] [backup] [restore] [verify]"
    print "  default runs setup plus all three phases; --reuse skips setup"
    print "  and replays the named phases against the previous run's disks"
    return
  }
  let named = raw |> where ! .starts_with("--")
  var phases: List[RestorePhase] = []
  if named.is_empty() or named == ["all"] {
    phases = all_phases
  } else {
    for name in named {
      let phase = phase_named(name)
      if phase == null {
        fail f"unknown drill phase {name}"
      }
      phases += [phase]
    }
  }
  if !reuse {
    let _ = setup()?
  } else {
    for name in ["boot1-state.ext4", "skeleton-state.ext4", "backup.ext4", "blank.ext4"] {
      guard fp"{drill_home()?}/{name}".exists() else {
        fail f"--reuse needs a prior setup run; missing {name}"
      }
    }
  }
  if BackupDisk in phases {
    phase_backup()
  }
  if RestoreBlank in phases {
    phase_restore()
  }
  if VerifyRestored in phases {
    phase_verify()
  }
  if phases == all_phases {
    print "PASS restore-drill: blank-disk restore boots with a clean re-backup"
  }
}

proc main(...argv: List[Str]) {
  if let Err(problem) = try { drill(argv)? } {
    eprint $problem.message
    exit 1
  }
}
