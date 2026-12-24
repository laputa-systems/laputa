##! Native SSH client for the maintained-guest network-recovery drill. Each
##! operation opens one fresh session to the DHCP-assigned address, verifies the
##! pinned host key, and runs one fixed guest command. `hold` runs two commands
##! in one session and waits in between until the file named by its argument
##! exists. The host test owns the keys and decides when a connection should
##! succeed or fail.
const HOLD_LIMIT_MS = 120000

proc main(...argv: List[Str]) [fs, process, net, env, time, error, io] {
  let host = argv[0]
  let port = argv[1].parse_int()?
  let key = Path(argv[2])
  let host_key = argv[3]
  let operation = argv[4]
  let argument = if argv.len() > 5 { argv[5] } else { "" }
  let command = match operation {
    "probe" => "print \"ssh-probe-ok\"",
    "hold" => "print \"ssh-held\"",
    "info" => "",
    "read" => f"print p\"{argument}\".read_text()?.trim()",
    "status" => "let out = p\"/home/probe/ssh-status.out\"; let err = p\"/home/probe/ssh-status.err\"; for name in [\"dhcp-eth0\", \"ra-eth0\", \"dhcp6-eth0\"] { let s = process.run(process.command_argv(p\"/usr/bin/xinit\", [\"xinit\", \"status\", name], p\"/home/probe\", {}, b\"\", out, err, timeout: 15s))?; assert s.ok; print out.read_text()?.trim() }",
    else => { fail "unknown probe operation" },
  }
  with session = ssh.connect({host: host, port: port, user: "probe", key: key, host_key: host_key, timeout_ms: 6000})? {
    let info = ssh.info(session)?
    if info.host_key != host_key {
      fail f"host key {info.host_key} differs from the pinned {host_key}"
    }
    if operation == "info" {
      print $info.host_key
    } else {
      let result = ssh.exec(session, command, {timeout_ms: 20000})?
      if result.exit_code != 0 or result.missing {
        fail "remote command failed: " + (result.stderr.utf8() ?? "")
      }
      io.write_stdout_bytes(result.stdout)?
      return when operation != "hold"

      io.flush_stdout()?
      var waited = 0
      while ! Path(argument).exists()? {
        fail "the held session was never released" when waited >= HOLD_LIMIT_MS
        time.sleep(100ms)
        waited += 100
      }

      let again = ssh.exec(session, "print \"ssh-held-again\"", {timeout_ms: 20000})?
      fail "the held session lost its second command" when again.exit_code != 0 or again.missing
      io.write_stdout_bytes(again.stdout)?
    }
  }
}
main(@args)?
