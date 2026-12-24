##! Resolver information from IPv6 router advertisements for one interface.
##!
##! The kernel acts on everything else a router advertisement carries: it forms
##! SLAAC addresses, installs the default route with protocol `ra` and applies
##! the advertised MTU, each under its advertised lifetime. Linux does not act on
##! the RDNSS and DNSSL options (RFC 8106); it forwards them to route-netlink
##! listeners in the ND user-option group. This module reads those messages,
##! keeps each server and search name until its advertised lifetime ends, and
##! hands the result to the DHCP clients' resolver coordinator as the
##! contribution `INTERFACE.ra`, so /etc/resolv.conf keeps one writer, one lock
##! and one composition order.
use lib.dhcp_dns
use lib.icmp
use lib.nettools

## The route-netlink multicast bitmask of the ND user-option group (RTNLGRP_ND_USEROPT, group 20).
export const ND_USEROPT_GROUPS = 524288

## The route-netlink message type that carries ND user options.
export const RTM_NEWNDUSEROPT = 68

## A lifetime that never expires.
export const INFINITE_LIFETIME = 4294967295

## How many router solicitations one start, interface change or lost notification sends.
export const SOLICITATIONS = 3

## The interval between those solicitations, in milliseconds (RFC 4861 RTR_SOLICITATION_INTERVAL).
export const SOLICITATION_INTERVAL_MS = 4000

## The longest wait between two passes of the loop, in milliseconds. Each pass
## first takes pending stop signals, so a stop is acted on well inside
## ra-eth0's stop timeout.
export const PASS_WAIT_MS = 250

## The signals that stop the listener. It captures them rather than using
## signal hooks, so a stop is acted on between passes, never inside a
## coordinator update that holds the lock.
export const STOP_SIGNALS = ["TERM", "INT", "HUP", "QUIT"]

const NLMSG_HEADER = 16
const NLMSG_OVERRUN = 4
const NDUSEROPT_HEADER = 16
const AF_INET6 = 10
const ICMPV6_ROUTER_ADVERTISEMENT = 134
const ND_OPT_RDNSS = 25
const ND_OPT_DNSSL = 31
const SECOND_NS = 1000000000
const MILLISECOND_NS = 1000000
const MAX_READS = 64
const DATAGRAM_BYTES = 65536
const ROUTER_SOLICITATION = b"\x85\0\0\0\0\0\0\0"

## The two resolver options of RFC 8106: recursive servers and search names.
export enum ResolverOption {
  Rdnss,
  Dnssl,
}

## One resolver option a router advertised on an interface; `lifetime` is in
## seconds.
export type Advertised = {ifindex: Int, kind: ResolverOption, lifetime: Int, values: List[Str]}

## One learned server or search name and the monotonic instant, in nanoseconds,
## when it expires; null never expires.
export type Learned = {value: Str, expires: Int?}

## Everything the interface has learned, in the order it was first advertised.
export type Knowledge = {servers: List[Learned], search: List[Learned]}

## Nothing learned.
export const NOTHING: Knowledge = Knowledge(servers: [], search: [])

## The contribution name this module owns beside the DHCP client's own.
export pure contribution_interface(interface: Str) -> Str {
  f"{interface}.ra"
}

pure option_values(kind: ResolverOption, body: Bytes) -> Result[List[Str], Error] {
  return dns_names(body) when kind == Dnssl
  fail f"RDNSS option of {body.len() + 8} bytes holds no whole address" when body.is_empty() or body.len() % 16 != 0
  Ok([icmp.ipv6_text(body[index * 16..index * 16 + 16]) for index in range(body.len() / 16)])
}

## The domain names of a DNSSL option body: uncompressed labels, each name
## ending in a zero byte, and zero padding after the last.
export pure dns_names(body: Bytes) -> Result[List[Str], Error] {
  var names = []
  var labels = []
  var offset = 0
  while offset < body.len() {
    let length = body.byte_at(offset) ?? 0
    offset += 1
    if length == 0 {
      if ! labels.is_empty() {
        names += [labels.join(".").lower()]
        labels = []
      }

      continue
    }

    fail f"DNSSL label length {length} is a pointer or longer than 63 bytes" when length > 63
    fail "DNSSL label overruns its option" when offset + length > body.len()
    labels += [body[offset..offset + length] as Str]
    offset += length
  }

  fail "DNSSL name is not terminated" unless labels.is_empty()
  Ok(names)
}

