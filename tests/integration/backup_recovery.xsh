##! Prove that a backup attempt lost after a successful quiesce is released.
##!
##! One virtio-serial agent, installed only on the disposable state disk, drives a
##! maintained guest. Timer jobs run the shipped quiesce hook with the shipped
##! recovery flags over `logger` and `dhcp-eth0`, plus `oxish`, which the
##! test stops first, and then block, as a backup does while rustic runs. Each job
##! is lost a different way: its timeout expires, an operator cancels it, its leader
##! is killed with SIGKILL, and the scheduler restarts. Every case must return the
##! acquired services to service within the bound BACKUP.md publishes, keep the
##! previously stopped service down, start no new attempt after a cancellation, and
##! leave the repeated recovery as a no-op.
##! Another lost attempt must preserve an operator stop issued after acquisition.
use guest_drill

const PROOF_DIR = "/var/lib/backup-recovery"
const RUNNER = "/etc/laputa/backup-recovery/runner.xsh"
const WINDOW_RUNNER_PATH = "/etc/laputa/backup-recovery/window.xsh"
const STOPPED = "oxish"
const WATCHED = ["logger", "dhcp-eth0", "oxish"]
const QUIESCED = ["logger", "dhcp-eth0"]
const TIMEOUT_JOB_MS = 20000
const QUIESCE_DIR = "/var/lib/laputa-timers/quiesce"
const WINDOWS = ["record", "first-stop", "all-stops", "first-release", "last-release", "retired", "retry"]
const RETRY_TIMEOUT_MS = 1000
const RETRY_WAIT_MS = 3000
const RETRY_ATTEMPTS = 5

const RUNNER_SOURCE = r"""#!/usr/bin/xsh
proc main(...argv: List[Str]) [fs, process, time, env, error] -> Result[Unit, Error] {
  let job = e"LAPUTA_TIMER_NAME" ?? ""
  let dir = p"/var/lib/backup-recovery"
  dir.mkdir(parents: true)?
  let attempts = fp"{dir}/{job}.attempts"
  let seen = if attempts.exists()? { attempts.read_text()? } else { "" }
  attempts.write(seen + f"attempt={e"LAPUTA_TIMER_ATTEMPT" ?? "?"} pid={process.current_pid()?}\n")?
  let status = process.run(process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa/backup-quiesce.xsh", "stop"] + argv))?
  guard status.ok else { fail "the shipped quiesce hook failed" }
  fp"{dir}/{job}.quiesced".write(f"{process.current_pid()?}\n")?
  time.sleep(900s)?
}
"""

const WINDOW_RUNNER = r"""#!/usr/bin/xsh
use backup_quiesce

proc mark(job: Str, cut: Str) [fs, process, time, error] -> Result[Unit, Error] {
  fp"/var/lib/backup-recovery/{job}.window".write(f"{cut} {process.current_pid()?}\n")?
  time.sleep(900s)?
}

proc main(...argv: List[Str]) [fs, process, time, io, env, error] -> Result[Unit, Error] {
  let job = e"LAPUTA_TIMER_NAME" ?? ""
  let attempt = (e"LAPUTA_TIMER_ATTEMPT" ?? "0").parse_int()?
  let cut = argv[0]
  let options = match backup_quiesce.quiesce_options(["stop"] + argv[1..]) {
    Ok(value) => value,
    Err(problem) => { return Err(error.failure(problem)) },
  }
  let qe = backup_quiesce.quiesce_env_default()
  let record = backup_quiesce.quiesce_plan(qe, job, attempt, options.services, p"/proc/sys/kernel/random/boot_id".read_text()?.trim(), time.now(), options)?
  backup_quiesce.quiesce_write_record(qe, record)?
  if cut == "record" { mark(job, cut)? }
  var stopped = 0
  for service in record.services {
    if service.acquired {
      backup_quiesce.quiesce_stop_service(qe, record, service.name)?
      stopped += 1
      if stopped == 1 and cut == "first-stop" { mark(job, cut)? }
    }
  }
  if cut == "all-stops" or cut == "retry" { mark(job, cut)? }
  var released = 0
  for service in record.services {
    if service.acquired {
      backup_quiesce.quiesce_release_service(qe, record, service.name, record.release_timeout_ms)?
      released += 1
      if released == 1 and cut == "first-release" { mark(job, cut)? }
    }
  }
  if cut == "last-release" { mark(job, cut)? }
  let _ = backup_quiesce.quiesce_release_record(qe, job, 0)?
  if cut == "retired" { mark(job, cut)? }
}
"""

