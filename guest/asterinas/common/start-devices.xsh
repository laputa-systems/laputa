#!/bin/xsh --
proc main() [fs, process, error] {
  let service = unix.spawn_process_group(
    process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-devices/devices.xsh", "--", "watch", "standard"], env: {PATH: "/usr/bin:/bin"}),
    notify: true,
  )?
  let readiness = unix.poll_fd(service.notify_fd, ["readable"], 30000)?
  guard "readable" in readiness else { fail "the device service did not signal readiness" }
  p"/run/laputa-devices.pid".write(f"{service.pid}\n")
}

main()
