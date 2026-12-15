##! Prove scheduled, quiesced, checked, retained backups and a receipt-bound restore.
##!
##! The test boots the rebuilt qemu-maintained generation twice. The first boot runs
##! the shipped backup runner from a laputa-timers interval job against a fixture
##! repository on an attached disk; the second boot restores the snapshot named by
##! the newest receipt onto a blank disk and verifies the quiesced state. It reuses
##! the restore-drill provisioning, launch, and serial helpers.
use guest_drill
use restore_drill
use system.timers

const STATE_MKFS_SIZE = "256M"
const BACKUP_SIZE = "768M"
const BLANK_SIZE = "256M"
const KEEP_LAST = 3
const PROOF_RUNS = 5
const PROOF_INTERVAL_MS = 10000
const FAIL_INTERVAL_MS = 8000
const DAILY_HOUR = 3
const DAILY_MINUTE = 17

const AGENT_READY = "LAPUTA_BACKUP_AGENT_READY"
const AGENT_FAILED = "LAPUTA_BACKUP_AGENT_FAILED"
const RESTORE_OK = "BACKUP_RESTORE_OK"
const RESTORE_FAILED = "BACKUP_RESTORE_FAILED"
const FAILED = "LAPUTA_MAINTAINED_PROOF_FAILED"

const WRITER = r"""#!/usr/bin/xsh
proc main(log_path: Str, pid_path: Str) {
  let log = Path(log_path)
  let pid = Path(pid_path)
  pid.write(f"{process.current_pid()?}\n")?
  var count = 0
  loop {
    let current = if log.exists()? { log.read_text()? } else { "" }
    log.write(current + f"tick {count}\n")?
    count += 1
    time.sleep(50ms)?
  }
}
main(@args)?
"""

const QUIESCE = r"""#!/usr/bin/xsh
proc console(text: Str) {
  p"/dev/console".write(text + "\n")
}
proc main() {
  var waited = 0
  while ! p"/etc/oxish/host_ed25519_key".exists()? and waited < 30000 {
    time.sleep(100ms)?
    waited += 100
  }
  guard p"/etc/oxish/host_ed25519_key".exists()? else { fail "no host key before backup" }
  waited = 0
  while ! p"/var/lib/backup-proof/writer.pid".exists()? and waited < 30000 {
    time.sleep(100ms)?
    waited += 100
  }
  guard p"/var/lib/backup-proof/writer.pid".exists()? else { fail "the proof writer did not start" }
  let pid = p"/var/lib/backup-proof/writer.pid".read_text()?.trim().parse_int()?
  process.kill(pid, signal: "STOP")?
  time.sleep(200ms)?
  let status = process.run(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/backup-quiesce.xsh", "stop", "logger", "dhcp-eth0", "--timeout-ms", "20000"],
  ))?
  guard status.ok else { fail "the shipped quiesce hook failed" }
  let lines = p"/var/lib/backup-proof/writer.log".read_text()?.lines() |> where .trim() != "" |> collect
  guard ! lines.is_empty() else { fail "the proof writer wrote no state" }
  let identity = [
    p"/etc/oxish/host_ed25519_key",
    p"/etc/oxish/accounts",
    p"/etc/passwd",
    p"/etc/group",
    p"/etc/shadow",
    p"/etc/hostname",
    p"/etc/laputa/first-boot/applied",
  ]
  var manifest = ""
  for item in identity {
    guard item.exists()? else { fail f"identity file is missing: {item.display()}" }
    manifest += f"{hash.sha256(item)?.hex()}  {item.display()}\n"
  }
  p"/var/lib/backup-proof/identity-hashes.txt".write(manifest)?
  let record = {
    state: "quiesced",
    writer_lines: lines.len(),
    logger: "down",
    dhcp: "down",
    wall_ms: time.now(),
  }
  p"/var/lib/backup-proof/quiesce.json".write(json.encode(record)? + "\n")?
  console(f"BACKUP_PROOF_QUIESCED writer_lines={lines.len()}")
}
main()?
"""