enum Stimulus: Str {
    Timeout = "timeout",
    Cancel = "cancel",
    Kill = "sigkill",
    Restart = "scheduler-restart",
}

type ServiceView = {service: Any, control: Str, queued: Bool}

type View = {services: Map[ServiceView], files: Map[Str], scheduler: Any, scheduler_log: Str}

type Reply = {exit: Int, stdout: Str, stderr: Str}

type Held = {name: Str, prior_desired: Str, acquired: Bool}

type Quiesce = {services: List[Str], flags: List[Str]}

type Retries = {max: Int, delay_ms: Int}

type Job = {name: Str, timeout_ms: Int, retries: Retries?, command: List[Str]}

type Lost = {started_ns: Int, scheduler_before: Int}

type Recovery = {elapsed_ms: Int, how: Stimulus}

type Attempts = {count: Int, text: Str}

pure agent_fixture(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/tests/integration/fixtures/backup_recovery_agent.xsh"
}

pure profile_backup(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/profiles/qemu-maintained/etc/laputa/backup.json"
}

pure quiesce_helper(drill: guest_drill.Drill) -> Path {
  fp"{drill.root}/system/backup_quiesce.xsh"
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
      {name: "backup configuration", path: profile_backup(drill)},
      @guest_drill.host_requirements()?,
    ],
  )?
  missing += guest_drill.host_arch_problem()?
  guest_drill.skip_if_missing(missing)
}

## The services and recovery flags of the shipped quiesce hook.
proc shipped_quiesce(drill: guest_drill.Drill) [fs, error] -> Result[Quiesce] {
  let document = json.read(profile_backup(drill))?
  let command = json.get(document, ["quiesce", "command"], null).require(List[Str])?
  var services = []
  var flags = []
  var after_stop = false
  for word in command {
    if ! after_stop {
      after_stop = word == "stop"
    } else if ! flags.is_empty() or word.starts_with("--") {
      flags += [word]
    } else {
      services += [word]
    }
  }

  assert after_stop and ! flags.is_empty(), f"the shipped hook has no stop command with recovery flags: {command.join(" ")}"
  for service in QUIESCED {
    assert service in services, f"the shipped hook no longer quiesces {service}: {services.join(", ")}"
  }

  Ok({services, flags})
}

pure flag_value(flags: List[Str], name: Str) -> Result[Int] {
  var index = 0
  while index + 1 < flags.len() {
    return flags[index + 1].parse_int() when flags[index] == name
    index += 2
  }

  Err(guest_drill.drill_failure(f"the shipped hook has no {name} flag"))
}

pure retry_flags(flags: List[Str]) -> List[Str] {
  let overrides = [
    {name: "--recover-timeout-ms", value: RETRY_TIMEOUT_MS},
    {name: "--recover-retry-ms", value: RETRY_WAIT_MS},
    {name: "--recover-attempts", value: RETRY_ATTEMPTS},
  ]
  var result = []
  var index = 0
  while index + 1 < flags.len() {
    var value = flags[index + 1]
    for item in overrides {
      if item.name == flags[index] {
        value = f"{item.value}"
      }
    }

    result += [flags[index], value]
    index += 2
  }

  for item in overrides {
    if ! (item.name in result) {
      result += [item.name, f"{item.value}"]
    }
  }

  result
}

## BACKUP.md: detection 0.5 s, the writer proven stopped within 4 s, then one release of at
## most the per-service bound for each acquired service when xinit does not answer.
pure published_bound_ms(acquired: Int, recover_timeout_ms: Int) -> Int {
  4500 + acquired * recover_timeout_ms
}

pure seconds_text(milliseconds: Int) -> Str {
  (milliseconds.float() / 1000.0).format(precision: 1)
}

pure name_list(names: List[Str]) -> Str {
  "[" + [f"'{name}'" for name in names].join(", ") + "]"
}