## The resolver options of one ND user-option message payload: the RDNSS and
## DNSSL options of a router advertisement received on `ifindex`. Other
## options and other ICMPv6 messages yield nothing.
export pure parse_useropt(payload: Bytes) -> Result[List[Advertised], Error] {
  fail "ND user-option message is shorter than its header" when payload.len() < NDUSEROPT_HEADER
  let family = payload.byte_at(0) ?? 0
  let length = bytes.unpack_le(payload, 2, 2) ?? 0
  let ifindex = bytes.unpack_le(payload, 4, 4) ?? 0
  let icmp_type = payload.byte_at(8) ?? 0
  return Ok([]) unless family == AF_INET6 and icmp_type == ICMPV6_ROUTER_ADVERTISEMENT
  fail f"ND user options of {length} bytes overrun the message" when NDUSEROPT_HEADER + length > payload.len()
  let options = payload[NDUSEROPT_HEADER..NDUSEROPT_HEADER + length]
  var offset = 0
  let found: List[Advertised] = collect {
    while offset < options.len() {
      fail "ND option header is truncated" when options.len() - offset < 2
      let option_type = options.byte_at(offset) ?? 0
      let units = options.byte_at(offset + 1) ?? 0
      fail "ND option has length zero" when units == 0
      let size = units * 8
      fail "ND option overruns the message" when offset + size > options.len()
      if option_type == ND_OPT_RDNSS or option_type == ND_OPT_DNSSL {
        let selected = if option_type == ND_OPT_RDNSS { Rdnss } else { Dnssl }
        fail f"resolver option type {option_type} is shorter than its header" when size < 16
        let lifetime = bytes.unpack_be(options, 4, offset + 4) ?? 0
        let values = option_values(selected, options[offset + 8..offset + size])?
        yield {ifindex, kind: selected, lifetime, values}
      }

      offset += size
    }
  }
  Ok(found)
}

## The resolver options in one route-netlink datagram. A header that does not
## fit, or a kernel overrun report, is an error: the caller must solicit again.
export pure parse_datagram(datagram: Bytes) -> Result[List[Advertised], Error] {
  var offset = 0
  let found: List[Advertised] = collect {
    while offset < datagram.len() {
      fail f"netlink header truncated at byte {offset}" when datagram.len() - offset < NLMSG_HEADER
      let length = bytes.unpack_le(datagram, 4, offset) ?? 0
      fail f"netlink length {length} at byte {offset} does not fit the datagram" when length < NLMSG_HEADER or length > datagram.len() - offset
      let kind = bytes.unpack_le(datagram, 2, offset + 4) ?? 0
      fail "kernel reported a notification overrun" when kind == NLMSG_OVERRUN
      if kind == RTM_NEWNDUSEROPT {
        yield @parse_useropt(datagram[offset + NLMSG_HEADER..offset + length])?
      }

      offset += (length + 3) / 4 * 4
    }
  }

  Ok(found)
}

pure merge(current: List[Learned], values: List[Str], lifetime: Int, expires: Int?) -> List[Learned] {
  var kept: List[Learned] = []
  for entry in current {
    if entry.value not in values {
      kept += [entry]
    } else if lifetime > 0 {
      kept += [{value: entry.value, expires}]
    }
  }

  return kept when lifetime == 0
  for value in values {
    if [entry for entry in kept if entry.value == value].is_empty() {
      kept += [{value, expires}]
    }
  }

  kept
}

## Applies one advertised option at monotonic instant `now`: a lifetime of
## zero withdraws its values, any other lifetime refreshes them, and an
## infinite lifetime never expires.
export pure learn(known: Knowledge, item: Advertised, now: Int) -> Knowledge {
  let expires: Int? = if item.lifetime == INFINITE_LIFETIME { null } else { now + item.lifetime * SECOND_NS }
  return {...known, search: merge(known.search, item.values, item.lifetime, expires)} when item.kind == Dnssl
  {...known, servers: merge(known.servers, item.values, item.lifetime, expires)}
}

pure alive(entry: Learned, now: Int) -> Bool {
  if let deadline = entry.expires { deadline > now } else { true }
}

## Drops everything whose lifetime has ended by `now`.
export pure expire(known: Knowledge, now: Int) -> Knowledge {
  {
    servers: [entry for entry in known.servers if alive(entry, now)],
    search: [entry for entry in known.search if alive(entry, now)],
  }
}

## The earliest instant something learned expires, or null.
export pure next_expiry(known: Knowledge) -> Int? {
  var earliest: Int? = null
  for entry in known.servers.extend(known.search) {
    if let deadline = entry.expires {
      if let current = earliest {
        earliest = if deadline < current { deadline } else { current }
      } else {
        earliest = deadline
      }
    }
  }

  earliest
}

