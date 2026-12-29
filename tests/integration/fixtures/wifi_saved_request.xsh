##! Synthetic driver barrier: signal successful authentication or cancel while pending.
use system.wifi_saved as saved

cli main(folder: Path, pending = false) [fs, process, net, time, io, error] {
  let request = saved.read_request()?
  let home = saved.Network(b"home", .Psk)
  let lab = saved.Network(b"lab", .Sae)
  let plan = saved.prepare(folder, request, [home, lab])?
  if pending {
    unix.signal_setup(["USR1"])
    fp"{folder}/ready".write_atomic("pending")
    let _ = unix.poll_fds([], 10s)?
    guard "USR1" in unix.take_signals()? else { fail "no confirmation" }
  }
  saved.commit(folder, plan)
  match plan.action {
    saved.Connect(_, _) => print "joined"
    saved.Remove(_) => print "forgotten"
  }
}
