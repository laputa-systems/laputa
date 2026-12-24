##! The effects of the DHCPv6 client: link and address observation through
##! route netlink, the UDP socket, the leased address, the resolver
##! contribution `INTERFACE.dhcp6` and the record a later run and the status line
##! read. The protocol is dhcp6_machine.xsh and the messages are dhcp6_wire.xsh.
##!
##! The client touches one address, its lease, always as a /128 without a
##! prefix route. Routes, SLAAC addresses and addresses it finds already on the
##! interface stay with their owners.
use dhcp6_machine as machine
use dhcp6_wire as wire
use lib.boot_clock
use lib.dhcp_dns
use lib.net_state
use lib.nettools
use ra_resolver as ra

## The directory of the client's record. /run starts empty at boot, and the
## record's instants are readings of the boot clock, so neither outlives a boot.
export const DHCP6_RUN_DIR = p"/run/dhcp6"

const RECORD_VERSION = 1
const PROGRAM = "dhcp6-client"
const SCOPE_UNIVERSE = 0
const SCOPE_LINK = 253
const IFA_F_DADFAILED = 8
const IFA_F_TENTATIVE = 64
const EADDRNOTAVAIL = 99
const EAGAIN_CODES = [11, 35]
const MAX_READS = 16
const LOOK_MS = 30000
const LOOK_SOON_MS = 1000

## The record file: who the client is, its phase, and the lease it holds.
## Identifiers are lists of byte values and instants are boot-clock
## milliseconds.
export type Dhcp6Record = {
  version: Int,
  phase: Str,
  duid: List[Int],
  iaid: Int,
  lease: Dhcp6RecordedLease?,
}

## The lease as the record file holds it.
export type Dhcp6RecordedLease = {
  server: List[Int],
  address: Str,
  preferred_until: Int?,
  valid_until: Int?,
  renew_at: Int?,
  rebind_at: Int?,
  servers: List[Str],
  search: List[Str],
}

type LinkView = {ifindex: Int, identity: wire.Dhcp6Identity, carrier_changes: Int}

type Look = {link: LinkView?, sighting: machine.Dhcp6Sighting}

type Session = {
  interface: Str,
  record_file: Path,
  layout: dhcp_dns.Layout,
  link: LinkView?,
  socket: Int?,
  client: machine.Dhcp6Client,
  published: dhcp_dns.Contribution?,
  saved: Dhcp6Record?,
}

## The contribution name the client owns beside `INTERFACE` and `INTERFACE.ra`.
export pure dhcp6_contribution_name(interface: Str) -> Str {
  f"{interface}.dhcp6"
}

## The resolver contribution of a lease, or null without one.
export pure dhcp6_contribution(interface: Str, lease: machine.Dhcp6Lease?) -> dhcp_dns.Contribution? {
  guard let held = lease else {
    return null
  }

  ra.resolver_contribution(dhcp6_contribution_name(interface), held.servers, held.search)
}

pure byte_values(data: Bytes) -> List[Int] {
  [data.byte_at(index) ?? 0 for index in range(data.len())]
}

## The record of a client. `phase` is the machine's phase name, or `stopped`.
export pure dhcp6_record(client: machine.Dhcp6Client, phase: Str) -> Dhcp6Record {
  let identity = client.identity ?? {duid: b"", iaid: 0}
  let lease: Dhcp6RecordedLease? = if let held = client.lease {
    {...held, server: byte_values(held.server)}
  } else {
    null
  }
  {version: RECORD_VERSION, phase, duid: byte_values(identity.duid), iaid: identity.iaid, lease}
}

## The client a record describes, offline until it sees the link. A record
## without a lease yields a client that knows nothing.
export pure dhcp6_restored(text: Str) -> Result[machine.Dhcp6Client, Error] {
  let record = json.decode(text)?.require(Dhcp6Record)?
  fail f"record version {record.version} is not {RECORD_VERSION}" when record.version != RECORD_VERSION
  guard let held = record.lease else {
    return Ok(machine.dhcp6_client(null, null))
  }

  fail f"recorded address {held.address} is not IPv6" when nettools.ipv6_parse(held.address) == null
  let identity: wire.Dhcp6Identity = {duid: bytes.from_ints(record.duid)?, iaid: record.iaid}
  let lease: machine.Dhcp6Lease = {...held, server: bytes.from_ints(held.server)?}
  Ok(machine.dhcp6_client(identity, lease))
}

