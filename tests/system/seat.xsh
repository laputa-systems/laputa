##! The seat service as its clients see it. The transcripts are those of the Rust seatd that it replaced. No device is opened here; the guest
##! proofs do that.
use packages.laputa-seat.device

const SERVICE = p"packages/laputa-seat/seat.xsh"

const OPEN_SEAT = 1
const CLOSE_SEAT = 2
const OPEN_DEVICE = 3
const CLOSE_DEVICE = 4
const DISABLED = 5
const SWITCH = 6
const PING = 7

const NAMED = b"\x06\0seat0\0"

type Answer = {word: Str, body: Bytes}

type Service = {process: ProcessHandle, socket: Path, log: Path}
type ConsoleFixture = {service: Service, events: Int}
enum ConsoleEvent { Ready, Released, Forgotten, Withdrawal(Int) }

proc own_group() -> Result[Str, Error] {
  let own = unix.id()?
  for known in own.groups { return Ok(known.name) when known.gid == own.gid }
  fail "this user's group has no name"
}

proc start(ctx: TestContext) -> Result[Service, Error] {
  let root = test.temp_dir(ctx, name: "seat")?
  let socket = fp"{root}/s"
  start_at(ctx, socket)
}

proc start_at(ctx: TestContext, socket: Path) -> Result[Service, Error] {
  let log = fp"{socket.parent}/log"
  let child = spawn process.command_argv(ctx.xsh_bin, ["xsh", SERVICE.display(), "--", socket.display(), own_group()?], stdout: log, stderr: log)?
  for _ in range(500) {
    if let Ok(probe) = unix.connect_stream(socket, 1s) {
      unix.close_fd(probe)
      return Ok(Service(process: child, socket:, log:))
    }
    time.sleep(20ms)
  }
  fail f"the service did not start: {log.read_text() ?? ""}"
}

proc start_console_fixture(ctx: TestContext) -> Result[ConsoleFixture, Error] {
  let root = test.temp_dir(ctx, name: "seat-vt")?
  let executable = fp"{root}/seat.xsh"
  executable.write(SERVICE.read_text()?)
  for name in ["console.xsh", "device.xsh"] {
    fp"{root}/{name}".write(fp"tests/system/fixtures/seat/{name}".read_text()?)
  }
  fp"{root}/shown".write("1")
  let socket = fp"{root}/s"
  let log = fp"{root}/log"
  let events = unix.listen_stream(fp"{root}/events")?
  var started = false
  defer { if !started { unix.close_fd(events) } }
  let child = spawn process.command_argv(ctx.xsh_bin, ["xsh", executable.display(), "--", socket.display(), own_group()?], env: {SEAT_TEST_DIR: root.display()}, stdout: log, stderr: log)?
  defer { if !started { let _ = process.kill(child.pid, signal: "TERM") } }
  assert next_event(events)? == .Ready, log.read_text() ?? ""
  started = true
  Ok(ConsoleFixture(service: Service(process: child, socket:, log:), events:))
}

proc stop(service: Service) {
  process.kill(service.process.pid, signal: "TERM")
  let _ = process.wait_timeout([service.process], 10s)?
  assert !service.socket.exists()?, "the socket is removed"
}

proc join(service: Service) -> Result[Int, Error] {
  unix.connect_stream(service.socket, 5s)
}

pure message(word: Int, body: Bytes) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_le(word, 2)?, bytes.pack_le(body.len(), 2)?, body]))
}

proc ask(fd: Int, word: Int, body = b"") {
  let _ = unix.write_all_fd(fd, message(word, body)?)?
}

pure whole(value: Int) -> Result[Bytes, Error] {
  bytes.pack_signed(value, 4, "little")
}

pure path_body(path: Str) -> Result[Bytes, Error] {
  let text = bytes.concat([bytes.from_text(path), b"\0"])
  Ok(bytes.concat([bytes.pack_le(text.len(), 2)?, text]))
}

proc take(fd: Int, size: Int) -> Result[Bytes, Error] {
  var data = b""
  while data.len() < size {
    guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 10s)?.is_empty() else { fail "no answer" }
    let part = unix.read_fd(fd, size - data.len())?
    guard !part.is_empty() else { fail "disconnected" }
    data = bytes.concat([data, part])
  }
  Ok(data)
}

