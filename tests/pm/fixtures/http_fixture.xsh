##! Sequential HTTP/1.0 serving for the test fixture servers: one GET per
##! connection, and a body delimited by the close unless the caller adds
##! Content-Length.

## One parsed request; the connection stays open until it is answered.
export type HttpFixtureRequest = {conn: Int, peer: Str, line: Str, target: Str, headers: Map[Str]}

## Listens on an ephemeral IPv4 port and publishes the port number to a file.
export proc http_fixture_listen(host: Str, port_file: Path) [net, fs, process, error] -> Result[Int, Error] {
  let c = linux.net_constants()
  let listener = linux.socket(c.AF_INET, c.SOCK_STREAM)?
  linux.setsockopt_int(listener, c.SOL_SOCKET, c.SO_REUSEADDR, 1)
  linux.bind(listener, {family: "inet", address: host, port: 0})
  linux.listen(listener, 5)
  # XSH traps TERM for its own cancellation, which a blocked accept never
  # reaches; the owning test stops the server with TERM.
  process.set_signal_action("TERM", "default")
  port_file.write_atomic(f"{linux.getsockname(listener)?.port}")
  listener
}

proc read_head(conn: Int) -> Result[Str] {
  var received = b""
  while true {
    let chunk = unix.read_fd(conn, 4096)?
    return "" when chunk.is_empty()
    received = bytes.concat([received, chunk])
    let text = received as Str
    let end = text.find("\r\n\r\n")
    return text[0..end] when end != null
    return "" when received.len() > 65536
  }
  ""
}

proc send_all(conn: Int, data: Bytes) {
  let c = linux.net_constants()
  var rest = data
  while ! rest.is_empty() {
    let sent = linux.sendto(conn, rest, null, c.MSG_NOSIGNAL)?
    rest = rest[sent..]
  }
}

## Answers one request and closes its connection. A client that went away is
## reported and does not stop the server.
export proc http_fixture_reply(
  request: HttpFixtureRequest,
  status: Int,
  reason: Str,
  headers: List[Str],
  body: Bytes,
  log = true,
) [net, process, io, error] {
  let c = linux.net_constants()
  let head = [f"HTTP/1.0 {status} {reason}"].extend(headers).join("\r\n") + "\r\n\r\n"
  if let Err(problem) = send_all(request.conn, bytes.concat([bytes.from_text(head), body])) {
    eprint f"{request.peer}: {problem.message}"
  }
  if log {
    eprint f"{request.peer} - - \"{request.line}\" {status} -"
  }
  io.flush_stderr()
  let _ = linux.shutdown(request.conn, c.SHUT_WR)
  let _ = unix.close_fd(request.conn)
}

## Answers with an error status and a short HTML body.
export proc http_fixture_error(request: HttpFixtureRequest, status: Int, reason: Str, log = true) [net, process, io, error] {
  let body = bytes.from_text(f"<!DOCTYPE HTML>\n<p>Error code: {status}</p>\n<p>Message: {reason}.</p>\n")
  http_fixture_reply(
    request,
    status,
    reason,
    ["Connection: close", "Content-Type: text/html;charset=utf-8", f"Content-Length: {body.len()}"],
    body,
    log:,
  )
}

## Blocks until the next GET request. Other methods are refused with 501.
export proc http_fixture_next(listener: Int, log = true) [net, process, io, error] -> Result[HttpFixtureRequest, Error] {
  while true {
    let accepted = linux.accept(listener)?
    let head = read_head(accepted.fd) ?? ""
    let lines = head.split("\r\n")
    let words = lines[0].split(" ")
    if words.len() < 2 {
      let _ = unix.close_fd(accepted.fd)
      continue
    }
    var headers: Map[Str] = {}
    for line in lines[1..] {
      let colon = line.find(":")
      if colon != null {
        headers[line[0..colon].lower()] = line[colon + 1..line.byte_len()].trim()
      }
    }
    let request = HttpFixtureRequest(
      conn: accepted.fd,
      peer: accepted.peer.address,
      line: lines[0],
      target: words[1],
      headers:,
    )
    return request when words[0] == "GET"
    http_fixture_error(request, 501, f"Unsupported method ('{words[0]}')", log:)
  }
}