pure remaining(deadline: Int?, now: Int, least: Int) -> net_state.Lifetime {
  guard let at = deadline else {
    return net_state.Forever
  }

  let left = (at - now) / 1000
  net_state.Seconds(if left < least { least } else { left })
}

## The interface address of a lease at `now`: a /128 that brings no prefix route,
## with the lifetimes the lease has left.
export pure dhcp6_leased_address(ifindex: Int, lease: machine.Dhcp6Lease, now: Int) -> net_state.Address {
  {
    ifindex,
    family: net_state.Inet6,
    local: lease.address,
    prefix: 128,
    peer: null,
    broadcast: null,
    scope: SCOPE_UNIVERSE,
    flags: net_state.IFA_F_NOPREFIXROUTE,
    lifetimes: {preferred: remaining(lease.preferred_until, now, 0), valid: remaining(lease.valid_until, now, 1)},
  }
}

## What one observation shows for `address` on the interface.
export pure dhcp6_sighting(state: net_state.State, ifindex: Int, address: Str) -> machine.Dhcp6Sighting {
  for entry in net_state.addresses_of(state, ifindex) {
    continue when entry.family != net_state.Inet6 or entry.local != address
    return machine.Duplicate when entry.flags.bit_and(IFA_F_DADFAILED) != 0
    return machine.Tentative when entry.flags.bit_and(IFA_F_TENTATIVE) != 0
    return machine.Ready
  }

  machine.Missing
}

pure can_send(state: net_state.State, link: net_state.Link) -> Bool {
  return false unless net_state.is_up(link) and net_state.has_carrier(link)
  for entry in net_state.addresses_of(state, link.ifindex) {
    let settled = entry.flags.bit_and(IFA_F_TENTATIVE.bit_or(IFA_F_DADFAILED)) == 0
    return true when entry.family == net_state.Inet6 and entry.scope == SCOPE_LINK and settled
  }

  false
}

proc say(message: Str) {
  ra.log_service_line(PROGRAM, message)
}

proc clock() [time, error] -> Result[Int, Error] {
  Ok(boot_clock.millis(boot_clock.now()?))
}

proc roll() [env, error] -> Result[machine.Dhcp6Dice, Error] {
  let drawn = random.secure_bytes(8)?
  Ok(
    {
      xid: bytes.unpack_be(drawn, 4)? % (wire.DHCP6_MAX_XID + 1),
      jitter: bytes.unpack_be(drawn, 4, 4)? % (machine.DHCP6_JITTER_MAX + 1),
    },
  )
}

proc look(interface: Str, lease: machine.Dhcp6Lease?) [fs, process, env, error] -> Result[Look, Error] {
  let state = net_state.observe()?
  for link in state.links {
    continue when link.name != interface
    let sighting = if let held = lease { dhcp6_sighting(state, link.ifindex, held.address) } else { machine.Missing }
    return Ok({link: null, sighting}) unless can_send(state, link)
    let identity = wire.dhcp6_identity(link.mac ?? b"")?
    let carrier_changes = fp"/sys/class/net/{interface}/carrier_changes".read_text()?.trim().parse_int()?
    return Ok({link: {ifindex: link.ifindex, identity, carrier_changes}, sighting})
  }

  Ok({link: null, sighting: machine.Missing})
}

proc open_socket(interface: Str) [process, net, error] -> Result[Int, Error] {
  let c = linux.net_constants()
  let socket = linux.socket(c.AF_INET6, c.SOCK_DGRAM.bit_or(c.SOCK_NONBLOCK))?
  let bound = try {
    linux.setsockopt_int(socket, c.IPPROTO_IPV6, c.IPV6_V6ONLY, 1)?
    linux.setsockopt_bytes(socket, c.SOL_SOCKET, c.SO_BINDTODEVICE, bytes.from_text(interface))?
    linux.bind(socket, {family: "inet6", address: "::", port: wire.DHCP6_CLIENT_PORT, scope_id: 0})?
  }
  if let Err(problem) = bound {
    unix.close_fd(socket)
    return Err(problem)
  }

  Ok(socket)
}

proc transmit(session: Session, message: machine.Dhcp6Outgoing) [process, net, error] -> Result[Unit, Error] {
  guard let socket = session.socket else {
    fail "no socket"
  }
  guard let link = session.link else {
    fail "no link"
  }
  let data = wire.dhcp6_encode(message.kind, message.xid, link.identity, message.elapsed_ms, message.server, message.address)?
  let _ = linux.sendto(
    socket,
    data,
    {family: "inet6", address: wire.DHCP6_SERVERS_GROUP, port: wire.DHCP6_SERVER_PORT, scope_id: link.ifindex},
  )?
  Ok()
}