proc provision_state(
  drill: guest_drill.Drill,
  scratch: Path,
  jobs: List[Job],
) [fs, process, env, time, error] -> Result[Path] {
  let staging = fp"{scratch}/state-staging"
  let state = fp"{scratch}/state.ext4"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/lib/laputa-timers", mode: 0o755},
      {path: "var/lib/backup-recovery", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )

  let far = time.to_calendar((time.now() + 21600000) * 1000000, utc: true)?
  let schedule = {kind: "calendar", hour: far.hour, minute: far.minute}
  let job_dir = fp"{staging}/etc/laputa/timers/jobs.d"
  job_dir.mkdir()
  for job in jobs {
    let base = {
      format: "laputa-timer-job-1",
      name: job.name,
      schedule,
      command: job.command,
      timeout_ms: job.timeout_ms,
      overlap: "skip",
      missed: "coalesce",
    }
    let document = if job.retries == null {
      json.encode(base, pretty: true)?
    } else {
      json.encode({...base, retries: job.retries}, pretty: true)?
    }
    fp"{job_dir}/{job.name}.json".write(document + "\n")
  }

  let runner = fp"{staging}{RUNNER}"
  runner.parent().mkdir()
  guest_drill.write_executable(runner, RUNNER_SOURCE)
  fp"{runner.parent()}/window.xsh".write(WINDOW_RUNNER)
  guest_drill.copy_mode(quiesce_helper(drill), fp"{runner.parent()}/backup_quiesce.xsh")
  guest_drill.copy_executable(agent_fixture(drill), fp"{staging}/etc/laputa/recovery-agent.xsh")
  let boot_hooks = fp"{staging}/etc/rc.d"
  boot_hooks.mkdir()
  guest_drill.write_executable(
    fp"{boot_hooks}/99-recovery-agent.boot",
    guest_drill.spawn_hook("/etc/laputa/recovery-agent.xsh"),
  )

  guest_drill.apply_state(drill, staging)
  guest_drill.build_state_image(drill, staging, state)
  Ok(state)
}

proc execute(agent: Int, argv: List[Str], limit_s: Int = 30) [net, process, error] -> Result[Reply] {
  guest_drill.agent_request(agent, {op: "exec", argv, limit_s})?.require()
}

proc timers_command(agent: Int, arguments: List[Str]) [net, process, error] -> Result[Str] {
  let reply = execute(agent, ["/usr/bin/xsh", "/usr/lib/laputa/timers.xsh", @arguments])?
  assert reply.exit == 0, f"timers {arguments.join(" ")} failed: {json.encode(reply)?}"
  Ok(reply.stdout)
}

proc job_state(agent: Int, name: Str) [net, process, error] -> Result[Str] {
  let status = guest_drill.parse_timers_status(timers_command(agent, ["status", "--json"])?)?
  Ok(guest_drill.timers_job(status, name)?.state)
}

proc xinit(agent: Int, arguments: List[Str]) [net, process, error] {
  let reply = execute(agent, ["/usr/bin/xinit", @arguments], 60)?
  assert reply.exit == 0, f"xinit {arguments.join(" ")} failed: {json.encode(reply)?}"
}

proc observe(agent: Int, files: List[Str] = []) [net, process, error] -> Result[View] {
  guest_drill.agent_request(agent, {op: "observe", services: WATCHED, files})?.require()
}

proc reconcile(agent: Int, name: Str) [net, process, error] -> Result[Str] {
  let reply = execute(agent, ["/usr/bin/xsh", "/usr/lib/laputa/backup-quiesce.xsh", "reconcile", name], 180)?
  assert reply.exit == 0, f"reconcile {name} failed: {json.encode(reply)?}"
  Ok(reply.stdout)
}

pure service_of(view: View, name: Str) -> Any {
  let found = view.services[name].service
  if found == null { {} } else { found }
}

pure shown(view: View, name: Str) -> Str {
  json.encode(service_of(view, name)) ?? "unprintable"
}

pure is_up(view: View, name: Str) -> Bool {
  let service = service_of(view, name)
  json.get(service, ["desired"], null) == "up" and json.get(service, ["state"], null) == "running"
}

pure is_down(view: View, name: Str) -> Bool {
  json.get(service_of(view, name), ["desired"], null) == "down"
}

pure identity(view: View, name: Str) -> List[Any] {
  let service = service_of(view, name)
  [json.get(service, [key], null) for key in ["pid", "restarts", "desired", "state"]]
}

pure all_quiesced_up(view: View) -> Bool {
  [name for name in QUIESCED if is_up(view, name)].len() == QUIESCED.len()
}

pure scheduler_pid(view: View) -> Int {
  guard view.scheduler != null else {
    return 0
  }
  json.get(view.scheduler, ["pid"], 0).require(Int) ?? 0
}

pure count_events(text: Str, event: Str, job: Str) -> Int {
  [line for line in text.lines() if f"event={event}" in line and f"name={job}" in line].len()
}

