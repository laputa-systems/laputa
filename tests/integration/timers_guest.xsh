##! Prove the supervised timer scheduler on the maintained qemu-maintained image.
##!
##! One virtio-serial agent, installed only on the disposable state disk, drives
##! the guest. The test runs a short-interval job and a bounded-retry job, cancels
##! and resumes a job, pauses the VM through QMP, flushes state before a cold
##! boot, restarts the scheduler through xinit, and reads the same status through
##! the existing remote program. It exercises only the state disk; the immutable
##! generation is unchanged.
use guest_drill
use system.timers

const INTERVAL_MS = 3000
const FAIL_INTERVAL_MS = 4000
const PAUSE_SECONDS = 20
const POST_PAUSE_WINDOW = 7
const DAILY_HOUR = 3
const DAILY_MINUTE = 17
const TIMER_LOG_DIR = "/var/lib/timers-proof"

const PROBE = r"""#!/usr/bin/xsh
proc main(target: Str) [fs, env, error] {
  let name = e"LAPUTA_TIMER_NAME" ?? "?"
  let attempt = e"LAPUTA_TIMER_ATTEMPT" ?? "?"
  let missed = e"LAPUTA_TIMER_MISSED" ?? "?"
  let scheduled = e"LAPUTA_TIMER_SCHEDULED_WALL_MS" ?? "?"
  let started = e"LAPUTA_TIMER_START_WALL_MS" ?? "?"
  let boot = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
  let line = f"{name} attempt={attempt} missed={missed} scheduled={scheduled} started={started} boot={boot}\n"
  let file = Path(target)
  let current = if file.exists()? { file.read_text()? } else { "" }
  file.write(current + line)?
}
"""

const FAIL = r"""#!/usr/bin/xsh
proc main(target: Str) [fs, env, error] {
  let name = e"LAPUTA_TIMER_NAME" ?? "?"
  let attempt = e"LAPUTA_TIMER_ATTEMPT" ?? "?"
  let missed = e"LAPUTA_TIMER_MISSED" ?? "?"
  let scheduled = e"LAPUTA_TIMER_SCHEDULED_WALL_MS" ?? "?"
  let started = e"LAPUTA_TIMER_START_WALL_MS" ?? "?"
  let line = f"{name} attempt={attempt} missed={missed} scheduled={scheduled} started={started}\n"
  let file = Path(target)
  let current = if file.exists()? { file.read_text()? } else { "" }
  file.write(current + line)?
  fail "intentional failure"
}
"""

type Reply = {exit: Int, stdout: Str, stderr: Str}

type Seen = {
  service: Any,
  boot_id: Str,
  wall_ms: Int,
  boot_ns: Int,
  interval_log: Str,
  calendar_log: Str,
  failing_log: Str,
  cancel_marker: Bool,
  scheduler_log: Str,
}

type Envelope = {protocol: Str, ok: Bool, result: Any}

type RemoteResult = {exit_code: Int, stdout_b64: Str, stderr_b64: Str}

type Retries = {max: Int, delay_ms: Int}

type Provisioned = {state: Path, calendar_ms: Int, daily_next: Int}

type Carried = {boot_id: Str, interval: timers.TimerStatusJob, calendar_next: Int?, daily_next: Int?}

pure remote_program(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/system/remote_guest.xsh"
}

pure profile_job(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/profiles/qemu-maintained/etc/laputa/timers/jobs.d/daily-sync.json"
}

pure agent_fixture(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/tests/integration/fixtures/timers_guest_agent.xsh"
}

proc require_prerequisites(drill: guest_drill.Drill) [fs, process, env, error] {
  var missing = guest_drill.missing_requirements(
    [
      {name: "xsh", path: drill.xsh},
      {name: "core", path: drill.core},
      {name: "bundle", path: drill.bundle},
      {name: "kernel", path: fp"{drill.bundle}/vmlinuz"},
      {name: "disk", path: fp"{drill.bundle}/disk.img"},
      {name: "agent fixture", path: agent_fixture(drill)},
      {name: "apply fixture", path: guest_drill.apply_fixture(drill)},
      {name: "remote program", path: remote_program(drill)},
      {name: "profile job", path: profile_job(drill)},
      @guest_drill.host_requirements()?,
    ],
  )?
  missing += guest_drill.host_arch_problem()?
  guest_drill.skip_if_missing(missing)
}