# A removal the kernel refuses ends the run while the record still names the
# address, so the restarted client takes it back and tries again.
proc withdraw(interface: Str, address: Str) [fs, process, net, error] {
  guard let ifindex = ra.current_ifindex(interface) else {
    return
  }
  let entry: net_state.Address = {
    ifindex,
    family: net_state.Inet6,
    local: address,
    prefix: 128,
    peer: null,
    broadcast: null,
    scope: SCOPE_UNIVERSE,
    flags: 0,
    lifetimes: null,
  }
  match net_state.apply(net_state.RemoveAddress(entry)) {
    Ok(_) => say(f"removed {address}")
    Err(net_state.ChangeFailure.Refused {errno}) if errno == EADDRNOTAVAIL => say(f"{address} was already gone")
    Err(problem) => fail f"could not remove {address}: {problem.message}"
  }
}

proc occupied(session: Session, address: Str) [process, env, error] -> Result[Bool, Error] {
  guard let link = session.link else {
    return Ok(false)
  }
  Ok(dhcp6_sighting(net_state.observe()?, link.ifindex, address) != machine.Missing)
}

proc install(
  session: Session,
  lease: machine.Dhcp6Lease,
) [process, net, env, time, error] -> Result[machine.Dhcp6Sighting, Error] {
  guard let link = session.link else {
    return Ok(machine.Refused)
  }
  net_state.apply(net_state.ReplaceAddress(dhcp6_leased_address(link.ifindex, lease, clock()?)))?
  say(f"holding {lease.address}/128 on {session.interface}")
  Ok(machine.Tentative)
}

proc keep(session: Session, phase: Str) [fs, process, net, time, error] -> Result[Session, Error] {
  let record = dhcp6_record(session.client, phase)
  if record != session.saved {
    session.record_file.write_atomic(json.encode(record)?)
  }
  let wanted = dhcp6_contribution(session.interface, session.client.lease)
  if wanted != session.published {
    let outcome = ra.publish_contribution(session.layout, dhcp6_contribution_name(session.interface), wanted)?
    say(f"{json.encode(wanted)?}: {outcome}")
  }
  Ok({...session, published: wanted, saved: record})
}

# The record names an address before the address exists, and stops naming it
# only after it is gone, so a run that is killed in between leaves no address
# without an owner. It never names an address another owner already holds.
proc drive(earlier: Session, event: machine.Dhcp6Event) [fs, process, net, env, time, error] -> Result[Session, Error] {
  let step = machine.dhcp6_step(earlier.client, event, clock()?, roll()?)
  let phase = machine.dhcp6_phase_name(step.client.phase)
  let before = machine.dhcp6_phase_name(earlier.client.phase)
  if phase != before {
    say(f"{before} -> {phase}")
  }
  for effect in step.effects {
    if let machine.Withdraw(address) = effect {
      withdraw(earlier.interface, address)
    }
  }
  for effect in step.effects {
    if let machine.Install(lease, fresh) = effect {
      if fresh and occupied(earlier, lease.address)? {
        say(f"{lease.address} is already on {earlier.interface} and is not this client's; leaving it alone")
        return drive({...earlier, client: step.client}, machine.Sighted(machine.Foreign))
      }
    }
  }
  let session = keep({...earlier, client: step.client}, phase)?
  for effect in step.effects {
    match effect {
      machine.Transmit(message) => {
        if let Err(problem) = transmit(session, message) {
          say(f"could not send: {problem.message}")
        }
      }
      machine.Install(lease, _) => {
        let sighting = install(session, lease) ?? { |problem|
          say(f"could not hold {lease.address}: {problem.message}")
          machine.Refused
        }
        return drive(session, machine.Sighted(sighting))
      }
      else => {}
    }
  }
  Ok(session)
}

proc relink(session: Session, link: LinkView?) [fs, process, net, env, time, error] -> Result[Session, Error] {
  return Ok(session) when link == session.link
  if let socket = session.socket {
    unix.close_fd(socket)
  }
  let closed: Session = {...session, link: null, socket: null}
  guard let present = link else {
    return drive(closed, machine.LinkDown)
  }
  match open_socket(session.interface) {
    Ok(socket) => drive({...closed, link: present, socket}, machine.LinkUp(present.identity))
    Err(problem) => {
      say(f"could not listen on {session.interface}: {problem.message}")
      drive(closed, machine.LinkDown)
    }
  }
}