pure decode_event(data: Bytes) -> Result[ConsoleEvent, Error] {
  guard data.len() == 9 else { fail "an event has nine bytes" }
  let tag = data[0..1]
  let value = bytes.unpack_le(data, 8, 1)?
  if tag == b"R" and value == 0 { return Ok(.Ready) }
  if tag == b"L" and value == 0 { return Ok(.Released) }
  if tag == b"F" and value == 0 { return Ok(.Forgotten) }
  if tag == b"W" and value > 0 { return Ok(.Withdrawal(value)) }
  fail "unknown or malformed console event"
}

proc next_event(listener: Int) -> Result[ConsoleEvent, Error] {
  let fd = unix.accept_stream(listener, 10s)?
  defer unix.close_fd(fd)
  let data = take(fd, 9)?
  guard !unix.poll_fds([{fd: fd, events: ["readable"]}], 10s)?.is_empty() else { fail "event sender did not close" }
  guard unix.read_fd(fd, 1)?.is_empty() else { fail "event has trailing bytes" }
  decode_event(data)
}

pure withdrawal(event: ConsoleEvent) -> Result[Int, Error] {
  match event {
    Withdrawal(stamp) => Ok(stamp)
    else => { fail "expected a withdrawal event" }
  }
}

proc held_by(service: Service, holder: Str) {
  for _ in range(250) {
    return when fp"{service.socket}.holder".read_text()? == holder
    time.sleep(20ms)
  }
  fail f"the holder is {fp"{service.socket}.holder".read_text()?}, not {holder}"
}

test test_root_can_read_who_has_the_seat [fs, net, process, env, time, error] { |ctx|
  let service = start(ctx)?
  held_by(service, "")
  let client = join(service)?
  ask(client, OPEN_SEAT)
  held_by(service, p"/proc/self/stat".read_text()?.words()[0])
  assert fs.stat(fp"{service.socket}.holder")?.mode % 512 == 0o600
  unix.close_fd(client)
  held_by(service, "")
  stop(service)
}

test test_console_event_decoder_rejects_malformed_messages {
  assert decode_event(b"R\0\0\0\0\0\0\0\0")? == .Ready
  assert decode_event(b"L\0\0\0\0\0\0\0\0")? == .Released
  assert decode_event(b"W\x01\0\0\0\0\0\0\0")? == .Withdrawal(1)
  for invalid in [b"", b"R", b"R\0\0\0\0\0\0\0\0\0", b"X\0\0\0\0\0\0\0\0", b"R\x01\0\0\0\0\0\0\0", b"L\x01\0\0\0\0\0\0\0", b"W\0\0\0\0\0\0\0\0"] {
    assert decode_event(invalid) is Err(_)
  }
}

test test_console_event_channel_rejects_trailing_bytes [fs, net, process, error] { |ctx|
  let socket = fp"{test.temp_dir(ctx, name: "seat-event")?}/events"
  let listener = unix.listen_stream(socket)?
  defer unix.close_fd(listener)
  let fd = unix.connect_stream(socket, 1s)?
  let _ = unix.write_all_fd(fd, b"R\0\0\0\0\0\0\0\0x")?
  unix.close_fd(fd)
  assert next_event(listener) is Err(_)
}

# COUNT answers: each its word, and the number or the bytes that came with it.
proc answers(fd: Int, count: Int) -> Result[List[Answer], Error] {
  let words: Map[Str] = {
    "32769": "opened", "32770": "closed", "32771": "device", "32772": "device closed", "32773": "disable", "32774": "enable", "32775": "pong",
    "32776": "switched", "32777": "disabled", "65535": "refused",
  }
  var found: List[Answer] = []
  for _ in range(count) {
    let header = take(fd, 4)?
    let size = bytes.unpack_le(header, 2, 2)?
    found += [Answer(word: words[f"{bytes.unpack_le(header, 2, 0)?}"], body: if size == 0 { b"" } else { take(fd, size)? })]
  }
  Ok(found)
}

proc words(fd: Int, count: Int) -> Result[List[Str], Error] {
  Ok([answer.word for answer in answers(fd, count)?])
}

proc open_descriptors(service: Service) -> Result[Int, Error] {
  Ok([entry for entry in fs.children(fp"/proc/{service.process.pid}/fd")?].len())
}

