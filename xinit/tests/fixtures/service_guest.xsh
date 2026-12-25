#!/bin/xsh --
##! The guest side of service_vm_host.xsh, never run on a host. As PID 1 it
##! prepares a disposable machine and becomes xinit, whose inittab scans the
##! services written here and runs the proof the kernel command line names.

const SELF = "/guest/service_guest.xsh"
const STATE = p"/run/proof"
const FLOOD_LOG = p"/var/log/flood"

type UnitStatus = {state: Str, pid: Int, ready: Bool, restarts: Int}

type Identity = {uids: List[Str], gids: List[Str], groups: List[Str]}

type FloodAccount = {kept: Int, dropped: Int, total: Int}

type Report = {pid: Int, child: Int, cwd: Str, home: Str, identity: Identity}

const OPERATOR = Identity(uids: ["1000", "1000", "1000", "1000"], gids: ["1000", "1000", "1000", "1000"], groups: [])

# xinit gives a `once` entry no terminal.
proc say(line: Str) {
  p"/dev/console".write(f"{line}\n")
}

proc identity_of(pid: Int) -> Result[Identity] {
  var found = Identity(uids: [], gids: [], groups: [])
  for line in fp"/proc/{pid}/status".read_text()?.lines() {
    let words = line.words()
    continue when words.is_empty()
    match words[0] {
      "Uid:" => { found.uids = words[1..] }
      "Gid:" => { found.gids = words[1..] }
      "Groups:" => { found.groups = words[1..] }
      else => {}
    }
  }
  found
}

proc unit(name: Str) -> Result[UnitStatus] {
  let file = fp"/run/xinit/{name}.json"
  return UnitStatus(state: "", pid: 0, ready: false, restarts: 0) unless file.exists()
  json.read(file)?.require(UnitStatus)?
}

proc xinit(...argv: List[Str]) -> Result[Str] {
  let done = run.capture --text --timeout=20s /bin/xsh /usr/bin/xinit -- @argv
  fail f"xinit {argv.join(" ")}: {done.stderr}" unless done.status.ok
  done.stdout
}

proc service(name: Str, fields: Str, argv: Str) {
  fp"/usr/lib/xinit/services/{name}.xsh".write(f"""##! Proof service.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv(p"/bin/xsh", ["xsh", "{SELF}", "--", {argv}], cwd: p"/run/proof", env: {{HOME: "/run/proof"}}),
  targets: ["boot"],
{fields}
}}
""")
}

## A longrun that records its own identity, starts one descendant in its group and reports ready.
proc worker(name: Str) {
  let pid = process.current_pid()?
  let child = process.spawn(process.command_argv(p"/bin/xsh", ["xsh", SELF, "--", "idle"], same_group: true))?
  print --flush f"{name} pid={pid}"
  let report = Report(pid:, child: child.pid, cwd: fs.cwd()?.display(), home: env.get("HOME") ?? "", identity: identity_of(pid)?)
  fp"{STATE}/{name}.json".write_atomic(json.encode(report)?)
  unix.write_all_fd((env.get("NOTIFY_FD") ?? "").parse_int()?, b"r")
  idle()
}

proc idle() {
  while true { time.sleep(1s) }
}

pure running(status: UnitStatus, other_than: Int) -> Bool {
  status.state == "running" and status.ready and status.pid != other_than
}

proc report_of(name: Str, other_than = 0) -> Result[Report] {
  wait until running(unit(name)?, other_than) within 20s every 20ms
  let report = json.read(fp"{STATE}/{name}.json")?.require(Report)?
  assert report.pid == unit(name)?.pid
  report
}

proc gone(pid: Int) {
  wait until ! fp"/proc/{pid}".exists()? within 20s every 20ms
}

proc run_as_services() {
  let ready = "  readiness: \"notify\",\n  ready_timeout_ms: 60000,\n  restart: {mode: \"always\", delay_ms: 50},"
  service("plain", ready, "\"worker\", \"plain\"")
  service("operator", f"{ready}\n  run_as: {{user: \"laputa\"}},", "\"worker\", \"operator\"")
  service("member", f"{ready}\n  run_as: {{user: \"laputa\", group: \"seat\", supplementary_groups: true}},", "\"worker\", \"member\"")
  service("stranger", "  run_as: {user: \"no-such-user\"},\n  restart: {mode: \"never\"},", "\"worker\", \"stranger\"")
  service("outsider", "  run_as: {user: \"laputa\", group: \"no-such-group\"},\n  restart: {mode: \"never\"},", "\"worker\", \"outsider\"")
}

