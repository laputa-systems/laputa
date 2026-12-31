##! Listens for doas. Each request gets a process of its own, which decides, asks for the password, and starts the command. This one never reads
##! what a client sends.
use wire

const GROUP = "wheel"
const STEP = "/usr/lib/laputa-doas/request.xsh"

# Where a request's process finds its connection and the log.
const CONNECTION = 30
const LOG = 31

# Root is never refused. Of the others each leaves room for the rest, and commands leave room for the screen lock.
const MOST_COMMANDS = 64
const MOST_COMMANDS_OF_A_USER = 32
const MOST_UNLOCKS_OF_A_USER = 8
const BUSY = 200ms

## A request that has not ended.
export type Running = {pid: Int, uid: Int, unlock: Bool}

proc listen(socket: Path, owners: Str) -> Result[Int, Error] {
  # The lock belongs to this process, so a socket that is there now has no owner.
  if socket.exists() {
    guard fs.stat(socket)?.kind == "socket" else { fail f"{socket} is not a socket" }
    socket.remove()
  }
  let listener = unix.listen_stream(socket)?
  fs.set_owner(socket, uid: unix.id()?.euid, gid: group.lookup(owners)?.gid)
  socket.chmod(0o660)
  Ok(listener)
}

## Whether a user may begin one more command, or one more question of the screen lock, beside REQUESTS.
export pure has_room(uid: Int, unlock: Bool, requests: List[Running]) -> Bool {
  let others = [other for other in requests if other.unlock == unlock and other.uid != 0]
  let own = [other for other in others if other.uid == uid].len()
  uid == 0 or (if unlock { own < MOST_UNLOCKS_OF_A_USER } else { own < MOST_COMMANDS_OF_A_USER and others.len() < MOST_COMMANDS })
}

# Returns null if there are too many requests already.
proc begin(listener: Int, unlock: Bool, requests: List[Running]) -> Result[Running?, Error] {
  let connection = unix.accept_stream(listener, 0ms)?
  defer unix.close_fd(connection)
  let names = linux.net_constants()
  let uid = bytes.unpack_le(linux.getsockopt_bytes(connection, names.SOL_SOCKET, names.SO_PEERCRED, 12)?, 4, 4)?
  if !has_room(uid, unlock, requests) {
    let _ = wire.send(connection, wire.REFUSED, b"\x01too many commands of doas are running")
    return Ok(null)
  }
  unix.dup_fd(connection, CONNECTION)
  defer unix.close_fd(CONNECTION)
  let step = process.command_argv(p"/usr/bin/xsh", ["xsh", STEP, "--", if unlock { "unlock" } else { "command" }], cwd: p"/", env: {PATH: "/usr/bin:/bin"}, env_clear: true)
  Ok(Running(pid: unix.spawn_process_group(step, new_session: true)?.pid, uid:, unlock:))
}

proc main() [fs, net, process, env, time, io, error] {
  unix.signal_setup(["TERM", "INT"])
  let _lock = fs.lock(fp"{wire.SOCKET}.lock", nonblocking: true, mode: 0o600)?
  let commands = listen(wire.SOCKET, GROUP)?
  let unlocks = listen(wire.UNLOCK_SOCKET, GROUP)?
  unix.dup_fd(2, LOG)
  let channel = e"NOTIFY_FD" ?? ""
  if channel != "" {
    let _ = unix.write_all_fd(channel.parse_int()?, b"\n")?
    unix.close_fd(channel.parse_int()?)
  }
  var requests: List[Running] = []
  while true {
    let ready = unix.poll_fds([{fd: fd, events: ["readable"]} for fd in [commands, unlocks]], if requests.is_empty() { null } else { 1s })?
    break when !unix.take_signals()?.is_empty()
    let ended = [child.pid for child in unix.reap_child_events()?]
    requests = [request for request in requests if request.pid not in ended]
    for entry in ready {
      match begin(entry.fd, entry.fd == unlocks, requests) {
        Ok(request) => { if request != null { requests += [request] } }
        Err(problem) => {
          eprint --flush f"a request cannot begin: {problem.message}"
          time.sleep(BUSY)
        }
      }
    }
  }
  # The commands that run go on. Their processes tell their clients how they end.
  wire.SOCKET.remove()
  wire.UNLOCK_SOCKET.remove()
}
