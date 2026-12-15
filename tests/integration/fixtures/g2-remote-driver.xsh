##! Verified native SSH operations for the G2 lifecycle drill.
use system.remote

proc main(...argv: List[Str]) [fs, process, net, env, time, error, io] {
  let repo = Path(argv[0])
  let port = argv[1].parse_int()?
  let key = Path(argv[2])
  let host_key = argv[3]
  let account = argv[4]
  let operation = argv[5]
  let timeout_ms = argv[6].parse_int()?
  let program = remote.remote_program(repo)?
  let target: remote.RemoteTarget = {host: "127.0.0.1", port: port, user: account, key: key, host_key: host_key, timeout_ms: timeout_ms}
  if operation == "inspect" {
    with session = remote.remote_connect(target)? {
      print json.encode(remote.remote_inspect(session, program)?)?
    }
  } else if operation == "info" {
    with session = remote.remote_connect(target)? {
      print json.encode(ssh.info(session)?)?
    }
  } else if operation == "run" {
    let request = json.decode(argv[7])?.require(List[Str])?
    with session = remote.remote_connect(target)? {
      let result = remote.remote_run(session, program, request)?
      print json.encode({exit_code: result.exit_code, signaled: result.signaled, truncated: result.truncated, stdout: result.stdout.utf8() ?? "", stderr: result.stderr.utf8() ?? ""})?
    }
  } else if operation == "read" {
    let log_path = argv[7]
    with session = remote.remote_connect(target)? {
      let result = remote.remote_run(session, program, ["/usr/bin/cat", log_path])?
      print json.encode({exit_code: result.exit_code, stdout: result.stdout.utf8() ?? "", stderr: result.stderr.utf8() ?? ""})?
    }
  } else if operation == "stage" {
    let source = Path(argv[7])
    let name = argv[8]
    let digest = remote.remote_digest(source)?
    with session = remote.remote_connect(target)? {
      print json.encode(remote.remote_stage(session, program, source, name, digest)?)?
    }
  } else if operation == "diagnose" {
    with session = remote.remote_connect(target)? {
      print json.encode(remote.remote_diagnose(session, program)?)?
    }
  } else if operation == "wrong-key" {
    let wrong: remote.RemoteTarget = {...target, host_key: "SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"}
    match remote.remote_connect(wrong) {
      Ok(_) => fail "a wrong host key was accepted"
      Err(SshError.HostKeyMismatch {..}) => print "refused"
      Err(other) => fail "unexpected host key failure: " + other.message
    }
  } else {
    fail "unknown remote driver operation"
  }
}
main(@args)?
