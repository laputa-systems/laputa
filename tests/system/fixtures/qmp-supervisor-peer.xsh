##! Fake QEMU: serves the QMP socket named on its command line and records what
##! the supervisor asked for under the profile root. The test that installs it
##! prepends the shebang for its XSH.

type QmpKey = {data: Str}
type QmpKeyEvent = {key: QmpKey, down: Bool}
type QmpEvent = {data: QmpKeyEvent}
enum Axis: Str { X = "x", Y = "y" }
enum Motion: Str { Absolute = "abs" }
type QmpCoordinate = {axis: Axis, value: Int}
type QmpAxis = {type: Motion, data: QmpCoordinate}
type QmpRequest = {execute: Str, id: Int, arguments: Any}

proc argument_after(name: Str) [error] -> Result[Str] {
  for i in range(args.len()) {
    return args[i + 1] when args[i] == name
  }
  Err(error.failure(f"missing {name}"))
}

proc append_line(file: Path, line: Str) {
  let before = if file.exists() { file.read_text()? } else { "" }
  file.write(f"{before}{line}\n")
}

proc send(conn: Int, data: Str) {
  let c = linux.net_constants()
  var rest = bytes.from_text(data)
  while ! rest.is_empty() {
    let sent = linux.sendto(conn, rest, null, c.MSG_NOSIGNAL)?
    rest = rest[sent..]
  }
}

proc send_return(conn: Int, id: Int) {
  send(conn, f"""{{"return":{{}},"id":{id}}}
""")
}

proc send_error(conn: Int, id: Int, desc: Str) {
  send(conn, f"""{{"error":{{"class":"GenericError","desc":{json.encode(desc)?}}},"id":{id}}}
""")
}

type Line = {line: Str, rest: Str, eof: Bool}

proc read_line(conn: Int, buffered: Str) -> Result[Line] {
  var pending = buffered
  while true {
    let end = pending.find("\n")
    if end != null {
      return {line: pending[0..end], rest: pending[end + 1..pending.byte_len()], eof: false}
    }
    let chunk = unix.read_fd(conn, 65536)?
    break when chunk.is_empty()
    pending += chunk.utf8()?
  }
  {line: pending, rest: "", eof: pending == ""}
}

pure expected_input() -> List[Str] {
  var expected: List[Str] = []
  for key in ["l", "a", "p", "u", "t", "a", "ret"] {
    for down in [true, false] {
      expected += [f"{key}:{down}"]
    }
  }
  expected + ["ctrl:true", "d:true", "d:false", "ctrl:false"]
}

proc serve(conn: Int, root: Path) [net, fs, process, io, error] {
  append_line(fp"{root}/connections", "connection")
  send(conn, "{\"QMP\":{}}\n")
  let opening = read_line(conn, "")?
  let first = json.decode(opening.line)?.require(Record)?
  let first_execute: Str = first.get("execute")?.require()?
  let first_id: Int = first.get("id")?.require()?
  assert first_execute == "qmp_capabilities"
  let reject_ready = fp"{root}/reject-ready"
  if reject_ready.exists()? {
    reject_ready.remove()
    send_error(conn, first_id, "retry ready")
    return
  }
  send_return(conn, first_id)
  var previous_id = first_id
  var received: List[Str] = []
  var buffered = opening.rest
  while true {
    let next = read_line(conn, buffered)?
    break when next.eof
    buffered = next.rest
    let request = json.decode(next.line)?.require(QmpRequest)?
    assert request.id > previous_id
    previous_id = request.id
    let arguments = request.arguments.require(Record)?
    if request.execute == "input-send-event" {
      let events: List[Any] = arguments.get("events")?.require()?
      if let Ok(motion) = arguments.get("events")?.require(List[QmpAxis]) {
        assert !(root / "native-events").exists()?
        assert motion == [
          QmpAxis(Absolute, QmpCoordinate(X, 28672)),
          QmpAxis(Absolute, QmpCoordinate(Y, 8192)),
        ]
      } else {
        let keys: List[QmpEvent] = arguments.get("events")?.require()?
        received += [[f"{event.data.key.data}:{event.data.down}" for event in keys].join(",")]
      }
      append_line(root / "native-events", json.encode(events)?)
    } else if request.execute == "screendump" {
      let filename: Str = arguments.get("filename")?.require()?
      append_line(fp"{root}/screenshot-requests", filename)
      let reject = fp"{root}/reject-screenshot"
      if reject.exists()? {
        reject.remove()
        send_error(conn, request.id, "retry screenshot")
        continue
      }
      let previous = root / "terminal.ppm"
      if previous.exists() and !fp"{filename}".exists() {
        previous.copy(to: fp"{filename}")
      } else {
        let pixel = bytes.from_ints(if fp"{root}/reader-exits".exists() { [0, 0, 0] } else { [255, 0, 255] })?
        fp"{filename}".write(bytes.concat([b"P6\n16 1\n255\n"].extend([pixel for _ in range(16)])))
      }
      if fp"{root}/ready-after-capture".exists()? {
        print "LAPUTA_FIXTURE_PROOF_READY"
        io.flush_stdout()
      }
      if fp"{root}/final-failure".exists()? {
        eprint "QEMU_FATAL after screenshot"
        io.flush_stderr()
      }
    } else {
      fail f"unexpected QMP request: {next.line}"
    }
    break when fp"{root}/disconnect-input".exists()? and ! received.is_empty() and received[received.len() - 1] == "l:true"
    send_return(conn, request.id)
  }
  if received.len() == 18 {
    assert received == expected_input()
    if fp"{root}/interrupted-capture".exists() {
      print "LAPUTA_PROOF_SCREENSHOT ghostty-clocksource: Watchdog remote CPU 1 read timed out"
      print "text"
    }
    if (root / "terminal.ppm").exists() {
      print "LAPUTA_PROOF_SCREENSHOT ghostty-text"
      print "LAPUTA_PROOF_SCREENSHOT play-text"
    } else {
      print "LAPUTA_FIXTURE_PROOF_OK"
    }
    io.flush_stdout()
  }
}

proc main() [net, fs, process, io, error] {
  if args.len() == 2 and args[0] == "-run-with" and args[1] == "help" {
    print "  exit-with-parent=<bool (on/off)>"
    return
  }
  let socket_path = argument_after("-qmp")?.split(",")[0]
  let root = fp"{argument_after("-kernel")?}".parent.parent
  if fp"{root}/startup-exit".exists()? {
    eprint "qemu: device model missing"
    exit 1
  }
  # XSH traps TERM for its own cancellation, which a blocked accept never
  # reaches; QEMU stand-ins must die when the supervisor terminates them.
  process.set_signal_action("TERM", "default")
  fp"{root}/qemu-pid".write(f"{process.current_pid()?}")
  fp"{root}/kernel-cmdline".write(argument_after("-append")?)
  let c = linux.net_constants()
  let server = linux.socket(c.AF_UNIX, c.SOCK_STREAM)?
  linux.bind(server, {family: "unix", address: socket_path[5..socket_path.byte_len()]})
  linux.listen(server, 8)
  let greeting = if fp"{root}/ready-after-capture".exists()? { "LAPUTA_PROOF_SCREENSHOT browser-page" } else { "LAPUTA_FIXTURE_PROOF_READY" }
  print $greeting
  io.flush_stdout()
  while true {
    let accepted = linux.accept(server)?
    serve(accepted.fd, root)
    unix.close_fd(accepted.fd)
  }
}

main()?