proc prove_run_as() {
  let scanner = json.get(json.read(p"/run/xinit/scanner.json")?, ["pid"])?.require(Int)?
  let root = identity_of(1)?

  let plain = report_of("plain")?
  assert plain.identity == identity_of(scanner)? and plain.identity == root
  say("PASS a service without run_as keeps the scanner's identity")

  let first = report_of("operator")?
  assert first.identity == OPERATOR, json.encode(first.identity)?
  assert identity_of(first.child)? == OPERATOR
  assert first.cwd == "/run/proof" and first.home == "/run/proof"
  say("PASS run_as sets every ID, drops the groups and keeps the environment and directory")

  let member = report_of("member")?.identity
  assert member.uids == OPERATOR.uids and member.gids == ["26", "26", "26", "26"], json.encode(member)?
  assert (member.groups |> sort) == ["26", "4", "5"], json.encode(member)?
  say("PASS a named group and the supplementary groups are applied on request")

  for name in ["stranger", "outsider"] {
    assert unit(name)?.state == "failed" and unit(name)?.pid == 0
    assert ! fp"{STATE}/{name}.json".exists()?
  }
  say("PASS an unknown user or group fails that service without starting it")

  process.kill(first.pid, signal: "KILL")
  let second = report_of("operator", other_than: first.pid)?
  assert second.identity == OPERATOR and unit("operator")?.restarts == 1
  gone(first.child)
  let logs = xinit("logs", "operator")?
  assert f"operator pid={first.pid}" in logs and f"operator pid={second.pid}" in logs, logs
  say("PASS a crash is cleaned up and restarted under the same identity, with its output kept")

  let _ = xinit("stop", "operator")?
  wait until unit("operator")?.state == "down" within 20s every 20ms
  gone(second.pid)
  gone(second.child)
  assert identity_of(scanner)? == root
  assert json.get(json.read(p"/run/xinit/scanner.json")?, ["pid"])?.require(Int)? == scanner
  say("PASS stop ends the descendants and the scanner keeps its identity")
}

proc wait_for(path_value: Path) {
  wait until path_value.exists()? within 30s every 20ms
}

## Write numbered lines to both streams, in bursts that wait for a file when `gate` names one.
proc counter(name: Str, count: Int, gate: Int) {
  for index in range(count) {
    if index == gate {
      fp"{STATE}/{name}.gate".write("")
      wait_for(fp"{STATE}/{name}.go")
    }
    unix.write_all_fd(1, bytes.from_text(f"out-{index}\n"))
    unix.write_all_fd(2, bytes.from_text(f"err-{index}\n"))
  }
  fp"{STATE}/{name}.done".write("")
  idle()
}

proc polite() {
  unix.signal_setup(["TERM"])
  print --flush "hello"
  fp"{STATE}/polite.up".write("")
  while "TERM" not in unix.take_signals()? { time.sleep(20ms) }
  print --flush "goodbye"
}

proc log_services() {
  let never = "  restart: {mode: \"never\"},"
  service("counter", f"{never}\n  run_as: {{user: \"laputa\"}},\n  log: {{mode: \"append\", max_size: 20000, keep: 50}},", "\"counter\", \"counter\", \"3000\", \"1500\"")
  service("flood", f"{never}\n  log: {{mode: \"append\", max_size: 0, keep: 0}},", "\"counter\", \"flood\", \"4000\", \"3000\"")
  service("brief", never, "\"brief\"")
  service("polite", "  restart: {mode: \"always\"},", "\"polite\"")
  FLOOD_LOG.mkdir()
  linux.mount(b"flood", FLOOD_LOG, fstype: "tmpfs", options: ["size=64k", "mode=0700"])
}

proc numbers(name: Str, prefix: Str) -> Result[List[Int]] {
  [line.byte_slice(4) as Int for line in xinit("logs", name)?.lines() if line.starts_with(prefix)]
}

proc logger_pid(name: Str) -> Result[Int] {
  fp"/run/xinit/log/{name}.lock".read_text()?.trim().parse_int()?
}

proc flood_account() -> Result[FloodAccount] {
  var kept = 0
  var dropped = 0
  for line in xinit("logs", "flood")?.lines() {
    if line.starts_with("dropped ") {
      dropped += line.words()[1] as Int
    } else {
      kept += 1
    }
  }
  FloodAccount(kept:, dropped:, total: kept + dropped)
}

