##! Local QMP protocol cases. Each test plays the peer for one run of
##! tests/system/fixtures/qmp-client.xsh, built with the XSH named by $XSH or
##! the one running the test.

type Session = {scratch: FsRoot, server: Int, conn: Int, client: ProcessHandle, stdout: Path, stderr: Path, stdin: Int?}
type Finished = {status: Int, stdout: Str, stderr: Str}
type Request = {line: Record, execute: Str, id: Int}

proc start(ctx: TestContext, kind: Str, hold_stdin = false) -> Result[Session] {
  let repo = path.absolute(p".")?
  # The socket path must fit sun_path, which the test's own directory may not.
  fp"{repo}/.work/tmp".mkdir()
  let scratch = fs.tempdir_in(fp"{repo}/.work/tmp")?
  let dir = scratch.host_path()?
  let socket = fp"{dir}/q"
  let c = linux.net_constants()
  let server = linux.socket(c.AF_UNIX, c.SOCK_STREAM)?
  linux.bind(server, {family: "unix", address: socket.display()})
  linux.listen(server, 1)
  let configured = (e"XSH" ?? "").trim()
  let xsh = if configured == "" { ctx.xsh_bin } else { fp"{configured}" }
  let script = fp"{repo}/tests/system/fixtures/qmp-client.xsh"
  let argv = [xsh.display(), script.display(), "--", socket.display(), kind]
  let environment = {XSH_MODULE_PATH: repo.display(), XSH_UNIX_REAL: "1"}
  let stdout = fp"{dir}/stdout"
  let stderr = fp"{dir}/stderr"
  var stdin = null
  var reader = null
  var input = p"/dev/null"
  if hold_stdin {
    input = fp"{dir}/stdin"
    fs.mkfifo(input, 0o600)
    reader = unix.open_fd(input, nonblock: true)?
    stdin = unix.open_fd(input, write: true)?
  }
  let command = process.command_argv(xsh, argv, repo, environment, stdin: input, stdout:, stderr:)
  let client = spawn command?
  if let fd = reader {
    unix.close_fd(fd)
  }
  assert ! unix.poll_fd(server, ["readable"], 3000)?.is_empty(), "the client never connected"
  {scratch, server, conn: linux.accept(server)?.fd, client, stdout, stderr, stdin}
}

proc finish(session: Session, limit = 5s) -> Result[Finished] {
  let done = process.wait_timeout([session.client], limit)?
  assert done != null, "the client did not exit in time"
  unix.close_fd(session.conn)
  unix.close_fd(session.server)
  if let fd = session.stdin {
    unix.close_fd(fd)
  }
  let status = done.status.shell_code()?
  {status, stdout: session.stdout.read_text()?, stderr: session.stderr.read_text()?}
}

proc receive(conn: Int, max: Int, limit_ms = 3000) -> Result[Bytes] {
  assert ! unix.poll_fd(conn, ["readable"], limit_ms)?.is_empty(), "the peer read timed out"
  unix.read_fd(conn, max)?
}

proc read_line(conn: Int, limit_ms = 3000) -> Result[Bytes] {
  let c = linux.net_constants()
  let parts: List[Bytes] = collect {
    while true {
      assert ! unix.poll_fd(conn, ["readable"], limit_ms)?.is_empty(), "the peer read timed out"
      let peeked = linux.recvfrom(conn, 65536, c.MSG_PEEK)?.data
      break when peeked.is_empty()
      let endings = regex.find_bytes("\n", peeked)?
      let wanted = if endings.is_empty() { peeked.len() } else { endings[0].start + 1 }
      yield unix.read_fd(conn, wanted)?
      break when ! endings.is_empty()
    }
  }
  bytes.concat(parts)
}

proc read_request(conn: Int, limit_ms = 3000) -> Result[Request] {
  let line = json.decode(read_line(conn, limit_ms)?.utf8()?)?.require(Record)?
  let execute: Str = line.get("execute")?.require()?
  let id: Int = line.get("id")?.require()?
  {line, execute, id}
}

