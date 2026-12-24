##! Scripted DHCPv4 and DNS server for the guest drills. The drills have no
##! threads, so `guest_drill.start_server` runs this as its own process. It
##! writes one JSON line per event to stdout and reads its mode from the control
##! file before answering each request.
##!
##! usage: dhcp_server.xsh INTERFACE CONTROL [ADDRESS=ANSWER...]
use guest_drill

const DHCPDISCOVER = 1
const DHCPOFFER = 2
const DHCPREQUEST = 3
const DHCPACK = 5
const DHCPNAK = 6

type Via = {destination: Str, prefix: Int, gateway: Str}

type Config = {lease: Int, t1: Int, t2: Int, prefix: Int, mtu: Int?, dns: List[Str], routes: List[Via]}

type Reply = {kind: Int, type_name: guest_drill.ReplyType, address: Str, config: Config}

type Request = {
  kind: Int,
  type_name: Str,
  xid: Int,
  flags: Int,
  ciaddr: Str,
  chaddr: Bytes,
  requested_ip: Str?,
  server_id: Str?,
  destination: Str,
}

type Decision = {mode: guest_drill.Mode, hold_until: Int, reply: Reply?}

pure config(lease: Int, t1: Int, t2: Int, resolver: Str, route: guest_drill.Destination) -> Config {
  {
    lease,
    t1,
    t2,
    prefix: 24,
    mtu: null,
    dns: [
      resolver,
    ],
    routes: [
      {
        destination: "0.0.0.0",
        prefix: 0,
        gateway: guest_drill.SERVER_IP,
      },
      {
        destination: route.destination,
        prefix: route.prefix,
        gateway: guest_drill.SERVER_IP,
      },
    ],
  }
}

pure cfg_a() -> Config {
  config(20, 6, 15, guest_drill.SERVER_IP, guest_drill.ROUTE_OLD)
}

pure cfg_a2() -> Config {
  config(20, 6, 15, guest_drill.DNS_B_IP, guest_drill.ROUTE_NEW)
}

pure cfg_b() -> Config {
  config(10, 4, 8, guest_drill.DNS_B_IP, guest_drill.ROUTE_B)
}

pure cfg_long() -> Config {
  config(60, 20, 50, guest_drill.SERVER_IP, guest_drill.ROUTE_B)
}

# The lease Google Cloud gives a VM: a /32, an on-link host route to a gateway
# outside it, a default route through that gateway, and a lowered MTU.
pure cfg_host_route() -> Config {
  {
    lease: 20,
    t1: 6,
    t2: 15,
    prefix: 32,
    mtu: guest_drill.HOST_ROUTE_MTU,
    dns: [guest_drill.OFF_PREFIX_GATEWAY],
    routes: [
      {destination: guest_drill.OFF_PREFIX_GATEWAY, prefix: 32, gateway: "0.0.0.0"},
      {destination: "0.0.0.0", prefix: 0, gateway: guest_drill.OFF_PREFIX_GATEWAY},
    ],
  }
}

pure answer(kind: Int, address: Str, settings: Config) -> Reply {
  if kind == DHCPDISCOVER {
    return {kind: DHCPOFFER, type_name: .Offer, address, config: settings}
  }

  {kind: DHCPACK, type_name: .Ack, address, config: settings}
}

