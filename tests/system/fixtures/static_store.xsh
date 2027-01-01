##! A loopback HTTP server over the directory STORE, with the part of static hosting that an update uses: Range. It writes its address to STORE.url and one line for each answer to STORE.log. A file STORE.faults/NAME spoils the answers for NAME, one line for each: `status CODE`, `cut BYTES`, `stall BYTES`, `zeros BYTES`, `damage` or `whole`.
const first_port = 20000
const ports = 20000

pure header(lines: List[Str], name: Str) -> Str? {
  for line in lines { return line.split(":", maxsplit: 1)[1].trim() when line.lower().starts_with(f"{name}:") }
  null
}

proc next_fault(store: Path, name: Str) -> Result[List[Str], Error] {
  let file = fp"{store}.faults/{name}"
  return Ok(["none"]) unless file.exists()?
  let lines = file.read_lines()?
  if lines.len() > 1 { file.write_lines(lines[1..lines.len()]) } else { file.remove() }
  Ok(lines[0].split(" "))
}

proc answer(connection: TcpConnection, status: Int, headers: List[Str], body: Bytes) {
  let head = [f"HTTP/1.1 {status} answer", "Connection: close", @headers, "", ""].join("\r\n")
  connection.send(bytes.concat([bytes.from_text(head), body]), timeout: 10s)
}

proc serve(connection: TcpConnection, store: Path) -> Result[Unit, Error] {
  var text = ""
  while "\r\n\r\n" not in text {
    let part = connection.recv(4096, timeout: 5s)?
    return Ok() when part.is_empty()
    text += part.utf8()?
  }
  let lines = text.split("\r\n")
  let target = lines[0].split(" ")[1]
  return Ok() when ".." in target
  let file = fp"{store}{target}"
  let range_text = header(lines, "range") ?? ""
  let fault = next_fault(store, file.name())?
  let argument = if fault.len() > 1 { fault[1] as Int } else { 0 }

  var status = 200
  var body = b""
  var length = 0
  var headers: List[Str] = []
  if fault[0] == "status" {
    status = argument
    headers = ["Retry-After: 0"]
  } else if ! file.exists()? {
    status = 404
  } else {
    let data = file.read_bytes()?
    if range_text != "" and fault[0] != "whole" {
      let start = range_text.delete("bytes=-") as Int
      status = 206
      headers += [f"Content-Range: bytes {start}-{data.len() - 1}/{data.len()}"]
      body = data[start..data.len()]
    } else {
      body = data
    }
    body = bytes.concat([b"damage", body[6..body.len()]]) when fault[0] == "damage"
    length = body.len()
    body = body[0..argument] when fault[0] in ["cut", "stall"]
    body = bytes.zero(argument)? when fault[0] == "zeros"
  }
  headers += [f"Content-Length: {length}"]
  let journal = fp"{store}.log"
  journal.write(f"{journal.read_text()?}{status} {target} {range_text}\n")
  answer(connection, status, headers, body)
  # Nothing more arrives until the client gives up or loses its power.
  if fault[0] == "stall" { let _ = connection.recv(1, timeout: 120s) }
  Ok()
}

proc main(store_name: Str) [fs, net, time, error] {
  let store = fp"{store_name}"
  fp"{store}.log".write("")
  var port = first_port + time.now() % ports
  var opened = net.listen("127.0.0.1", port)
  for _ in range(100) {
    break when opened is Ok(_)
    port += 1
    opened = net.listen("127.0.0.1", port)
  }
  let listener = opened?
  fp"{store}.url".write_atomic(f"http://127.0.0.1:{port}")
  loop {
    if let Ok(connection) = listener.accept(timeout: 1s) {
      if let Err(problem) = serve(connection, store) { eprint f"{problem.message}" }
      connection.close()
    }
  }
}