proc prove_logs() {
  wait_for(p"/run/proof/counter.gate")
  wait until xinit("logs", "-n", "1", "counter")? in ["out-1499\n", "err-1499\n"] within 20s every 50ms
  let first = logger_pid("counter")?
  process.kill(first, signal: "KILL")
  p"/run/proof/counter.go".write("")
  wait_for(p"/run/proof/counter.done")
  let all = [index for index in range(3000)]
  wait until numbers("counter", "err-")?.len() == 3000 within 30s every 100ms
  assert numbers("counter", "out-")? == all and numbers("counter", "err-")? == all
  assert logger_pid("counter")? != first and p"/var/log/counter/current.3".exists()?
  say("PASS both streams stay complete and ordered across rotations and a killed logger")

  wait until unit("brief")?.state == "down" within 20s every 20ms
  wait until xinit("logs", "-t", "brief")?.ends_with(" err last words\n") within 20s every 50ms
  wait until ! fp"/proc/{logger_pid("brief")?}".exists()? within 20s every 20ms
  say("PASS a service that fails at once keeps its message, and its logger ends")

  wait_for(p"/run/proof/flood.gate")
  p"/run/proof/flood.go".write("")
  wait_for(p"/run/proof/flood.done")
  linux.mount(b"flood", FLOOD_LOG, fstype: "tmpfs", options: ["remount", "size=4m", "mode=0700"])
  wait until flood_account()?.total == 8000 within 20s every 200ms
  let account = flood_account()?
  assert account.dropped > 0 and account.kept > 0
  say(f"PASS a full disk never blocks the service, and the log counts what it lost ({account.kept} kept, {account.dropped} dropped)")

  let current = p"/var/log/polite/current"
  wait_for(p"/run/proof/polite.up")
  wait until xinit("logs", "polite")? == "hello\n" within 20s every 50ms
  current.remove()
  p"/run/proof/polite.up".remove()
  let polite_logger = logger_pid("polite")?
  let _ = xinit("restart", "polite")?
  wait_for(p"/run/proof/polite.up")
  wait until xinit("logs", "polite")? == "goodbye\nhello\n" within 20s every 50ms
  assert logger_pid("polite")? == polite_logger
  assert current.metadata()?.mode % 0o1000 == 0o600
  say("PASS a removed log is created again, and one logger spans a restart")

  let scanner = json.get(json.read(p"/run/xinit/scanner.json")?, ["pid"])?.require(Int)?
  let loggers = [logger_pid(name)? for name in ["counter", "flood", "polite"]]
  p"/run/proof/polite.up".remove()
  process.kill(scanner, signal: "TERM")
  gone(scanner)
  for pid in loggers { assert ! fp"/proc/{pid}".exists()? }
  wait_for(p"/run/proof/polite.up")
  wait until xinit("logs", "polite")? == "goodbye\nhello\ngoodbye\nhello\n" within 20s every 50ms
  say("PASS scanner shutdown stores the last output and leaves no logger")
}

proc boot() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  linux.mount(b"run", p"/run", fstype: "tmpfs", options: ["mode=0755"])
  p"/usr/lib/xinit/services".mkdir()
  STATE.mkdir()
  STATE.chmod(0o1777)
  p"/etc/passwd".write("root:x:0:0:root:/root:/bin/false\nlaputa:x:1000:1000:user:/home/laputa:/bin/false\n")
  p"/etc/group".write("root:x:0:\nwheel:x:4:laputa\ntty:x:5:laputa\nseat:x:26:laputa\nlaputa:x:1000:\nxinit-admin:x:124:\n")
  p"/etc/inittab".write(f"::respawn:/bin/xsh /usr/bin/xinit -- scan boot\n::once:/bin/xsh {SELF} -- proof\n")
  match proof_name()? {
    "logs" => log_services()
    else => run_as_services()
  }
  unix.exec(process.command_argv(p"/bin/xsh", ["xsh", "/usr/bin/xinit"], env: {PATH: "/bin:/usr/bin"}))
}

proc proof_name() -> Result[Str] {
  for word in p"/proc/cmdline".read_text()?.words() {
    return word.byte_slice(12) when word.starts_with("xinit_proof=")
  }
  fail "the kernel command line names no xinit_proof="
}

proc prove() {
  wait until p"/run/xinit/scanner.json".exists()? within 20s every 20ms
  match proof_name()? {
    "run-as" => prove_run_as()
    "logs" => prove_logs()
    other => fail f"unknown proof {other}"
  }
}

proc main(...argv: List[Str]) {
  if argv.is_empty() {
    fail "only PID 1 of a disposable guest may run this" unless process.current_pid()? == 1
    boot()
    return
  }
  match argv[0] {
    "worker" => worker(argv[1])
    "idle" => idle()
    "counter" => counter(argv[1], argv[2] as Int, argv[3] as Int)
    "polite" => polite()
    "brief" => {
      eprint --flush "last words"
      exit 1
    }
    "proof" => {
      match prove() {
        Ok(_) => say("XINIT_GUEST_OK")
        Err(problem) => say(f"XINIT_GUEST_FAILED {problem.message}")
      }
      process.kill(1, signal: "USR2")
    }
    other => fail f"unknown mode {other}"
  }
}
