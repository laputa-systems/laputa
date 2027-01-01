##! The messages of doas and its service: a kind, a length of 32 bits, and the content.

## Where the service listens for commands.
export const SOCKET = p"/run/doas.sock"
## Where it listens for the screen lock, which waits for no command.
export const UNLOCK_SOCKET = p"/run/doas-unlock.sock"

## The client asks for a command. The body has its flags, the user, the terminal type and the arguments, each ended by a zero byte. The descriptors
## are its standard streams, its directory, and a terminal if the command gets one.
export const REQUEST = 1
## The client answers with the password.
export const PASSWORD = 2
## The service asks for the password.
export const ASK = 3
## The command starts.
export const STARTED = 4
## The request ends without a command: an exit status of one byte, and the reason.
export const REFUSED = 5
## The command ended: 1 if by a signal, and the status or the signal.
export const ENDED = 6
## Verify only the connected user's password. No command, identity or descriptors.
export const UNLOCK = 7
## An empty probe also succeeds for an unconfigured desktop.
export const UNLOCKED = 8

const HEADER = 5

## A message with the descriptors that came along, which are the receiver's to close.
export type Message = {kind: Int, body: Bytes, lent: List[Int]}

## Send a message with descriptors.
export proc send(fd: Int, kind: Int, body = b"", lent: List[Int] = []) [net, process, error] -> Result[Unit, Error] {
  let sent = linux.sendto(fd, bytes.concat([bytes.pack_le(kind, 1)?, bytes.pack_le(body.len(), 4)?]), rights: lent)?
  guard sent == HEADER else { fail "a message did not fit" }
  unix.write_all_fd(fd, body)
}

# Wait until FD can be read, at most until PATIENCE has passed since STARTED.
proc await_input(fd: Int, started: Int, patience: Duration) {
  let spent = time.millis((time.monotonic()? - started) / 1000000)
  guard spent < patience and !unix.poll_fds([{fd: fd, events: ["readable"]}], patience - spent)?.is_empty() else { fail "the message did not come in time" }
}

## The next message of at most MOST bytes, or null if the other side has left. All of it has to come within PATIENCE.
export proc receive(fd: Int, most: Int, patience: Duration) [net, process, time, error] -> Result[Message?, Error] {
  let started = time.monotonic()?
  await_input(fd, started, patience)
  let head = linux.recvfrom(fd, HEADER)?
  let lent: List[Int] = collect {
    for item in head.control {
      for number in item.data.chunks(4) { yield bytes.unpack_le(number, 4, 0)? }
    }
  }
  return Ok(null) when head.data.is_empty()
  guard head.data.len() == HEADER else { fail "a message is cut off" }
  let size = bytes.unpack_le(head.data, 4, 1)?
  guard size <= most else { fail f"a message of {size} bytes is too long" }
  var parts: List[Bytes] = []
  var missing = size
  while missing > 0 {
    await_input(fd, started, patience)
    let part = unix.read_fd(fd, missing)?
    guard !part.is_empty() else { fail "a message is cut off" }
    parts += [part]
    missing -= part.len()
  }
  Ok(Message(kind: bytes.unpack_le(head.data, 1, 0)?, body: bytes.concat(parts), lent:))
}
