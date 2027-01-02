#!/bin/xsh
##! Lends the screen and the input devices to one compositor at a time, so that it needs no privileges. It speaks the protocol of seatd over
##! a socket that only a group can open.
use console
use device

const SOCKET = p"/run/seatd.sock"
const GROUP = "seat"

const NANOSECONDS = 1000000000
const NAME = b"seat0\0"
const HEADER = 4
const LONGEST_PATH = 256
const LONGEST = HEADER + 2 + LONGEST_PATH
# With this many clients, one that is not active makes room for the next.
const MOST_CLIENTS = 16
# Clients can cause as many lines as they like. The log takes this many in a while and then counts the rest.
const MOST_LINES = 50
const LINES_AGAIN = 60 * NANOSECONDS
# After a client could not connect, the others are served for a while before the next attempt.
const ACCEPT_AGAIN = 1s
const MOST_DEVICES = 128
const DISABLE_LIMIT = 5 * NANOSECONDS

const OPEN_SEAT = 1
const CLOSE_SEAT = 2
const OPEN_DEVICE = 3
const CLOSE_DEVICE = 4
const DISABLED = 5
const SWITCH = 6
const PING = 7

# Answers and notices.
const SEAT_OPENED = 32769
const SEAT_CLOSED = 32770
const DEVICE_OPENED = 32771
const DEVICE_CLOSED = 32772
const DISABLE = 32773
const ENABLE = 32774
const PONG = 32775
const SWITCHED = 32776
const SEAT_DISABLED = 32777
const REFUSED = 65535

# The option to receive descriptors, which Linux has since 6.16.
const SO_PASSRIGHTS = 83

const EPERM = 1
const ENOENT = 2
const EIO = 5
const EBADF = 9
const EAGAIN = 11
const EBUSY = 16
const EINVAL = 22
const EMFILE = 24

# New has no seat yet, or waits for its first turn. Leaving was told to stop, and Away has done so. Gone gave its seat back.
enum Phase: Str { New = "new", Active = "active", Pausing = "pausing", Leaving = "leaving", Away = "away", Gone = "gone" }

type Client = {fd: Int, pid: Int, session: Int?, phase: Phase, devices: List[device.Device], input: Bytes}

# How many more lines clients can cause until AGAIN, and how many were left out.
type Lines = {left: Int, omitted: Int, again: Int}

# Clients are named by their descriptors. JOINED has those with a seat, the newest first. LEAVING_CONSOLE and ARRIVING are set while the kernel
# waits for an answer about the console that is shown. TROUBLE has what was said about the handoff that is being retried.
type Seat = {listener: Int, follows: Bool, shown: Int?, clients: List[Client], joined: List[Int], active: Int?, next: Int?, pending: List[device.Device], pending_console: Int?, leaving_console: Bool, arriving: Bool, disable_deadline: Int?, trouble: List[Str], client_lines: Lines, device_lines: Lines}

proc say(line: Str) -> Unit {
  eprint --flush $line
}

proc say_omitted(lines: Lines) -> Unit {
  if lines.omitted > 0 { say(f"{lines.omitted} lines were left out") }
}

# Say what a client caused.
proc note(before: Lines, line: Str) -> Result[Lines, Error] {
  let now = time.monotonic()?
  var lines = before
  if now >= before.again {
    say_omitted(before)
    lines = Lines(left: MOST_LINES, omitted: 0, again: now + LINES_AGAIN)
  }
  return Ok({...lines, omitted: lines.omitted + 1}) when lines.left == 0
  say(line)
  Ok({...lines, left: lines.left - 1})
}

# Say what stops a handoff, once for all its attempts.
proc complain(before: Seat, line: Str) -> Seat {
  return before when line in before.trouble
  say(line)
  {...before, trouble: [@before.trouble, line]}
}

pure client_of(seat: Seat, fd: Int) -> Result[Client, Error] {
  for client in seat.clients { return Ok(client) when client.fd == fd }
  fail f"no client {fd}"
}

pure put(seat: Seat, changed: Client) -> Seat {
  {...seat, clients: [if client.fd == changed.fd { changed } else { client } for client in seat.clients]}
}

