##! Maintained-guest drill: identity proof, pending-boot fallback and firewall
##! failure on the built qemu-maintained bundle.
##!   xsh tests/integration/maintained_guest.xsh --proof | --fallback | --firewall
##!   xsh tests/integration/maintained_guest.xsh --state-disk DIR (format DIR/state.ext4 only)
##! Other host drills import its provisioning, launch and serial procs.

use system.build_store

const invalid_ruleset = "table inet laputa {\n  chain input {\n    this is not nftables syntax\n  }\n}\n"
const ready_marker = "LAPUTA_MAINTAINED_PROOF_READY"
const ok_marker = "LAPUTA_MAINTAINED_PROOF_OK"
const failed_marker = "LAPUTA_MAINTAINED_PROOF_FAILED"
const logger_ok_marker = "LAPUTA_MAINTAINED_LOGGER_OK"
const dhcp_ok_marker = "LAPUTA_MAINTAINED_DHCP_OK"
const health_marker = "LAPUTA_ACTIVATION_HEALTH"
const boot_marker = "LAPUTA_BOOT_MARKER"
const boot_marker_count = "LAPUTA_BOOT_MARKER_COUNT"
const firewall_ok_marker = "LAPUTA_FIREWALL_FAILURE_PROOF_OK"

## The nftables ruleset a provisioned state disk carries.
export enum MaintainedRuleset { PackagedRuleset, InvalidRuleset, MissingRuleset }

## One service state recorded in a guest boot marker.
export type MaintainedService = {name: Str, state: Str}

type BrokenRuleset = {name: Str, ruleset: MaintainedRuleset}

## The boot marker a maintained guest prints on its console.
export type MaintainedMarker = {
  boot_serial: Int,
  failed_generation: Str,
  format: Str,
  generation_id: Str,
  profile: Str,
  root_digest: Str,
  services: List[MaintainedService],
}

type ArgvReply = {argv: List[Str]}

type ActivationSummary = {current: Str, pending: Str?, attempts: Int, serial: Int, last: Str?}

## The repository root, two directories above the running drill script.
export proc maintained_guest_root() -> Result[Path, Error] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

## Repository scratch directory for drill temporaries.
export proc maintained_guest_scratch() -> Result[Path, Error] {
  let scratch = fp"{maintained_guest_root()?}/.work/tmp"
  scratch.mkdir()
  scratch
}

## Directory holding the built qemu-maintained bundle and drill disks.
export proc maintained_guest_outputs() -> Result[Path, Error] {
  fp"{maintained_guest_root()?}/target/laputa/qemu-maintained"
}

proc host_arch() -> Result[Str] {
  let machine = system.uname()?.machine
  if machine in ["arm64", "aarch64"] { "aarch64" } else { machine }
}

proc host_is_darwin() -> Result[Bool] {
  system.uname()?.sysname == "Darwin"
}

## Run one XSH script from the repository root and return its standard output.
export proc maintained_guest_run_xsh(args: List[Str], limit = 60s) -> Result[Str, Error] {
  let root = maintained_guest_root()?
  let xsh_root = if let Ok(value) = e"XSH_ROOT" {
    fp"{value}"
  } else {
    fp"{root.parent()}/xsh"
  }
  let fallback = if host_is_darwin() {
    fp"{xsh_root}/target/debug/xsh"
  } else {
    fp"{root}/.out/host/{host_arch()?}/xsh"
  }
  let binary = if let Ok(value) = e"LAPUTA_XSH" { fp"{value}" } else { fallback }
  let scratch = maintained_guest_scratch()?
  let overlay = {XSH_MODULE_PATH: f"{root}:{xsh_root}/core", TMPDIR: f"{scratch}"}
  let argv = [f"{binary}", @args]
  let result = cd (root) { env (overlay) { run.capture --text --timeout=limit @argv }? }?
  if ! result.status.ok { fail result.stderr }
  result.stdout
}

proc drill_fixture(operation: Str, extra: List[Str]) -> Result[Str] {
  let fixture = fp"{maintained_guest_root()?}/tests/integration/fixtures/maintained-fallback.xsh"
  maintained_guest_run_xsh([f"{fixture}", "--", operation, @extra])
}