const RELEASE = r"""#!/usr/bin/xsh
proc main() {
  let status = process.run(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/backup-quiesce.xsh", "start", "logger", "dhcp-eth0", "--timeout-ms", "20000"],
  ))?
  guard status.ok else { fail "the shipped release hook failed" }
  let pid = p"/var/lib/backup-proof/writer.pid".read_text()?.trim().parse_int()?
  process.kill(pid, signal: "CONT")?
  p"/var/lib/backup-proof/release.log".write(f"released wall_ms={time.now()}\n")?
}
main()?
"""

const MOUNT_HOOK = r"""#!/bin/xsh
proc main() {
  p"/mnt".mkdir()
  p"/mnt/backup".mkdir()
  var waited = 0
  while ! p"/dev/vdc".exists()? and waited < 10000 {
    time.sleep(100ms)?
    waited += 100
  }
  guard p"/dev/vdc".exists()? else {
    p"/dev/console".write("BACKUP_MOUNT_FAILED no /dev/vdc\n")
    fail "the backup disk did not appear"
  }
  linux.mount(b"/dev/vdc", p"/mnt/backup", fstype: "ext4", options: ["nosuid", "nodev"])
  guard p"/mnt/backup/keys/password".exists()? else {
    p"/dev/console".write("BACKUP_MOUNT_FAILED no fixture key\n")
    fail "the backup disk is not mounted"
  }
  p"/mnt/backup/home".mkdir()
  p"/dev/console".write("BACKUP_MOUNT_OK\n")
}
main()?
"""

const RESTORE_HOOK = r"""#!/bin/xsh
proc main() {
  let cmdline = p"/proc/cmdline".read_text()?
  if "LAPUTA_BACKUP_RESTORE=1" in cmdline {
    let status = process.run(process.command_argv(
      p"/usr/bin/xsh",
      ["xsh", "/etc/laputa/backup-restore/restore.xsh"],
      cwd: p"/",
    ))?
    if ! status.ok {
      p"/dev/console".write("BACKUP_RESTORE_FAILED boot hook\n")
    }
  }
}
main()?
"""

const INIT_HOOK = r"""#!/bin/xsh
proc main() {
  let status = process.run(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/backup.xsh", "init", "--config", "/etc/laputa/backup-proof.json"],
    cwd: p"/",
  ))?
  if status.ok {
    p"/dev/console".write("BACKUP_INIT_OK\n")
  } else {
    p"/dev/console".write("BACKUP_INIT_FAILED\n")
  }
}
main()?
"""

const WRITER_HOOK = r"""#!/bin/xsh
let _ = unix.spawn_process_group(process.command_argv(
  p"/usr/bin/xsh",
  ["/usr/bin/xsh", "/etc/laputa/backup-proof/writer.xsh", "/var/lib/backup-proof/writer.log", "/var/lib/backup-proof/writer.pid"],
))?
"""

const AGENT_HOOK = r"""#!/bin/xsh
let _ = unix.spawn_process_group(process.command_argv(
  p"/usr/bin/xsh",
  ["/usr/bin/xsh", "/etc/laputa/backup-proof/agent.xsh"],
))?
"""

type Retries = {max: Int, delay_ms: Int}
type TimerDocument = {name: Str, schedule: Record, command: List[Str], timeout_ms: Int, retries: Retries?}

pure fixture(drill: guest_drill.Drill, name: Str) -> Path {
  fp"{drill.root}/tests/integration/fixtures/{name}"
}

pure agent_fixture(drill: guest_drill.Drill) -> Path {
  fixture(drill, "backup_schedule_agent.xsh")
}

pure restore_fixture(drill: guest_drill.Drill) -> Path {
  fixture(drill, "backup_restore_guest.xsh")
}

pure profile_file(drill: guest_drill.Drill, name: Str) -> Path {
  fp"{drill.root}/profiles/qemu-maintained/etc/laputa/{name}"
}

