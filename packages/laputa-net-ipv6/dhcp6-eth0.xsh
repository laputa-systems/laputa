##! xinit service for the maintained profile's DHCPv6 client on eth0, and the
##! profile's DHCPv6 status.
##!
##! The client asks for one address (RFC 8415 IA_NA) and owns exactly that: the
##! leased /128, its lifetimes, and the resolver contribution `eth0.dhcp6`. The
##! kernel owns the advertised default route, the prefix routes and the SLAAC
##! addresses, which ra-eth0 reports; dhcp-eth0 reports the DHCPv4 lease.
##!
##! Three levels stay separate: the process runs and is armed (`state`,
##! `ready`), a server granted a lease that the interface holds (`dhcp6=`
##! below), and nothing here claims that the Internet is reachable.

const interface = "eth0"
const RT_SCOPE_UNIVERSE = 0
const IFA_F_DADFAILED = 8
const IFA_F_TENTATIVE = 64

## The client's record, which holds its phase and lease.
export const RECORD_FILE = p"/run/dhcp6/eth0.json"

## The client's contribution file in the coordinator's run directory, which
## laputa-net's dhcp-eth0 owns in `resolver_paths()`. dhcp6_policy.xsh pins this
## path to that owner.
export const CONTRIBUTION_FILE = p"/run/dhcpc/dns/eth0.dhcp6.dns"

## The part of the recorded lease the status line shows. Instants are
## boot-clock milliseconds; null never comes.
export type Dhcp6LeaseReport = {address: Str, valid_until: Int?, renew_at: Int?, servers: Int, search: Int}

## Whether the interface holds the leased address: usable, still in duplicate
## address detection, or not at all.
export enum Dhcp6Held { Usable, Unsettled, Absent }

## What one status report observed.
export type Dhcp6Observation = {phase: Str, lease: Dhcp6LeaseReport?, held: Dhcp6Held, published: Bool, now: Int}

## The exact client invocation.
export pure dhcp6_argv() -> List[Str] {
  ["xsh", "/usr/lib/laputa-net-ipv6/dhcp6-client.xsh", interface]
}

## The xinit service record. Nothing needs it: a network without a DHCPv6
## server must not hold back boot, rescue or login. Readiness is notify: the
## client writes its byte once it takes stop signals and follows the link,
## before any server has answered.
export let service = {
  name: f"dhcp6-{interface}",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/xsh", dhcp6_argv(), env: {XSH_MODULE_PATH: "/usr/lib/xsh/core"}),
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

pure dhcp6_left(deadline: Int?, now: Int) -> Str {
  guard let at = deadline else {
    return "never"
  }

  if at > now { f"{(at - now) / 1000}" } else { "0" }
}

## `leased` when the interface holds the leased address in a usable state,
## `checking` while duplicate address detection runs on it, `missing` when the
## lease is live and the interface does not hold it, and `waiting` without a
## live lease.
export pure dhcp6_verdict(observed: Dhcp6Observation) -> Str {
  guard let lease = observed.lease else {
    return "waiting"
  }

  if let end = lease.valid_until {
    return "waiting" when observed.now >= end
  }

  match observed.held {
    Usable => "leased"
    Unsettled => "checking"
    Absent => "missing"
  }
}

## The status line for one observation. `valid` and `renew` are seconds from now.
export pure dhcp6_report(observed: Dhcp6Observation) -> Str {
  let head = f"dhcp6={dhcp6_verdict(observed)} phase={observed.phase}"
  let resolver = if observed.published { "published" } else { "none" }
  guard let lease = observed.lease else {
    return f"{head} resolver={resolver} source=dhcp6"
  }

  let times = f"valid={dhcp6_left(lease.valid_until, observed.now)} renew={dhcp6_left(lease.renew_at, observed.now)}"
  f"{head} address={lease.address}/128 {times} servers={lease.servers} search={lease.search} resolver={resolver} source=dhcp6"
}

proc held(address: Str) [process, env, error] -> Result[Dhcp6Held, Error] {
  let dump = linux.network_dump()?
  fail "the address dump is incomplete" unless dump.enumeration_succeeded
  let links = [link.ifindex for link in dump.links if link.name == interface]
  for entry in dump.addresses {
    if entry.family == "inet6" and entry.ifindex in links and entry.address == address and entry.scope == RT_SCOPE_UNIVERSE {
      return Ok(if entry.flags.bit_and(IFA_F_TENTATIVE.bit_or(IFA_F_DADFAILED)) == 0 { Usable } else { Unsettled })
    }
  }

  Ok(Absent)
}

# The status hook's effects exclude the clock, so the boot clock comes from
# /proc/uptime, which counts suspend as CLOCK_BOOTTIME does.
proc uptime_ms() [fs, error] -> Result[Int, Error] {
  let seconds = p"/proc/uptime".read_text()?.words()[0].split(".")
  Ok(seconds[0].parse_int()? * 1000)
}

proc observe() [fs, process, env, error] -> Result[Dhcp6Observation, Error] {
  let now = uptime_ms()?
  let published = CONTRIBUTION_FILE.exists()?
  return Ok({phase: "unstarted", lease: null, held: Absent, published, now}) unless RECORD_FILE.exists()?
  let record = json.decode(RECORD_FILE.read_text()?)?.require(Record)?
  let phase = record.get("phase")?.require(Str)?
  guard let lease = record.get("lease")?.require(Record?)? else {
    return Ok({phase, lease: null, held: Absent, published, now})
  }

  let address = lease.get("address")?.require(Str)?
  Ok(
    {
      phase,
      lease: {
        address,
        valid_until: lease.get("valid_until")?.require(Int?)?,
        renew_at: lease.get("renew_at")?.require(Int?)?,
        servers: lease.get("servers")?.require(List[Str])?.len(),
        search: lease.get("search")?.require(List[Str])?.len(),
      },
      held: held(address)?,
      published,
      now,
    },
  )
}

## Reports the DHCPv6 lease, whether the interface holds it, and the resolver
## contribution. A report that cannot observe reads `dhcp6=unobserved`, never a
## silent empty state.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let observed = try { observe()? }
  if let Ok(value) = observed {
    Ok(dhcp6_report(value))
  } else {
    Ok("dhcp6=unobserved")
  }
}