pure decide(mode: guest_drill.Mode, hold_until: Int, now: Int, message: Request) -> Decision {
  let kind = message.kind
  let bound = kind == DHCPREQUEST and message.requested_ip == null and message.ciaddr != "0.0.0.0"
  let renew = bound and ! guest_drill.is_broadcast_destination(message.destination)
  let acquiring = kind == DHCPDISCOVER or kind == DHCPREQUEST
  let wants_b = kind == DHCPREQUEST and message.requested_ip == guest_drill.LEASE_B
  var next = mode
  var hold = hold_until
  var reply: Reply? = null
  match mode {
    guest_drill.LeaseA => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_A, cfg_a())
      }
    }
    guest_drill.Initial => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_A, cfg_a())
      }
    }
    guest_drill.RenewChange => {
      if kind == DHCPREQUEST {
        next = guest_drill.Steady2
      }

      if acquiring {
        reply = answer(kind, guest_drill.LEASE_A, cfg_a2())
      }
    }
    guest_drill.SilentRenew => {
      if acquiring and ! (kind == DHCPREQUEST and renew) {
        if kind == DHCPREQUEST {
          next = guest_drill.Steady2
        }

        reply = answer(kind, guest_drill.LEASE_A, cfg_a2())
      }
    }
    guest_drill.Steady2 => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_A, cfg_a2())
      }
    }
    guest_drill.NakRenew => {
      if kind == DHCPREQUEST {
        next = guest_drill.NakHold
        hold = now + 5000000000
        reply = {kind: DHCPNAK, type_name: guest_drill.Nak, address: "0.0.0.0", config: cfg_a()}
      }
    }
    guest_drill.NakHold => {
      if kind == DHCPDISCOVER {
        if now >= hold_until {
          next = guest_drill.SelectingB
          reply = answer(kind, guest_drill.LEASE_B, cfg_b())
        }
      } else if wants_b {
        next = guest_drill.SteadyB
        reply = answer(kind, guest_drill.LEASE_B, cfg_b())
      }
    }
    guest_drill.SelectingB => {
      if wants_b {
        next = guest_drill.SteadyB
        reply = answer(kind, guest_drill.LEASE_B, cfg_b())
      } else if kind == DHCPDISCOVER {
        reply = answer(kind, guest_drill.LEASE_B, cfg_b())
      }
    }
    guest_drill.SteadyB => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_B, cfg_b())
      }
    }
    guest_drill.Expire => {}
    guest_drill.NormalLong => {
      if acquiring {
        next = guest_drill.SteadyLong
        reply = answer(kind, guest_drill.LEASE_B, cfg_long())
      }
    }
    guest_drill.SteadyLong => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_B, cfg_long())
      }
    }
    guest_drill.HostRoute => {
      if acquiring {
        reply = answer(kind, guest_drill.LEASE_A, cfg_host_route())
      }
    }
  }

  {mode: next, hold_until: hold, reply}
}

pure ip_bytes(address: Str) -> Result[Bytes] {
  bytes.from_ints([part as Int for part in address.split(".")])
}

pure ip_text(data: Bytes, offset: Int) -> Str {
  [f"{data.byte_at(offset + index) ?? 0}" for index in range(4)].join(".")
}

pure option(kind: Int, payload: Bytes) -> Result[Bytes] {
  if payload.len() > 255 {
    fail "DHCP option too long"
  }

  Ok(bytes.concat([bytes.from_ints([kind, payload.len()])?, payload]))
}

pure encode_classless(routes: List[Via]) -> Result[Bytes] {
  let parts: List[Bytes] = collect {
    for route in routes {
      let significant = (route.prefix + 7) / 8
      yield @[
        bytes.from_ints([route.prefix])?,
        ip_bytes(route.destination)?.slice(0, significant),
        ip_bytes(route.gateway)?,
      ]
    }
  }
  Ok(bytes.concat(parts))
}

pure build_reply(reply: Reply, request: Request, server: Str) -> Result[Bytes] {
  let zero = ip_bytes("0.0.0.0")?
  var parts = [
    bytes.from_ints([2, 1, 6, 0])?,
    bytes.pack_be(request.xid, 4)?,
    bytes.pack_be(0, 2)?,
    bytes.pack_be(request.flags, 2)?,
    zero,
    ip_bytes(reply.address)?,
    ip_bytes(server)?,
    zero,
    request.chaddr,
    bytes.zero(192)?,
    b"c\x82Sc",
    option(53, bytes.from_ints([reply.kind])?)?,
    option(54, ip_bytes(server)?)?,
  ]
  if reply.kind != DHCPNAK {
    let settings = reply.config
    parts += [
      option(51, bytes.pack_be(settings.lease, 4)?)?,
      option(58, bytes.pack_be(settings.t1, 4)?)?,
      option(59, bytes.pack_be(settings.t2, 4)?)?,
      option(1, ip_bytes(if settings.prefix == 32 { "255.255.255.255" } else { "255.255.255.0" })?)?,
    ]
    if settings.prefix != 32 {
      parts += [option(28, ip_bytes("192.0.2.255")?)?]
    }

    if let mtu = settings.mtu {
      parts += [option(26, bytes.pack_be(mtu, 2)?)?]
    }

    if ! settings.dns.is_empty() {
      parts += [option(6, bytes.concat([ip_bytes(item)? for item in settings.dns]))?]
    }

    if ! settings.routes.is_empty() {
      parts += [option(121, encode_classless(settings.routes)?)?]
    }
  }

  parts += [b"\xff"]
  Ok(bytes.concat(parts))
}