proc require_prerequisites(drill: guest_drill.Drill) [fs, process, env, error] {
  var missing = guest_drill.missing_requirements([
    {name: "xsh", path: drill.xsh},
    {name: "core", path: drill.core},
    {name: "bundle", path: drill.bundle},
    {name: "kernel", path: fp"{drill.bundle}/vmlinuz"},
    {name: "disk", path: fp"{drill.bundle}/disk.img"},
    {name: "agent fixture", path: agent_fixture(drill)},
    {name: "restore fixture", path: restore_fixture(drill)},
    {name: "apply fixture", path: guest_drill.apply_fixture(drill)},
    {name: "profile job", path: profile_file(drill, "timers/jobs.d/backup.json")},
    {name: "daily-sync job", path: profile_file(drill, "timers/jobs.d/daily-sync.json")},
    {name: "profile config", path: profile_file(drill, "backup.json")},
    {name: "mkfs.ext4", path: p"/sbin/mkfs.ext4"},
    {name: "qemu-system-x86_64", path: process.which("qemu-system-x86_64") ?? p"/nonexistent"},
    {name: "kvm", path: p"/dev/kvm"},
  ])?
  missing += guest_drill.host_arch_problem()?
  guest_drill.skip_if_missing(missing)
}

proc stage_base(drill: guest_drill.Drill, staging: Path) [fs, process, error] {
  guest_drill.stage_base(drill, staging, [
    {path: "var/lib/dhcpc", mode: 0o700},
    {path: "var/lib/laputa", mode: 0o755},
    {path: "var/lib/laputa-timers", mode: 0o755},
    {path: "var/lib/backup-proof", mode: 0o755},
    {path: "var/log", mode: 0o755},
  ])
}

proc write_timer_job(jobs: Path, document: TimerDocument) [fs, error] {
  let base = {
    format: "laputa-timer-job-1",
    name: document.name,
    schedule: document.schedule,
    command: document.command,
    timeout_ms: document.timeout_ms,
    overlap: "skip",
    missed: "skip",
  }
  let text = if document.retries == null {
    json.encode(base, pretty: true)?
  } else {
    json.encode({...base, retries: document.retries}, pretty: true)?
  }
  fp"{jobs}/{document.name}.json".write(text + "\n")
}

proc write_jobs(drill: guest_drill.Drill, staging: Path) [fs, process, error] {
  let jobs = fp"{staging}/etc/laputa/timers/jobs.d"
  jobs.mkdir()
  guest_drill.copy_mode(profile_file(drill, "timers/jobs.d/backup.json"), fp"{jobs}/backup.json")
  guest_drill.copy_mode(profile_file(drill, "timers/jobs.d/daily-sync.json"), fp"{jobs}/daily-sync.json")
  write_timer_job(jobs, {
    name: "backup-proof",
    schedule: {kind: "interval", every_ms: PROOF_INTERVAL_MS},
    command: ["/usr/bin/xsh", "/usr/lib/laputa/backup.xsh", "run", "--config", "/etc/laputa/backup-proof.json"],
    timeout_ms: 120000,
    retries: null,
  })
  write_timer_job(jobs, {
    name: "backup-fail",
    schedule: {kind: "interval", every_ms: FAIL_INTERVAL_MS},
    command: ["/usr/bin/xsh", "/usr/lib/laputa/backup.xsh", "run", "--config", "/etc/laputa/backup-fail.json"],
    timeout_ms: 30000,
    retries: {max: 1, delay_ms: 200},
  })
  let cancel = fp"{staging}/var/lib/laputa-timers/cancel/backup"
  cancel.parent().mkdir()
  cancel.write("cancelled\n")
}

proc write_configs(drill: guest_drill.Drill, staging: Path) [fs, error] {
  var proof = json.read(profile_file(drill, "backup.json"))?
  proof = json.set(proof, ["sources"], ["/etc", "/home", "/var"])?
  proof = json.set(proof, ["retention"], {keep_last: KEEP_LAST})?
  proof = json.set(proof, ["quiesce"], {command: ["/usr/bin/xsh", "/etc/laputa/backup-proof/quiesce.xsh"], timeout_ms: 60000})?
  proof = json.set(proof, ["release"], {command: ["/usr/bin/xsh", "/etc/laputa/backup-proof/release.xsh"], timeout_ms: 60000})?
  let text = json.encode(proof, pretty: true)? + "\n"
  fp"{staging}/etc/laputa/backup.json".write(text)
  fp"{staging}/etc/laputa/backup-proof.json".write(text)
  let failing = {
    format: "laputa-backup-config-1",
    repository: "/mnt/backup/fail-repo",
    password_file: "/mnt/backup/keys/missing",
    sources: ["/etc", "/home", "/var"],
    exclude_if_present: ".no-backup",
    retention: {keep_last: KEEP_LAST},
    rustic: "/usr/bin/rustic",
  }
  fp"{staging}/etc/laputa/backup-fail.json".write(json.encode(failing, pretty: true)? + "\n")
}