# The memory that the service holds, in KiB.
proc resident(service: Service) -> Result[Int, Error] {
  for line in fp"/proc/{service.process.pid}/status".read_lines()? {
    if line.starts_with("VmRSS:") { return line.words()[1].parse_int() }
  }
  fail "no memory figure"
}

proc is_cut_off(fd: Int) -> Result[Bool, Error] {
  match take(fd, 1) {
    Ok(_) => Ok(false)
    Err(problem) => Ok(problem.message == "disconnected" or problem.errno == 104)
  }
}

test test_one_client_opens_and_closes_the_seat [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let client = join(service)?
  ask(client, PING)
  ask(client, OPEN_SEAT)
  ask(client, PING)
  ask(client, CLOSE_SEAT)
  ask(client, PING)
  let said = answers(client, 6)?
  assert [answer.word for answer in said] == ["pong", "opened", "enable", "pong", "closed", "pong"]
  assert said[1].body == NAMED
  unix.close_fd(client)
  stop(service)
}

test test_what_cannot_be_done_is_refused_with_the_reason [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let client = join(service)?
  ask(client, OPEN_SEAT)
  ask(client, OPEN_DEVICE, path_body("/dev/null")?)
  ask(client, OPEN_DEVICE, path_body("/dev/input/event99999")?)
  ask(client, CLOSE_DEVICE, whole(99)?)
  ask(client, SWITCH, whole(0)?)
  ask(client, SWITCH, whole(-3)?)
  ask(client, SWITCH, whole(99)?)
  ask(client, SWITCH, whole(1)?)
  ask(client, DISABLED)
  ask(client, CLOSE_SEAT)
  let said = answers(client, 11)?
  assert [answer.word for answer in said] == ["opened", "enable", "refused", "refused", "refused", "refused", "refused", "refused", "switched", "refused", "closed"]
  assert [bytes.unpack_le(answer.body, 4, 0)? for answer in said if answer.word == "refused"] == [2, 2, 9, 22, 22, 22, 16]
  unix.close_fd(client)
  stop(service)
}

test test_the_seat_goes_to_another_client_and_back [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let first = join(service)?
  let second = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  ask(second, OPEN_SEAT)
  assert words(second, 1)? == ["opened"]
  ask(second, OPEN_DEVICE, path_body("/dev/null")?)
  assert bytes.unpack_le(answers(second, 1)?[0].body, 4, 0)? == 1, "only the active client opens devices"
  ask(first, SWITCH, whole(2)?)
  assert words(first, 2)? == ["disable", "switched"]
  ask(first, DISABLED)
  assert words(first, 1)? == ["disabled"]
  assert words(second, 1)? == ["enable"]
  ask(second, CLOSE_SEAT)
  assert words(second, 1)? == ["closed"]
  ask(first, CLOSE_SEAT)
  assert words(first, 2)? == ["enable", "closed"]
  unix.close_fd(first)
  unix.close_fd(second)
  stop(service)
}

test test_the_newest_waiting_client_is_next_also_when_the_active_one_dies [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let first = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  let older = join(service)?
  ask(older, OPEN_SEAT)
  assert words(older, 1)? == ["opened"]
  let newer = join(service)?
  ask(newer, OPEN_SEAT)
  assert words(newer, 1)? == ["opened"]
  unix.close_fd(first)
  assert words(newer, 1)? == ["enable"]
  assert unix.poll_fds([{fd: older, events: ["readable"]}], 100ms)?.is_empty()
  unix.close_fd(older)
  unix.close_fd(newer)
  stop(service)
}

test test_a_client_that_breaks_the_protocol_is_cut_off [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let good = join(service)?
  ask(good, OPEN_SEAT)
  assert words(good, 2)? == ["opened", "enable"]
  let broken = [
    message(999, b"")?, message(OPEN_SEAT, b"\x01")?, message(OPEN_DEVICE, b"\x09\0")?, message(CLOSE_DEVICE, b"\x01\x02")?, message(CLOSE_SEAT, b"")?,
    message(DISABLED, b"")?, message(SWITCH, whole(1)?)?, b"\x07\0\xff\xff",
  ]
  for bad in broken {
    let client = join(service)?
    let _ = unix.write_all_fd(client, bad)?
    assert is_cut_off(client)?, f"{bad.hex()}"
    unix.close_fd(client)
  }
  # With a seat.
  let paths = [b"", b"\x01\0\0\0", b"\x05\0/dev", b"\x06\0/d\0v\0\0", b"\x07\0/dev\0"]
  for bad in [message(OPEN_SEAT, b"")?, @[message(OPEN_DEVICE, body)? for body in paths]] {
    let client = join(service)?
    ask(client, OPEN_SEAT)
    assert words(client, 1)? == ["opened"]
    let _ = unix.write_all_fd(client, bad)?
    assert is_cut_off(client)?, f"{bad.hex()}"
    unix.close_fd(client)
  }
  ask(good, PING)
  assert words(good, 1)? == ["pong"], "the others do not notice"
  unix.close_fd(good)
  stop(service)
}