pure parse_options(data: Bytes) -> Map[Bytes] {
  var options: Map[Bytes] = {}
  var index = 0
  while index < data.len() {
    let kind = data.byte_at(index) ?? 0
    index += 1
    continue when kind == 0
    break when kind == 255 or index >= data.len()
    let length = data.byte_at(index) ?? 0
    index += 1
    options[f"{kind}"] = data.slice(index, length)
    index += length
  }

  options
}

pure option_address(options: Map[Bytes], kind: Str) -> Str? {
  let payload = options.get(kind) ?? b""
  return null when payload.len() != 4
  ip_text(payload, 0)
}

pure type_label(kind: Int) -> Str {
  match kind {
    1 => "discover"
    3 => "request"
    4 => "decline"
    7 => "release"
    8 => "inform"
    else => f"{kind}"
  }
}

pure parse_dhcp(data: Bytes, destination: Str) -> Result[Request?] {
  return Ok(null) when data.len() < 240 or data.slice(236, 4) != b"c\x82Sc"
  let options = parse_options(data.slice(240))
  let kind = (options.get("53") ?? b"\0").byte_at(0) ?? 0
  Ok({
    kind,
    type_name: type_label(kind),
    xid: bytes.unpack_be(data, 4, offset: 4)?,
    flags: bytes.unpack_be(data, 2, offset: 10)?,
    ciaddr: ip_text(data, 12),
    chaddr: data.slice(28, 16),
    requested_ip: option_address(options, "50"),
    server_id: option_address(options, "54"),
    destination,
  })
}

pure dns_answer(data: Bytes, resolved: Str) -> Result[Bytes?] {
  guard data.len() >= 12 else {
    return Ok(null)
  }
  let question = data.slice(12)
  var end = -1
  for index in range(question.len()) {
    if question.byte_at(index) == 0 {
      end = index
      break
    }
  }

  return Ok(null) when end < 0 or question.len() < end + 5
  let qtype = bytes.unpack_be(question, 2, offset: end + 1)?
  let header = bytes.concat([data[..2], b"\x81\x80\0\x01\0\x01\0\0\0\0"])
  let query = question.slice(0, end + 5)
  if qtype != 1 {
    return Ok(bytes.concat([header, query, b"\xc0\x0c\0\x01\0\x01\0\0\0\0\0\0"]))
  }

  Ok(bytes.concat([header, query, b"\xc0\x0c\0\x01\0\x01\0\0\0\0\0\x04", ip_bytes(resolved)?]))
}

proc emit(value: Any) [net, process, error] {
  let line = bytes.from_text(json.encode(value)? + "\n")
  var sent = 0
  while sent < line.len() {
    sent += unix.write_fd(1, line.slice(sent))?
  }
}

pure entry(record: guest_drill.LogRecord, at: Int) -> guest_drill.Entry {
  {
    record,
    type_name: "",
    kind: 0,
    ciaddr: "",
    requested_ip: null,
    server_id: null,
    destination: "",
    reply: null,
    answer: "",
    error: "",
    at,
  }
}

