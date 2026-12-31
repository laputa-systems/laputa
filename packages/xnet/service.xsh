##! xinit service for the xnet node daemon. The daemon syncs the controller, keeps
##! the peer map, runs path discovery and supervises one adapter per peer. Its
##! durable enrollment and map state lives in /var/lib/xnet on the state tree, so a
##! reboot resumes without enrolling again.
## The configuration `xnet` and the lab write; the package ships none.
export const agent_path = p"/etc/xnet/agent.json"
## Durable state directory: enrollment keys, controller map, relay grant, adapter state.
export const state_dir = p"/var/lib/xnet"
## The system XSH shared by the daemon and its configuration check.
export const runtime_path = p"/usr/bin/xsh"
## The daemon entry point of the pinned xnet sources.
export const daemon_path = p"/usr/lib/xnet/src/node/daemon.xsh"

pure restart_policy() -> Record {
  {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000}
}

## The node daemon argv. A file containing `rotate` at the reload path rotates keys
## online without a restart; touching the stop path stops the daemon and its adapters.
## `tick_ms` 200 keeps probe RTT under the path contract's direct-upgrade threshold.
export pure daemon_argv(
  agent = agent_path,
  stop_file = p"/run/xnet/stop",
  reload_file = p"/run/xnet/reload",
  tick_ms = 200,
) -> List[Str] {
  [
    f"{runtime_path}",
    f"{daemon_path}",
    "--agent",
    f"{agent}",
    "--stop-file",
    f"{stop_file}",
    "--reload-file",
    f"{reload_file}",
    "--tick-ms",
    f"{tick_ms}",
  ]
}

## Boot only with a valid node configuration. Enrollment supplies keys later.
export proc boot_targets(agent: Path, runtime: Path, checker: Path, sources: Path) [fs, process, error] -> List[Str] {
  return [] unless agent.is_file() ?? false
  let command = process.command_argv(runtime, [runtime, checker, agent], env: {XSH_MODULE_PATH: sources})
  if process.run(command)?.ok { ["boot"] } else { [] }
}

## The xinit service record. The daemon needs the firewall and the network up; its
## adapters open UDP sockets and the daemon speaks rtnetlink and WireGuard generic
## netlink, so the service keeps network access. It reads its configuration, CA and
## resolver files under /etc, its state, the CA trust store its TLS client checks
## (`/etc/laputa/trust-policy` links into `/var/lib/laputa/trust`) and `/dev/null`
## for the adapters it spawns, and writes only its config, state and /run directory.
export let service = {
  name: "xnet",
  kind: "longrun",
  command: process.command_argv(
    runtime_path,
    daemon_argv(),
    env: {XSH_MODULE_PATH: "/usr/lib/xnet/src"},
  ),
  targets: boot_targets(agent_path, runtime_path, p"/usr/lib/xnet/configured.xsh", p"/usr/lib/xnet/src"),
  dependencies: {
    need: [
      "firewall",
      "net",
    ],
  },
  stop_timeout_ms: 10000,
  restart: restart_policy(),
  logging: "append",
  confine: {
    read: ["/usr", "/etc", "/proc", "/var/lib/xnet", "/var/lib/laputa/trust", "/dev/null"],
    write: ["/etc/xnet", "/var/lib/xnet", "/run/xnet"],
    network: true,
  },
}

## Reports the daemon's own status document: state, generation, peers and path.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let snapshot = fp"{state_dir}/daemon.status.json"
  return Ok("state=absent") unless snapshot.exists()
  if let Ok(value) = json.read(snapshot) {
    let state = json.get(value, ["state"], "unknown").require(Str) ?? "unknown"
    let generation = json.get(value, ["generation"], 0).require(Int) ?? 0
    let peers = json.get(value, ["peers"], 0).require(Int) ?? 0
    let active = json.get(value, ["active"], 0).require(Int) ?? 0
    let path_mode = json.get(value, ["path"], "none").require(Str) ?? "none"
    Ok(f"state={state} generation={generation} peers={peers} active={active} path={path_mode}")
  } else {
    Ok("state=unreadable")
  }
}
