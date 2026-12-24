#!/bin/xsh
##! Wait until the kernel has the network interface NAME, then become PROGRAM. A service for an adapter that may be missing, or plugged in later, sleeps here and is not restarted over and over.
##!   when-link.xsh NAME PROGRAM [ARGUMENT...]
proc wait_for(name: Str) {
  let numbers = linux.net_constants()
  let events = linux.netlink_open(numbers.NETLINK_ROUTE, numbers.RTMGRP_LINK)?
  defer unix.close_fd(events)
  while ! fp"/sys/class/net/{name}".exists()? {
    let _ = unix.poll_fds([{fd: events, events: ["readable"]}])?
    # The queue overflows when many links change at once. The next look at sysfs covers what was lost.
    let _ = linux.recvfrom(events, 65536)
  }
}

proc main(name: Str, ...argv: List[Str]) [fs, net, process, error] {
  wait_for(name)
  unix.exec(process.command_argv(Path(argv[0]), argv))
}
main(@args)