## Whether the text is a link-local address (fe80::/10).
export pure link_local_address(text: Str) -> Bool {
  guard let raw = nettools.ipv6_parse(text) else {
    return false
  }

  raw.byte_at(0) == 254 and (raw.byte_at(1) ?? 0) / 64 == 2
}

## Whether a learned server can stand in the resolver file: a unicast address
## that needs no zone. Link-local servers (fe80::/10) would need one, and the
## resolver file this coordinator writes carries none.
export pure usable_server(text: Str) -> Bool {
  guard let raw = nettools.ipv6_parse(text) else {
    return false
  }
  return false when raw.byte_at(0) == 255 or link_local_address(text)
  var total = 0
  for index in range(raw.len()) {
    total += raw.byte_at(index) ?? 0
  }

  total > 0
}

## The contribution called `name` for these servers and search names, or null
## when none can be used. Servers keep their order up to the coordinator's
## limit; search names follow while the coordinator still accepts the
## contribution.
export pure resolver_contribution(name: Str, offered: List[Str], names: List[Str]) -> dhcp_dns.Contribution? {
  let servers = [server for server in offered if usable_server(server)] |> take(dhcp_dns.MAX_SERVERS)
  var search = []
  for entry in names {
    let candidate = [@search, entry]
    if dhcp_dns.contribution_ok({interface: name, servers, search: candidate}) {
      search = candidate
    }
  }

  return null when servers.is_empty() and search.is_empty()
  {interface: name, servers, search}
}

## The contribution the knowledge asks for, or null when it asks for nothing.
export pure contribution(interface: Str, known: Knowledge) -> dhcp_dns.Contribution? {
  resolver_contribution(
    contribution_interface(interface),
    [entry.value for entry in known.servers],
    [entry.value for entry in known.search],
  )
}

## The coordinator paths, as laputa-net's dhcp-eth0 gives them in its
## `resolver_paths()`.
export type ResolverPaths = {run_dir: Path, resolv_dir: Path, resolv_name: Str, static_file: Path}

## The coordinator layout for those paths.
export pure coordinator_layout(paths: ResolverPaths) -> dhcp_dns.Layout {
  {
    run_dir: paths.run_dir,
    destination_dir: paths.resolv_dir,
    destination: paths.resolv_name,
    static_path: paths.static_file,
    lock_wait_ms: dhcp_dns.LOCK_WAIT_MS,
  }
}

## Whether to send a router solicitation now: the interface exists, fewer than
## SOLICITATIONS went out since the last start, interface change or lost
## notification, and either no server is known or a notification was lost,
## which may have been the one that withdrew a known server.
export pure solicitation_wanted(present: Bool, servers_known: Bool, recovering: Bool, sent: Int) -> Bool {
  present and sent < SOLICITATIONS and (recovering or ! servers_known)
}

## Publishes the contribution called `name`, or withdraws it when `item` is
## null, and says what happened.
export proc publish_contribution(
  layout: dhcp_dns.Layout,
  name: Str,
  item: dhcp_dns.Contribution?,
) [fs, time, error] -> Result[Str, Error] {
  match dhcp_dns.update(layout, name, item)? {
    dhcp_dns.Published => Ok("published")
    dhcp_dns.Unchanged => Ok("unchanged")
    dhcp_dns.Conflict(reason) => Ok(f"conflict: {reason}")
  }
}

## Publishes or withdraws this interface's contribution and says what happened.
export proc publish(
  layout: dhcp_dns.Layout,
  interface: Str,
  item: dhcp_dns.Contribution?,
) [fs, time, error] -> Result[Str, Error] {
  publish_contribution(layout, contribution_interface(interface), item)
}

## The interface's current index, or null while it does not exist.
export proc current_ifindex(interface: Str) [fs, error] -> Int? {
  let entry = fp"/sys/class/net/{interface}/ifindex"
  let text = try { entry.read_text()? } ?? ""
  if let Ok(value) = text.trim().parse_int() {
    value
  } else {
    null
  }
}

## Sends one router solicitation from the interface to all routers.
export proc solicit(ifindex: Int) [net, process, error] {
  let c = linux.net_constants()
  let fd = linux.socket(c.AF_INET6, c.SOCK_RAW, c.IPPROTO_ICMPV6)?
  defer unix.close_fd(fd)
  linux.setsockopt_int(fd, c.IPPROTO_IPV6, c.IPV6_MULTICAST_HOPS, 255)
  linux.setsockopt_int(fd, c.IPPROTO_IPV6, c.IPV6_MULTICAST_IF, ifindex)
  let _ = linux.sendto(fd, ROUTER_SOLICITATION, {family: "inet6", address: "ff02::2", port: 0, scope_id: ifindex})?
}

