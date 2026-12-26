#!/bin/xsh
##! Listens for doas. Each request gets a process of its own, which decides, asks for the password, and starts the command. This one never reads
##! what a client sends.
const SOCKET = p"/run/doas.sock"
const GROUP = "wheel"
const STEP = "/usr/lib/laputa-doas/request.xsh"

# Where a request's process finds its connection and the log.
const CONNECTION = 30
const LOG = 31

const MOST_REQUESTS = 64
const BUSY = 200ms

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

proc begin(listener: Int) -> Result[Int, Error] {
  let connection = unix.accept_stream(listener, 0ms)?
  defer unix.close_fd(connection)
  unix.dup_fd(connection, CONNECTION)
  defer unix.close_fd(CONNECTION)
  let step = process.command_argv(p"/usr/bin/xsh", ["xsh", STEP], cwd: p"/", env: {PATH: "/usr/bin:/bin"}, env_clear: true)
  Ok(unix.spawn_process_group(step, new_session: true)?.pid)
}

proc main() [fs, net, process, env, time, io, error] {
  unix.signal_setup(["TERM", "INT"])
  let _lock = fs.lock(fp"{SOCKET}.lock", nonblocking: true, mode: 0o600)?
  let listener = listen(SOCKET, GROUP)?
  unix.dup_fd(2, LOG)
  let channel = e"NOTIFY_FD" ?? ""
  if channel != "" {
    let _ = unix.write_all_fd(channel.parse_int()?, b"\n")?
    unix.close_fd(channel.parse_int()?)
  }
  var requests: List[Int] = []
  while true {
    let full = requests.len() >= MOST_REQUESTS
    let watched = if full { [] } else { [{fd: listener, events: ["readable"]}] }
    let ready = unix.poll_fds(watched, if requests.is_empty() { null } else if full { BUSY } else { 1s })?
    break when !unix.take_signals()?.is_empty()
    let ended = [child.pid for child in unix.reap_child_events()?]
    requests = [pid for pid in requests if pid not in ended]
    continue when ready.is_empty()
    match begin(listener) {
      Ok(pid) => { requests += [pid] }
      Err(problem) => {
        eprint f"a request cannot begin: {problem.message}"
        time.sleep(BUSY)
      }
    }
  }
  # The commands that run go on. Their processes tell their clients how they end.
  SOCKET.remove()
}