proc write_job(jobs: Path, name: Str, schedule: Any, script: Str, retries: Retries? = null) [fs, error] {
  let base = {
    format: "laputa-timer-job-1",
    name,
    schedule,
    command: ["/usr/bin/xsh", f"/etc/laputa/timers/{script}.xsh", f"{TIMER_LOG_DIR}/{name}.log"],
    timeout_ms: 10000,
    overlap: "skip",
    missed: "coalesce",
  }
  let document = if retries == null {
    json.encode(base, pretty: true)?
  } else {
    json.encode({...base, retries}, pretty: true)?
  }
  fp"{jobs}/{name}.json".write(document + "\n")
}

proc provision_state(drill: guest_drill.Drill, scratch: Path) [fs, process, env, time, error] -> Result[Provisioned] {
  let staging = fp"{scratch}/state-staging"
  let state = fp"{scratch}/state.ext4"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/lib/laputa-timers", mode: 0o755},
      {path: "var/lib/timers-proof", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )

  let timer_root = fp"{staging}/etc/laputa/timers"
  let jobs = fp"{timer_root}/jobs.d"
  jobs.mkdir()
  guest_drill.copy_mode(profile_job(drill), fp"{jobs}/daily-sync.json")

  let now = time.now()
  let calendar_ms = (now + 900000) / 60000 * 60000
  let calendar_at = time.to_calendar(calendar_ms * 1000000, utc: true)?
  write_job(jobs, "interval", {kind: "interval", every_ms: INTERVAL_MS}, "probe")
  write_job(jobs, "calendar", {kind: "calendar", hour: calendar_at.hour, minute: calendar_at.minute}, "probe")
  write_job(jobs, "failing", {kind: "interval", every_ms: FAIL_INTERVAL_MS}, "fail", {max: 2, delay_ms: 200})
  guest_drill.write_executable(fp"{timer_root}/probe.xsh", PROBE)
  guest_drill.write_executable(fp"{timer_root}/fail.xsh", FAIL)
  guest_drill.copy_executable(agent_fixture(drill), fp"{staging}/etc/laputa/timers-agent.xsh")
  let boot_hooks = fp"{staging}/etc/rc.d"
  boot_hooks.mkdir()
  guest_drill.write_executable(
    fp"{boot_hooks}/99-timers-agent.boot",
    guest_drill.spawn_hook("/etc/laputa/timers-agent.xsh"),
  )
  guest_drill.copy_executable(remote_program(drill), fp"{staging}/etc/laputa/remote_guest.xsh")

  guest_drill.apply_state(drill, staging)
  guest_drill.build_state_image(drill, staging, state)
  Ok({state, calendar_ms, daily_next: guest_drill.next_daily_ms(DAILY_HOUR, DAILY_MINUTE, now)?})
}

proc job_now(agent: Int, name: Str) [net, process, error] -> Result[timers.TimerStatusJob] {
  guest_drill.timers_job(guest_drill.timers_status(agent)?, name)
}

pure attempt_lines(text: Str) -> Result[List[Int]] {
  var attempts = [
    token.split("=", maxsplit: 1)[1] as Int
    for line in text.lines()
    for token in line.words()
    if token.starts_with("attempt=")
  ]
  Ok(attempts)
}

pure highest(values: List[Int]) -> Int {
  var found = 0
  for value in values {
    if value > found {
      found = value
    }
  }

  found
}

pure int_list(values: List[Int]) -> Str {
  "[" + [f"{value}" for value in values].join(", ") + "]"
}

proc seen(agent: Int) [net, process, error] -> Result[Seen] {
  guest_drill.agent_request(agent, {op: "status"})?.require()
}

pure service_number(value: Seen, field: Str) -> Int {
  guard value.service != null else {
    return 0
  }
  json.get(value.service, [field], 0).require(Int) ?? 0
}

pure scheduler_up(value: Seen) -> Bool {
  guard value.service != null else {
    return false
  }
  json.get(value.service, ["state"], null) == "running" and json.get(value.service, ["ready"], null) == true and service_number(
    value,
    "pid",
  ) > 0
}

proc wait_scheduler(agent: Int) [net, process, time, error] -> Result[Seen] {
  let outcome = retry backoff 200ms..200ms within 300s {
    let value = seen(agent)?
    assert scheduler_up(value), f"service {json.encode(value.service)?}"
    value
  }
  let ready = outcome ?? { |last| return Err(guest_drill.timed_out("laputa-timers running", last)) }
  Ok(ready)
}

proc wait_runs(
  agent: Int,
  name: Str,
  above: Int,
  seconds: Duration,
  what: Str,
) [net, process, time, error] -> Result[timers.TimerStatusJob] {
  let outcome = retry backoff 200ms..200ms within seconds {
    let item = job_now(agent, name)?
    assert item.counts.runs > above, f"runs {item.counts.runs}"
    item
  }
  let found = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
  Ok(found)
}