## Install the package-seeded trust store into a state staging tree.
export proc maintained_guest_seed_trust_store(staging: Path) {
  let files = fp"{maintained_guest_root()?}/packages/ca-certificates/files"
  let generation = fp"{staging}/var/lib/laputa/trust/generations/1"
  generation.mkdir()
  fp"{files}/cacert.pem".copy(to: fp"{generation}/ca-certificates.crt")
  fp"{files}/trust-policy".copy(to: fp"{generation}/trust-policy")
  fp"{generation}/owner".write("package-seed\n")
  fp"{staging}/var/lib/laputa/trust/accepted".write("1\n")
  fp"{staging}/var/lib/laputa/trust/active".symlink(to: p"generations/1")
  fp"{staging}/etc/laputa".mkdir()
  fp"{staging}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  fp"{staging}/etc/ssl/certs".mkdir()
  fp"{staging}/etc/ssl/cert.pem".symlink(to: p"certs/ca-certificates.crt")
  fp"{staging}/etc/ssl/certs/ca-certificates.crt".symlink(
    to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt",
  )
}

## Create `etc`, `home` and `var` in a state staging tree, then copy the
## baselayout `/etc` and the maintained inittab into it.
export proc maintained_guest_seed_etc(staging: Path) {
  let root = maintained_guest_root()?
  for name in ["etc", "home", "var"] {
    fp"{staging}/{name}".mkdir()
  }

  for entry in fs.children(fp"{root}/packages/baselayout/files/rootfs/etc")? {
    continue when entry.name == "inittab"
    let source = entry.path
    let dest = fp"{staging}/etc/{entry.name}"
    run cp -a $source $dest
  }

  let inittab = fp"{root}/profiles/qemu-maintained/etc/inittab"
  run cp -a $inittab fp"{staging}/etc/inittab"
}

## Format a fresh private state disk below `outputs` unless one already exists.
export proc maintained_guest_ensure_state_image(
  outputs: Path,
  ruleset: MaintainedRuleset = PackagedRuleset,
  apply_args: List[Str] = [],
  trust_store = false,
) {
  let state_image = fp"{outputs}/state.ext4"
  return when state_image.exists()
  let root = maintained_guest_root()?
  let staging = fp"{outputs}/state-staging"
  staging.remove()
  maintained_guest_seed_etc(staging)
  match ruleset {
    PackagedRuleset => fp"{root}/packages/crabtables/nftables.conf".copy(to: fp"{staging}/etc/nftables.conf")
    InvalidRuleset => fp"{staging}/etc/nftables.conf".write(invalid_ruleset)
    MissingRuleset => {}
  }

  fp"{staging}/etc/network".mkdir()
  fp"{root}/packages/laputa-net/interfaces".copy(to: fp"{staging}/etc/network/interfaces", overwrite: true)
  # dhcpc creates only its leaf directory with a plain mkdir, so /var/lib must exist.
  fp"{staging}/var/lib/dhcpc".mkdir()
  fp"{staging}/var/lib/dhcpc".chmod(0o700)
  fp"{staging}/var/lib/laputa".mkdir()
  fp"{staging}/var/log".mkdir()
  fp"{staging}/format".write("laputa-maintained-state-1\n")
  if trust_store {
    maintained_guest_seed_trust_store(staging)
  }

  let apply_fixture = fp"{root}/tests/integration/fixtures/maintained-state-apply.xsh"
  let _ = maintained_guest_run_xsh([f"{apply_fixture}", "--", f"{staging}", @apply_args])?
  if host_is_darwin() {
    let images = fp"{root}/seed/images.xsh"
    let image = maintained_guest_run_xsh([f"{images}", "--", "ref", "--arch", host_arch()?])?.trim()
    let volume = f"{root}:/laputa"
    let inside_staging = f"/laputa/{staging.relative_to(root)}"
    let inside_image = f"/laputa/{state_image.relative_to(root)}"
    let identity = unix.id()?
    let owner = f"{identity.uid}:{identity.gid}"
    run docker run "--rm" "--network" none "-v" $volume $image /sbin/mkfs.ext4 "-q" "-F" "-d" $inside_staging \
      $inside_image 256M
    run docker run "--rm" "--network" none "-v" $volume $image chown $owner $inside_image
  } else {
    run unshare "-Ur" /sbin/mkfs.ext4 "-q" "-F" "-d" $staging $state_image 256M
  }

  state_image.chmod(0o600)
  staging.remove()
}

