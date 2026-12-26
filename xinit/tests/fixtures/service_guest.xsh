#!/bin/xsh --
##! The guest side of service_vm_host.xsh, never run on a host. As PID 1 it
##! prepares a disposable machine and becomes xinit, whose inittab scans the
##! services written here and runs the proof the kernel command line names.

const SELF = "/guest/service_guest.xsh"
const STATE = p"/run/proof"
const HERMITS = p"/run/proof/hermits"

type UnitStatus = {state: Str, pid: Int, ready: Bool, restarts: Int}

type Identity = {uids: List[Str], gids: List[Str], groups: List[Str]}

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
  let ready = "  readiness: \"notify\",\n  restart: {mode: \"always\", delay_ms: 50},"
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

## A process that leaves its session and group and ignores TERM.
proc hermit() {
  process.set_signal_action("TERM", "ignore")
  fp"{HERMITS}/{process.current_pid()?}".write("")
  idle()
}

## A longrun with one descendant that only its cgroup still ties to it, and one in its group.
proc householder(name: Str) {
  let argv = ["xsh", SELF, "--", "hermit"]
  let _ = process.spawn(process.command_argv(p"/bin/xsh", argv, new_session: true))?
  worker(name)
}

proc tree_services() {
  HERMITS.mkdir()
  let fields = "  readiness: \"notify\",\n  stop_timeout_ms: 100,\n  restart: {mode: \"always\", delay_ms: 20, max_delay_ms: 20},"
  service("house", fields, "\"householder\", \"house\"")
  service("neighbour", fields, "\"worker\", \"neighbour\"")
}

## Every hermit that has started, oldest first. Its file is named for its PID, and PIDs only grow in a fresh guest.
proc hermits(count: Int) -> Result[List[Int]] {
  wait until [entry.name for entry in fs.children(HERMITS)?].len() >= count within 20s every 20ms
  let started = [entry.name.parse_int()? for entry in fs.children(HERMITS)?]
  assert started.len() == count, f"{started.len()} hermits started, not {count}"
  started |> sort
}

## Every hermit but the newest is gone, and the newest runs in the cgroup of its service.
proc only_last_hermit(count: Int) {
  let pids = hermits(count)?
  for pid in pids[..count - 1] { gone(pid) }
  let last = pids[count - 1]
  assert "0::/xinit/house" in fp"/proc/{last}/cgroup".read_lines()?
  assert fp"/proc/{last}/stat".exists()?
}

proc prove_tree() {
  let foreign = process.spawn(process.command_argv(p"/bin/xsh", ["xsh", SELF, "--", "idle"], new_session: true))?
  let neighbour = report_of("neighbour")?
  var house = report_of("house")?
  only_last_hermit(1)
  say("PASS a process in its own session starts inside the service's cgroup")

  process.kill(house.pid, signal: "KILL")
  house = report_of("house", other_than: house.pid)?
  only_last_hermit(2)
  say("PASS a crash ends the whole tree before the service starts again")

  for round in range(3, 13) {
    let _ = xinit("restart", "house")?
    house = report_of("house", other_than: house.pid)?
    only_last_hermit(round)
  }
  say("PASS ten restarts leave one tree")

  assert unit("neighbour")?.pid == neighbour.pid
  let scanner = json.get(json.read(p"/run/xinit/scanner.json")?, ["pid"])?.require(Int)?
  process.kill(scanner, signal: "KILL")
  gone(scanner)
  house = report_of("house", other_than: house.pid)?
  only_last_hermit(13)
  gone(neighbour.pid)
  assert report_of("neighbour", other_than: neighbour.pid)?.pid > 0
  say("PASS a new scanner ends the trees a killed scanner left")

  let _ = xinit("stop", "house")?
  wait until unit("house")?.state == "down" within 20s every 20ms
  gone(house.pid)
  for pid in hermits(13)? { gone(pid) }
  let left = [entry.name for entry in fs.children(p"/sys/fs/cgroup/xinit")? if entry.kind == "dir"]
  assert left == ["neighbour"], left.join(" ")
  say("PASS a stop leaves neither a process nor a cgroup")

  assert process.kill(foreign.pid, signal: "0") is Ok(_)
  say("PASS a process outside the services is not touched")
}

## A service that tries what its domain allows and what it does not.
proc boxed() {
  let refused = [
    {act: "write outside", done: p"/run/proof/outside".write("x") is Ok(_)},
    {act: "read outside", done: p"/etc/passwd".read_text() is Ok(_)},
    {act: "internet socket", done: linux.socket(linux.net_constants().AF_INET, linux.net_constants().SOCK_DGRAM) is Ok(_)},
  ] |> where { |attempt| ! attempt.done } |> map { |attempt| attempt.act } |> collect()
  p"/run/boxed/report".write(refused.join(","))
  unix.write_all_fd((env.get("NOTIFY_FD") ?? "").parse_int()?, b"r")
  idle()
}

proc confined_services() {
  let domain = "read: [\"/bin\", \"/usr\", \"/guest\", \"/proc\"], write: [\"/run/boxed\"]"
  service("boxed", f"  readiness: \"notify\",\n  confine: {{{domain}}},\n  resources: {{cpu_max: 50}},", "\"boxed\"")
  service("impossible", "  readiness: \"notify\",\n  restart: {delay_ms: 600000, max_delay_ms: 600000},\n  confine: {read: [\"/no-such-path\"]},", "\"boxed\"")
}

proc prove_confined() {
  wait until unit("boxed")?.ready within 20s every 20ms
  let report = p"/run/boxed/report".read_text()?
  assert report == "write outside,read outside,internet socket", report
  assert ! p"/run/proof/outside".exists()?
  assert p"/sys/fs/cgroup/xinit/boxed/cpu.max".read_text()?.trim() == "50000 100000"
  say("PASS a confined service writes its own directory and nothing outside it")
  wait until unit("impossible")?.state != "" within 20s every 20ms
  assert unit("impossible")?.pid == 0
  say("PASS a service whose domain cannot be enforced does not start")
}

proc boot() {
  linux.mount(b"proc", p"/proc", fstype: "proc")
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")
  linux.mount(b"cgroup2", p"/sys/fs/cgroup", fstype: "cgroup2")
  linux.mount(b"devtmpfs", p"/dev", fstype: "devtmpfs")
  linux.mount(b"run", p"/run", fstype: "tmpfs", options: ["mode=0755"])
  p"/usr/lib/xinit/services".mkdir()
  STATE.mkdir()
  STATE.chmod(0o1777)
  p"/etc/passwd".write("root:x:0:0:root:/root:/bin/false\nlaputa:x:1000:1000:user:/home/laputa:/bin/false\n")
  p"/etc/group".write("root:x:0:\nwheel:x:4:laputa\ntty:x:5:laputa\nseat:x:26:laputa\nlaputa:x:1000:\nxinit-admin:x:124:\n")
  p"/etc/inittab".write(f"::respawn:/bin/xsh /usr/bin/xinit -- scan boot\n::once:/bin/xsh {SELF} -- proof\n")
  match proof_name()? {
    "tree" => tree_services()
    "confined" => confined_services()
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
    "tree" => prove_tree()
    "confined" => prove_confined()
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
    "hermit" => hermit()
    "boxed" => boxed()
    "householder" => householder(argv[1])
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