test test_what_came_before_a_wrong_message_in_one_write_still_counts [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let wrong = message(999, b"")?
  let first = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  let second = join(service)?
  ask(second, OPEN_SEAT)
  assert words(second, 1)? == ["opened"]
  let _ = unix.write_all_fd(first, bytes.concat([message(CLOSE_SEAT, b"")?, wrong]))?
  assert words(second, 1)? == ["enable"]
  ask(second, PING)
  assert words(second, 1)? == ["pong"], "it is enabled only once"
  let _ = unix.write_all_fd(second, bytes.concat([message(PING, b"")?, b"\x07\0\xff\xff"]))?
  assert words(second, 1)? == ["pong"]
  assert is_cut_off(second)?
  let third = join(service)?
  let _ = unix.write_all_fd(third, bytes.concat([message(OPEN_SEAT, b"")?, wrong]))?
  assert words(third, 2)? == ["opened", "enable"]
  assert is_cut_off(third)?
  let last = join(service)?
  ask(last, OPEN_SEAT)
  assert words(last, 2)? == ["opened", "enable"], "the seat is free again"
  for fd in [first, second, third, last] { unix.close_fd(fd) }
  stop(service)
}

test test_idle_clients_make_room_and_the_active_one_does_not [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let seated = join(service)?
  ask(seated, OPEN_SEAT)
  assert words(seated, 2)? == ["opened", "enable"]
  let idle = [join(service)? for _ in range(30)]
  let late = join(service)?
  ask(late, OPEN_SEAT)
  assert words(late, 1)? == ["opened"]
  assert is_cut_off(idle[0])?, "the oldest goes first"
  ask(seated, PING)
  assert words(seated, 1)? == ["pong"]
  for fd in [seated, late, @idle] { unix.close_fd(fd) }
  stop(service)
}

test test_messages_may_come_in_pieces_and_descriptors_with_them_are_refused_or_dropped [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let client = join(service)?
  for byte in message(OPEN_SEAT, b"")?.chunks(1) {
    let _ = unix.write_all_fd(client, byte)?
    time.sleep(10ms)
  }
  assert words(client, 2)? == ["opened", "enable"]
  let before = open_descriptors(service)?
  # Since Linux 6.16 the kernel refuses them for the service. An older one takes the message and drops them.
  var taken = 0
  for _ in range(20) {
    match linux.sendto(client, message(PING, b"")?, rights: [0, 0, 0]) {
      Ok(_) => { taken += 1 }
      Err(problem) => { assert problem.errno == 1, problem.message }
    }
  }
  assert taken in [0, 20]
  assert words(client, taken)?.len() == taken
  assert open_descriptors(service)? == before
  unix.close_fd(client)
  stop(service)
}

test test_a_client_that_never_reads_does_not_stop_the_service [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let deaf = join(service)?
  let pings = bytes.concat([message(PING, b"")? for _ in range(60)])
  var sent = 0
  while sent < 200000 {
    guard !unix.poll_fds([{fd: deaf, events: ["writable"]}], 10s)?.is_empty() else { fail "the service does not read" }
    match unix.write_fd(deaf, pings) {
      Ok(count) => { sent += count }
      Err(_) => { break }
    }
  }
  let good = join(service)?
  ask(good, PING)
  assert words(good, 1)? == ["pong"]
  unix.close_fd(good)
  unix.close_fd(deaf)
  stop(service)
}

