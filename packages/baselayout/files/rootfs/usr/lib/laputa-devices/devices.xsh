#!/bin/xsh
##! Gives the nodes in /dev the group and mode of a policy: "standard", "kiosk" or "desktop".
##!   devices.xsh -- scan POLICY    settles every device once
##!   devices.xsh -- watch POLICY   settles every device, reports readiness, and then settles each new device
use device_nodes
use device_policy

const roots = device_nodes.Roots(sys: p"/sys", dev: p"/dev")

proc watch(policy: device_nodes.Policy) {
  let events = device_nodes.start(roots, policy, e"NOTIFY_FD"? as Int)?
  loop {
    device_nodes.catch_up(roots, policy, events)
    let _ = unix.poll_fd(events, ["readable"], timeout_ms: -1)?
  }
}

proc main(command: Str, name: Str) {
  let policy = device_nodes.load_policy(name.require()?)?
  match command {
    "scan" => {
      let failed = device_nodes.settle_all(roots, policy)?
      guard failed == 0 else { fail f"{failed} devices keep their old access" }
    }
    "watch" => watch(policy)
    else => fail "the command is scan or watch"
  }
}
