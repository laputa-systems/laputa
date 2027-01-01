proc say(message: Str) {
  p"/dev/console".write(f"{message}\n")
}

proc wait_unit(name: Str, previous: Int) -> Result[Int, Error] {
  for _ in range(300) {
    if let Ok(state) = json.read(fp"/run/xinit/{name}.json") {
      let pid = json.get(state, ["pid"], 0).require(Int)?
      if pid != 0 and pid != previous and json.get(state, ["state"], "").require(Str)? == "running" and json.get(state, ["ready"], false).require(Bool)? { return pid }
    }
    time.sleep(200ms)
  }
  fail f"{name} did not become ready"
}

proc compositor(previous: Int) -> Result[Int, Error] {
  for _ in range(300) {
    let found = [entry.pid for entry in process.list()? if entry.command == "tinyland" and entry.status != "Z" and entry.pid != previous]
    if found.len() == 1 and p"/run/user/1000/tinyland-wayland-0.sock".exists()? {
      let fd = unix.connect_stream(p"/run/user/1000/tinyland-wayland-0.sock", 200ms)
      if let Ok(socket) = fd { unix.close_fd(socket); return found[0] }
    }
    time.sleep(200ms)
  }
  fail "compositor did not become ready"
}

proc answer(fd: Int, word: Int, size: Int) -> Result[List[Int], Error] {
  guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 5s)?.is_empty() else { fail f"seat timeout waiting for {word}" }
  let head = linux.recvfrom(fd, 4)?
  var data = head.data
  while data.len() < 4 + size {
    guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 5s)?.is_empty() else { fail "incomplete seat reply" }
    let part = unix.read_fd(fd, 4 + size - data.len())?
    guard !part.is_empty() else { fail "seat disconnected" }
    data = bytes.concat([data, part])
  }
  guard data[..4] == bytes.concat([bytes.pack_le(word, 2)?, bytes.pack_le(size, 2)?]) else { fail "unexpected seat reply" }
  [bytes.unpack_le(item.data, 4, 0)? for item in head.control]
}

proc device(fd: Int, name: Str) -> Result[Int, Error] {
  let node = bytes.concat([bytes.from_text(name), b"\0"])
  let _ = unix.write_all_fd(fd, bytes.concat([b"\x03\0", bytes.pack_le(node.len() + 2, 2)?, bytes.pack_le(node.len(), 2)?, node]))?
  let lent = answer(fd, 32771, 4)?
  guard lent.len() == 1 else { fail f"{name} did not receive one descriptor" }
  lent[0]
}

proc master_held() {
  let probe = unix.open_fd(p"/dev/dri/card0", write: true, nonblock: true)?
  defer unix.close_fd(probe)
  if let Err(problem) = linux.ioctl(probe, linux.net_constants().DRM_IOCTL_SET_MASTER, b"", 0) {
    guard problem.errno == 16 else { fail f"unexpected DRM master error {problem.message}" }
  } else { fail "another file could take DRM master" }
}

proc keyboard() -> Result[Str, Error] {
  for entry in fs.children(p"/sys/class/input")? {
    continue unless entry.name.starts_with("event")
    let name = fp"{entry.path}/device/name"
    return f"/dev/input/{entry.name}" when name.read_text()?.trim() == "QEMU Virtio Keyboard"
  }
  fail "QEMU Virtio Keyboard is missing"
}

proc handoff() {
  let old = unix.connect_stream(p"/run/seatd.sock", 5s)?
  defer unix.close_fd(old)
  let next = unix.connect_stream(p"/run/seatd.sock", 5s)?
  defer unix.close_fd(next)
  for fd in [old, next] {
    let _ = unix.write_all_fd(fd, b"\x01\0\0\0")?
    let _ = answer(fd, 32769, 8)?
  }
  say("LAPUTA_SEAT_DRILL waiting for first client")
  let _ = answer(old, 32774, 0)?
  let keyboard_node = keyboard()?
  let input = device(old, keyboard_node)?
  defer unix.close_fd(input)
  let screen = device(old, "/dev/dri/card0")?
  defer unix.close_fd(screen)
  master_held()
  let _ = unix.write_all_fd(old, b"\x02\0\0\0")?
  say("LAPUTA_SEAT_DRILL waiting for second client")
  let _ = answer(next, 32774, 0)?
  let _ = answer(old, 32770, 0)?
  if let Err(problem) = unix.read_fd(input, 24) {
    guard problem.errno == 19 else { fail f"unexpected input error {problem.message}" }
  } else { fail "old input descriptor still reads" }
  if let Err(problem) = linux.ioctl(screen, linux.net_constants().DRM_IOCTL_DROP_MASTER, b"", 0) {
    guard problem.errno == 22 else { fail f"unexpected DRM error {problem.message}" }
  } else { fail "old screen still owns DRM master" }
  let replacement = device(next, "/dev/dri/card0")?
  defer unix.close_fd(replacement)
  master_held()
  let _ = unix.write_all_fd(next, b"\x02\0\0\0")?
  let _ = answer(next, 32770, 0)?
  say(f"LAPUTA_SEAT_DRILL handoff {keyboard_node}=ENODEV drm=EINVAL replacement=master")
}

proc drill() {
  let seat = wait_unit("seat", -1)?
  let first = compositor(-1)?
  run /usr/bin/xinit stop tinyland
  for _ in range(300) {
    break when [entry.pid for entry in process.list()? if entry.command == "tinyland" and entry.status != "Z"].is_empty()
    time.sleep(200ms)
  }
  guard [entry.pid for entry in process.list()? if entry.command == "tinyland" and entry.status != "Z"].is_empty() else { fail "compositor did not stop" }
  handoff()
  run /usr/bin/xinit start tinyland
  let before = compositor(first)?
  process.kill(seat, signal: "KILL")
  let recovered_seat = wait_unit("seat", seat)?
  let recovered = compositor(before)?
  guard [entry.pid for entry in process.list()? if entry.pid == before and entry.status != "Z"].is_empty() else { fail "old compositor survived broker loss" }
  say(f"LAPUTA_SEAT_DRILL recovery broker={seat}->{recovered_seat} compositor={before}->{recovered}")
  say("LAPUTA_USER_DRILL_OK")
}

if let Err(problem) = drill() {
  if p"/var/log/seat/current".exists()? { say(p"/var/log/seat/current".read_text()?) }
  say(f"LAPUTA_DRILL_FAILED {problem.message}")
}