pure session_owner(seat: Seat, session: Int) -> Result[Int?, Error] {
  for fd in seat.joined { return Ok(fd) when client_of(seat, fd)?.session == session }
  Ok(null)
}

# A client that does not read is cut off. The next read from it then ends its seat.
proc tell(fd: Int, word: Int, body = b"", lent: List[Int] = []) {
  let message = bytes.concat([bytes.pack_le(word, 2)?, bytes.pack_le(body.len(), 2)?, body])
  let sent = linux.sendto(fd, message, rights: lent) ?? 0
  if sent != message.len() { let _ = linux.shutdown(fd, linux.net_constants().SHUT_RDWR) }
}

proc refuse(fd: Int, errno: Int) {
  tell(fd, REFUSED, bytes.pack_le(errno, 4)?)
}

# Let the client of the joined ones use the devices.
proc begin(before: Seat, fd: Int) -> Result[Seat, Error] {
  return Ok(before) unless before.pending.is_empty() and !before.leaving_console
  let client = client_of(before, fd)?
  return Ok(before) unless client.phase == .New or client.phase == .Away
  if before.follows { if let own = client.session { console.take(own)? } }
  var devices: List[device.Device] = []
  for lent in client.devices {
    match device.grant(lent) {
      Ok(held) => { devices += [held] }
      Err(problem) => {
        say(f"cannot restore {lent.path}: {problem.message}")
        let all = [@devices, @client.devices[devices.len()..]]
        let _ = linux.shutdown(fd, linux.net_constants().SHUT_RDWR)
        return Ok({...put(before, {...client, devices: all}), active: fd})
      }
    }
  }
  tell(fd, ENABLE)
  Ok({...put(before, {...client, devices: devices, phase: .Active}), active: fd})
}

# The first of the clients that can begin. One that has not stopped yet cannot, and asks for its turn when it has.
pure first_ready(seat: Seat, waiting: List[Int]) -> Result[Int?, Error] {
  for fd in waiting { return Ok(fd) when client_of(seat, fd)?.phase != .Leaving }
  Ok(null)
}

# Give the seat to the client whose turn it is, if there is one.
proc pass_on(before: Seat) -> Result[Seat, Error] {
  return Ok(before) when before.active != null or !before.pending.is_empty() or before.leaving_console
  let after = {...before, next: null}
  let chosen = if let next = before.next { first_ready(before, [next])? } else { null }
  let turn = if chosen != null {
    chosen
  } else if !before.follows {
    first_ready(before, before.joined)?
  } else if before.shown == null {
    null
  } else {
    session_owner(before, before.shown)?
  }
  return Ok(after) when turn == null
  match begin(after, turn) {
    Ok(begun) => Ok(begun)
    Err(problem) => {
      say(f"client {turn} cannot begin: {problem.message}")
      Ok(after)
    }
  }
}

# Take the devices from the active client and tell it.
proc pause(before: Seat, fd: Int) -> Result[Seat, Error] {
  let client = client_of(before, fd)?
  var after = before
  var devices: List[device.Device] = []
  var failed = false
  for lent in client.devices {
    match device.revoke(lent) {
      Ok(revoked) => { devices += [revoked] }
      Err(problem) => {
        after = complain(after, f"cannot revoke {lent.path}: {problem.message}")
        devices += [lent]
        failed = true
      }
    }
  }
  if failed { return Ok(put(after, {...client, devices: devices, phase: .Pausing})) }
  tell(fd, DISABLE)
  Ok({...put(after, {...client, devices: devices, phase: .Leaving}), disable_deadline: time.monotonic()? + DISABLE_LIMIT})
}