proc write_scripts(drill: guest_drill.Drill, staging: Path) [fs, error] {
  let directory = fp"{staging}/etc/laputa/backup-proof"
  directory.mkdir()
  guest_drill.write_executable(fp"{directory}/writer.xsh", WRITER)
  guest_drill.write_executable(fp"{directory}/quiesce.xsh", QUIESCE)
  guest_drill.write_executable(fp"{directory}/release.xsh", RELEASE)
  guest_drill.write_executable(fp"{directory}/agent.xsh", agent_fixture(drill).read_text()?)
  let hooks = fp"{staging}/etc/rc.d"
  hooks.mkdir()
  guest_drill.write_executable(fp"{hooks}/95-backup-mount.boot", MOUNT_HOOK)
  guest_drill.write_executable(fp"{hooks}/96-backup-init.boot", INIT_HOOK)
  guest_drill.write_executable(fp"{hooks}/97-backup-writer.boot", WRITER_HOOK)
  guest_drill.write_executable(fp"{hooks}/98-backup-agent.boot", AGENT_HOOK)
}

proc backup_state(drill: guest_drill.Drill, scratch: Path) [fs, process, env, error] -> Result[Path] {
  let staging = fp"{scratch}/backup-staging"
  stage_base(drill, staging)
  write_jobs(drill, staging)
  write_configs(drill, staging)
  write_scripts(drill, staging)
  guest_drill.apply_state(drill, staging)
  let image = fp"{scratch}/backup-state.ext4"
  guest_drill.build_state_image(drill, staging, image)
  Ok(image)
}

proc format_disk(staging: Path, image: Path, size: Str) [fs, process, error] {
  run /sbin/mkfs.ext4 "-q" "-F" "-d" $staging $image $size
  image.chmod(0o600)
  staging.remove()
}

proc restore_state(drill: guest_drill.Drill, scratch: Path) [fs, process, error] -> Result[Path] {
  let staging = fp"{scratch}/restore-staging"
  stage_base(drill, staging)
  let directory = fp"{staging}/etc/laputa/backup-restore"
  directory.mkdir()
  guest_drill.write_executable(fp"{directory}/restore.xsh", restore_fixture(drill).read_text()?)
  let hooks = fp"{staging}/etc/rc.d"
  hooks.mkdir()
  guest_drill.write_executable(fp"{hooks}/99-backup-restore.boot", RESTORE_HOOK)
  let image = fp"{scratch}/restore-state.ext4"
  format_disk(staging, image, STATE_MKFS_SIZE)
  Ok(image)
}

proc backup_disk(scratch: Path, password: Str) [fs, process, error] -> Result[Path] {
  let staging = fp"{scratch}/backup-disk-staging"
  let keys = fp"{staging}/keys"
  keys.mkdir()
  keys.chmod(0o700)
  fp"{keys}/password".write(password + "\n", mode: 0o600)
  fp"{keys}/password".chmod(0o600)
  fp"{staging}/home".mkdir()
  let image = fp"{scratch}/backup.ext4"
  format_disk(staging, image, BACKUP_SIZE)
  Ok(image)
}

proc blank_disk(scratch: Path) [fs, process, error] -> Result[Path] {
  let staging = fp"{scratch}/blank-staging"
  staging.mkdir()
  let image = fp"{scratch}/blank.ext4"
  format_disk(staging, image, BLANK_SIZE)
  Ok(image)
}

proc repository_password() [fs, net, process, error] -> Result[Str] {
  let fd = unix.open_fd(p"/dev/urandom")?
  defer unix.close_fd(fd)
  Ok("fixture-" + unix.read_fd(fd, 32)?.sha256().hex()[0..32])
}

proc observation(agent: Int) [net, process, error] -> Result[Any] {
  guest_drill.agent_request(agent, {op: "status"})
}

proc scheduler_log(value: Any) [error] -> Result[Str] {
  Ok(json.get(value, ["scheduler_log"], "").require(Str) ?? "")
}

