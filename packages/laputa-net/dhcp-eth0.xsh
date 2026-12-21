##! xinit service for the maintained profile's supervised DHCPv4 client on eth0.
##!
##! The client is a foreground process that holds an exclusive lock on its
##! run-dir state, writes the readiness byte once the interface is resolved and
##! its loop is armed (not once it has a lease), and publishes its lease state
##! under /run/dhcpc. Leases persist in /var/lib/dhcpc on the maintained state
##! disk, so a reboot re-requests the remembered lease instead of discovering
##! from scratch. Four levels stay separate: the process runs (`state`, `pid`),
##! the client is armed (the notify byte, shown as `ready`), a lease is
##! configured (`lease=` below), and nothing here claims that the Internet is
##! reachable.
##!
##! The client contributes its lease's resolvers to dhcpc's resolver
##! coordinator, which composes /etc/resolv.conf from the read-only operator
##! static file at /etc/dhcpc/resolv.static and the per-interface contributions
##! kept under /run/dhcpc; the coordinator is the only writer of the
##! destination. `resolver_paths()` owns that layout, and every contributor
##! on the host, such as laputa-net-ipv6's `ra-eth0`, takes it from here. This
##! service configures IPv4 only and reports nothing about IPv6: laputa-net's
##! own drop-in disables IPv6, and laputa-net-ipv6 replaces that policy and
##! reports it.

const interface = "eth0"

## Where dhcpc's resolver coordinator keeps its per-interface contributions
## (`run_dir`), the destination it writes (`resolv_dir`/`resolv_name`), and
## the operator's read-only static file.
export type ResolverPaths = {run_dir: Path, resolv_dir: Path, resolv_name: Str, static_file: Path}

## The maintained profile's coordinator layout.
export pure resolver_paths() -> ResolverPaths {
  {run_dir: p"/run/dhcpc", resolv_dir: p"/etc", resolv_name: "resolv.conf", static_file: p"/etc/dhcpc/resolv.static"}
}

## The exact dhcpc invocation for the maintained profile. Lease state persists
## in /var/lib/dhcpc on the state disk, and the coordinator uses
## `resolver_paths()`.
export pure dhcp_argv() -> List[Str] {
  let paths = resolver_paths()
  [
    "dhcpc",
    "--lease-dir",
    "/var/lib/dhcpc",
    "--run-dir",
    f"{paths.run_dir}",
    "--resolv-dir",
    f"{paths.resolv_dir}",
    "--resolv-name",
    paths.resolv_name,
    "--static-file",
    f"{paths.static_file}",
    interface,
  ]
}

## The xinit service record. Nothing needs the lease: a missing DHCP server
## must not hold back boot, rescue or login, so nothing takes `need` on this
## service; dependents use `after` at most.
##
## Readiness is notify. The client writes its readiness byte once the
## interface is resolved and its loop is armed, before it acquires a lease;
## `ready` therefore means the process is armed, and the published lease
## state below is the configured level.
export let service = {
  name: f"dhcp-{interface}",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/dhcpc", dhcp_argv()),
  targets: [
    "boot",
  ],
  readiness: "notify",
  ready_timeout_ms: 5000,
  stop_timeout_ms: 2000,
  restart: {
    mode: "always",
    delay_ms: 500,
    max_delay_ms: 30000,
    stable_after_ms: 10000,
  },
  logging: "append",
}

## Reports the lease state the client published, or that none exists yet. A
## missing or unreadable state file reads as `lease=unknown`, never as a failure.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let published = fp"/run/dhcpc/{interface}.status"

  let summary = if ! published.exists() {
    "lease=unknown"
  } else {
    try {
      let report = json.decode(published.read_text()?)?.require(Record)?
      let state = report.get("state")?.require(Str)?
      let address = report.get("address")?
      let prefix = report.get("prefix")?
      if address != null and prefix != null {
        f"lease={state} address={address.require(Str)?}/{prefix.require(Int)?}"
      } else {
        f"lease={state}"
      }
    } ?? "lease=unknown"
  }

  Ok(summary)
}
