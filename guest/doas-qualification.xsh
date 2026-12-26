#!/bin/xsh

type ChildEvent = {pid: Int, status: Status}

proc qualification_detached(command: Command) [process, time, error] -> Result[Status, Error] {
  let child = spawn command?
  let event = process.wait_timeout([child], 30s)?
  return event.status when event != null
  process.kill(child.pid, signal: "KILL")
  let _ = process.wait_any([child])?
  fail "detached privilege qualification timed out"
}

proc qualification_payload(marker: Str) {
  let identity = unix.id()?
  let root = user.lookup("root")?
  let groups = user.groups("root", primary_gid: root.gid)?
  assert identity.uid == root.uid and identity.euid == root.uid
  assert identity.gid == root.gid and identity.egid == root.gid
  assert identity.supplementary.len() == groups.len()
  for gid in groups { assert gid in identity.supplementary }
  assert env.path("HOME")? == root.home
  assert env.get("USER")? == "root" and env.get("DOAS_USER")? == "laputa"
  assert env.get_or("LAPUTA_LEFT_BEHIND", "")? == "", "the caller's environment reached the command"
  assert p"/proc/self/cgroup".read_text()? == p"/run/doas-qualification/caller-group".read_text()?, "command escaped caller group"
  fp"/run/doas-qualification/{marker}".write("executed\n")
}

