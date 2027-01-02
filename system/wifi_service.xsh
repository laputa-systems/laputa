#!/bin/xsh
##! Root-only experimental station, serialized with the controller's event loop.
use system.wifi_controller as ctl
use system.wifi_saved as store
use system.wifi_service_protocol as protocol

const RUNTIME = p"/run/laputa-station"
const DIRECTORY = p"/var/lib/laputa-station"
const SOCKET = p"/run/laputa-station/control"

type Reply = {controller: ctl.Controller, body: Bytes}

proc private_dir(path: Path) {
  for ancestor in [path.parent().parent(), path.parent()] {
    let parent = fs.stat(ancestor, follow_symlinks: false)?
    guard parent.kind == "dir" and parent.uid == 0 and parent.mode.bit_and(0o022) == 0 else { fail "unsafe station parent" }
  }
  if fs.stat(path, follow_symlinks: false) is Err(is NotFound) {
    let root = fs.open_root(path.parent())?
    root.mkdir(p"laputa-station", mode: 0o700)
  }
  let meta = fs.stat(path, follow_symlinks: false)?
  guard meta.kind == "dir" and meta.uid == 0 and meta.mode % 4096 == 0o700 else { fail "unsafe station directory" }
}

proc listen() -> Result[Int, Error] {
  match fs.stat(SOCKET, follow_symlinks: false) {
    Ok(meta) => {
      guard meta.kind == "socket" and meta.uid == 0 and meta.mode % 4096 == 0o600 and meta.nlink == 1 else { fail "unsafe station socket" }
      SOCKET.remove()
    }
    Err(is NotFound) => {}
    Err(problem) => { return Err(problem) }
  }
  unix.listen_stream(SOCKET)
}

proc serve(controller: ctl.Controller, request: protocol.Request) -> Result[Reply, Error] {
  var c = controller
  let known = store.networks(DIRECTORY)?
  let action: store.Request = match request {
    protocol.Look => {
      let scanned = ctl.scan(c)?
      c = scanned.controller
      guard scanned.offers != null else { return Reply(c, b"refused") }
      let public = protocol.overview(scanned.offers, known, ctl.current(c))
      let body = bytes.from_text(json.encode(public)?)
      return Reply(c, b"refused") when body.len() > 65536
      return Reply(c, body)
    }
    protocol.Forget(ssid) => {
      guard let network = protocol.resolve(ssid, known) else { return Reply(c, b"refused") }
      .Forget(network)
    }
    protocol.Join(requested, password) => {
      let scanned = ctl.scan(c)?
      c = scanned.controller
      guard scanned.offers != null else { return Reply(c, b"refused") }
      guard let network = protocol.confirm(requested, [item.network for item in scanned.offers]) else { return Reply(c, b"refused") }
      .Join(network, password)
    }
  }
  let result = ctl.command(c, action)?
  Reply(result.controller, if result.ok { b"ok" } else { b"refused" })
}

proc turn(controller: ctl.Controller, fd: Int) -> Result[ctl.Controller, Error] {
  defer unix.close_fd(fd)
  var c = controller
  var data = b""
  let deadline = time.monotonic()? + 1000000000
  var complete = false
  while data.len() <= 512 and time.monotonic()? < deadline {
    if c.link != null { c = ctl.tick(c, time.monotonic()? + 50000000)?.controller }
    let pause = if c.link == null { 50ms } else { 0ms }
    continue when unix.poll_fds([{fd, events: ["readable"]}], pause)?.is_empty()
    guard let part = unix.read_fd(fd, 513 - data.len()) else { break }
    if part.is_empty() {
      complete = true
      break
    }
    data = bytes.concat([data, part])
  }
  var reply = Reply(c, b"refused")
  if complete {
    if let Ok(request) = protocol.decode(data) { reply = serve(c, request)? }
  }
  # Nonblocking. A departed client cannot undo a confirmed join or stop renewal.
  let _ = unix.write_fd(fd, reply.body)
  reply.controller
}

proc run_station() {
  guard args.is_empty() and applet.current_euid() == 0 else { fail "root service only" }
  private_dir(RUNTIME)
  private_dir(DIRECTORY)
  let lock = fs.lock(RUNTIME, nonblocking: true)?
  defer fs.unlock(lock)
  let _ = store.networks(DIRECTORY)?
  unix.signal_setup(["TERM", "INT"])
  var c = ctl.open("wlan0", DIRECTORY)?
  defer { ctl.close(c) }
  let listener = listen()?
  defer {
    unix.close_fd(listener)
    SOCKET.remove()
  }
  while unix.take_signals()?.is_empty() {
    ctl.attend(c)
    c = ctl.tick(c, time.monotonic()? + 100000000)?.controller
    break unless unix.take_signals()?.is_empty()
    continue when unix.poll_fds([{fd: listener, events: ["readable"]}], 0ms)?.is_empty()
    guard let fd = unix.accept_stream(listener, 100ms) else { continue }
    c = turn(c, fd)?
  }
}

if run_station() is Err(_) {
  eprint "wifi: station service failed"
  exit 1
}
