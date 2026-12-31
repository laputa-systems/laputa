#!/bin/xsh
##! One request of doas: who asks, whether they may, the password, and the command until it ends. Runs as root and belongs to nobody's terminal.
use confine
use policy
use wire

const POLICY = p"/etc/doas.conf"
const MORE_POLICY = p"/etc/doas.d"
const SHADOW = p"/etc/shadow"
const START = "/usr/lib/laputa-doas/start.xsh"

const CONNECTION = 30
const LOG = 31
# Where start.xsh finds the command's standard streams and its directory.
const STREAMS = 40

const LONGEST_REQUEST = 1048576
const LONGEST_PASSWORD = 4096
const LONGEST_NAME = 200
const REQUEST_TIME = 5s
const PASSWORD_TIME = 2m
const WRONG_PASSWORD_DELAY = 2s

const SO_PEERGROUPS = 59
const SO_PEERPIDFD = 77
const MOST_GROUPS_BYTES = 65536

# What the kernel says of the process that connected.
type Caller = {pid: Int, uid: Int, name: Str, groups: List[Int], cgroup: Str, confined: Bool}

type Asked = {quiet: Bool, target: Str, term: Str, argv: List[Str], lent: List[Int]}

proc log(text: Str) {
  let _ = unix.write_all_fd(LOG, bytes.from_text(f"{text}\n"))
}

proc refuse(why: Str, status: Int = 1) {
  let _ = wire.send(CONNECTION, wire.REFUSED, bytes.concat([bytes.pack_le(status, 1)?, bytes.from_text(why)]))
}

proc caller() -> Result[Caller, Error] {
  let names = linux.net_constants()
  let peer = linux.getsockopt_bytes(CONNECTION, names.SOL_SOCKET, names.SO_PEERCRED, 12)?
  let pid = bytes.unpack_le(peer, 4, 0)?
  let uid = bytes.unpack_le(peer, 4, 4)?
  guard pid > 0 else { fail "the caller is in another process namespace" }
  let own = [bytes.unpack_le(number, 4, 0)? for number in linux.getsockopt_bytes(CONNECTION, names.SOL_SOCKET, SO_PEERGROUPS, MOST_GROUPS_BYTES)?.chunks(4)]
  let held = bytes.unpack_le(linux.getsockopt_bytes(CONNECTION, names.SOL_SOCKET, SO_PEERPIDFD, 4)?, 4, 0)?
  defer unix.close_fd(held)
  let bound = confine.confined(fp"/proc/{pid}")?
  let cgroup = group_of(pid)?
  # The number was that of the caller all the time if the caller still runs now.
  guard unix.poll_fds([{fd: held, events: ["readable"]}], 0ms)?.is_empty() else { fail "the caller has ended" }
  Ok(Caller(pid:, uid:, name: user.by_uid(uid)?.name, groups: [bytes.unpack_le(peer, 4, 8)?, @own], cgroup:, confined: bound))
}

proc read_request(message: wire.Message) -> Result[Asked, Error] {
  guard message.kind == wire.REQUEST else { fail "the client sent no request" }
  let words = message.body.utf8()?.split("\0")
  guard words.len() >= 5 and words[-1] == "" and words[3] != "" else { fail "the request names no command" }
  guard message.lent.len() in [4, 5] else { fail f"the request came with {message.lent.len()} descriptors" }
  Ok(Asked(quiet: words[0] == "n", target: words[1], term: words[2], argv: words[3..words.len() - 1], lent: message.lent))
}

pure named(name: Str, uid: Int) -> List[Str] {
  [name, f"{uid}"]
}

proc is_password_of(name: Str, password: Str, lock_probe = false) -> Result[Bool, Error] {
  for line in SHADOW.read_text()?.lines() {
    let fields = line.split(":")
    continue unless fields[0] == name
    guard fields.len() >= 2 else { fail "missing password field" }
    return Ok(true) when lock_probe and password == "" and fields[1] in ["", "*"]
    return Ok(fields[1].starts_with("$") and applet.verify_password(password, fields[1]))
  }
  Ok(false)
}

# Ask for the password of NAME. Returns why the answer is not enough, or null.
proc ask(name: Str) -> Result[Str?, Error] {
  wire.send(CONNECTION, wire.ASK)
  let answer = wire.receive(CONNECTION, LONGEST_PASSWORD, PASSWORD_TIME)?
  return Ok("no password was given") when answer == null
  guard answer.kind == wire.PASSWORD else { fail "the client sent no password" }
  return Ok(null) when is_password_of(name, answer.body.utf8() ?? "")?
  time.sleep(WRONG_PASSWORD_DELAY)
  Ok("Authentication failed")
}

# The control group of the caller, where the command goes: it lives as long as the caller's service and counts against its limits. This process stays out
# of it, because the caller may be able to freeze it.
proc group_of(pid: Int) -> Result[Str, Error] {
  for line in fp"/proc/{pid}/cgroup".read_text()?.lines() {
    return Ok(line.byte_slice(3)) when line.starts_with("0::/")
  }
  fail "the caller has no readable cgroup v2 membership"
}