proc job_now(agent: Int, name: Str) [net, process, error] -> Result[timers.TimerStatusJob] {
  guest_drill.timers_job(guest_drill.timers_status(agent)?, name)
}

proc wait_scheduler(agent: Int) [net, process, time, error] {
  let outcome = retry backoff 200ms..200ms within 300s {
    let service = json.get(observation(agent)?, ["service"], null)
    assert service != null and json.get(service, ["state"], null) == "running" and json.get(service, ["ready"], null) == true and (json.get(service, ["pid"], 0).require(Int) ?? 0) > 0, f"service {json.encode(service)?}"
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out("laputa-timers running", last)) }
}

proc wait_cancelled(agent: Int, name: Str) [net, process, time, error] -> Result[timers.TimerStatusJob] {
  let outcome = retry backoff 200ms..200ms within 15s {
    let item = job_now(agent, name)?
    assert item.state == "cancelled", f"state {item.state}"
    item
  }
  let held = outcome ?? { |last| return Err(guest_drill.timed_out(f"{name} cancelled", last)) }
  Ok(held)
}

proc snapshot_ids(listing: Any) [error] -> Result[List[Str]] {
  let entries = listing.require(List[Any]) ?? [listing]
  let ids: List[Str] = collect {
    for entry in entries {
      let grouped = json.get(entry, ["snapshots"], null)
      if grouped != null {
        for snapshot in grouped.require(List[Any])? {
          yield json.get(snapshot, ["id"], null).require(Str)?
        }
      } else {
        yield json.get(entry, ["id"], null).require(Str)?
      }
    }
  }
  Ok(ids)
}

proc agent_snapshots(agent: Int) [net, process, error] -> Result[List[Str]] {
  let reply = guest_drill.agent_request(agent, {op: "snapshots"})?
  assert json.get(reply, ["exit"], null) == 0, f"rustic snapshots failed: {json.encode(reply)?}"
  snapshot_ids(json.decode(json.get(reply, ["stdout"], "").require()?)?)
}

pure attempt_numbers(text: Str) -> Result[List[Int]] {
  var attempts = [
    token.split("=", maxsplit: 1)[1] as Int
    for line in text.lines()
    if "name=backup-fail" in line and ("event=job-finish" in line or "event=job-retry" in line)
    for token in line.words()
    if token.starts_with("attempt=")
  ]
  Ok(attempts)
}

pure int_list(values: List[Int]) -> Str {
  "[" + [f"{value}" for value in values].join(", ") + "]"
}