test test_a_second_service_leaves_the_first_alone_and_a_dead_one_leaves_no_trouble [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let log = fp"{service.socket.parent}/second"
  let second = process.run(process.command_argv(ctx.xsh_bin, ["xsh", SERVICE.display(), "--", service.socket.display(), own_group()?], stdout: log, stderr: log))?
  assert !second.ok
  let client = join(service)?
  ask(client, PING)
  assert words(client, 1)? == ["pong"]
  unix.close_fd(client)
  process.kill(service.process.pid, signal: "KILL")
  let _ = process.wait_timeout([service.process], 10s)?
  assert service.socket.exists()?
  stop(start_at(ctx, service.socket)?)
  service.socket.write("a file")
  assert !process.run(process.command_argv(ctx.xsh_bin, ["xsh", SERVICE.display(), "--", service.socket.display(), own_group()?], stdout: log, stderr: log))?.ok
  assert service.socket.read_text()? == "a file"
}

test test_the_supervisor_learns_that_the_socket_is_there [fs, net, process, time, error] { |ctx|
  let socket = fp"{test.temp_dir(ctx, name: "seat")?}/s"
  let service = unix.spawn_process_group(process.command_argv(ctx.xsh_bin, ["xsh", SERVICE.display(), "--", socket.display(), own_group()?]), notify: true)?
  defer { let _ = unix.kill_process_group(service.pid, "TERM") }
  assert !unix.poll_fds([{fd: service.notify_fd, events: ["readable"]}], 10s)?.is_empty()
  assert unix.notify_ready(service.notify_fd)?
  assert socket.exists()?
  unix.notify_close(service.notify_fd)
}

test test_the_socket_is_for_its_group_only [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let stat = fs.stat(service.socket)?
  assert stat.mode.bit_and(0o777) == 0o660
  assert stat.gid == unix.id()?.gid
  stop(service)
}

test test_only_the_kernels_own_names_of_screens_and_input_devices_count {
  assert device.kind("/dev/dri/card0") != null
  assert device.kind("/dev/input/event12") != null
  for path in [
    "", "/dev/null", "/dev/dri/", "/dev/dri/card", "/dev/dri/renderD128", "/dev/dri/card0/", "/dev/dri/card00", "/dev/dri/card-1", "/dev/dri/card+1",
    "/dev/dri/../sda", "/dev/dri/card0/../../sda", "/dev/dri/by-path/pci-card", "/dev/input/mice", "/dev/input/event", "/dev/input/event 1", "/dev/input/event1x",
    "/dev/hidraw0", "dev/dri/card0", "//dev/dri/card0", "/dev/tty1", "/dev/mem",
  ] { assert device.kind(path) == null, path }
}

test test_failed_device_withdrawal_keeps_the_handle_for_retry [fs, process, error] {
  let fd = unix.open_fd(p"/dev/null")?
  defer unix.close_fd(fd)
  let input = device.Device(id: 1, path: "/dev/null", kind: .Input, fd:, opens: 1, granted: true)
  let screen = device.Device(id: 2, path: "/dev/null", kind: .Screen, fd:, opens: 1, granted: true)
  for held in [input, screen] {
    assert device.revoke(held) is Err(_)
    assert device.withdraw([held])? == [held]
    assert unix.fd_stat(fd)?.kind == "char"
  }
}

test test_unacknowledged_disable_expires_and_late_ack_is_safe [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let first = join(service)?
  let second = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  ask(second, OPEN_SEAT)
  assert words(second, 1)? == ["opened"]
  ask(first, SWITCH, whole(2)?)
  assert words(first, 2)? == ["disable", "switched"]
  assert unix.poll_fds([{fd: second, events: ["readable"]}], 4s)?.is_empty()
  assert words(second, 1)? == ["enable"]
  ask(first, DISABLED)
  assert words(first, 1)? == ["disabled"]
  ask(second, PING)
  assert words(second, 1)? == ["pong"]
  unix.close_fd(first)
  unix.close_fd(second)
  stop(service)
}

test test_a_late_acknowledgement_gets_the_free_seat_back [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let first = join(service)?
  let second = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  ask(second, OPEN_SEAT)
  assert words(second, 1)? == ["opened"]
  ask(first, SWITCH, whole(2)?)
  assert words(first, 2)? == ["disable", "switched"]
  assert words(second, 1)? == ["enable"], "the limit passed"
  unix.close_fd(second)
  assert unix.poll_fds([{fd: first, events: ["readable"]}], 200ms)?.is_empty(), "it has not stopped yet"
  ask(first, DISABLED)
  assert words(first, 2)? == ["disabled", "enable"]
  unix.close_fd(first)
  stop(service)
}

