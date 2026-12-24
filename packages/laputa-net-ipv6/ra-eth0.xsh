##! xinit service for the maintained profile's IPv6 resolver listener on eth0,
##! and the profile's IPv6 status.
##!
##! laputa-net-ipv6 makes IPv6 stateless autoconfiguration. Its drop-in
##! /usr/lib/sysctl.d/30-ipv6-autoconf.conf, applied after laputa-net's
##! IPv6-off 20-ipv6.conf, enables the stack, accepts router advertisements and
##! forms SLAAC addresses. The package requires crabtables, whose ruleset
##! filters the IPv6 traffic this admits. The kernel owns those addresses,
##! the advertised default route (protocol `ra`) and the advertised MTU, each
##! under its lifetime. This service owns only the resolver information the
##! advertisements carry (RDNSS and DNSSL), which it hands to dhcpc's resolver
##! coordinator as the contribution `eth0.ra`; the coordinator stays the single
##! writer of /etc/resolv.conf. The DHCPv6 lease belongs to dhcp6-eth0, and
##! this status counts no address of it.
##!
##! Three levels stay separate: the process runs and is armed (`state`,
##! `ready`), the kernel holds an advertised address and route (`ipv6=`
##! below), and nothing here claims that the Internet is reachable.

const interface = "eth0"
const ipv6_policy = p"/usr/lib/sysctl.d/30-ipv6-autoconf.conf"
## The listener's contribution file in the coordinator's run directory, which
## laputa-net's dhcp-eth0 owns in `resolver_paths()`. A service record cannot
## load another service module, so ipv6_policy.xsh pins this path to that
## owner.
export const CONTRIBUTION_FILE = p"/run/dhcpc/dns/eth0.ra.dns"
const IFA_F_PERMANENT = 128
const IFA_F_NOPREFIXROUTE = 512
const RT_SCOPE_UNIVERSE = 0
const RTPROT_RA = 9

## One kernel setting the policy requires on the interface.
export type Setting = {key: Str, value: Str}

## The interface settings the policy requires, in report order.
export const POLICY: List[Setting] = [
  {key: "disable_ipv6", value: "0"},
  {key: "forwarding", value: "0"},
  {key: "accept_ra", value: "1"},
  {key: "autoconf", value: "1"},
  {key: "accept_ra_mtu", value: "1"},
]

## What one status report observed. `settings` holds the value in force for
## each POLICY key, or "?" when it could not be read; `slaac` counts global
## addresses the kernel formed from an advertisement, `static` permanent
## global addresses, and `defaults` advertised default routes. A DHCPv6 lease
## is in neither count.
export type Ipv6Observation = {
  policy: Bool,
  settings: List[Str],
  enumerated: Bool,
  slaac: Int,
  static: Int,
  defaults: Int,
  mtu: Int?,
  servers: Int,
  search: Int,
}

## The exact listener invocation.
export pure ra_argv() -> List[Str] {
  ["xsh", "/usr/lib/laputa-net-ipv6/ra-resolver.xsh", interface]
}

## The xinit service record. Nothing needs it: a network without IPv6 routers
## must not hold back boot, rescue or login. Readiness is notify: the listener
## writes its byte once it has joined the ND user-option group, before any
## router has answered.
export let service = {
  name: f"ra-{interface}",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/xsh", ra_argv(), env: {XSH_MODULE_PATH: "/usr/lib/xsh/core"}),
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

## `autoconfigured` when the policy holds and the kernel holds an advertised
## address and default route, `waiting` when the policy holds and no router has
## advertised both yet, and `unexpected` when the policy is missing, a setting
## differs, or the observation is incomplete.
export pure ipv6_verdict(observed: Ipv6Observation) -> Str {
  let wanted = [entry.value for entry in POLICY]
  return "unexpected" unless observed.policy and observed.enumerated and observed.settings == wanted
  return "autoconfigured" when observed.slaac > 0 and observed.defaults > 0
  "waiting"
}

## The status line for one observation.
export pure ipv6_report(observed: Ipv6Observation) -> Str {
  let pairs = [
    f"{POLICY[index].key}:{observed.settings[index]}"
    for index in range(POLICY.len())
    if index < observed.settings.len()
  ]
  let policy = if observed.policy { "installed" } else { "missing" }
  let mtu = if let value = observed.mtu { f"{value}" } else { "?" }
  let enumerated = if observed.enumerated { 1 } else { 0 }
  f"ipv6={ipv6_verdict(observed)} policy={policy} sysctl={pairs.join(",")} slaac={observed.slaac} static={observed.static} routes={observed.defaults} mtu={mtu} servers={observed.servers} search={observed.search} enumerated={enumerated} source=ra"
}

proc setting(key: Str) [fs, error] -> Str {
  let entry = fp"/proc/sys/net/ipv6/conf/{interface}/{key}"
  try { entry.read_text()?.trim() } ?? "?"
}

proc contribution_counts() -> Result[List[Int], Error] {
  return Ok([0, 0]) unless CONTRIBUTION_FILE.exists()
  let value = json.decode(CONTRIBUTION_FILE.read_text()?)?.require(Record)?
  let servers = value.get("servers")?.require(List[Str])?
  let search = value.get("search")?.require(List[Str])?
  Ok([servers.len(), search.len()])
}

## Whether an address is the one dhcp6-eth0 installs: a host address without a
## prefix route. The kernel gives an address it forms from an advertisement the
## advertised prefix length.
export pure is_dhcp6_lease(prefix: Int, flags: Int) -> Bool {
  prefix == 128 and flags.bit_and(IFA_F_NOPREFIXROUTE) != 0
}

proc observe() [fs, process, env, error] -> Result[Ipv6Observation, Error] {
  let dump = linux.network_dump()?
  let links = [link for link in dump.links if link.name == interface]
  let ifindex = if links.is_empty() { -1 } else { links[0].ifindex }
  let mtu = if let Ok(value) = setting("mtu").parse_int() { value } else { null }
  var slaac = 0
  var static = 0
  for address in dump.addresses {
    continue when is_dhcp6_lease(address.prefix_length, address.flags)
    if address.family == "inet6" and address.ifindex == ifindex and address.scope == RT_SCOPE_UNIVERSE {
      if address.flags.bit_and(IFA_F_PERMANENT) == 0 { slaac += 1 } else { static += 1 }
    }
  }

  var defaults = 0
  for route in dump.routes {
    if route.family == "inet6" and route.destination_prefix_length == 0 and route.protocol == RTPROT_RA {
      defaults += 1
    }
  }

  let counts = contribution_counts() ?? [0, 0]
  Ok({
    policy: ipv6_policy.exists()?,
    settings: [setting(item.key) for item in POLICY],
    enumerated: dump.enumeration_succeeded,
    slaac,
    static,
    defaults,
    mtu,
    servers: counts[0],
    search: counts[1],
  })
}

## Reports the IPv6 policy in force, what the kernel took from router
## advertisements, and the resolver contribution. A report that cannot observe
## reads `ipv6=unobserved`, never a silent empty state.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let observed = try { observe()? }
  if let Ok(value) = observed {
    Ok(ipv6_report(value))
  } else {
    Ok("ipv6=unobserved")
  }
}
