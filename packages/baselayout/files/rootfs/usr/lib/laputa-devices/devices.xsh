#!/bin/xsh
##! Gives the nodes in /dev the group and mode of a policy: "standard", "kiosk" or "desktop".
##!   devices.xsh -- scan POLICY              settles every device once
##!   devices.xsh -- watch POLICY [PROGRAM]   settles every device, reports readiness, and then settles each new device; PROGRAM runs then, and after a block device has come
use device_nodes
use device_policy

const roots = device_nodes.Roots(sys: p"/sys", dev: p"/dev")
const PROGRAM_POLL_MS = 1000

# Only one PROGRAM runs at a time, and what comes meanwhile starts it once more, so a device that comes and goes can't pile them up.
proc watch(policy: device_nodes.Policy, program: Path?) {
  let events = device_nodes.start(roots, policy, e"NOTIFY_FD"? as Int)?
  var running: ProcessHandle? = null
  var wanted = true
  loop {
    wanted = device_nodes.catch_up(roots, policy, events)? or wanted
    if let child = running {
      if process.wait_timeout([child], 0ms)? != null { running = null }
    }
    if wanted and running == null and program != null {
      wanted = false
      match spawn process.command_argv(program, [program.name()], env: {PATH: "/usr/bin:/bin"}) {
        Ok(child) => running = child
        Err(problem) => eprint --flush f"devices: {program}: {problem.message}"
      }
    }
    let _ = unix.poll_fd(events, ["readable"], timeout_ms: if running == null { -1 } else { PROGRAM_POLL_MS })?
  }
}

proc main(command: Str, name: Str, ...program: List[Str]) {
  let policy = device_nodes.load_policy(name.require()?)?
  match command {
    "scan" => {
      let failed = device_nodes.settle_all(roots, policy)?
      guard failed == 0 else { fail f"{failed} devices keep their old access" }
    }
    "watch" => watch(policy, if program.is_empty() { null } else { Path(program[0]) })
    else => fail "the command is scan or watch"
  }
}