proc leave(before: Seat, fd: Int) -> Result[Seat, Error] {
  let client = client_of(before, fd)?
  let own = client.session
  return Ok(before) when own == null or client.phase == .Gone
  let failed = device.withdraw(client.devices)?
  for lent in failed { say(f"{lent.path} still granted, seat handoff blocked") }
  let left = {
    ...put(before, {...client, devices: [], phase: .Gone}),
    pending: [@before.pending, @failed],
    joined: [other for other in before.joined if other != fd], next: if before.next == fd { null } else { before.next },
    active: if before.active == fd { null } else { before.active },
    disable_deadline: if before.active == fd { null } else { before.disable_deadline },
  }
  let after = if before.active == fd { pass_on(left)? } else { left }
  let idle = if before.active == fd { after.active == null } else { client.phase != .New }
  if before.follows and idle {
    return Ok({...after, pending_console: own}) unless failed.is_empty() and !after.leaving_console
    if let Err(problem) = console.give_back(own) { say(f"console {own} is not given back: {problem.message}") }
  }
  Ok(after)
}

proc disconnect(before: Seat, fd: Int) -> Result[Seat, Error] {
  let after = leave(before, fd)?
  unix.close_fd(fd)
  Ok({...after, clients: [client for client in after.clients if client.fd != fd]})
}

# The session that a new client gets: the console that is shown, or the least free number.
proc new_session(seat: Seat) -> Result[Int, Error] {
  if seat.follows {
    if let active = seat.active { guard client_of(seat, active)?.phase == .Leaving else { fail "the seat is in use" } }
    let shown = console.shown()?
    guard session_owner(seat, shown)? == null else { fail f"console {shown} has a client" }
    return Ok(shown)
  }
  var session = 1
  while session_owner(seat, session)? != null { session += 1 }
  Ok(session)
}

proc open_seat(before: Seat, client: Client) -> Result[Seat, Error] {
  guard client.session == null else { fail "a client gets one seat" }
  let session = new_session(before)?
  let joined = {
    ...put(before, {...client, session: session}), joined: [client.fd, @before.joined],
    shown: if before.follows { session } else { before.shown },
  }
  tell(client.fd, SEAT_OPENED, bytes.concat([bytes.pack_le(NAME.len(), 2)?, NAME]))
  if joined.active == null { begin(joined, client.fd) } else { Ok(joined) }
}

proc open_device(before: Seat, client: Client, body: Bytes) -> Result[Seat, Error] {
  guard body.len() > 2 and bytes.unpack_le(body, 2, 0)? == body.len() - 2 and body.find(b"\0", start: 2) == body.len() - 1 else { fail "a path has another length" }
  let path = body[2..body.len() - 1].utf8()?
  if client.phase != .Active {
    refuse(client.fd, EPERM)
    return Ok(before)
  }
  for lent in client.devices {
    continue when lent.path != path
    tell(client.fd, DEVICE_OPENED, bytes.pack_le(lent.id, 4)?, [lent.fd])
    return Ok(put(before, {...client, devices: [if other.id == lent.id { {...other, opens: other.opens + 1} } else { other } for other in client.devices]}))
  }
  if client.devices.len() >= MOST_DEVICES {
    refuse(client.fd, EMFILE)
    return Ok(before)
  }
  if device.kind(path) == null {
    refuse(client.fd, ENOENT)
    return Ok(before)
  }
  var id = 1
  for lent in client.devices { id = lent.id + 1 when lent.id >= id }
  match device.open(id, path) {
    Ok(lent) => {
      tell(client.fd, DEVICE_OPENED, bytes.pack_le(id, 4)?, [lent.fd])
      Ok(put(before, {...client, devices: [@client.devices, lent]}))
    }
    Err(problem) => {
      refuse(client.fd, problem.errno ?? EIO)
      Ok({...before, device_lines: note(before.device_lines, f"{path} does not open: {problem.message}")?})
    }
  }
}

proc close_device(before: Seat, client: Client, body: Bytes) -> Result[Seat, Error] {
  guard body.len() == 4 else { fail "a device number has 4 bytes" }
  let id = bytes.unpack_le(body, 4, 0)?
  for lent in client.devices {
    continue when lent.id != id
    let last = lent.opens == 1
    if last {
      let _ = device.revoke(lent)?
      unix.close_fd(lent.fd)
    }
    tell(client.fd, DEVICE_CLOSED)
    let others = [other for other in client.devices if other.id != id]
    return Ok(put(before, {...client, devices: if last { others } else { [@others, {...lent, opens: lent.opens - 1}] }}))
  }
  refuse(client.fd, EBADF)
  Ok(before)
}