proc send(conn: Int, data: Bytes, limit_ms = 3000) {
  let c = linux.net_constants()
  var rest = data
  while ! rest.is_empty() {
    assert ! unix.poll_fd(conn, ["writable"], limit_ms)?.is_empty(), "the peer write timed out"
    let sent = linux.sendto(conn, rest, null, c.MSG_NOSIGNAL + c.MSG_DONTWAIT)?
    rest = rest[sent..]
  }
}

proc send_text(conn: Int, text: Str, limit_ms = 3000) {
  send(conn, bytes.from_text(text), limit_ms)
}

pure returned(id: Int) -> Str {
  f"""{{"return":{{}},"id":{id}}}
"""
}

pure refused(id: Int, desc: Str) -> Str {
  f"""{{"error":{{"class":"GenericError","desc":"{desc}"}},"id":{id}}}
"""
}

proc negotiate(conn: Int, limit_ms = 3000) -> Result[Request] {
  send_text(conn, "{\"QM", limit_ms)
  send_text(conn, "P\":{}}\r\n", limit_ms)
  let capability = read_request(conn, limit_ms)?
  assert capability.execute == "qmp_capabilities"
  send_text(conn, returned(capability.id), limit_ms)
  let request = read_request(conn, limit_ms)?
  assert request.execute == "query-status"
  assert request.id != capability.id
  request
}

test test_stop_and_continue_dispatch_once_and_skip_events [fs, net, process, env, time, error] { |ctx|
  for command in ["stop", "cont"] {
    let session = start(ctx, command)?
    send_text(session.conn, "{\"QMP\":{}}\n")
    let capability = read_request(session.conn)?
    send_text(session.conn, returned(capability.id))
    let request = read_request(session.conn)?
    send_text(session.conn, "{\"event\":\"STOP\"}\n" + returned(request.id))
    assert read_line(session.conn)?.is_empty()
    let result = finish(session)?
    assert result.status == 0, result.stderr
    assert [capability.execute, request.execute] == ["qmp_capabilities", command]
  }
}

test test_stop_rejection_is_reported_without_replay [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "stop")?
  send_text(session.conn, "{\"QMP\":{}}\n")
  let capability = read_request(session.conn)?
  send_text(session.conn, returned(capability.id))
  let request = read_request(session.conn)?
  send_text(session.conn, refused(request.id, "cannot stop"))
  assert read_line(session.conn)?.is_empty()
  let result = finish(session)?
  assert result.status != 0
  assert "cannot stop" in result.stderr
  assert [capability.execute, request.execute] == ["qmp_capabilities", "stop"]
}

test test_commands_share_one_deadline_with_a_slow_peer [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "slow-multi")?
  let first = negotiate(session.conn)?
  time.sleep(120ms)
  send_text(session.conn, returned(first.id))
  assert read_request(session.conn)?.execute == "query-name"
  assert read_line(session.conn)?.is_empty()
  let result = finish(session)?
  assert result.status != 0
  assert "timed out" in result.stderr or "deadline expired" in result.stderr, result.stderr
}

test test_fragmented_greeting_and_coalesced_event_and_response [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  let request = negotiate(session.conn)?
  send_text(session.conn, "{\"event\":\"STOP\"}\r\n" + returned(request.id).replace("\n", with: "\r\n"))
  let result = finish(session)?
  assert result.status == 0, result.stderr
  assert "ok" in result.stdout
}

test test_buffered_event_flood_cannot_outlive_session_deadline [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "flood")?
  let request = negotiate(session.conn)?
  time.sleep(20ms)
  process.kill(session.client.pid, signal: "STOP")
  {
    defer process.kill(session.client.pid, signal: "CONT")
    var events = ""
    for _ in range(100) {
      events += "{\"event\":\"X\"}\n"
    }
    send_text(session.conn, events + returned(request.id))
    time.sleep(250ms)
  }
  let result = finish(session)?
  assert result.status != 0
  assert "deadline expired" in result.stderr
}

