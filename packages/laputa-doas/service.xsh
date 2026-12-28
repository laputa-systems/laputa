#!/bin/xsh
##! Listens for doas. Each request gets a process of its own, which decides, asks for the password, and starts the command. This one never reads
##! what a client sends.
use wire

const GROUP = "wheel"
const STEP = "/usr/lib/laputa-doas/request.xsh"

# Where a request's process finds its connection and the log.
const CONNECTION = 30
const LOG = 31

const MOST_REQUESTS = 64
# One user, root apart, leaves room for the others.
const MOST_OF_A_USER = 32
const BUSY = 200ms

type Running = {pid: Int, uid: Int}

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

# Returns null if the user has too many requests already.
proc begin(listener: Int, requests: List[Running]) -> Result[Running?, Error] {
  let connection = unix.accept_stream(listener, 0ms)?
  defer unix.close_fd(connection)
  let names = linux.net_constants()
  let uid = bytes.unpack_le(linux.getsockopt_bytes(connection, names.SOL_SOCKET, names.SO_PEERCRED, 12)?, 4, 4)?
  if uid != 0 and [other for other in requests if other.uid == uid].len() >= MOST_OF_A_USER {
    let _ = wire.send(connection, wire.REFUSED, b"\x01too many commands of doas are running")
    return Ok(null)
  }
  unix.dup_fd(connection, CONNECTION)
  defer unix.close_fd(CONNECTION)
  let step = process.command_argv(p"/usr/bin/xsh", ["xsh", STEP], cwd: p"/", env: {PATH: "/usr/bin:/bin"}, env_clear: true)
  Ok(Running(pid: unix.spawn_process_group(step, new_session: true)?.pid, uid:))
}

proc main() [fs, net, process, env, time, io, error] {
  unix.signal_setup(["TERM", "INT"])
  let _lock = fs.lock(fp"{wire.SOCKET}.lock", nonblocking: true, mode: 0o600)?
  let listener = listen(wire.SOCKET, GROUP)?
  unix.dup_fd(2, LOG)
  let channel = e"NOTIFY_FD" ?? ""
  if channel != "" {
    let _ = unix.write_all_fd(channel.parse_int()?, b"\n")?
    unix.close_fd(channel.parse_int()?)
  }
  var requests: List[Running] = []
  while true {
    let full = requests.len() >= MOST_REQUESTS
    let watched = if full { [] } else { [{fd: listener, events: ["readable"]}] }
    let ready = unix.poll_fds(watched, if requests.is_empty() { null } else if full { BUSY } else { 1s })?
    break when !unix.take_signals()?.is_empty()
    let ended = [child.pid for child in unix.reap_child_events()?]
    requests = [request for request in requests if request.pid not in ended]
    continue when ready.is_empty()
    match begin(listener, requests) {
      Ok(request) => { if request != null { requests += [request] } }
      Err(problem) => {
        eprint f"a request cannot begin: {problem.message}"
        time.sleep(BUSY)
      }
    }
  }
  # The commands that run go on. Their processes tell their clients how they end.
  wire.SOCKET.remove()
}