proc stopped(before: Seat, client: Client) -> Result[Seat, Error] {
  if client.phase != .Leaving {
    refuse(client.fd, EBUSY)
    return Ok(before)
  }
  let away = put(before, {...client, phase: .Away})
  tell(client.fd, SEAT_DISABLED)
  # After the limit nobody may be active, and the seat may be this client's again.
  pass_on(if before.active == client.fd { {...away, active: null, disable_deadline: null} } else { away })
}

proc switch_session(before: Seat, client: Client, body: Bytes) -> Result[Seat, Error] {
  guard body.len() == 4 else { fail "a session has 4 bytes" }
  let session = bytes.unpack_signed(body, 0, 4, "little")?
  var after = before
  if client.phase != .Active {
    refuse(client.fd, EPERM)
    return Ok(before)
  }
  if session <= 0 {
    refuse(client.fd, EINVAL)
    return Ok(before)
  }
  if session != client.session and before.next == null {
    if before.follows {
      if let Err(problem) = console.show(client.session ?? 0, session) {
        refuse(client.fd, problem.errno ?? EIO)
        return Ok(before)
      }
    } else {
      let owner = session_owner(before, session)?
      if owner == null {
        refuse(client.fd, EINVAL)
        return Ok(before)
      }
      after = pause({...before, next: owner}, client.fd)?
    }
  }
  tell(client.fd, SWITCHED)
  Ok(after)
}

# Do what a client asks. A failure means that it does not follow the protocol, and ends the connection.
proc answer(before: Seat, fd: Int, word: Int, body: Bytes) -> Result[Seat, Error] {
  let client = client_of(before, fd)?
  guard body.is_empty() or word in [OPEN_DEVICE, CLOSE_DEVICE, SWITCH] else { fail f"word {word} has no body" }
  if word == PING {
    tell(fd, PONG)
    return Ok(before)
  }
  return open_seat(before, client) when word == OPEN_SEAT
  guard client.session != null and client.phase != .Gone else { fail "the client has no seat" }
  if word == CLOSE_SEAT {
    let after = leave(before, fd)?
    tell(fd, SEAT_CLOSED)
    return Ok(after)
  }
  return open_device(before, client, body) when word == OPEN_DEVICE
  return close_device(before, client, body) when word == CLOSE_DEVICE
  return stopped(before, client) when word == DISABLED
  return switch_session(before, client, body) when word == SWITCH
  fail f"word {word} means nothing"
}

proc cut_off(seat: Seat, fd: Int, why: Str) -> Result[Seat, Error] {
  disconnect({...seat, client_lines: note(seat.client_lines, f"client {fd} ends: {why}")?}, fd)
}

# Read what FD sent, and answer every whole message. One read can hold several: what the first ones changed counts also when a later one is wrong.
proc serve(before: Seat, fd: Int) -> Result[Seat, Error] {
  let data = match unix.read_fd(fd, LONGEST) {
    Ok(found) => found
    Err(problem) => { return cut_off(before, fd, problem.message) }
  }
  return cut_off(before, fd, "it left or did not read") when data.is_empty()
  var seat = before
  var input = bytes.concat([client_of(seat, fd)?.input, data])
  while input.len() >= HEADER {
    let size = bytes.unpack_le(input, 2, 2)?
    return cut_off(seat, fd, f"a message of {size} bytes is too long") when size > LONGEST - HEADER
    break when input.len() < HEADER + size
    match answer(seat, fd, bytes.unpack_le(input, 2, 0)?, input[HEADER..HEADER + size]) {
      Ok(after) => { seat = after }
      Err(problem) => { return cut_off(seat, fd, problem.message) }
    }
    input = input[HEADER + size..]
  }
  Ok(put(seat, {...client_of(seat, fd)?, input: input}))
}