test test_multiple_commands_share_connection_and_use_unique_ids [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "multi")?
  let first = negotiate(session.conn)?
  send_text(session.conn, returned(first.id))
  let second = read_request(session.conn)?
  assert second.execute == "query-name"
  assert second.id != first.id
  send_text(session.conn, returned(second.id))
  let result = finish(session)?
  assert result.status == 0, result.stderr
}

test test_rejected_command_is_not_indeterminate [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "mutation")?
  let request = negotiate(session.conn)?
  send_text(session.conn, refused(request.id, "no"))
  let result = finish(session)?
  assert result.status != 0
  assert "Rejected" in result.stderr
  assert "Indeterminate" not in result.stderr
}

test test_blockstats_decodes_one_row_per_backend_past_events [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "blockstats")?
  send_text(session.conn, "{\"QMP\":{}}\n")
  let capability = read_request(session.conn)?
  send_text(session.conn, returned(capability.id))
  let request = read_request(session.conn)?
  assert request.execute == "query-blockstats"
  let root = "{\"device\":\"root\",\"stats\":{\"rd_bytes\":4096,\"wr_bytes\":512,\"rd_operations\":2,\"wr_operations\":1}}"
  let data = "{\"node-name\":\"data0\",\"stats\":{\"wr_bytes\":8192,\"wr_operations\":3}}"
  send_text(session.conn, "{\"event\":\"BLOCK_IO_ERROR\"}\n" + f"""{{"return":[{root},{data}],"id":{request.id}}}
""")
  let result = finish(session)?
  assert result.status == 0, result.stderr
  assert result.stdout.lines() == ["root||4096|512|2|1", "|data0|0|8192|0|3"], result.stdout
}

test test_blockstats_error_reply_reports_qemu_description [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "blockstats")?
  send_text(session.conn, "{\"QMP\":{}}\n")
  let capability = read_request(session.conn)?
  send_text(session.conn, returned(capability.id))
  let request = read_request(session.conn)?
  send_text(session.conn, refused(request.id, "no block layer"))
  let result = finish(session)?
  assert result.status != 0
  assert "Rejected" in result.stderr, result.stderr
  assert "no block layer" in result.stderr, result.stderr
}

test test_lost_mutation_reply_is_indeterminate [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "mutation")?
  let _ = negotiate(session.conn)?
  linux.shutdown(session.conn, linux.net_constants().SHUT_RDWR)
  let result = finish(session)?
  assert result.status != 0
  assert "Indeterminate" in result.stderr
}

test test_disconnect_at_mutation_send_is_indeterminate [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "mutation")?
  send_text(session.conn, "{\"QMP\":{}}\n")
  let capability = read_request(session.conn)?
  send_text(session.conn, returned(capability.id))
  linux.shutdown(session.conn, linux.net_constants().SHUT_RDWR)
  let result = finish(session)?
  assert result.status != 0
  assert "Indeterminate" in result.stderr
}

test test_wrong_response_id_is_rejected [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  let request = negotiate(session.conn)?
  send_text(session.conn, returned(request.id + 1))
  let result = finish(session)?
  assert result.status != 0
  assert "unexpected QMP response id" in result.stderr
}

test test_frame_limit_is_enforced [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  var block = b"x"
  while block.len() < 1048576 + 4096 {
    block = bytes.concat([block, block])
  }
  let c = linux.net_constants()
  var rest = block[0..1048576 + 4096]
  while ! rest.is_empty() {
    assert ! unix.poll_fd(session.conn, ["writable"], 3000)?.is_empty(), "the peer write timed out"
    let sent = linux.sendto(session.conn, rest, null, c.MSG_NOSIGNAL + c.MSG_DONTWAIT)
    break when sent is Err(_)
    let count = sent?
    rest = rest[count..]
  }
  let result = finish(session)?
  assert result.status != 0
  assert "frame exceeds" in result.stderr
}

