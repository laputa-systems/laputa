#!/bin/xsh --
##! Log in to the packaged OxiSH login server over loopback TCP and check what each session gets.
##! Mode "login" must pass. The other modes break one property each and must fail on its check.
error SshLoginError = Failed

const PORT = 2222
const HOST_KEY = p"/etc/oxish/host_ed25519_key"
const ACCOUNTS = p"/etc/oxish/accounts"
const PROBE = "/usr/bin/xsh /usr/lib/asterinas/case/probe.xsh"
const WORK = p"/run/ssh-login"
const SERVER_LOG = p"/run/ssh-login/server.log"
const PROMPT_END = "\x1b]133;B"

type Client = {key: Path, host_key: Str}
type Outcome = {code: Int, out: Str, err: Str}
type Reading = {before: Str, after: Str}
type Terminal = {pid: Int, master: Int, replica: Int}

proc check(name: Str, ok: Bool, detail: Str) [fs, io, error] {
  if ok {
    eprint --flush f"SSH_OK {name}"
    return
  }
  eprint --flush f"SSH_CHECK_FAILED {name}: {detail.trim()}"
  if SERVER_LOG.exists()? {
    eprint --flush f"server log: {SERVER_LOG.read_text()?.trim()}"
  }
  fail f"ssh-login check failed: {name}"
}

proc generate_key(path: Path) [fs, process, env, error] -> Result[Str, Error] {
  run oxish-keygen "-f" $path "-C" "ssh-login" > /dev/null
  let public = run.text oxish-keygen "-y" "-f" $path
  Ok(public.trim())
}

pure server_argv(accounts: Path, group_file: Path, extra: List[Str]) -> List[Str] {
  [
    "--mode", "login", "--bind", "127.0.0.1", "--port", f"{PORT}", "--host-key-file", f"{HOST_KEY}",
    "--accounts", f"{accounts}", "--passwd-file", "/etc/passwd", "--group-file", f"{group_file}",
    @extra,
  ]
}

proc server_refusal(argv: List[Str]) [fs, process, env, error] -> Result[Str, Error] {
  match try { run.capture --text --timeout=5s oxish-server @argv } {
    Ok(out) => Ok(f"exit status {out.status.shell_code()?}: {out.stdout}{out.stderr}")
    Err(problem) => Ok(f"the server was not refused: {problem.message}")
  }
}

proc session(client: Client, login: Str, command: Str) [fs, process, env, error] -> Result[Outcome, Error] {
  let out = run.capture --text --timeout=30s ssh "-p" $PORT "-i" $client.key "--host-key" $client.host_key "-T" f"{login}@127.0.0.1" $command
  Ok({code: out.status.shell_code()?, out: out.stdout, err: out.stderr})
}

proc wait_listening() [process, time, error] {
  for _ in range(100) {
    for listener in process.port(PORT)? {
      return when listener.state == "LISTEN"
    }
    time.sleep(100ms)
  }
  fail "the login server did not listen"
}

proc expect(terminal: Terminal, pending: Str, marker: Str) [process, io, time, error] -> Result[Reading, Error] {
  var seen = pending
  for _ in range(300) {
    let parts = seen.split(marker)
    return Ok({before: parts[0], after: parts[1..].join(marker)}) when parts.len() > 1
    if "readable" in unix.poll_fd(terminal.master, ["readable"], timeout_ms: 100)? {
      seen += unix.read_fd(terminal.master, 4096)?.decode_lossy()
    }
  }
  Err(SshLoginError.Failed(f"no {marker.trim()} from the terminal: {seen}"))
}

proc wait_exit(terminal: Terminal) [process, io, time, error] -> Result[Int, Error] {
  for _ in range(300) {
    for event in unix.reap_child_events()?.collect() {
      return Ok(event.status.shell_code()?) when event.pid == terminal.pid
    }
    if "readable" in unix.poll_fd(terminal.master, ["readable"], timeout_ms: 100)? {
      let _ = unix.read_fd(terminal.master, 4096)?
    }
  }
  process.kill(terminal.pid, "KILL")?
  Err(SshLoginError.Failed("the terminal session did not end"))
}

proc open_terminal(client: Client, login: Str) [process, error] -> Result[Terminal, Error] {
  let pty = unix.open_pty()?
  unix.set_window_size(31, 97, fd: pty.master)?
  let argv = ["ssh", "-p", f"{PORT}", "-i", f"{client.key}", "--host-key", client.host_key, "-t", f"{login}@127.0.0.1"]
  let child = unix.spawn_with_tty(process.command_argv(p"/usr/bin/ssh", argv), tty: pty.name)?
  Ok({pid: child.pid, master: pty.master, replica: pty.replica})
}

proc type_line(terminal: Terminal, line: Str) [process, io, error] {
  unix.write_all_fd(terminal.master, bytes.from_text(f"{line}\r"))?
}

proc account_groups(login: Str, gid: Int) [fs, error] -> Result[Str, Error] {
  var groups = [gid]
  for line in p"/etc/group".read_text()?.lines() {
    if let [_, _, id, members] = line.split(":") {
      groups = [@groups, id as Int] when login in members.split(",")
    }
  }
  Ok((groups |> sort |> map f"{.}").join(","))
}