# Run the command until it ends. If the client leaves or asks for it, end the command.
proc carry(who: Caller, asked: Asked, target: Str) -> Result[Unit, Error] {
  for index in range(4) { unix.dup_fd(asked.lent[index], STREAMS + index) }
  let term = if rx"^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$".matches(asked.term) { asked.term } else { "dumb" }
  let start = process.command_argv(p"/usr/bin/xsh", ["xsh", START, "--", who.name, target, term, who.cgroup, @asked.argv], cwd: p"/", env: {PATH: "/usr/bin:/bin"}, env_clear: true)
  let command = if asked.lent.len() == 5 {
    let terminal = unix.ttyname(asked.lent[4])?
    guard terminal.starts_with("/dev/pts/") else { fail f"{terminal} is not a terminal of a program" }
    unix.spawn_with_tty(start, terminal)?.pid
  } else {
    unix.spawn_process_group(start, new_session: true)?.pid
  }
  for fd in [STREAMS, STREAMS + 1, STREAMS + 2, STREAMS + 3, @asked.lent] { unix.close_fd(fd) }
  var watched = [CONNECTION]
  while true {
    let event = unix.wait_pid1_event(1h, ready_fds: watched)?
    for child in event.children {
      continue when child.pid != command
      let body = if child.status.signaled() { [1, child.status.signal_number()?] } else { [0, child.status.shell_code()?] }
      let _ = wire.send(CONNECTION, wire.ENDED, bytes.concat([bytes.pack_le(part, 1)? for part in body]))
      return
    }
    if !event.ready.is_empty() {
      watched = []
      for signal in ["TERM", "CONT"] { let _ = unix.kill_process_group(command, signal) }
    }
  }
}

# Check the password for the screen lock.
proc unlock(who: Caller, message: wire.Message) -> Result[Unit, Error] {
  guard message.kind == wire.UNLOCK and message.lent.is_empty() else { fail "invalid unlock request" }
  let password = message.body.utf8()?
  if "\0" not in password and is_password_of(who.name, password, lock_probe: true)? { return wire.send(CONNECTION, wire.UNLOCKED) }
  if password != "" {
    log(f"wrong password for the lock: {who.name} (process {who.pid})")
    time.sleep(WRONG_PASSWORD_DELAY)
  }
  refuse("Authentication failed")
}

pure shortened(name: Str) -> Str {
  if name.byte_len() <= LONGEST_NAME { name } else { f"{name[0..LONGEST_NAME / 4]}... of {name.byte_len()} bytes" }
}

proc serve(for_lock: Bool) -> Result[Unit, Error] {
  let message = wire.receive(CONNECTION, if for_lock { LONGEST_PASSWORD } else { LONGEST_REQUEST }, REQUEST_TIME)?
  # One that leaves without a request gets no line in the log, which it could fill.
  return when message == null
  # A process can confine itself after it connected, so this comes after its request.
  let who = caller()?
  if who.confined {
    log(f"refused: process {who.pid} of {who.name} is confined")
    refuse("a confined program cannot become another user")
    return
  }
  return unlock(who, message) when for_lock
  let asked = read_request(message)?
  let target = user.lookup(asked.target) ?? null
  if target == null {
    refuse(f"no user {asked.target}")
    return
  }
  var names = named(who.name, who.uid)
  for gid in who.groups {
    names += [f":{gid}"]
    if let Ok(known) = group.by_gid(gid) { names += [f":{known.name}"] }
  }
  let rules = match policy.load_all(POLICY, MORE_POLICY) {
    Ok(found) => found
    Err(problem) => {
      log(f"nothing is permitted: {problem.message}")
      refuse("the policy has an error, so nothing is permitted; the log of the doas service says where")
      return
    }
  }
  let answer = policy.decide(rules, names, named(target.name, target.uid), asked.argv)
  let what = f"{who.name} (process {who.pid}) as {target.name}: {json.encode(shortened(asked.argv[0]))?}"
  if answer == .No {
    log(f"refused: {what}")
    refuse("not permitted")
    return
  }
  if answer == .Password {
    let problem = if asked.quiet { "a password is needed" } else { ask(who.name)? }
    if problem != null {
      log(f"refused, {problem}: {what}")
      refuse(problem)
      return
    }
  }
  log(f"permitted: {what}")
  wire.send(CONNECTION, wire.STARTED)
  carry(who, asked, target.name)
}

proc main(kind: Str) [fs, net, process, env, time, io, error] {
  unix.pid1_setup([], subreaper: false, allow_non_pid1: true)
  if let Err(problem) = serve(kind == "unlock") {
    log(f"a request ends: {problem.message}")
    refuse("the request failed; the log of the doas service says why")
  }
}