test test_silent_peer_times_out_and_connection_closes [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  assert receive(session.conn, 1)?.is_empty()
  let result = finish(session)?
  assert result.status != 0
  assert "timed out" in result.stderr
}

test test_large_request_retries_after_peer_drains [fs, net, process, env, time, error] { |ctx|
  let host = system.uname()?
  let poll_syscalls = {x86_64: "271", aarch64: "73"}
  guard host.sysname == "Linux" and host.machine in poll_syscalls else {
    test.skip("requires Linux ppoll observation")
    return
  }
  let poll_syscall = poll_syscalls.get(host.machine)?
  let session = start(ctx, "backpressure")?
  send_text(session.conn, "{\"QMP\":{}}\n", 12000)
  let capability = read_request(session.conn, 12000)?
  send_text(session.conn, returned(capability.id), 12000)
  let c = linux.net_constants()
  assert ! unix.poll_fd(session.conn, ["readable"], 12000)?.is_empty()
  assert ! linux.recvfrom(session.conn, 1, c.MSG_PEEK)?.data.is_empty()
  let deadline = time.monotonic()? + 8000000000
  var waiting = false
  while ! waiting and time.monotonic()? < deadline and process.wait_timeout([session.client], 1ms)? == null {
    for task in fs.children(fp"/proc/{session.client.pid}/task")? {
      let fields = (fp"{task.path}/syscall".read_text() ?? "").split(" ")
      if fields[0] == poll_syscall {
        waiting = true
        break
      }
    }
    if ! waiting {
      time.sleep(5ms)
    }
  }
  assert waiting, "client did not wait for a stalled peer"
  let request = read_request(session.conn, 12000)?
  assert request.execute == "query-status"
  var expected = "A"
  while expected.byte_len() < 4194304 {
    expected += expected
  }
  let arguments = request.line.get("arguments")?.require(Record)?
  let payload: Str = arguments.get("payload")?.require()?
  assert payload == expected
  send_text(session.conn, returned(request.id), 12000)
  assert receive(session.conn, 1, 12000)?.is_empty()
  let result = finish(session, limit: 15s)?
  assert result.status == 0, result.stderr
  assert result.stdout == "ok\n"
}

test test_error_and_timeout_close_socket_while_caller_stays_alive [fs, net, process, env, time, error] { |ctx|
  for kind in ["caught-error", "caught-timeout"] {
    let session = start(ctx, kind, hold_stdin: true)?
    if kind == "caught-error" {
      send_text(session.conn, "{\"QMP\":{}}\n")
      let capability = read_request(session.conn)?
      send_text(session.conn, returned(capability.id + 1))
    }
    assert receive(session.conn, 1)?.is_empty()
    assert process.wait_timeout([session.client], 1ms)? == null, "caller exited before socket closure"
    if let fd = session.stdin {
      assert unix.write_fd(fd, b"release\n")? == 8
      unix.close_fd(fd)
    }
    let result = finish({...session, stdin: null})?
    assert result.status == 0, result.stderr
    assert result.stdout == "caught\n"
  }
}

test test_partial_greeting_eof_fails [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  send_text(session.conn, "{\"QMP\":")
  linux.shutdown(session.conn, linux.net_constants().SHUT_RDWR)
  let result = finish(session)?
  assert result.status != 0
  assert "QMP socket" in result.stderr
}

test test_invalid_greeting_fails_before_request [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  send_text(session.conn, "{\"other\":{}}\n")
  assert read_line(session.conn)?.is_empty()
  let result = finish(session)?
  assert result.status != 0
}

test test_eof_before_greeting_fails [fs, net, process, env, time, error] { |ctx|
  let session = start(ctx, "readonly")?
  linux.shutdown(session.conn, linux.net_constants().SHUT_RDWR)
  let result = finish(session)?
  assert result.status != 0
  assert "QMP socket" in result.stderr
}