proc receive(earlier: Session) [fs, process, net, env, time, error] -> Result[Session, Error] {
  var session = earlier
  for _ in range(MAX_READS) {
    guard let socket = session.socket else {
      return Ok(session)
    }
    guard let link = session.link else {
      return Ok(session)
    }
    match linux.recvfrom(socket, wire.DHCP6_MAX_MESSAGE + 1) {
      Err(problem) => {
        if (problem.errno ?? 0) not in EAGAIN_CODES {
          say(f"could not receive: {problem.message}")
        }
        return Ok(session)
      }
      Ok(datagram) => {
        continue unless ra.link_local_address(datagram.address.address)
        match wire.dhcp6_decode(datagram.data, link.identity) {
          Ok(message) => {
            session = drive(session, machine.Received(message))?
          }
          Err(problem) => say(f"dropped a message: {problem.message}")
        }
      }
    }
  }
  Ok(session)
}

proc restore(record_file: Path) [fs, process, net, error] -> machine.Dhcp6Client {
  return machine.dhcp6_client(null, null) unless record_file.exists() ?? false
  let restored = try { dhcp6_restored(record_file.read_text()?)? }
  restored ?? { |problem|
    say(f"ignored the earlier record: {problem.message}")
    machine.dhcp6_client(null, null)
  }
}

pure soonest(limit: Int, deadlines: List[Int?], now: Int) -> Int {
  var pause = limit
  for deadline in deadlines {
    if let at = deadline {
      let left = if at > now { at - now } else { 0 }
      pause = if left < pause { left } else { pause }
    }
  }
  pause
}

## Runs the client for one interface on the coordinator at `paths`.
export proc serve_with(interface: Str, paths: ra.ResolverPaths) [fs, net, process, env, time, error] {
  serve(interface, ra.coordinator_layout(paths), fp"{DHCP6_RUN_DIR}/{interface}.json")
}

## Runs the client for one interface until a stop signal. It captures the stop
## signals, joins the link and address notifications, takes back the lease and
## resolver contribution an earlier run recorded, and reports readiness, all
## before any server has answered. On a stop signal it withdraws its resolver
## contribution, leaves the leased address in place under the lifetimes the
## kernel already counts, and returns; it sends no Release.
export proc serve(
  interface: Str,
  layout: dhcp_dns.Layout,
  record_file: Path,
) [fs, net, process, env, time, error] {
  unix.signal_setup(ra.STOP_SIGNALS)
  let monitor = net_state.subscribe()?
  defer unix.close_fd(monitor)
  record_file.parent().mkdir(parents: true)
  var session = keep(
    {
      interface,
      record_file,
      layout,
      link: null,
      socket: null,
      client: restore(record_file),
      published: {interface: dhcp6_contribution_name(interface), servers: [], search: []},
      saved: null,
    },
    "offline",
  )?
  ra.notify_service_ready()
  var look_at = 0
  loop {
    let stops = unix.take_signals()?
    if ! stops.is_empty() {
      record_file.write_atomic(json.encode(dhcp6_record(session.client, "stopped"))?)
      let withdrawn = ra.publish_contribution(layout, dhcp6_contribution_name(interface), null)?
      say(f"stopping on {stops[0]}; kept the address and withdrew the contribution: {withdrawn}")
      return
    }

    if clock()? >= look_at {
      match look(interface, session.client.lease) {
        Ok(seen) => {
          let known = session.link
          session = relink(session, seen.link)?
          if known != null and known == seen.link and session.client.lease != null {
            session = drive(session, machine.Sighted(seen.sighting))?
          }
          look_at = clock()? + LOOK_MS
        }
        Err(problem) => {
          say(f"could not observe {interface}: {problem.message}")
          look_at = clock()? + LOOK_SOON_MS
        }
      }
    }

    session = drive(session, machine.Tick)?
    let now = clock()?
    if session.link == null or session.client.phase == machine.Checking {
      look_at = now + soonest(LOOK_SOON_MS, [look_at], now)
    }

    let pause = soonest(ra.PASS_WAIT_MS, [look_at, machine.dhcp6_deadline(session.client)], now)
    var watched = [{fd: monitor, events: ["readable"]}]
    if let socket = session.socket {
      watched += [{fd: socket, events: ["readable"]}]
    }
    for ready in unix.poll_fds(watched, (pause + 1) * 1ms)? {
      if ready.fd == monitor {
        if net_state.drain(monitor)? != net_state.Quiet {
          look_at = 0
        }
      } else {
        session = receive(session)?
      }
    }
  }
}