## QEMU argv for the maintained profile, selecting a generation from the
## activation record below `outputs` when `use_generations` is set.
export proc maintained_guest_boot_argv(use_generations: Bool) -> Result[List[Str], Error] {
  let reply = if use_generations {
    drill_fixture("argv", [f"{maintained_guest_outputs()?}/generations"])?
  } else {
    drill_fixture("argv-plain", [])?
  }
  json.decode(reply)?.require(ArgvReply)?.argv
}

proc argument_index(argv: List[Str], flag: Str) -> Result[Int] {
  for index in range(argv.len()) {
    return index when argv[index] == flag
  }

  fail f"QEMU argv has no {flag}"
}

## Start QEMU with the serial console in `console` and its stderr in `errlog`.
## The returned handle owns the guest.
export proc maintained_guest_launch(
  argv: List[Str],
  console: Path,
  errlog: Path,
  extra_cmdline = "",
  cwd: Path? = null,
) -> Result[ProcessHandle, Error] {
  var fixed = argv
  let serial = argument_index(fixed, "-serial")?
  fixed[serial + 1] = f"file:{console}"
  let append = argument_index(fixed, "-append")?
  if extra_cmdline != "" {
    fixed[append + 1] += extra_cmdline
  }

  for index in range(fixed.len() - 1) {
    if fixed[index] == "-qmp" {
      let parts = fixed[index + 1].split("unix:", maxsplit: 1)
      if parts.len() == 2 {
        fp"{parts[1].split(",", maxsplit: 1)[0]}".remove()
      }

      break
    }
  }

  console.remove()
  let directory = cwd ?? maintained_guest_root()?
  let guest = spawn process.command_argv(fixed[0], fixed, cwd: directory, stdout: p"/dev/null", stderr: errlog)?
  guest
}

## Test whether console bytes contain an ASCII marker.
export pure maintained_guest_saw(output: Bytes, marker: Str) -> Bool {
  bytes.from_text(marker) in output
}

proc first_marker(console: Path, needles: List[Str], seconds: Int) -> Result[Str] {
  let deadline = time.monotonic()? + seconds * 1000000000
  while time.monotonic()? < deadline {
    if console.exists() {
      let output = console.read_bytes()?
      if maintained_guest_saw(output, "Kernel panic") {
        fail f"guest kernel panicked; inspect {console}"
      }

      for needle in needles {
        return needle when maintained_guest_saw(output, needle)
      }
    }

    time.sleep(2s)
  }

  ""
}

## Wait until the console contains `needle`; a kernel panic fails at once.
export proc maintained_guest_wait_for(console: Path, needle: Str, seconds: Int) {
  if first_marker(console, [needle], seconds)? == "" {
    fail f"timed out waiting for {needle}; inspect {console}"
  }
}

proc wait_for_any(console: Path, needles: List[Str], seconds: Int) -> Result[Str] {
  let found = first_marker(console, needles, seconds)?
  if found == "" {
    let listed = needles.join("', '")
    fail f"timed out waiting for ['{listed}']; inspect {console}"
  }

  found
}

## Wait at most `limit` for a child and return its status, or null on timeout.
## The XSH runtime observes a pending signal only between handle waits, not
## inside one, so the wait is sliced.
export proc maintained_guest_wait_status(child: ProcessHandle, limit: Duration) -> Result[Status?, Error] {
  var waited = 0ms
  while waited < limit {
    let done = process.wait_timeout([child], 200ms)?
    return done.status when done != null
    waited += 200ms
  }
  null
}

## Wait for the guest to exit on its own; kill it and fail after `limit`.
export proc maintained_guest_wait_exit(guest: ProcessHandle, limit: Duration) {
  guard maintained_guest_wait_status(guest, limit)? != null else {
    guest.cancel(signal: "KILL")
    fail "QEMU did not exit in time"
  }
}