# With too many clients, the process that has the most of them loses one, so that a compositor finds room whatever other programs hold. One without
# a seat goes first, then one that waits for its first turn, and of these the oldest.
proc make_room(before: Seat) -> Result[Seat, Error] {
  return Ok(before) when before.clients.len() < MOST_CLIENTS
  var chosen: Int? = null
  var most = 0
  for client in before.clients {
    continue when client.fd == before.active
    let rank = if client.session == null or client.phase == .Gone { 2 } else if client.phase == .New { 1 } else { 0 }
    let weight = [other for other in before.clients if other.pid == client.pid].len() * 3 + rank
    if weight > most {
      chosen = client.fd
      most = weight
    }
  }
  if chosen == null { Ok(before) } else { cut_off(before, chosen, "it makes room for another") }
}

proc welcome(before: Seat) -> Result[Seat, Error] {
  let fd = unix.accept_stream(before.listener, 0ms)?
  let names = linux.net_constants()
  let peer = linux.getsockopt_bytes(fd, names.SOL_SOCKET, names.SO_PEERCRED, 12)?
  let pid = bytes.unpack_le(peer, 4, 0)?
  let lines = note(before.client_lines, f"client {fd} is process {pid} of user {bytes.unpack_le(peer, 4, 4)?}")?
  let after = make_room({...before, client_lines: lines})?
  Ok({...after, clients: [@after.clients, Client(fd:, pid:, session: null, phase: .New, devices: [], input: b"")]})
}

proc console_arrived(before: Seat) -> Result[Seat, Error] {
  match console.shown() {
    Ok(shown) => {
      if let Err(problem) = console.arrived(shown) { say(f"console {shown} does not learn that it is shown: {problem.message}") }
      pass_on({...before, shown: shown, arriving: false})
    }
    Err(problem) => {
      Ok({...complain(before, f"the console that is shown is not known: {problem.message}"), arriving: true})
    }
  }
}

# Let the kernel switch away from the console that is shown, once its compositor has lost its devices.
proc release_console(before: Seat) -> Result[Seat, Error] {
  let pausing = if let active = before.active { client_of(before, active)?.phase == .Pausing } else { false }
  return Ok(before) when !before.leaving_console or pausing or !before.pending.is_empty()
  match console.shown() {
    Ok(shown) => {
      match console.let_go(shown) {
        Ok(_) => Ok({...before, leaving_console: false})
        Err(problem) => {
          # The kernel forgets a switch when the console is given back before the answer. Then this console stays shown.
          return Ok({...before, leaving_console: false, shown: shown}) when problem.errno == EINVAL
          Ok(complain(before, f"console {shown} stays: {problem.message}"))
        }
      }
    }
    Err(problem) => Ok(complain(before, f"the console that is shown is not known: {problem.message}"))
  }
}

# Once nothing stops a handoff, return a console that is still owed to the kernel, and only then let the next client take one.
proc settle(before: Seat) -> Result[Seat, Error] {
  return Ok(before) when before.leaving_console or !before.pending.is_empty()
  if let own = before.pending_console {
    if let Err(problem) = console.give_back(own) { say(f"console {own} is not given back: {problem.message}") }
  }
  pass_on({...before, pending_console: null})
}

proc console_leaves(before: Seat) -> Result[Seat, Error] {
  return Ok(before) when before.leaving_console
  var after: Seat = {...before, shown: null, leaving_console: true, arriving: false}
  if let active = before.active { if client_of(before, active)?.phase == .Active { after = pause(after, active)? } }
  settle(release_console(after)?)
}

proc retry_handoff(before: Seat) -> Result[Seat, Error] {
  var after = before
  if let active = after.active {
    if client_of(after, active)?.phase == .Pausing { after = pause(after, active)? }
  }
  if after.arriving { after = console_arrived(after)? }
  settle(release_console(after)?)
}

# What the file beside the socket says: the process ID of the client that has the screen and the keyboard, and nothing when no client does.
pure holder(seat: Seat) -> Result[Str, Error] {
  let active = seat.active
  return Ok("") when active == null
  let client = client_of(seat, active)?
  Ok(if client.phase == .Active { f"{client.pid}" } else { "" })
}