## Tells xinit that the service is ready, once, on its NOTIFY_FD.
export proc notify_service_ready() {
  let channel = e"NOTIFY_FD" ?? ""
  return when channel.is_empty()
  let fd = channel as Int
  let _ = unix.write_fd(fd, b"1")?
  unix.close_fd(fd)
}

## Writes one service log line, which xinit captures from stdout, unbuffered.
export proc log_service_line(program: Str, message: Str) {
  let line = bytes.from_text(f"{program}: {message}\n")
  var sent = 0
  while sent < line.len() {
    sent += unix.write_fd(1, line[sent..line.len()])?
  }
}

proc say(message: Str) {
  log_service_line("ra-resolver", message)
}

## Runs the listener for one interface on the coordinator at `paths`.
export proc listen_with(interface: Str, paths: ResolverPaths) [fs, net, process, env, time, error] {
  listen(interface, coordinator_layout(paths))
}

## Runs the listener for one interface until a stop signal. It captures the
## stop signals and joins the ND user-option group before anything else,
## withdraws a contribution an earlier run left behind, reports readiness, and
## solicits routers when it starts, when the interface reappears with no server
## known, and after a lost or undecodable notification. A lost notification
## drops nothing already learned. On a stop signal it withdraws its
## contribution and returns.
export proc listen(interface: Str, layout: dhcp_dns.Layout) [fs, net, process, env, time, error] {
  unix.signal_setup(STOP_SIGNALS)
  let c = linux.net_constants()
  let fd = linux.netlink_open(c.NETLINK_ROUTE, ND_USEROPT_GROUPS)?
  defer unix.close_fd(fd)
  say(f"withdrew the earlier contribution: {publish(layout, interface, null)?}")
  notify_service_ready()
  var known = NOTHING
  var ifindex = null
  var solicitations = 0
  var recovering = false
  var next_solicitation = 0
  var published: dhcp_dns.Contribution? = null
  loop {
    let stops = unix.take_signals()?
    if ! stops.is_empty() {
      say(f"stopping on {stops[0]}; withdrew the contribution: {publish(layout, interface, null)?}")
      return
    }

    let now = time.monotonic()?
    let observed = current_ifindex(interface)
    if observed != ifindex {
      say(
        f"{interface} index {observed ?? -1}; forgetting {known.servers.len()} servers and {known.search.len()} search names",
      )
      known = NOTHING
      ifindex = observed
      solicitations = 0
      next_solicitation = now
    }

    known = expire(known, now)
    let wanted_solicitation = solicitation_wanted(ifindex != null, ! known.servers.is_empty(), recovering, solicitations)
    if let index = ifindex {
      if wanted_solicitation and now >= next_solicitation {
        solicitations += 1
        recovering = recovering and solicitations < SOLICITATIONS
        next_solicitation = now + SOLICITATION_INTERVAL_MS * MILLISECOND_NS
        match solicit(index) {
          Ok(_) => say(f"sent router solicitation {solicitations} on {interface}")
          Err(problem) => say(f"router solicitation {solicitations} failed: {problem.message}")
        }
      }
    }

    let wanted = contribution(interface, known)
    if wanted != published {
      say(f"{json.encode(wanted)?}: {publish(layout, interface, wanted)?}")
      published = wanted
    }

    var pause_ns = PASS_WAIT_MS * MILLISECOND_NS
    if let deadline = next_expiry(known) {
      pause_ns = if deadline - now < pause_ns { deadline - now } else { pause_ns }
    }

    if solicitation_wanted(ifindex != null, ! known.servers.is_empty(), recovering, solicitations) {
      pause_ns = if next_solicitation - now < pause_ns { next_solicitation - now } else { pause_ns }
    }

    let timeout_ms = if pause_ns <= 0 { 0 } else { pause_ns / MILLISECOND_NS + 1 }
    continue when unix.poll_fd(fd, ["readable"], timeout_ms)?.is_empty()
    var reads = 0
    while reads < MAX_READS and ! unix.poll_fd(fd, ["readable"], 0)?.is_empty() {
      reads += 1
      let parsed = try { parse_datagram(unix.read_fd(fd, DATAGRAM_BYTES)?)? }
      match parsed {
        Ok(items) => {
          let at = time.monotonic()?
          for item in items {
            if item.ifindex == (ifindex ?? -1) {
              known = learn(known, item, at)
            }
          }
        }
        Err(problem) => {
          say(f"notification lost or undecodable ({problem.message}); soliciting again")
          solicitations = 0
          recovering = true
          next_solicitation = time.monotonic()?
        }
      }
    }
  }
}