proc fail_if_bad(console: Path) {
  let output = console.read_bytes()?
  for marker in ["Kernel panic", "not syncing", failed_marker] {
    if maintained_guest_saw(output, marker) {
      fail f"guest proof failed with {marker}; inspect {console}"
    }
  }
}

## Validate the last boot marker the guest printed and return it.
export proc maintained_guest_validate_marker(
  console: Path,
  generation: Str,
  serial: Int,
  failed: Str,
) -> Result[MaintainedMarker, Error] {
  let prefix = bytes.from_text(boot_marker + " ")
  let lines = console.read_bytes()?.lines() |> where .starts_with(prefix)
  assert ! lines.is_empty(), "guest console names no boot marker"
  let line = lines[-1].utf8()?.trim()
  let decoded = json.decode(line.byte_slice(prefix.len()))?
  let fields = decoded.require(Map[Any])?
  let names = fields.keys().join(",")
  assert names == "boot_serial,failed_generation,format,generation_id,profile,root_digest,services", names
  let marker = decoded.require(MaintainedMarker)?
  assert marker.format == "laputa-boot-marker-1", marker.format
  assert marker.generation_id == generation, line
  assert marker.boot_serial == serial, line
  assert marker.failed_generation == failed, line
  assert marker.root_digest != "" and marker.profile != "", line
  assert ! marker.services.is_empty(), line
  for service in fields["services"].require(List[Map[Any]])? {
    assert service.keys().join(",") == "name,state", line
  }

  for service in marker.services {
    assert service.name != "" and service.state != "", line
  }

  for secret in ["ssh-ed25519", "tskey", "password", "secret"] {
    assert secret not in line, secret
  }

  marker
}

proc remove_state(outputs: Path) {
  for target in [fp"{outputs}/state.ext4", fp"{outputs}/generations"] {
    target.remove()
  }
}

proc proof_boot(argv: List[Str], outputs: Path, number: Int) -> Result[ProcessHandle] {
  maintained_guest_launch(
    argv,
    fp"{outputs}/maintained-proof-{number}.log",
    fp"{outputs}/maintained-proof-{number}.qemu.log",
    extra_cmdline: " LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1",
  )
}

proc proof_mode() {
  let outputs = maintained_guest_outputs()?
  let lease = build_store.lease_path(fp"{outputs}/current/disk.img")?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  remove_state(outputs)
  maintained_guest_ensure_state_image(outputs)
  let console1 = fp"{outputs}/maintained-proof-1.log"
  let argv = maintained_guest_boot_argv(false)?
  # The health reporter waits for a generation identity, which only activation boots carry.
  let first = proof_boot(argv, outputs, 1)?
  let seeded = try {
    maintained_guest_wait_for(console1, ready_marker, 420)
    maintained_guest_wait_exit(first, 120s)?
  }
  first.cancel(signal: "TERM", kill_after: 60s)
  seeded?
  let console2 = fp"{outputs}/maintained-proof-2.log"
  let second = proof_boot(argv, outputs, 2)?
  let proved = try {
    maintained_guest_wait_for(console2, ok_marker, 420)
    fail_if_bad(console2)
    let output = console2.read_bytes()?
    assert maintained_guest_saw(output, logger_ok_marker), "supervised syslog did not report running"
    assert maintained_guest_saw(output, dhcp_ok_marker), "supervised dhcpc did not report a bound lease"
    assert maintained_guest_saw(output, f"{boot_marker_count} 2"), "boot marker log did not accumulate across the reboot"
    assert maintained_guest_saw(output, "LAPUTA_MAINTAINED_EVENTS_OK"), "the scanner's event log did not survive the reboot"
    let _ = maintained_guest_validate_marker(console2, "current", 1, "")?
    print "PASS proof: identity survived the reboot with logger and dhcp supervised"
  }
  second.cancel(signal: "TERM", kill_after: 120s)
  proved?
}

proc activation_summary(generations: Path) -> Result[ActivationSummary] {
  json.decode(drill_fixture("status", [f"{generations}"])?)?.require()?
}