pure record_text(view: View, record_path: Str) -> Str {
  view.files[record_path].trim()
}

proc acquisitions(record: Any) [error] -> Result[List[Held]] {
  json.get(record, ["services"], []).require()
}

proc assert_acquired(job: Str, held: List[Held]) [error] {
  let got = [f"{item.name}={item.acquired}" for item in held] |> sort-by .
  let wanted = ["dhcp-eth0=true", "logger=true", f"{STOPPED}=false"]
  assert got == wanted, f"{job}: unexpected acquisition {json.encode(held)?}"
}

proc wait_scheduler(agent: Int) [net, process, time, error] {
  let outcome = retry backoff 200ms..200ms within 300s {
    let view = observe(agent)?
    let service = view.scheduler
    assert service != null and json.get(service, ["state"], null) == "running" and json.get(service, ["ready"], null) == true and scheduler_pid(
      view,
    ) > 0, f"scheduler {json.encode(service)?}"
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out("laputa-timers running", last)) }
}

proc wait_released(agent: Int, job: Str, what: Str) [net, process, time, error] {
  let outcome = retry backoff 200ms..200ms within 15s {
    let released = count_events(observe(agent)?.scheduler_log, "quiesce-released", job)
    assert released == 1, f"{released} releases"
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
}

proc wait_up(agent: Int, names: List[Str], seconds: Duration, what: Str) [net, process, time, error] {
  let outcome = retry backoff 200ms..200ms within seconds {
    let view = observe(agent)?
    for name in names {
      assert is_up(view, name), f"{name} is {shown(view, name)}"
    }

    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
}

proc kill_leader(agent: Int, leader: Int) [net, process, time, error] -> Result[Lost] {
  let started_ns = time.monotonic()?
  let reply = execute(agent, ["/usr/bin/kill", "-KILL", f"{leader}"])?
  assert reply.exit == 0, f"could not kill the attempt leader: {json.encode(reply)?}"
  Ok({started_ns, scheduler_before: 0})
}

proc lose(
  agent: Int,
  stimulus: Stimulus,
  job: Str,
  leader: Int,
  requested_ns: Int,
) [net, process, time, error] -> Result[Lost] {
  match stimulus {
    Timeout => {
      let outcome = retry backoff 500ms..500ms within 80s {
        assert count_events(observe(agent)?.scheduler_log, "job-timeout", job) > 0, "no timeout yet"
        true
      }
      let _ = outcome ?? { |last| return Err(guest_drill.timed_out(f"{job} to time out", last)) }
      Ok({started_ns: requested_ns + TIMEOUT_JOB_MS * 1000000, scheduler_before: 0})
    }
    Cancel => {
      let started_ns = time.monotonic()?
      let _ = timers_command(agent, ["cancel", job])?
      Ok({started_ns, scheduler_before: 0})
    }
    Kill => kill_leader(agent, leader)
    Restart => {
      let before = scheduler_pid(observe(agent)?)
      let started_ns = time.monotonic()?
      xinit(agent, ["restart", "laputa-timers"])
      Ok({started_ns, scheduler_before: before})
    }
  }
}

proc attempt_count(agent: Int, job: Str) [net, process, error] -> Result[Attempts] {
  let attempts = f"{PROOF_DIR}/{job}.attempts"
  let text = observe(agent, [attempts])?.files[attempts]
  Ok({count: text.trim().lines().len(), text})
}

proc check_after(agent: Int, stimulus: Stimulus, job: Str, lost: Lost, view: View) [net, process, time, error] {
  match stimulus {
    Timeout => {}
    Cancel => {
      let first = attempt_count(agent, job)?
      assert first.count == 1, f"{job}: a cancelled job started again: {json.encode(first.text)?}"
      time.sleep(8s)
      let later = attempt_count(agent, job)?
      assert later.count == 1, f"{job}: a retry started after the cancellation: {json.encode(later.text)?}"
      let state = job_state(agent, job)?
      assert state == "cancelled", f"{job}: state is {state}"
      let record_path = f"{QUIESCE_DIR}/{job}.json"
      assert record_text(observe(agent, [record_path])?, record_path) == "", f"{job}: the quiesce record came back"
    }
    Kill => {
      time.sleep(5s)
      let attempts = attempt_count(agent, job)?
      assert attempts.count == 1, f"{job}: the killed attempt started again: {json.encode(attempts.text)?}"
    }
    Restart => {
      let pid = scheduler_pid(view)
      assert pid != 0 and pid != lost.scheduler_before, f"{job}: the scheduler did not restart ({lost.scheduler_before} -> {pid})"
    }
  }
}

## Run one job to its blocked, quiesced state, lose it, and check the recovery.
proc lost_attempt(
  agent: Int,
  job: Str,
  bound_ms: Int,
  stimulus: Stimulus,
  operator_stop: Str = "",
) [net, process, time, error] -> Result[Recovery] {
  let before = observe(agent)?
  for name in QUIESCED {
    assert is_up(before, name), f"{name} is not up before {job}: {shown(before, name)}"
  }

  assert is_down(before, STOPPED), f"{STOPPED} is not down before {job}: {shown(before, STOPPED)}"
  let stopped_before = identity(before, STOPPED)
  let marker = f"{PROOF_DIR}/{job}.quiesced"
  let record_path = f"{QUIESCE_DIR}/{job}.json"
  let requested_ns = time.monotonic()?
  let _ = timers_command(agent, ["run-now", job])?
  let quiesced = retry backoff 1s..1s within 120s {
    let view = observe(agent, [marker, record_path])?
    assert view.files[marker].trim() != "", "no quiesced marker"
    view
  }
  let observed = quiesced ?? { |last| return Err(guest_drill.timed_out(f"{job} to quiesce", last)) }
  let leader = observed.files[marker].trim() as Int
  let record = json.decode(observed.files[record_path])?
  let token = json.get(record, ["token"], "").require(Str)?
  assert_acquired(job, acquisitions(record)?)
  for name in QUIESCED {
    assert is_down(observed, name), f"{job}: {name} is not stopped while quiesced"
    assert observed.services[name].control == token, f"{job}: {name} is not owned by {token}"
  }

  assert identity(observed, STOPPED) == stopped_before, f"{job}: {STOPPED} changed during the quiesce"
  guest_drill.log(f"{job}: quiesced by {token}, leader pid {leader}")

  if operator_stop != "" {
    xinit(agent, ["stop", operator_stop])
    let superseded = retry backoff 200ms..200ms within 60s {
      let view = observe(agent)?
      assert is_down(view, operator_stop) and view.services[operator_stop].control == "", f"{operator_stop} is {shown(view, operator_stop)}"
      true
    }
    let _ = superseded ?? { |last|
      return Err(guest_drill.timed_out(f"{job} operator stop to supersede the quiesce token", last))
    }
  }

  let lost = lose(agent, stimulus, job, leader, requested_ns)?

  let recovery_limit = time.millis(bound_ms + 5000)
  let recovering = retry backoff 1s..1s within recovery_limit {
    let view = observe(agent, [record_path, marker])?
    for name in QUIESCED {
      let matched = if name == operator_stop { is_down(view, name) } else { is_up(view, name) }
      assert matched, f"{name} is {shown(view, name)}"
    }

    assert record_text(view, record_path) == "", "the quiesce record remains"
    view
  }
  let value = recovering ?? { |last| return Err(guest_drill.timed_out(f"{job} recovery", last)) }
  let elapsed_ns = time.monotonic()? - lost.started_ns
  let elapsed_ms = elapsed_ns / 1000000
  assert elapsed_ns <= bound_ms * 1000000, f"{job}: recovery took {seconds_text(elapsed_ms)}s, past the published {seconds_text(bound_ms)}s"
  assert is_down(value, STOPPED), f"{job}: {STOPPED} was started: {shown(value, STOPPED)}"
  assert value.services[STOPPED].control == before.services[STOPPED].control, f"{job}: {STOPPED} control changed"
  assert identity(value, STOPPED) == stopped_before, f"{job}: {STOPPED} changed during recovery"
  for name in QUIESCED {
    assert value.services[name].control != token or is_up(value, name), f"{job}: {name} still owned by {token}"
    assert ! value.services[name].queued, f"{job}: {name} still has a queued request"
  }

  wait_released(agent, job, f"{job} release in the scheduler log")
  assert ! ("quiesce-release-exhausted" in observe(agent)?.scheduler_log), f"{job}: the release was exhausted"

  let settled = observe(agent)?
  let repeated = [reconcile(agent, job)?, reconcile(agent, job)?]
  for text in repeated {
    assert f"quiesce job={job} released=false" in text.lower(), f"{job}: a repeated recovery was not a no-op: {json.encode(text)?}"
  }

  let again = observe(agent, [record_path])?
  assert record_text(again, record_path) == "", f"{job}: the record came back"
  for name in WATCHED {
    assert identity(again, name) == identity(settled, name), f"{job}: repeated recovery moved {name}"
    assert again.services[name].control == settled.services[name].control, f"{job}: repeated recovery changed {name} ownership"
  }

  assert count_events(again.scheduler_log, "quiesce-released", job) == 1, f"{job}: the scheduler released again"
  check_after(agent, stimulus, job, lost, again)
  Ok({elapsed_ms, how: stimulus})
}

pure owned_at(cut: Str) -> List[Str] {
  match cut {
    "first-stop" => ["logger"]
    "all-stops" => QUIESCED
    "retry" => QUIESCED
    "first-release" => ["dhcp-eth0"]
    else => []
  }
}

proc signal_scanner(agent: Int, signal: Str, scanner: Int) [net, process, error] {
  let reply = execute(agent, ["/usr/bin/kill", signal, f"{scanner}"])?
  assert reply.exit == 0, json.encode(reply)?
}

proc kill_window_leader(
  agent: Int,
  cut: Str,
  job: Str,
  leader: Int,
  record_path: Str,
  scanner: Int,
) [net, process, time, error] -> Result[Int] {
  if cut == "retry" {
    signal_scanner(agent, "-STOP", scanner)
  }

  let lost = kill_leader(agent, leader)?
  if cut == "retry" {
    let failing = retry backoff 200ms..200ms within 30s {
      let view = observe(agent, [record_path])?
      assert count_events(view.scheduler_log, "quiesce-release-failed", job) > 0, "no failed release yet"
      view
    }
    let failed = failing ?? { |last| return Err(guest_drill.timed_out(f"{job} release failure", last)) }
    assert record_text(failed, record_path) != "", "failed release retired its record"
    assert count_events(failed.scheduler_log, "quiesce-release-exhausted", job) == 0, f"{job}: the release was exhausted"
  }

  Ok(lost.started_ns)
}

proc window_attempt(agent: Int, cut: Str, bound_ms: Int) [net, process, time, error] {
  let job = f"backup-window-{cut}"
  let marker = f"{PROOF_DIR}/{job}.window"
  let record_path = f"{QUIESCE_DIR}/{job}.json"
  let before = observe(agent)?
  for name in QUIESCED {
    assert is_up(before, name), f"{job}: {name} is not up: {shown(before, name)}"
  }

  assert is_down(before, STOPPED), f"{job}: {STOPPED} is not down: {shown(before, STOPPED)}"
  let _ = timers_command(agent, ["run-now", job])?
  let writer_path = f"/var/lib/laputa-timers/runs/{job}.json"
  let marked = retry backoff 1s..1s within 120s {
    let view = observe(agent, [marker, record_path, writer_path])?
    assert view.files[marker].trim() != "", "no window marker"
    view
  }
  let observed = marked ?? { |last| return Err(guest_drill.timed_out(f"{job} marker", last)) }
  let words = observed.files[marker].words()
  assert words.len() == 2, f"{job}: unexpected marker {json.encode(observed.files[marker])?}"
  assert words[0] == cut, f"{job}: marker is for {words[0]}"
  let leader = words[1] as Int
  assert leader > 1, f"{job}: unexpected leader pid {leader}"
  assert json.get(json.decode(observed.files[writer_path])?, ["pid"], null) == leader, f"{job}: the recorded writer is not the leader"
  let owned = owned_at(cut)
  var held: List[Held] = []
  if cut != "retired" {
    let record = json.decode(observed.files[record_path])?
    held = acquisitions(record)?
    assert_acquired(job, held)
    let token = json.get(record, ["token"], "").require(Str)?
    for name in QUIESCED {
      let is_owner = observed.services[name].control == token
      assert is_owner == name in owned, f"{cut} {name} {json.encode(observed.services[name])?}"
      if name in owned {
        assert is_down(observed, name), f"{cut} {name} {shown(observed, name)}"
      }
    }

    if cut == "record" {
      for name in QUIESCED {
        assert is_up(observed, name), f"{cut} {name} {shown(observed, name)}"
      }
    }

    if cut == "first-stop" {
      assert is_up(observed, "dhcp-eth0"), f"{cut} dhcp-eth0 {shown(observed, "dhcp-eth0")}"
    }
  } else {
    assert record_text(observed, record_path) == "", f"{job}: the retired record remains"
  }

  let untouched = [name for name in QUIESCED if ! (name in owned)]
  let readied = retry backoff 200ms..200ms within 60s {
    let view = observe(agent, [record_path])?
    for name in untouched {
      assert is_up(view, name), f"{name} is {shown(view, name)}"
    }

    view
  }
  let ready = readied ?? { |last| return Err(guest_drill.timed_out(f"{job} untouched services ready", last)) }
  assert identity(ready, STOPPED) == identity(before, STOPPED), f"{job}: {STOPPED} changed during the quiesce"

  var scanner = 0
  if cut == "retry" {
    let state_path = "/run/xinit/scanner.json"
    scanner = json.get(json.decode(observe(agent, [state_path])?.files[state_path])?, ["pid"], 0).require(Int)?
    assert scanner > 1, f"refusing to stop scanner pid {scanner}"
  }

  let killed = try { kill_window_leader(agent, cut, job, leader, record_path, scanner)? }
  if cut == "retry" {
    signal_scanner(agent, "-CONT", scanner)
  }

  let started_ns = killed?

  var recovery_bound_ms = bound_ms
  if cut == "retry" {
    let acquired_count = [item for item in held if item.acquired].len()
    let retry_cycle_ms = acquired_count * RETRY_TIMEOUT_MS + RETRY_WAIT_MS
    recovery_bound_ms = published_bound_ms(acquired_count, RETRY_TIMEOUT_MS) + (RETRY_ATTEMPTS - 1) * retry_cycle_ms
  }

  let recovery_limit = time.millis(recovery_bound_ms + 5000)
  let recovering = retry backoff 500ms..500ms within recovery_limit {
    let view = observe(agent, [record_path])?
    assert all_quiesced_up(view) and record_text(view, record_path) == "", "not recovered"
    view
  }
  let value = recovering ?? { |last| return Err(guest_drill.timed_out(f"{job} recovery", last)) }
  assert time.monotonic()? - started_ns <= recovery_bound_ms * 1000000, f"{job}: recovery passed the {seconds_text(recovery_bound_ms)}s bound"
  assert identity(value, STOPPED) == identity(before, STOPPED), f"{job}: {STOPPED} changed during recovery"
  for name in untouched {
    assert identity(value, name) == identity(ready, name), f"{job}: recovery restarted untouched {name}"
  }

  assert value.services[STOPPED].control == before.services[STOPPED].control, f"{job}: {STOPPED} control changed"
  for name in QUIESCED {
    assert ! value.services[name].queued, f"{job}: {name} still has a queued request"
  }

  if cut != "retired" {
    wait_released(agent, job, f"{job} released")
  }

  let settled = observe(agent)?
  for _ in [1, 2] {
    let text = reconcile(agent, job)?
    assert f"quiesce job={job} released=false" in text.lower(), f"{job}: a repeated recovery was not a no-op: {json.encode(text)?}"
  }

  let again = observe(agent, [record_path])?
  assert record_text(again, record_path) == "", f"{job}: the record came back"
  for name in WATCHED {
    assert identity(again, name) == identity(settled, name), f"{job}: repeated recovery moved {name}"
    assert again.services[name].control == settled.services[name].control, f"{job}: repeated recovery changed {name} ownership"
  }

  assert count_events(again.scheduler_log, "quiesce-release-exhausted", job) == 0, f"{job}: the release was exhausted"
  if cut == "retry" {
    let failures = count_events(again.scheduler_log, "quiesce-release-failed", job)
    assert 1 <= failures and failures < RETRY_ATTEMPTS, f"{job}: {failures} failed releases"
  }

  print f"PASS backup-window-{cut}: recovered and repeated reconcile was a no-op"
}

proc scenarios(
  drill: guest_drill.Drill,
  agent: Int,
  bound_ms: Int,
  job_names: List[Str],
) [fs, net, process, time, error] {
  let copy_path = "/etc/laputa/backup-recovery/backup_quiesce.xsh"
  let shipped_path = "/usr/lib/laputa/backup-quiesce.xsh"
  let copies = observe(agent, [copy_path, shipped_path])?.files
  let pinned = quiesce_helper(drill).read_text()?
  assert copies[copy_path] == copies[shipped_path] and copies[shipped_path] == pinned, "installed quiesce helper differs from pinned source"
  wait_scheduler(agent)
  wait_up(agent, QUIESCED, 120s, "logger and dhcp-eth0 up")
  xinit(agent, ["stop", STOPPED])
  let stopping = retry backoff 200ms..200ms within 60s {
    let view = observe(agent)?
    assert is_down(view, STOPPED), f"{STOPPED} is {shown(view, STOPPED)}"
    true
  }
  let _ = stopping ?? { |last| return Err(guest_drill.timed_out(f"{STOPPED} stopped", last)) }
  print f"PASS armed: published recovery bound {seconds_text(bound_ms)}s, {STOPPED} stopped by the operator, jobs={name_list(job_names)}"

  let cases = [
    {job: "backup-timeout", stimulus: Timeout},
    {job: "backup-cancel", stimulus: Cancel},
    {job: "backup-kill", stimulus: Kill},
    {job: "backup-restart", stimulus: Restart},
  ]
  for item in cases {
    let recovery = lost_attempt(agent, item.job, bound_ms, item.stimulus)?
    print f"PASS {item.job}: {recovery.how} released logger and dhcp-eth0 in {seconds_text(recovery.elapsed_ms)}s of {seconds_text(bound_ms)}s, {STOPPED} stayed down, repeated recovery was a no-op"
  }

  let operator = lost_attempt(agent, "backup-operator", bound_ms, .Kill, "logger")?
  print f"PASS backup-operator: recovery in {seconds_text(operator.elapsed_ms)}s preserved the operator's later logger stop and restored dhcp-eth0"
  xinit(agent, ["start", "logger"])
  wait_up(agent, ["logger"], 60s, "logger restored for windows")
  for cut in WINDOWS {
    window_attempt(agent, cut, bound_ms)
  }

  print "PASS backup recovery: timeout, cancellation, SIGKILL and scheduler restart restored acquired services and preserved later operator intent"
}

proc debug_state(agent: Int) [net, process, error] {
  let attempt = try {
    let view = observe(agent)?
    print ("DEBUG scheduler log\n" + guest_drill.tail_text(view.scheduler_log, 6000))
    print ("DEBUG services " + guest_drill.head_text(json.encode(view.services)?, 3000))
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let shipped = shipped_quiesce(drill)?
  let bound_ms = published_bound_ms(shipped.services.len(), flag_value(shipped.flags, "--recover-timeout-ms")?)
  let scratch = guest_drill.scratch_dir(drill, "backup-recovery.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)

  let command = ["/usr/bin/xsh", RUNNER, @shipped.services, STOPPED, @shipped.flags]
  var jobs: List[Job] = [
    {name: "backup-timeout", timeout_ms: TIMEOUT_JOB_MS, retries: null, command},
    {name: "backup-cancel", timeout_ms: 0, retries: {max: 2, delay_ms: 3000}, command},
    {name: "backup-kill", timeout_ms: 0, retries: null, command},
    {name: "backup-restart", timeout_ms: 0, retries: null, command},
    {name: "backup-operator", timeout_ms: 0, retries: null, command},
  ]
  for cut in WINDOWS {
    let window_flags = if cut == "retry" { retry_flags(shipped.flags) } else { shipped.flags }
    jobs += [
      {
        name: f"backup-window-{cut}",
        timeout_ms: 0,
        retries: null,
        command: [
          "/usr/bin/xsh",
          WINDOW_RUNNER_PATH,
          cut,
          @shipped.services,
          STOPPED,
          @window_flags,
        ],
      },
    ]
  }

  guest_drill.create_tap(drill, "rtap0", "192.0.5.1")
  defer guest_drill.delete_tap("rtap0")
  let state = provision_state(drill, scratch, jobs)?
  let console = fp"{scratch}/recovery-console.log"
  let guest = guest_drill.launch(drill, scratch, "recovery", state, "rtap0", console)?
  guest_drill.wait_console(console, "LAPUTA_RECOVERY_AGENT_READY", 420, ["LAPUTA_RECOVERY_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.agent_ping(agent)
  guest_drill.qmp_connect(guest.qmp)
  let checked = try { scenarios(drill, agent, bound_ms, [job.name for job in jobs])? }
  if let Err(problem) = checked {
    debug_state(agent)
    return Err(problem)
  }

  guest_drill.stop_guest(guest)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {...guest_drill.DRILL_OPTIONS, ip_tool: guest_drill.IP_TOOL_OPTION}, command: "backup_recovery.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    guest_drill.enter_netns("LAPUTA_BACKUP_RECOVERY_NETNS", argv)
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    eprint f"FAIL: {problem.message}"
    exit 1
  }
}
