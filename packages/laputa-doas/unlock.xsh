#!/bin/xsh
##! Check the desktop user's password without requesting an administrative command.
use wire

proc main() {
  let connection = unix.connect_stream(wire.UNLOCK_SOCKET, 5s)?
  defer unix.close_fd(connection)
  let names = linux.net_constants()
  let peer = linux.getsockopt_bytes(connection, names.SOL_SOCKET, names.SO_PEERCRED, 12)?
  guard bytes.unpack_le(peer, 4, 4)? == 0 else { fail "unlock service is not root" }
  wire.send(connection, wire.UNLOCK, bytes.from_text(io.stdin_text()?))
  let result = wire.receive(connection, 65536, 5s)?
  exit if result != null and result.kind == wire.UNLOCKED and result.body.is_empty() and result.lent.is_empty() { 0 } else { 1 }
}
main()