proc udp_socket(interface: Str, address: Str, port: Int) [net, process, error] -> Result[Int] {
  let constants = linux.net_constants()
  let fd = linux.socket(constants.AF_INET, constants.SOCK_DGRAM)?
  linux.setsockopt_int(fd, constants.SOL_SOCKET, constants.SO_REUSEADDR, 1)
  linux.setsockopt_bytes(fd, constants.SOL_SOCKET, constants.SO_BINDTODEVICE, bytes.from_text(interface + "\0"))
  if port == 67 {
    linux.setsockopt_int(fd, constants.SOL_SOCKET, constants.SO_BROADCAST, 1)
    linux.setsockopt_int(fd, constants.IPPROTO_IP, constants.IP_PKTINFO, 1)
  }

  linux.bind(fd, {family: "inet", address, port, scope_id: 0})
  Ok(fd)
}

proc main(interface: Str, control: Path, ...resolvers: List[Str]) [fs, net, process, time, error] {
  let constants = linux.net_constants()
  let parent = process.parent_pid()?
  let server = guest_drill.SERVER_IP
  let guest = bytes.from_ints([2, 0, 0, 0, 0, 1])?
  let dhcp = udp_socket(interface, "0.0.0.0", 67)?
  var waits = [{fd: dhcp, events: ["readable"]}]
  var answers: Map[Str] = {}
  for item in resolvers {
    let pair = item.split("=")
    let fd = udp_socket(interface, pair[0], 53)?
    waits += [{fd, events: ["readable"]}]
    answers[f"{fd}"] = pair[1]
  }

  var mode = json.read(control)?.require(guest_drill.ModeCommand)?.mode
  var hold_until = 0
  var command_seq = 0
  emit(entry(.Ready, time.boottime()?))
  while process.parent_pid()? == parent {
    for ready in unix.poll_fds(waits, timeout: 250ms)? {
      guard "readable" in ready.events else {
        continue
      }
      let received = linux.recvfrom(ready.fd, 4096)?
      if ready.fd != dhcp {
        let resolved = answers.get(f"{ready.fd}")?
        let response = dns_answer(received.data, resolved)?
        if response != null {
          emit(
            {...entry(.Dns, time.boottime()?), type_name: "query", answer: resolved, destination: received.address.address},
          )
          let _ = linux.sendto(ready.fd, response, received.address)?
        }

        continue
      }

      var destination = ""
      for message in received.control {
        if message.level == constants.IPPROTO_IP and message.type == constants.IP_PKTINFO and message.data.len() >= 12 {
          destination = ip_text(message.data, 8)
        }
      }

      let parsed = parse_dhcp(received.data, destination)?
      continue when parsed == null
      continue when parsed.chaddr[..6] != guest
      let command_now = json.read(control)?.require(guest_drill.ModeCommand)?
      if command_now.seq != command_seq {
        command_seq = command_now.seq
        mode = command_now.mode
        hold_until = 0
      }

      let at = time.boottime()?
      let decision = decide(mode, hold_until, at, parsed)
      mode = decision.mode
      hold_until = decision.hold_until
      let reply = decision.reply
      var sent: guest_drill.ReplyType? = null
      if reply != null {
        let packet = build_reply(reply, parsed, server)?
        let broadcast = reply.kind == DHCPNAK or guest_drill.is_broadcast_destination(parsed.destination) or parsed.flags >= 32768 or parsed.ciaddr == "0.0.0.0"
        let target = if broadcast { "255.255.255.255" } else { parsed.ciaddr }
        let outcome = linux.sendto(dhcp, packet, {family: "inet", address: target, port: 68, scope_id: 0})
        if let Err(problem) = outcome {
          emit({...entry(.SendError, time.boottime()?), type_name: "send-error", error: problem.message})
        }

        sent = reply.type_name
      }

      emit({
        record: guest_drill.Dhcp,
        type_name: parsed.type_name,
        kind: parsed.kind,
        ciaddr: parsed.ciaddr,
        requested_ip: parsed.requested_ip,
        server_id: parsed.server_id,
        destination: parsed.destination,
        reply: sent,
        answer: "",
        error: "",
        at,
      })
    }
  }
}