proc scheduled_checks(console: Path, control: Path, expected_daily: Int) [fs, net, process, time, error] -> Result[Str] {
  guest_drill.wait_console(console, AGENT_READY, 420, [AGENT_FAILED, FAILED])
  let agent = guest_drill.agent_connect(control)?
  defer unix.close_fd(agent)
  guest_drill.agent_ping(agent)
  guest_drill.log("guest control agent answered")
  wait_scheduler(agent)
  assert json.get(observation(agent)?, ["receipt"], null) == null, "a receipt existed before the first backup"
  let value = guest_drill.timers_status(agent)?
  assert value.invalid.is_empty(), f"invalid job definitions: {json.encode(value.invalid)?}"
  for name in ["backup", "backup-proof", "backup-fail", "daily-sync"] {
    let _ = guest_drill.timers_job(value, name)?
  }
  let shipped = guest_drill.timers_job(value, "backup")?
  assert shipped.state == "cancelled", f"the shipped backup job is not cancelled: {shipped.state}"
  let daily = guest_drill.timers_job(value, "daily-sync")?
  assert daily.next.wall_ms == expected_daily, f"the shipped daily-sync next is {json.encode(daily.next)?} not {expected_daily}"
  print f"PASS armed: shipped backup cancelled, daily-sync next={expected_daily}"

  let counting = retry backoff 200ms..200ms within 60s {
    let item = job_now(agent, "backup-fail")?
    assert item.counts.failures >= 2 and item.last.outcome == "failed", f"failures {item.counts.failures} last {item.last.outcome}"
    item
  }
  let failing = counting ?? { |last| return Err(guest_drill.timed_out("the failing backup to be counted", last)) }
  let attempts = scheduler_log(observation(agent)?)? |> attempt_numbers(_)?
  assert !attempts.is_empty(), "the failing backup produced no start lines"
  var highest = 0
  for attempt in attempts {
    if attempt > highest {
      highest = attempt
    }
  }
  assert highest == 2, f"the failing backup was not bounded to two attempts: {int_list(attempts)}"
  assert failing.last.exit_code != null and failing.last.exit_code != 0, f"the failing backup recorded no nonzero exit: {json.encode(failing.last)?}"
  let _ = guest_drill.timers_command(agent, ["cancel", "backup-fail"])?
  let held_failures = wait_cancelled(agent, "backup-fail")?.counts.failures
  time.sleep(time.millis(FAIL_INTERVAL_MS * 5 / 2))
  let later = job_now(agent, "backup-fail")?
  assert later.counts.failures == held_failures, f"a cancelled failing backup kept retrying: {held_failures} -> {later.counts.failures}"
  let shown = if attempts.len() > 6 { attempts[..6] } else { attempts }
  print f"PASS failure: attempts={int_list(shown)} failures={held_failures} bounded and stopped after cancel"

  let proving = retry backoff 200ms..200ms within 360s {
    let item = job_now(agent, "backup-proof")?
    assert item.counts.runs >= PROOF_RUNS and item.state == "idle" and item.last.outcome == "ok", f"runs {item.counts.runs} state {item.state} last {item.last.outcome}"
    item
  }
  let proof = proving ?? { |last| return Err(guest_drill.timed_out("the scheduled backups and pruning", last)) }
  assert proof.last.outcome == "ok", f"the scheduled backup last outcome is {json.encode(proof.last)?}"
  let _ = guest_drill.timers_command(agent, ["cancel", "backup-proof"])?
  let _ = wait_cancelled(agent, "backup-proof")?
  time.sleep(2s)

  let observed = observation(agent)?
  let receipt = json.get(observed, ["receipt"], null)
  assert receipt != null, "the scheduled backup wrote no receipt: null"
  let _ = receipt.require(Record)?
  assert json.get(receipt, ["format"], null) == "laputa-backup-receipt-1", f"the receipt format is {json.encode(json.get(receipt, ["format"], null))?}"
  assert json.get(receipt, ["check", "ok"], null) == true, f"the receipt records no check: {json.encode(json.get(receipt, ["check"], null))?}"
  let snapshot = json.get(receipt, ["snapshot_id"], "").require(Str) ?? ""
  assert snapshot.byte_len() == 64, f"the receipt snapshot id is malformed: {json.encode(json.get(receipt, ["snapshot_id"], null))?}"
  let kept = json.get(receipt, ["kept_snapshot_ids"], []).require(List[Str]) ?? []
  assert kept.len() == KEEP_LAST, f"the receipt retains {kept.len()} snapshots, not {KEEP_LAST}: {kept.join(", ")}"
  assert json.get(receipt, ["keep_last"], null) == KEEP_LAST, f"the receipt policy is {json.encode(json.get(receipt, ["keep_last"], null))?}"
  assert snapshot in kept, "the receipt snapshot is outside its retained set"
  let listed = agent_snapshots(agent)?
  assert listed.len() == KEEP_LAST, f"pruning left {listed.len()} snapshots, not {KEEP_LAST}: {listed.join(", ")}"
  let listed_sorted = listed |> sort-by .
  let kept_sorted = kept |> sort-by .
  assert listed_sorted == kept_sorted, f"the receipt retained ids differ from the repository: {kept.join(", ")} vs {listed.join(", ")}"
  assert snapshot in listed, "the receipt snapshot is absent from the repository"
  let quiesce = json.get(observed, ["quiesce"], null)
  assert quiesce != null, "the backup wrote no quiesce marker"
  assert json.get(quiesce, ["logger"], null) == "down" and json.get(quiesce, ["dhcp"], null) == "down", f"the backup was not quiesced: {json.encode(quiesce)?}"
  let writer_lines = json.get(quiesce, ["writer_lines"], 0).require(Int)?
  assert writer_lines > 0, f"the quiesce marker recorded no writer state: {json.encode(quiesce)?}"
  let logged = scheduler_log(observed)?
  assert "event=backup-check" in logged, "the scheduler log does not record the repository check"
  assert f"event=backup-finish job=backup-proof outcome=ok snapshot={snapshot}" in logged, "the scheduler log does not record the successful snapshot"
  print f"PASS scheduled: runs={proof.counts.runs} snapshot={snapshot} kept={listed.len()} quiesced_writer_lines={writer_lines} check=ok"
  Ok(snapshot)
}