pure qualification_ask(words: List[Str]) -> Command {
  process.command_argv(p"/usr/bin/doas", ["doas", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", @words], stdout: p"/dev/null", stderr: p"/dev/null")
}

# The command's end is the client's, and the command does not outlive the client.
proc qualification_ends() {
  assert process.run(qualification_ask(["status"]))?.shell_code()? == 7
  let killed = process.run(qualification_ask(["signal"]))?
  assert killed.signaled() and killed.signal_number()? == process.signal("KILL")?.number
  let client = spawn qualification_ask(["linger"])?
  let marker = p"/run/doas-qualification/linger"
  for _ in range(100) {
    break when marker.exists()?
    time.sleep(50ms)
  }
  let command = marker.read_text()?.trim()
  assert fp"/proc/{command}".exists()?
  let workers = [entry.parent_pid for entry in process.list()? if f"{entry.pid}" == command]
  assert workers.len() == 1
  assert fp"/proc/{workers[0]}/cgroup".read_text()?.trim() == "0::/xinit/doas"
  process.kill(client.pid, signal: "KILL")
  let _ = wait client?
  for _ in range(100) {
    break when ! fp"/proc/{command}".exists()?
    time.sleep(50ms)
  }
  assert ! fp"/proc/{command}".exists()?, "the command outlived its client"
}

# From here on this program can gain no privileges.
proc qualification_confined() {
  linux.set_no_new_privs()
  assert ! process.run(qualification_ask(["payload", "confined"]))?.ok
  assert ! p"/run/doas-qualification/confined".exists()?
}

proc qualification_request_limit() {
  let clients = [unix.connect_stream(p"/run/doas.sock", 5s)? for _ in range(33)]
  let last = clients[-1]
  guard !unix.poll_fds([{fd: last, events: ["readable"]}], 5s)?.is_empty() else { fail "no refusal at the per-user request limit" }
  let reason = bytes.concat([b"\x01", bytes.from_text("too many commands of doas are running")])
  let expected = bytes.concat([b"\x05", bytes.pack_le(reason.len(), 4)?, reason])
  var reply = b""
  while reply.len() < expected.len() {
    let part = unix.read_fd(last, expected.len() - reply.len())?
    guard !part.is_empty() else { fail "short request-limit reply" }
    reply = bytes.concat([reply, part])
  }
  assert reply == expected
  for fd in clients { unix.close_fd(fd) }
}

proc qualification_laputa(terminal: Bool) {
  let identity = unix.id()?
  let laputa = user.lookup("laputa")?
  let groups = user.groups("laputa", primary_gid: laputa.gid)?
  assert identity.uid == laputa.uid and identity.euid == laputa.uid
  assert identity.gid == laputa.gid and identity.egid == laputa.gid
  assert identity.supplementary.len() == groups.len()
  for gid in groups { assert gid in identity.supplementary }
  assert process.session_id()? == process.current_pid()?
  if terminal {
    assert unix.isatty(0) and unix.isatty(1) and unix.isatty(2)
    let _ = unix.controlling_tty()?
  } else {
    assert ! unix.isatty(0) and ! unix.isatty(1) and ! unix.isatty(2)
    match unix.controlling_tty() {
      Ok(_) => fail "unexpected controlling terminal"
      Err(_) => {}
    }
  }
  let marker = if terminal { "terminal" } else { "detached" }
  let status = process.run(process.command_argv(
    p"/usr/bin/doas",
    ["doas", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "payload", marker],
  ))?
  assert status.ok
  if ! terminal {
    qualification_ends()
  }
  let check = process.run(process.command_argv(
    p"/usr/bin/doas",
    ["doas", "-C", "/run/doas-qualification/private.conf"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  ))?
  assert ! check.ok
  if ! terminal { qualification_confined() } else { qualification_request_limit() }
}

proc qualification_nobody() {
  let identity = unix.id()?
  let nobody = user.lookup("nobody")?
  let groups = user.groups("nobody", primary_gid: nobody.gid)?
  assert identity.uid == nobody.uid and identity.euid == nobody.uid
  assert identity.gid == nobody.gid and identity.egid == nobody.gid
  assert identity.supplementary.len() == groups.len()
  for gid in groups { assert gid in identity.supplementary }
  let status = process.run(process.command_argv(
    p"/usr/bin/doas",
    ["doas", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "payload", "unauthorized"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  ))?
  assert ! status.ok
}

proc qualification_denied_command() {
  let identity = unix.id()?
  let laputa = user.lookup("laputa")?
  assert identity.uid == laputa.uid and identity.euid == laputa.uid
  assert identity.gid == laputa.gid and identity.egid == laputa.gid
  let status = process.run(process.command_argv(
    p"/usr/bin/doas",
    ["doas", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "payload", "unauthorized-command"],
    stdout: p"/dev/null", stderr: p"/dev/null",
  ))?
  assert ! status.ok
}

proc qualification_restricted_policy() {
  let config = p"/etc/doas.conf"
  let original = config.read_text()?
  defer config.write(original)
  config.write(f"{original}\ndeny laputa cmd /usr/bin/xsh args /usr/lib/laputa/doas-qualification.xsh payload unauthorized-command\n")
  let status = qualification_detached(process.command_argv(
    p"/usr/bin/su",
    ["su", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "denied-command"],
    stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", new_session: true,
  ))?
  assert status.ok
  assert ! p"/run/doas-qualification/unauthorized-command".exists()?
}

proc qualification_refuse_start(group: Str, directory: Path, marker: Str) {
  let held = unix.open_fd(directory)?
  defer unix.close_fd(held)
  for number in [30, 31, 40, 41, 42] { unix.dup_fd(2, number) }
  unix.dup_fd(held, 43)
  let result = qualification_detached(process.command_argv(p"/usr/bin/xsh", [
    "xsh", "/usr/lib/laputa-doas/start.xsh", "--", "laputa", "root", "dumb", group,
    "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "unexpected", marker,
  ], stderr: p"/dev/null"))?
  for number in [30, 31, 40, 41, 42, 43] { unix.close_fd(number) }
  assert !result.ok and !fp"/run/doas-qualification/{marker}".exists()?
  if marker == "missing-group" { assert result.shell_code()? == 126 }
}

proc qualification_run() {
  let executable = p"/usr/bin/doas".resolve()?.metadata()?
  let root_user = user.lookup("root")?
  assert executable.kind == "file" and executable.uid == root_user.uid and ! executable.setuid
  assert ! executable.world_writable
  assert p"/proc/sys/dev/tty/legacy_tiocsti".read_text()?.trim() == "0"
  let root = p"/run/doas-qualification"
  root.mkdir()
  root.chmod(0o755)
  let caller_group = p"/proc/self/cgroup".read_text()?
  assert "0::/" in caller_group and "/xinit/doas" not in caller_group
  p"/run/doas-qualification/caller-group".write(caller_group)
  p"/run/doas-qualification/private.conf".write("permit nopass root\n", mode: 0o600)
  qualification_refuse_start("/absent-doas-qualification", p"/", "missing-group")
  qualification_refuse_start(caller_group.trim().byte_slice(3), p"/dev/null", "bad-dir")
  let detached = qualification_detached(process.command_argv(
    p"/usr/bin/su",
    ["su", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "detached"],
    stdin: p"/dev/null", stdout: p"/run/doas-qualification/detached.log", stderr: p"/run/doas-qualification/detached.log", new_session: true,
  ))?
  if ! detached.ok {
    p"/dev/console".write(p"/run/doas-qualification/detached.log".read_text()?)
  }
  assert detached.ok
  assert p"/run/doas-qualification/detached".read_text()? == "executed\n"
  let denied = qualification_detached(process.command_argv(
    p"/usr/bin/su",
    ["su", "nobody", "-s", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "nobody"],
    stdin: p"/dev/null", stdout: p"/dev/null", stderr: p"/dev/null", new_session: true,
  ))?
  assert denied.ok
  assert ! p"/run/doas-qualification/unauthorized".exists()?
  let pty = unix.open_pty()?
  let child = unix.spawn_with_tty(process.command_argv(
    p"/usr/bin/su",
    ["su", "laputa", "-s", "/usr/bin/xsh", "/usr/lib/laputa/doas-qualification.xsh", "terminal"],
  ), tty: pty.name)?
  var events: List[ChildEvent] = []
  var tries = 0
  while events.is_empty() and tries < 300 {
    time.sleep(100ms)
    events = unix.reap_child_events()?.collect()
    for chunk in range(0, 16) {
      let _ = chunk
      break unless "readable" in unix.poll_fd(pty.master, ["readable"], timeout_ms: 0)?
      p"/dev/console".write(unix.read_fd(pty.master, 4096)?)
    }
    tries += 1
  }
  if events.is_empty() {
    process.kill(child.pid, signal: "KILL")
    fail "terminal qualification timed out"
  }
  assert events.len() == 1 and events[0].pid == child.pid and events[0].status.ok
  unix.close_fd(pty.replica)
  unix.close_fd(pty.master)
  assert p"/run/doas-qualification/terminal".read_text()? == "executed\n"
  qualification_restricted_policy()
  print "LAPUTA_DOAS_QUALIFICATION_OK"
}

proc main(...argv: List[Str]) [fs, process, env, time, net, error] {
  if argv.is_empty() {
    qualification_run()?
  } else if argv == ["detached"] {
    qualification_laputa(false)?
  } else if argv == ["terminal"] {
    qualification_laputa(true)?
  } else if argv == ["denied-command"] {
    qualification_denied_command()?
  } else if argv == ["nobody"] {
    qualification_nobody()?
  } else if argv == ["status"] {
    exit 7
  } else if argv == ["signal"] {
    process.kill(process.current_pid()?, signal: "KILL")
  } else if argv == ["linger"] {
    p"/run/doas-qualification/linger".write(f"{process.current_pid()?}\n")
    time.sleep(1m)
  } else if argv.len() == 2 and argv[0] == "unexpected" {
    fp"/run/doas-qualification/{argv[1]}".write("started\n")
  } else if argv.len() == 2 and argv[0] == "payload" {
    qualification_payload(argv[1])?
  } else {
    fail "invalid qualification arguments"
  }
}
