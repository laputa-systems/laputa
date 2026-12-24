#!/bin/xsh --
##! Report, from inside an SSH session, the identity or the terminal the login server gave it.
proc identity() [fs, process, error] {
  let id = unix.id()?
  let groups = sorted_groups(id.supplementary)
  print f"PROBE_IDENTITY uid={id.uid} euid={id.euid} gid={id.gid} egid={id.egid} groups={groups}"
  let attempts = [
    f"setuid={outcome(unix.set_uid(0))}",
    f"setresuid={outcome(unix.set_resuid(real: 0, effective: 0, saved: 0))}",
    f"setgroups={outcome(unix.set_groups([0]))}",
    f"host-key={outcome(p"/etc/oxish/host_ed25519_key".read_text())}",
  ]
  let after = unix.id()?
  print f"PROBE_ROOT {attempts.join(" ")} uid={after.uid} euid={after.euid} groups={sorted_groups(after.supplementary)}"
}

pure sorted_groups(groups: List[Int]) -> Str {
  (groups |> sort |> map f"{.}").join(",")
}

pure outcome(result) -> Str {
  match result {
    Ok(_) => "allowed"
    Err(_) => "refused"
  }
}

proc terminal() [fs, process, time, error] {
  let name = unix.ttyname()?
  let device = fp"{name}".metadata()?
  let first = unix.window_size()?
  let pts = name.starts_with("/dev/pts/")
  let controlling = unix.foreground_group()? == process.group_id()?
  print --flush f"PROBE_TTY pts={pts} owner={device.uid} mode={device.mode.bit_and(0o777)} controlling={controlling} size={first.rows}x{first.cols}"
  for _ in range(100) {
    let size = unix.window_size()?
    if size.rows != first.rows or size.cols != first.cols {
      print --flush f"PROBE_RESIZED {size.rows}x{size.cols}"
      return
    }
    time.sleep(100ms)
  }
  print --flush "PROBE_RESIZED never"
}

proc main(what: Str) [fs, process, time, error] {
  match what {
    "identity" => identity()?
    "terminal" => terminal()?
    other => fail f"unknown probe {other}"
  }
}

main(@args)?