proc assert_console_without(console: Path, marker: Str) [fs, error] {
  if console.exists() and guest_drill.console_contains(console.read_bytes()?, marker) {
    fail f"guest reported {marker}; inspect {console}"
  }
}

proc phase_scheduled(drill: guest_drill.Drill, scratch: Path, state: Path, backup: Path, expected_daily: Int) [fs, net, process, env, time, error] -> Result[Str] {
  let image = restore_drill.restore_drill_state_image()?
  restore_drill.restore_drill_install_state(state, image)
  image.chmod(0o600)
  let sockets = guest_drill.socket_dir(drill)?
  sockets.mkdir()
  let control = fp"{sockets}/control.sock"
  control.remove()
  let console = fp"{scratch}/scheduled-console.log"
  var argv = restore_drill.restore_drill_boot_base_argv(drill.xsh)?
  argv += [
    "-chardev", f"socket,id=ctl,path={control},server=on,wait=off",
    "-device", "virtio-serial-pci",
    "-device", "virtserialport,chardev=ctl,name=laputa-ctl",
  ]
  let guest = restore_drill.restore_drill_launch(argv, console, fp"{scratch}/scheduled.qemu.log", extra_drives: [{id: "backup", image: backup}], strip_proof_flag: true)?
  let outcome = try { scheduled_checks(console, control, expected_daily)? }
  guest.cancel(signal: "TERM", kill_after: 15s)
  assert_console_without(console, FAILED)
  outcome
}

proc restore_checks(console: Path, snapshot: Str) [fs, process, time, error] {
  guest_drill.wait_console(console, RESTORE_OK, 420, [RESTORE_FAILED, FAILED])
  let text = console.read_bytes()?
  for marker in ["BACKUP_RESTORE_IDENTITY_OK", "BACKUP_RESTORE_QUIESCE_OK"] {
    assert guest_drill.console_contains(text, marker)?, f"the restore reported no {marker}"
  }
  assert guest_drill.console_contains(text, snapshot)?, "the restored snapshot is not the receipt snapshot"
  restore_drill.restore_drill_fail_if_bad(console)
  print f"PASS restore: blank disk carries snapshot={snapshot} with quiesced state"
}

proc phase_restore(drill: guest_drill.Drill, scratch: Path, state: Path, backup: Path, blank: Path, snapshot: Str) [fs, process, env, time, error] {
  let image = restore_drill.restore_drill_state_image()?
  restore_drill.restore_drill_install_state(state, image)
  image.chmod(0o600)
  let console = fp"{scratch}/restore-console.log"
  let guest = restore_drill.restore_drill_launch(
    restore_drill.restore_drill_boot_base_argv(drill.xsh)?,
    console,
    fp"{scratch}/restore.qemu.log",
    extra_cmdline: " LAPUTA_BACKUP_RESTORE=1",
    extra_drives: [{id: "backup", image: backup}, {id: "blank", image: blank}],
    strip_proof_flag: true,
  )?
  let outcome = try { restore_checks(console, snapshot)? }
  guest.cancel(signal: "TERM", kill_after: 15s)
  assert_console_without(console, RESTORE_FAILED)
  outcome?
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let scratch = guest_drill.scratch_dir(drill, "backup-schedule.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  let state = backup_state(drill, scratch)?
  let skeleton = restore_state(drill, scratch)?
  let backup = repository_password()? |> backup_disk(scratch, _)?
  let blank = blank_disk(scratch)?
  let expected_daily = guest_drill.next_daily_ms(DAILY_HOUR, DAILY_MINUTE, time.now())?
  let snapshot = phase_scheduled(drill, scratch, state, backup, expected_daily)?
  phase_restore(drill, scratch, skeleton, backup, blank, snapshot)
  print "PASS scheduled-backup: timer job, quiescence, check, retention, receipt-bound restore"
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, guest_drill.DRILL_OPTIONS, command: "backup_schedule.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      p"",
      options.keep,
    )?
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
