#!/bin/xsh
##! Private stdin-only root step for the experimental Workstation wifi command.
const DIRECTORY = p"/run/laputa-station"
const SOCKET = p"/run/laputa-station/control"

type Network = {ssid: Str, signal: Int, protection: Str}
type Overview = {networks: List[Network], saved: List[Str], connected: Str}

proc receive(fd: Int, limit: Int, seconds: Int) -> Result[Bytes, Error] {
  let deadline = time.monotonic()? + seconds * 1000000000
  var data = b""
  while data.len() <= limit {
    let left = deadline - time.monotonic()?
    guard left > 0 and ! unix.poll_fds([{fd, events: ["readable"]}], time.millis((left + 999999) / 1000000))?.is_empty() else { fail "timeout" }
    let part = unix.read_fd(fd, limit + 1 - data.len())?
    return data when part.is_empty()
    data = bytes.concat([data, part])
  }
  fail "message too long"
}

proc control() {
  guard args.is_empty() and applet.current_euid() == 0 else { fail "root step only" }
  let input = receive(0, 512, 5)?
  guard ! input.is_empty() else { fail "missing request" }
  let folder = fs.stat(DIRECTORY, follow_symlinks: false)?
  guard folder.kind == "dir" and folder.uid == 0 and folder.mode % 4096 == 0o700 else { fail "unsafe control directory" }
  let socket = fs.stat(SOCKET, follow_symlinks: false)?
  guard socket.kind == "socket" and socket.uid == 0 and socket.mode % 4096 == 0o600 and socket.nlink == 1 else { fail "unsafe control socket" }
  let fd = unix.connect_stream(SOCKET, 2s)?
  defer unix.close_fd(fd)
  guard unix.write_fd(fd, input)? == input.len() else { fail "short request" }
  linux.shutdown(fd, linux.net_constants().SHUT_WR)
  let reply = receive(fd, 65536, 90)?
  return when reply == b"ok"
  let overview = json.decode(reply as Str)?.require_exact(Overview)?
  print (json.encode(overview)?)
}

if control() is Err(_) {
  eprint "wifi: station unavailable or request refused"
  exit 1
}