proc listen(socket: Path, owners: Str) -> Result[Int, Error] {
  # The lock belongs to this process, so a socket that is there now has no owner.
  if socket.exists() {
    guard fs.stat(socket)?.kind == "socket" else { fail f"{socket} is not a socket" }
    socket.remove()
  }
  let listener = unix.listen_stream(socket)?
  # Closing a descriptor that a client sent along can take as long as the client likes, so the kernel refuses to pass one.
  linux.setsockopt_int(listener, linux.net_constants().SOL_SOCKET, SO_PASSRIGHTS, 0) ?? { |problem| say(f"clients can pass descriptors: {problem.message}") }
  fs.set_owner(socket, uid: unix.id()?.euid, gid: group.lookup(owners)?.gid)
  socket.chmod(0o660)
  Ok(listener)
}

proc main(socket: Path = SOCKET, owners: Str = GROUP) [fs, net, process, env, time, io, error] {
  unix.signal_setup(["USR1", "USR2", "TERM", "INT"])
  let _lock = fs.lock(fp"{socket}.lock", nonblocking: true, mode: 0o600)?
  var seat = Seat(listener: listen(socket, owners)?, follows: console.follows()?, shown: null, clients: [], joined: [], active: null, next: null, pending: [], pending_console: null, leaving_console: false, arriving: false, disable_deadline: null, trouble: [], client_lines: Lines(left: 0, omitted: 0, again: 0), device_lines: Lines(left: 0, omitted: 0, again: 0))
  let shown_to_root = fp"{socket}.holder"
  var held = holder(seat)?
  shown_to_root.write(held, mode: 0o600)
  let channel = e"NOTIFY_FD" ?? ""
  if channel != "" {
    let _ = unix.write_all_fd(channel.parse_int()?, b"\n")?
    unix.close_fd(channel.parse_int()?)
  }
  var running = true
  var accept_at: Int? = null
  var retry_at: Int? = null
  while running {
    let holds = holder(seat)?
    if holds != held {
      held = holds
      shown_to_root.write(held, mode: 0o600)
    }
    if let due = accept_at { accept_at = null when time.monotonic()? >= due }
    var watched = [{fd: client.fd, events: ["readable"]} for client in seat.clients]
    if accept_at == null { watched += [{fd: seat.listener, events: ["readable"]}] }
    let pausing = if let active = seat.active { client_of(seat, active)?.phase == .Pausing } else { false }
    let retrying = !seat.pending.is_empty() or seat.leaving_console or seat.arriving or seat.pending_console != null or pausing
    if retrying and retry_at == null { retry_at = time.monotonic()? + NANOSECONDS }
    if !retrying {
      retry_at = null
      seat = {...seat, trouble: []}
    }
    let ready = unix.poll_fds(watched, if accept_at == null and retry_at == null and seat.disable_deadline == null { null } else { ACCEPT_AGAIN })?
    if let due = retry_at {
      if time.monotonic()? >= due {
        if !seat.pending.is_empty() { seat = {...seat, pending: device.withdraw(seat.pending)?} }
        seat = retry_handoff(seat)?
        retry_at = time.monotonic()? + NANOSECONDS
      }
    }
    if let deadline = seat.disable_deadline {
      if time.monotonic()? >= deadline {
        seat = pass_on({...seat, active: null, disable_deadline: null})?
      }
    }
    let signals = unix.take_signals()?
    if seat.follows {
      seat = console_arrived(seat)? when "USR2" in signals
      seat = console_leaves(seat)? when "USR1" in signals
    }
    running = "TERM" not in signals and "INT" not in signals
    for entry in ready {
      if entry.fd == seat.listener {
        match welcome(seat) {
          Ok(after) => { seat = after }
          Err(problem) => {
            say(f"a client cannot connect: {problem.message}")
            accept_at = time.monotonic()? + NANOSECONDS
          }
        }
        continue
      }
      # A client that had to make room is gone.
      continue unless entry.fd in [client.fd for client in seat.clients]
      seat = serve(seat, entry.fd)?
    }
  }
  for client in seat.clients { seat = disconnect(seat, client.fd)? }
  for lines in [seat.client_lines, seat.device_lines] { say_omitted(lines) }
  socket.remove()
}