test test_a_late_acknowledgement_after_the_return_to_its_console_gets_the_seat_back [fs, net, process, time, error] { |ctx|
  let fixture = start_console_fixture(ctx)?
  defer unix.close_fd(fixture.events)
  let service = fixture.service
  let root = service.socket.parent
  var running = true
  defer { if running { let _ = process.kill(service.process.pid, signal: "TERM") } }
  let client = join(service)?
  defer unix.close_fd(client)
  ask(client, OPEN_SEAT)
  assert words(client, 2)? == ["opened", "enable"]
  process.kill(service.process.pid, signal: "USR1")
  assert words(client, 1)? == ["disable"]
  assert next_event(fixture.events)? == .Released
  fp"{root}/shown".write("2")
  process.kill(service.process.pid, signal: "USR2")
  time.sleep(6500ms)
  fp"{root}/shown".write("1")
  process.kill(service.process.pid, signal: "USR2")
  assert unix.poll_fds([{fd: client, events: ["readable"]}], 200ms)?.is_empty(), "it has not stopped yet"
  ask(client, DISABLED)
  assert words(client, 2)? == ["disabled", "enable"]
  ask(client, SWITCH, whole(2)?)
  assert words(client, 1)? == ["switched"]
  stop(service)
  running = false
}

test test_a_failed_look_at_the_console_delays_a_switch_and_does_not_lose_it [fs, net, process, time, error] { |ctx|
  let fixture = start_console_fixture(ctx)?
  defer unix.close_fd(fixture.events)
  let service = fixture.service
  let root = service.socket.parent
  var running = true
  defer { if running { let _ = process.kill(service.process.pid, signal: "TERM") } }
  let client = join(service)?
  defer unix.close_fd(client)
  ask(client, OPEN_SEAT)
  assert words(client, 2)? == ["opened", "enable"]
  fp"{root}/shown".write("unknown")
  process.kill(service.process.pid, signal: "USR1")
  assert words(client, 1)? == ["disable"], "the client stops also when the console is not known"
  assert unix.poll_fds([{fd: fixture.events, events: ["readable"]}], 100ms)?.is_empty()
  fp"{root}/shown".write("1")
  assert next_event(fixture.events)? == .Released
  ask(client, DISABLED)
  assert words(client, 1)? == ["disabled"]
  fp"{root}/shown".write("unknown")
  process.kill(service.process.pid, signal: "USR2")
  assert unix.poll_fds([{fd: client, events: ["readable"]}], 100ms)?.is_empty()
  fp"{root}/shown".write("1")
  assert words(client, 1)? == ["enable"]
  stop(service)
  running = false
}

test test_a_switch_that_the_kernel_forgot_does_not_hold_the_seat [fs, net, process, time, error] { |ctx|
  let fixture = start_console_fixture(ctx)?
  defer unix.close_fd(fixture.events)
  let service = fixture.service
  var running = true
  defer { if running { let _ = process.kill(service.process.pid, signal: "TERM") } }
  let first = join(service)?
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  ask(first, SWITCH, whole(2)?)
  assert words(first, 1)? == ["switched"]
  ask(first, CLOSE_SEAT)
  assert words(first, 1)? == ["closed"]
  unix.close_fd(first)
  process.kill(service.process.pid, signal: "USR1")
  assert next_event(fixture.events)? == .Forgotten
  let second = join(service)?
  defer unix.close_fd(second)
  ask(second, OPEN_SEAT)
  assert words(second, 2)? == ["opened", "enable"]
  process.kill(service.process.pid, signal: "USR1")
  assert words(second, 1)? == ["disable"]
  assert next_event(fixture.events)? == .Released, "a later switch works"
  stop(service)
  running = false
}

