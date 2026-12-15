##! Bounded QMP exchanges over a connected Unix stream.
## Whether a lost response may hide a completed mutation.
export enum QmpRequestKind { QmpReadOnly, QmpMutation }
## A command or a pause in milliseconds between commands in one QMP session.
export enum QmpStep { QmpExecute(Str, Str, QmpRequestKind), QmpDelay(Int) }
## Protocol failures, command rejections, and uncertain mutation outcomes.
export error QmpError = Protocol(message: Str) | Rejected(message: Str) | Indeterminate(operation: Str)

proc qmp_wait(fd: Int, event: Str, deadline: Int) {
  let remaining = deadline - time.monotonic()?
  return Err(QmpError.Protocol("QMP deadline expired")) when remaining <= 0
  let ready = unix.poll_fd(fd, [event], timeout_ms: (remaining + 999999) / 1000000)?
  if !(event in ready) { return Err(QmpError.Protocol("QMP socket unavailable or timed out")) }
}

type QmpFrame = {message: Any, pending: Bytes}
type QmpReply = {value: Any, pending: Bytes}

proc qmp_frame(fd: Int, pending: Bytes, deadline: Int) -> Result[QmpFrame, Error] {
  var buffer = pending
  var scanned = 0
  loop {
    return Err(QmpError.Protocol("QMP deadline expired")) when time.monotonic()? >= deadline
    let endings = regex.find_bytes("\n", buffer.slice(scanned))?
    if !endings.is_empty() {
      let end = scanned + endings[0].start
      return Err(QmpError.Protocol("QMP frame exceeds 1 MiB")) when end > 1048576
      let message = json.decode(buffer.slice(0, end) as Str)?
      return Err(QmpError.Protocol("QMP deadline expired")) when time.monotonic()? >= deadline
      return {message, pending: buffer.slice(end + 1)}
    }
    return Err(QmpError.Protocol("QMP frame exceeds 1 MiB")) when buffer.len() > 1048576
    scanned = buffer.len()
    qmp_wait(fd, "readable", deadline)
    let part = unix.read_fd(fd, 4096)?
    return Err(QmpError.Protocol("QMP socket closed")) when part.is_empty()
    buffer = bytes.concat([buffer, part])
  }
}

proc qmp_send(fd: Int, payload: Bytes, deadline: Int) {
  var offset = 0
  while offset < payload.len() {
    qmp_wait(fd, "writable", deadline)
    let written = unix.write_fd(fd, payload.slice(offset))?
    return Err(QmpError.Protocol("QMP socket closed while writing")) when written == 0
    offset += written
  }
}

proc qmp_response(fd: Int, pending: Bytes, id: Int, deadline: Int) -> Result[QmpReply, Error] {
  var buffer = pending
  loop {
    let frame = qmp_frame(fd, buffer, deadline)?
    buffer = frame.pending
    let message = frame.message
    continue when json.get(message, ["event"], null) != null
    if json.get(message, ["id"], null) != id { return Err(QmpError.Protocol("unexpected QMP response id")) }
    let failure = json.get(message, ["error"], null)
    return Err(QmpError.Rejected(json.encode(failure)?)) when failure != null
    return {value: json.get(message, ["return"])?, pending: buffer}
  }
}

proc qmp_command(fd: Int, pending: Bytes, execute: Str, arguments: Any, id: Int, deadline: Int) -> Result[QmpReply, Error] {
  let request = json.encode({execute, arguments, id})? + "\n"
  qmp_send(fd, bytes.from_text(request), deadline)
  qmp_response(fd, pending, id, deadline)?
}

## Execute ordered steps on one Unix connection with a session deadline.
export proc qmp_run(socket: Path, steps: List[QmpStep], timeout_ms: Int) [net, process, time, error] -> Result[Unit, Error] {
  return Err(QmpError.Protocol("QMP timeout must be positive")) when timeout_ms <= 0
  qmp_run_until(socket, steps, time.monotonic()? + timeout_ms * 1000000)
}

## Execute ordered steps before an absolute process-local monotonic deadline in nanoseconds.
export proc qmp_run_until(socket: Path, steps: List[QmpStep], deadline: Int) [net, process, time, error] -> Result[Unit, Error] {
  let remaining = deadline - time.monotonic()?
  return Err(QmpError.Protocol("QMP deadline expired")) when remaining <= 0
  let fd = unix.connect_stream(socket, timeout: time.millis((remaining + 999999) / 1000000))?
  defer unix.close_fd(fd)
  let greeting = qmp_frame(fd, b"", deadline)?
  let _ = json.get(greeting.message, ["QMP"])?.require(Record)?
  let capabilities = qmp_command(fd, greeting.pending, "qmp_capabilities", {}, 1, deadline)?
  var pending = capabilities.pending
  var id = 2
  for step in steps {
    match step {
      QmpDelay(milliseconds) => {
        if milliseconds < 0 or milliseconds * 1000000 > deadline - time.monotonic()? {
          return Err(QmpError.Protocol("QMP delay exceeds deadline"))
        }
        time.sleep(time.millis(milliseconds))
      },
      QmpExecute(execute, arguments, kind) => {
        let decoded = json.decode(arguments)?
        let result = qmp_command(fd, pending, execute, decoded, id, deadline)
        match result {
          Ok(reply) => {
            pending = reply.pending
            id += 1
          },
          Err(QmpError.Rejected {message}) => return Err(QmpError.Rejected(message)),
          Err(failure) => {
            return Err(QmpError.Indeterminate(execute)) when kind == QmpMutation
            return Err(failure)
          },
        }
      },
    }
  }
  Ok()
}