proc fallback_mode() {
  let outputs = maintained_guest_outputs()?
  let lease = build_store.lease_path(fp"{outputs}/current/disk.img")?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let generations = fp"{outputs}/generations"
  remove_state(outputs)
  maintained_guest_ensure_state_image(outputs)
  generations.mkdir()
  let _ = drill_fixture("setup", [f"{generations}"])?
  for attempt in [1, 2] {
    let argv = maintained_guest_boot_argv(true)?
    let console = fp"{outputs}/maintained-fallback-{attempt}.log"
    let guest = maintained_guest_launch(argv, console, fp"{outputs}/maintained-fallback-{attempt}.qemu.log")?
    # The guest's first boot asks for a reboot; a later one reports success and stays up.
    let booted = try {
      let _ = wait_for_any(console, [ready_marker, ok_marker], 420)?
      fail_if_bad(console)?
    }
    guest.cancel(signal: "KILL")
    booted?
    print f"PASS fallback: power cut during pending boot {attempt}"
  }

  let record = activation_summary(generations)?
  assert record.pending == "b" and record.attempts == 2 and record.serial == 2, json.encode(record)?
  let argv = maintained_guest_boot_argv(true)?
  let console = fp"{outputs}/maintained-fallback-3.log"
  let guest = maintained_guest_launch(argv, console, fp"{outputs}/maintained-fallback-3.qemu.log")?
  let fell_back = try {
    maintained_guest_wait_for(console, ok_marker, 420)
    fail_if_bad(console)
    let output = console.read_bytes()?
    assert maintained_guest_saw(output, health_marker), "health report missing on the fallback boot"
    let marker = maintained_guest_validate_marker(console, "a", record.serial, "b")?
    let names = [service.name for service in marker.services]
    assert "logger" in names and "oxish" in names and "dhcp-eth0" in names, names.join(",")
    assert maintained_guest_saw(output, f"{boot_marker_count} 3"), "boot marker log did not accumulate the failed boots"
    print f"PASS fallback: logs name failed generation b with service history: {json.encode(marker.services)?}"
  }
  guest.cancel(signal: "TERM", kill_after: 120s)
  fell_back?
  let final = activation_summary(generations)?
  assert final.pending == null and final.current == "a", json.encode(final)?
  print f"PASS fallback: activation record rests on a with pending cleared: {json.encode(final)?}"
}

proc firewall_mode() {
  let outputs = maintained_guest_outputs()?
  let lease = build_store.lease_path(fp"{outputs}/current/disk.img")?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let broken: List[BrokenRuleset] = [
    {name: "missing", ruleset: MissingRuleset},
    {name: "invalid", ruleset: InvalidRuleset},
  ]
  for {name, ruleset} in broken {
    remove_state(outputs)
    maintained_guest_ensure_state_image(outputs, ruleset:)
    let console = fp"{outputs}/maintained-firewall-{name}.log"
    let argv = maintained_guest_boot_argv(false)?
    let guest = maintained_guest_launch(
      argv,
      console,
      fp"{outputs}/maintained-firewall-{name}.qemu.log",
      extra_cmdline: " LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1 LAPUTA_FIREWALL_FAILURE_PROOF=1",
    )?
    let held = try {
      maintained_guest_wait_for(console, firewall_ok_marker, 420)
      fail_if_bad(console)
      let output = console.read_bytes()?
      assert ! maintained_guest_saw(output, ok_marker) and ! maintained_guest_saw(output, ready_marker), "a guest without a loadable ruleset reached the identity proof"
      maintained_guest_wait_exit(guest, 120s)
      print f"PASS firewall: {name} ruleset left the firewall failed and oxish down, then the guest powered itself off"
    }
    guest.cancel(signal: "TERM", kill_after: 60s)
    held?
  }
}

proc run_mode(argv: List[Str]) {
  if "--proof" in argv {
    proof_mode()?
  } else if "--fallback" in argv {
    fallback_mode()?
  } else if argv.len() == 2 and argv[0] == "--state-disk" {
    maintained_guest_ensure_state_image(path.absolute(Path(argv[1]))?)
  } else if "--firewall" in argv {
    firewall_mode()?
  } else {
    fail "usage: maintained_guest.xsh --proof | --fallback | --firewall | --state-disk DIR"
  }
}

proc main(...argv: List[Str]) {
  if let Err(problem) = try { run_mode(argv)? } {
    eprint $problem.message
    exit 1
  }
}