test test_a_client_that_has_not_stopped_does_not_keep_the_seat_from_others [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let oldest = join(service)?
  let stalled = join(service)?
  let newest = join(service)?
  ask(oldest, OPEN_SEAT)
  assert words(oldest, 2)? == ["opened", "enable"]
  for fd in [stalled, newest] {
    ask(fd, OPEN_SEAT)
    assert words(fd, 1)? == ["opened"]
  }
  ask(oldest, SWITCH, whole(2)?)
  assert words(oldest, 2)? == ["disable", "switched"]
  ask(oldest, DISABLED)
  assert words(oldest, 1)? == ["disabled"]
  assert words(stalled, 1)? == ["enable"]
  ask(stalled, SWITCH, whole(3)?)
  assert words(stalled, 2)? == ["disable", "switched"]
  assert words(newest, 1)? == ["enable"], "the limit passed"
  unix.close_fd(newest)
  assert words(oldest, 1)? == ["enable"]
  for fd in [oldest, stalled] { unix.close_fd(fd) }
  stop(service)
}

test test_a_switch_to_a_client_that_has_not_stopped_lets_another_begin [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let stalled = join(service)?
  let second = join(service)?
  let third = join(service)?
  ask(stalled, OPEN_SEAT)
  assert words(stalled, 2)? == ["opened", "enable"]
  for fd in [second, third] {
    ask(fd, OPEN_SEAT)
    assert words(fd, 1)? == ["opened"]
  }
  ask(stalled, SWITCH, whole(2)?)
  assert words(stalled, 2)? == ["disable", "switched"]
  assert words(second, 1)? == ["enable"], "the limit passed"
  ask(second, SWITCH, whole(1)?)
  assert words(second, 2)? == ["disable", "switched"]
  ask(second, DISABLED)
  assert words(second, 1)? == ["disabled"]
  assert words(third, 1)? == ["enable"]
  for fd in [stalled, second, third] { unix.close_fd(fd) }
  stop(service)
}

test test_the_log_can_be_read_while_the_service_runs_and_a_client_cannot_fill_it [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let client = join(service)?
  ask(client, OPEN_SEAT)
  ask(client, OPEN_DEVICE, path_body("/dev/input/event99999")?)
  assert words(client, 3)? == ["opened", "enable", "refused"]
  # The service replies before logging the refusal. Its next reply follows the flushed line.
  ask(client, PING)
  assert words(client, 1)? == ["pong"]
  let early = service.log.read_text()?
  assert "event99999 does not open" in early, early
  let request = message(OPEN_DEVICE, path_body("/dev/input/event99999")?)?
  let many = bytes.concat([request for _ in range(8)])
  for _ in range(1000) {
    let _ = unix.write_all_fd(client, many)?
    let _ = take(client, 64)?
  }
  let before = resident(service)?
  for _ in range(3000) {
    let _ = unix.write_all_fd(client, many)?
    let _ = take(client, 64)?
  }
  for _ in range(300) { unix.close_fd(join(service)?) }
  let after = resident(service)?
  assert after - before < 4096, f"{before} KiB became {after} KiB"
  let lines = service.log.read_text()?.lines()
  assert lines.len() < 200, f"{lines.len()} lines"
  assert [line for line in lines if " is process " in line].len() > 20, "devices that do not open leave no room for clients"
  unix.close_fd(client)
  stop(service)
  assert service.log.read_text()?.lines()[-1].ends_with(" lines were left out")
}

test test_waiting_clients_of_one_process_make_room_for_those_of_others [fs, net, process, time, error] { |ctx|
  let service = start(ctx)?
  let active = join(service)?
  ask(active, OPEN_SEAT)
  assert words(active, 2)? == ["opened", "enable"]
  let program = fp"{service.socket.parent}/other.xsh"
  let said = fp"{service.socket.parent}/other"
  program.write("proc main(socket: Path) [net, io, error] {\n  let fd = unix.connect_stream(socket, 5s)?\n  let _ = unix.write_all_fd(fd, b\"\\x01\\0\\0\\0\")?\n  var data = unix.read_fd(fd, 64)?\n  while !data.is_empty() {\n    print --flush data.hex()\n    data = unix.read_fd(fd, 64)?\n  }\n  print --flush \"left\"\n}\n")
  let other = spawn process.command_argv(ctx.xsh_bin, ["xsh", program.display(), "--", service.socket.display()], stdout: said, stderr: said)?
  defer { let _ = process.kill(other.pid, signal: "TERM") }
  for _ in range(500) {
    break when "\n" in (said.read_text() ?? "")
    time.sleep(20ms)
  }
  let waiting: List[Int] = []
  var held = waiting
  for _ in range(40) {
    let client = join(service)?
    ask(client, OPEN_SEAT)
    assert words(client, 1)? == ["opened"]
    held += [client]
  }
  assert "left" not in said.read_text()?, "the only client of its process stays"
  assert is_cut_off(held[0])?, "the oldest goes first"
  ask(active, PING)
  assert words(active, 1)? == ["pong"]
  for fd in [active, @held] { unix.close_fd(fd) }
  stop(service)
}