proc debug_state(agent: Int) [net, process, error] {
  let attempt = try {
    let value = guest_drill.agent_request(agent, {op: "status"})?
    var trimmed = value
    for key in ["scheduler_log", "interval_log", "calendar_log", "failing_log"] {
      trimmed = json.remove(trimmed, [key])?
    }

    print ("DEBUG observation " + guest_drill.head_text(json.encode(trimmed)?, 4000))
    let logs = value.require(Seen)?
    print ("DEBUG scheduler log\n" + guest_drill.tail_text(logs.scheduler_log, 8000))
    print ("DEBUG interval log\n" + guest_drill.tail_text(logs.interval_log, 4000))
    print ("DEBUG failing log\n" + guest_drill.tail_text(logs.failing_log, 4000))
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc first_boot_checks(
  agent: Int,
  guest: guest_drill.Guest,
  provisioned: Provisioned,
) [net, process, time, error] -> Result[Carried] {
  let first = wait_scheduler(agent)?
  let scheduler_pid = service_number(first, "pid")
  var value = guest_drill.timers_status(agent)?
  assert value.invalid.is_empty(), f"invalid job definitions: {json.encode(value.invalid)?}"
  for name in ["interval", "calendar", "failing", "daily-sync"] {
    let _ = guest_drill.timers_job(value, name)?
  }

  let daily = guest_drill.timers_job(value, "daily-sync")?
  assert daily.next.wall_ms == provisioned.daily_next, f"shipped daily-sync next is {json.encode(daily.next)?} not {provisioned.daily_next}"
  assert daily.counts.runs == 0, f"shipped daily-sync already ran: {json.encode(daily.counts)?}"
  let calendar = guest_drill.timers_job(value, "calendar")?
  assert calendar.next.wall_ms == provisioned.calendar_ms, f"calendar next is {json.encode(calendar.next)?} not {provisioned.calendar_ms}"
  print f"PASS armed: scheduler pid={scheduler_pid} jobs=4 daily-sync next={provisioned.daily_next} calendar next={provisioned.calendar_ms}"

  let two_runs = retry backoff 200ms..200ms within 20s {
    let item = job_now(agent, "interval")?
    assert item.counts.runs >= 2 and item.last.outcome == "ok", f"runs {item.counts.runs} last {item.last.outcome}"
    item
  }
  let interval = two_runs ?? { |last| return Err(guest_drill.timed_out("two completed interval runs", last)) }
  assert interval.last.outcome == "ok", f"interval last outcome is {json.encode(interval.last)?}"
  print f"PASS interval: runs={interval.counts.runs} last={interval.last.outcome} next_in={interval.next.in_ms}ms source={interval.next.source}"

  let bounded = retry backoff 200ms..200ms within 25s {
    let text = seen(agent)?.failing_log
    assert highest(attempt_lines(text)?) >= 3, "fewer than three attempts"
    text
  }
  let failing_log = bounded ?? { |last| return Err(guest_drill.timed_out("three bounded attempts", last)) }
  let attempts = attempt_lines(failing_log)?
  assert highest(attempts) == 3, f"retries exceeded the bound of 3 attempts: {int_list(attempts)}"
  let failing = job_now(agent, "failing")?
  assert failing.counts.failures >= 3, f"failures were not counted: {json.encode(failing.counts)?}"
  let shown = if attempts.len() > 6 { attempts[..6] } else { attempts }
  print f"PASS retries: attempts={int_list(shown)} failures={failing.counts.failures} bounded=3"

  assert guest_drill.timers_command(agent, ["cancel", "interval"])?.trim() != "", "cancel printed no confirmation"
  let cancelling = retry backoff 200ms..200ms within 10s {
    let item = job_now(agent, "interval")?
    assert item.state == "cancelled", f"state {item.state}"
    true
  }
  let _ = cancelling ?? { |last| return Err(guest_drill.timed_out("interval cancelled", last)) }
  assert seen(agent)?.cancel_marker, "the cancellation marker is absent from the state disk"
  let cancelled_runs = job_now(agent, "interval")?.counts.runs
  time.sleep(time.millis(INTERVAL_MS * 5 / 2))
  let held = job_now(agent, "interval")?
  assert held.counts.runs == cancelled_runs, f"a cancelled job ran: {cancelled_runs} -> {held.counts.runs}"
  print f"PASS cancellation: state={held.state} runs stayed {cancelled_runs} across two intervals"
  let _ = guest_drill.timers_command(agent, ["resume", "interval"])?
  let resumed = wait_runs(agent, "interval", cancelled_runs, 15s, "interval resumed")?
  print f"PASS resume: runs={resumed.counts.runs} state={resumed.state}"

  let before = seen(agent)?
  let before_status = guest_drill.timers_status(agent)?
  let before_interval = guest_drill.timers_job(before_status, "interval")?
  let _ = guest_drill.timers_job(before_status, "calendar")?
  guest_drill.qmp_execute(guest.qmp, "stop")
  time.sleep(time.seconds(PAUSE_SECONDS))
  guest_drill.qmp_execute(guest.qmp, "cont")
  time.sleep(time.seconds(POST_PAUSE_WINDOW))
  let after = seen(agent)?
  let after_status = guest_drill.timers_status(agent)?
  let after_interval = guest_drill.timers_job(after_status, "interval")?
  let wall_delta = after.wall_ms - before.wall_ms
  let boot_delta = after.boot_ns - before.boot_ns
  let runs_delta = after_interval.counts.runs - before_interval.counts.runs
  let coalesced_delta = after_interval.counts.coalesced - before_interval.counts.coalesced
  let classification = after_status.resume
  assert runs_delta <= 4, f"the pause produced a catch-up burst: {runs_delta} runs"
  assert service_number(after, "pid") == scheduler_pid and service_number(after, "restarts") == 0, f"the scheduler restarted across the pause: {json.encode(after.service)?}"
  if classification == "gap" {
    assert coalesced_delta >= 1, f"a measured guest gap did not coalesce: {json.encode(after_interval.counts)?}"
  }

  assert classification in ["gap", "wall-forward", "wall-backward", "steady"], f"unexpected resume classification {classification}"
  print f"PASS pause: resume={classification} wall_delta={wall_delta}ms boot_delta={boot_delta}ns runs_delta={runs_delta} coalesced_delta={coalesced_delta}"
  let _ = guest_drill.timers_job(after_status, "calendar")?
  assert ! (after_status.resume != before_status.resume and after_status.last_step == null), "the resume classification has no recorded step"

  let reboot_before = seen(agent)?
  value = guest_drill.timers_status(agent)?
  let carried = {
    boot_id: reboot_before.boot_id,
    interval: guest_drill.timers_job(value, "interval")?,
    calendar_next: guest_drill.timers_job(value, "calendar")?.next.wall_ms,
    daily_next: guest_drill.timers_job(value, "daily-sync")?.next.wall_ms,
  }
  let flushed = guest_drill.agent_request(agent, {op: "sync"})?
  assert json.get(flushed, ["exit"], null) == 0, "the guest could not flush its state disk before the cold boot"
  Ok(carried)
}

proc second_boot_checks(agent: Int, carried: Carried) [net, process, time, error] {
  let _ = wait_scheduler(agent)?
  let rebooted = retry backoff 200ms..200ms within 60s {
    assert seen(agent)?.boot_id != carried.boot_id, "the boot id is unchanged"
    true
  }
  let _ = rebooted ?? { |last| return Err(guest_drill.timed_out("a new boot id", last)) }
  let caught_up = wait_runs(agent, "interval", carried.interval.counts.runs, 30s, "the interval catch-up after reboot")?
  let reboot_runs_delta = caught_up.counts.runs - carried.interval.counts.runs
  assert caught_up.counts.coalesced > carried.interval.counts.coalesced, f"reboot downtime did not coalesce: {json.encode(carried.interval.counts)?} -> {json.encode(caught_up.counts)?}"
  assert reboot_runs_delta <= 3, f"reboot downtime backfilled {reboot_runs_delta} runs"
  assert caught_up.last.start_wall_ms != null and caught_up.last.start_wall_ms > (carried.interval.last.start_wall_ms ?? 0), f"last start did not advance: {json.encode(caught_up.last)?}"
  let after_reboot = guest_drill.timers_status(agent)?
  let calendar = guest_drill.timers_job(after_reboot, "calendar")?
  assert calendar.next.wall_ms == carried.calendar_next, f"the calendar anchor did not persist: {carried.calendar_next ?? 0} -> {json.encode(calendar.next)?}"
  assert guest_drill.timers_job(after_reboot, "daily-sync")?.next.wall_ms == carried.daily_next, "the shipped job definition did not persist"
  print f"PASS reboot: boot={carried.boot_id} -> {seen(agent)?.boot_id} runs_delta={reboot_runs_delta} coalesced={caught_up.counts.coalesced} calendar_anchor={carried.calendar_next ?? 0}"

  let reload_status = guest_drill.timers_status(agent)?
  let old_pid = reload_status.scheduler_pid
  let runs_before_restart = guest_drill.timers_job(reload_status, "interval")?.counts.runs
  let reply = guest_drill.agent_request(agent, {op: "restart"})?.require(Reply)?
  assert reply.exit == 0, f"xinit restart failed: {json.encode(reply)?}"
  let scheduled = retry backoff 200ms..200ms within 60s {
    let pid = guest_drill.timers_status(agent)?.scheduler_pid
    assert pid != 0 and pid != old_pid, f"scheduler pid {pid}"
    true
  }
  let _ = scheduled ?? { |last| return Err(guest_drill.timed_out("the restarted scheduler", last)) }
  let _ = wait_runs(agent, "interval", runs_before_restart, 20s, "runs after restart")?
  let restarted = guest_drill.timers_status(agent)?
  let restarted_interval = guest_drill.timers_job(restarted, "interval")?
  assert restarted_interval.counts.runs >= runs_before_restart, f"the restarted scheduler reset state: {json.encode(restarted_interval.counts)?}"
  print f"PASS restart: pid {old_pid} -> {restarted.scheduler_pid} runs={restarted_interval.counts.runs} state kept"

  let remote = guest_drill.agent_request(agent, {op: "remote"})?.require(Reply)?
  assert remote.exit == 0, f"the remote program failed: {json.encode(remote)?}"
  let lines = [line for line in remote.stdout.lines() if line.trim() != ""]
  assert lines.len() == 1, f"the remote reply is not one line: {json.encode(lines)?}"
  let envelope = json.decode(lines[0])?.require(Envelope)?
  assert envelope.protocol == "laputa-remote-1" and envelope.ok, f"the remote program refused: {lines[0]}"
  let result = envelope.result.require(RemoteResult)?
  assert result.exit_code == 0, f"the remote timer status exited {result.exit_code}: {result.stderr_b64}"
  let payload = result.stdout_b64.base64_decode()?.utf8()?
  let remote_status = guest_drill.parse_timers_status(payload)?
  for name in ["interval", "calendar", "failing", "daily-sync"] {
    let _ = guest_drill.timers_job(remote_status, name)?
  }

  print f"PASS remote: inspect op run argv reached the timer status with {remote_status.jobs.len()} jobs"
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let scratch = guest_drill.scratch_dir(drill, "timers-guest.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  guest_drill.create_tap(drill, "ttap0", "192.0.4.1")
  defer guest_drill.delete_tap("ttap0")
  let provisioned = provision_state(drill, scratch)?
  let console = fp"{scratch}/timers-console.log"
  let guest = guest_drill.launch(drill, scratch, "timers", provisioned.state, "ttap0", console)?
  guest_drill.wait_console(console, "LAPUTA_TIMERS_AGENT_READY", 420, ["LAPUTA_TIMERS_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  var open_agent = true
  defer {
    if open_agent {
      unix.close_fd(agent)
    }
  }
  guest_drill.agent_ping(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.log("guest control agent answered")
  let checked = try { first_boot_checks(agent, guest, provisioned)? }
  if let Err(problem) = checked {
    debug_state(agent)
    return Err(problem)
  }

  let carried = checked?
  guest_drill.stop_guest(guest)
  unix.close_fd(agent)
  open_agent = false
  guest_drill.log("guest flushed and stopped; cold booting the same state disk")

  guest_drill.create_tap(drill, "ttap1", "192.0.4.1")
  defer guest_drill.delete_tap("ttap1")
  let console2 = fp"{scratch}/timers-console-2.log"
  let second = guest_drill.launch(drill, scratch, "reboot", provisioned.state, "ttap1", console2)?
  guest_drill.qmp_connect(second.qmp)
  guest_drill.wait_console(console2, "LAPUTA_TIMERS_AGENT_READY", 420, ["LAPUTA_TIMERS_AGENT_FAILED"])
  let agent2 = guest_drill.agent_connect(second.control)?
  defer unix.close_fd(agent2)
  guest_drill.agent_ping(agent2)
  let continued = try { second_boot_checks(agent2, carried)? }
  if let Err(problem) = continued {
    debug_state(agent2)
    return Err(problem)
  }

  print "PASS timers guest: interval, retries, cancellation, pause, reboot, restart, remote status"
  guest_drill.stop_guest(second)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {...guest_drill.DRILL_OPTIONS, ip_tool: guest_drill.IP_TOOL_OPTION}, command: "timers_guest.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    guest_drill.enter_netns("LAPUTA_TIMERS_GUEST_NETNS", argv)
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