proc main() [fs, process, env, io, time, net, error] {
  let mode = p"/usr/lib/asterinas/case/mode".read_text()?.trim()
  if mode not in ["login", "root-allowed", "groups-dropped", "window-frozen"] {
    fail f"unknown ssh-login mode {mode}"
  }
  let account = user.lookup("laputa")?
  let groups = account_groups(account.name, account.gid)?
  WORK.mkdir(true)
  WORK.chmod(0o700)
  let home = fp"{account.home}"
  if !home.exists()? {
    home.mkdir(true)
    fs.chown(home, account, false)
  }
  if !HOST_KEY.parent().exists()? {
    HOST_KEY.parent().mkdir(true)
  }
  if !HOST_KEY.exists()? {
    let _ = generate_key(HOST_KEY)?
  }
  let fingerprint_line = run.text oxish-keygen "-l" "-f" $HOST_KEY
  let host_key = fingerprint_line.words()[1]
  let public = generate_key(WORK / "client")?
  let _ = generate_key(WORK / "stranger")?
  let owner = {key: WORK / "client", host_key: host_key}
  let stranger = {key: WORK / "stranger", host_key: host_key}

  var group_file = p"/etc/group"
  if mode == "groups-dropped" {
    group_file = p"/etc/oxish/group"
    let kept = [line for line in p"/etc/group".read_text()?.lines() if !line.starts_with("tty:")]
    group_file.write(kept.join("\n") + "\n", mode: 0o644)
  }
  let extra = if mode == "root-allowed" { ["--allow-root-login"] } else { [] }

  let loose = p"/etc/oxish/loose-accounts"
  loose.write(f"{account.name} {public}\n")
  loose.chmod(0o660)
  let loose_refusal = server_refusal(server_argv(loose, group_file, extra))?
  check("accounts-mode-refused", "not writable by others" in loose_refusal, loose_refusal)

  let rooted = p"/etc/oxish/root-accounts"
  rooted.write(f"root {public}\n", mode: 0o600)
  let root_refusal = server_refusal(server_argv(rooted, group_file, extra))?
  check("root-account-refused", "is root or in root's group" in root_refusal, root_refusal)

  ACCOUNTS.write(f"{account.name} {public}\n", mode: 0o600)
  let argv = server_argv(ACCOUNTS, group_file, extra)
  let server = spawn run oxish-server @argv > /dev/null 2> $SERVER_LOG ?
  defer server.cancel(signal: "TERM", kill_after: 2s)
  wait_listening()

  let id = session(owner, account.name, "id -u")?
  check("exec-login", id.code == 0 and id.out.trim() == f"{account.uid}", f"client status {id.code}: {id.out}{id.err}")
  let refused = session(stranger, account.name, "id -u")?
  check("wrong-key-refused", refused.code == 255 and "authentication failed" in refused.err, f"client status {refused.code}: {refused.out}{refused.err}")
  let root = session(owner, "root", "id -u")?
  check("root-login-refused", root.code == 255 and "authentication failed" in root.err, f"client status {root.code}: {root.out}{root.err}")

  let identity = session(owner, account.name, f"{PROBE} identity")?
  let expected_identity = f"PROBE_IDENTITY uid={account.uid} euid={account.uid} gid={account.gid} egid={account.gid} groups={groups}"
  let expected_root = f"PROBE_ROOT setuid=refused setresuid=refused setgroups=refused host-key=refused uid={account.uid} euid={account.uid} groups={groups}"
  let report = f"{identity.out}{identity.err}"
  check("exec-identity", expected_identity in identity.out.lines(), f"expected {expected_identity}, got {report}")
  check("root-not-regained", expected_root in identity.out.lines(), f"expected {expected_root}, got {report}")

  let exited = session(owner, account.name, "exit 7")?
  check("exec-exit-status", exited.code == 7, f"client status {exited.code}: {exited.err}")
  let killed = session(owner, account.name, "process.kill(process.current_pid()?, \"KILL\")")?
  check("exec-signal", killed.code == 137, f"client status {killed.code}: {killed.err}")

  let terminal = open_terminal(owner, account.name)?
  let prompt = expect(terminal, "", PROMPT_END)?
  type_line(terminal, f"{PROBE} terminal")
  let tty_line = expect(terminal, expect(terminal, prompt.after, "PROBE_TTY ")?.after, "\n")?
  let tty = tty_line.before.trim()
  let expected_tty = f"pts=true owner={account.uid} mode={0o600} controlling=true size=31x97"
  check("pty-allocated", tty == expected_tty, f"expected {expected_tty}, got {tty}")
  if mode != "window-frozen" {
    unix.set_window_size(40, 120, fd: terminal.master)?
  }
  let resized_line = expect(terminal, expect(terminal, tty_line.after, "PROBE_RESIZED ")?.after, "\n")?
  let resized = resized_line.before.trim()
  check("pty-window-change", resized == "40x120", f"expected 40x120, got {resized}")
  let _ = expect(terminal, resized_line.after, PROMPT_END)?
  type_line(terminal, "exit 7")
  let code = wait_exit(terminal)?
  check("pty-exit-status", code == 7, f"client status {code}")
  unix.close_fd(terminal.replica)?
  unix.close_fd(terminal.master)?
  eprint --flush "SSH_DONE"
}
main()