test test_console_is_released_before_the_next_request_when_revocation_succeeds [fs, net, process, time, error] { |ctx|
  let fixture = start_console_fixture(ctx)?
  defer unix.close_fd(fixture.events)
  let service = fixture.service
  let root = service.socket.parent
  var running = true
  defer { if running { let _ = process.kill(service.process.pid, signal: "TERM") } }
  fp"{root}/allow".write("")
  let client = join(service)?
  defer unix.close_fd(client)
  ask(client, OPEN_SEAT)
  assert words(client, 2)? == ["opened", "enable"]
  ask(client, OPEN_DEVICE, path_body("/dev/input/event0")?)
  assert words(client, 1)? == ["device"]
  process.kill(service.process.pid, signal: "USR1")
  assert words(client, 1)? == ["disable"]
  ask(client, PING)
  assert words(client, 1)? == ["pong"]
  assert fp"{root}/released".read_text()? == "1"
  assert fp"{root}/attempts".read_text()? == "1"
  stop(service)
  running = false
}

test test_console_waits_for_failed_revocation_and_serves_requests [fs, net, process, time, error] { |ctx|
  let fixture = start_console_fixture(ctx)?
  defer unix.close_fd(fixture.events)
  let service = fixture.service
  let root = service.socket.parent
  let child = service.process
  var running = true
  defer { if running { let _ = process.kill(child.pid, signal: "TERM") } }
  let first = join(service)?
  defer unix.close_fd(first)
  ask(first, OPEN_SEAT)
  assert words(first, 2)? == ["opened", "enable"]
  ask(first, OPEN_DEVICE, path_body("/dev/input/event0")?)
  let opened = answers(first, 1)?[0]
  assert opened.word == "device", opened.body.hex()
  ask(first, SWITCH, whole(2)?)
  assert words(first, 1)? == ["switched"]
  process.kill(child.pid, signal: "USR1")
  var previous = withdrawal(next_event(fixture.events)?)?
  ask(first, DISABLED)
  let refused = answers(first, 1)?[0]
  assert refused.word == "refused" and bytes.unpack_le(refused.body, 4, 0)? == 16
  ask(first, OPEN_DEVICE, path_body("/dev/input/event0")?)
  let denied = answers(first, 1)?[0]
  assert denied.word == "refused" and bytes.unpack_le(denied.body, 4, 0)? == 1
  for _ in range(6) {
    process.kill(child.pid, signal: "USR1")
    for _ in range(10) {
      ask(first, PING)
      assert words(first, 1)? == ["pong"]
    }
    assert !fp"{root}/released".exists()?
    let now = withdrawal(next_event(fixture.events)?)?
    assert now - previous >= 1000000000, "withdrawal retried too soon"
    previous = now
  }
  assert unix.poll_fds([{fd: first, events: ["readable"]}], 100ms)?.is_empty()
  assert service.log.read_text()?.split("cannot revoke").len() == 2, "each attempt says it again"
  fp"{root}/allow".write("")
  assert words(first, 1)? == ["disable"]
  for _ in range(500) {
    let event = next_event(fixture.events)?
    break when event == .Released
    let now = withdrawal(event)?
    assert now - previous >= 1000000000, "withdrawal retried too soon"
    previous = now
  }
  assert fp"{root}/released".read_text()? == "1"
  fp"{root}/shown".write("2")
  process.kill(child.pid, signal: "USR2")
  let second = join(service)?
  defer unix.close_fd(second)
  ask(second, OPEN_SEAT)
  assert words(second, 1)? == ["opened"]
  ask(first, DISABLED)
  assert words(first, 1)? == ["disabled"]
  assert words(second, 1)? == ["enable"]
  process.kill(child.pid, signal: "TERM")
  guard let ended = process.wait_timeout([child], 10s)? else { fail "the service did not stop" }
  running = false
  assert ended.status.ok
}
