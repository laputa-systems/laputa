##! Scripted IPv6 router and resolver for the SLAAC drill. On one interface it
##! multicasts a router advertisement every second (prefix, MTU, RDNSS and
##! DNSSL as the control file says) and answers AAAA queries on the resolver
##! addresses it is given: an `address` alone knows DNS_NAME, and
##! `address=answer` gives every name that answer. It logs one JSON line per
##! event and exits when its parent does.
use lib.nettools

## What the router currently advertises. `withdrawn` servers are advertised
## with lifetime zero; an empty list leaves that option out. `managed` sets the
## M and O flags, and only an `autonomous` prefix lets hosts form addresses.
export type RouterMode = {
  seq: Int,
  router_lifetime: Int,
  mtu: Int,
  prefix: Str,
  managed: Bool,
  autonomous: Bool,
  servers: List[Str],
  server_lifetime: Int,
  withdrawn: List[Str],
  search: List[Str],
  search_lifetime: Int,
}

## The name the resolver answers.
export const DNS_NAME = "slaac-test.laputa"

## The AAAA answer for that name.
export const DNS_ANSWER = "2001:db8:6::71"

type Wait = {fd: Int, events: List[Str]}

# Unbuffered, so the drill sees each line as it happens.
proc emit(value: Any) {
  let line = bytes.from_text(json.encode(value)? + "\n")
  var sent = 0
  while sent < line.len() {
    sent += unix.write_fd(1, line[sent..line.len()])?
  }
}

proc address_bytes(text: Str) [error] -> Result[Bytes, Error] {
  let raw = nettools.ipv6_parse(text)
  guard let value = raw else {
    fail f"not an IPv6 address: {text}"
  }
  Ok(value)
}

proc names_option(names: List[Str], lifetime: Int) -> Result[Bytes, Error] {
  let encoded: List[Bytes] = collect {
    for name in names {
      for label in name.split(".") {
        yield @[bytes.from_ints([label.byte_len()])?, bytes.from_text(label)]
      }

      yield bytes.from_ints([0])?
    }
  }
  let body = bytes.concat(encoded)
  let padding = (8 - (8 + body.len()) % 8) % 8
  Ok(
    bytes.concat(
      [bytes.from_ints([31, (8 + body.len() + padding) / 8, 0, 0])?, bytes.pack_be(lifetime, 4)?, body, bytes.zero(padding)?],
    ),
  )
}

proc servers_option(servers: List[Str], lifetime: Int) -> Result[Bytes, Error] {
  let addresses = [address_bytes(server)? for server in servers]
  Ok(
    bytes.concat(
      [bytes.from_ints([25, 1 + 2 * servers.len(), 0, 0])?, bytes.pack_be(lifetime, 4)?, bytes.concat(addresses)],
    ),
  )
}

proc advertisement(mode: RouterMode, mac: Bytes) -> Result[Bytes, Error] {
  var parts = [
    bytes.from_ints([134, 0, 0, 0, 64, if mode.managed { 192 } else { 0 }])?,
    bytes.pack_be(mode.router_lifetime, 2)?,
    bytes.zero(8)?,
    bytes.concat([bytes.from_ints([1, 1])?, mac]),
    bytes.concat([bytes.from_ints([5, 1, 0, 0])?, bytes.pack_be(mode.mtu, 4)?]),
    bytes.concat(
      [
        bytes.from_ints([3, 4, 64, if mode.autonomous { 192 } else { 128 }])?,
        bytes.pack_be(86400, 4)?,
        bytes.pack_be(14400, 4)?,
        bytes.zero(4)?,
        address_bytes(mode.prefix)?,
      ],
    ),
  ]
  if ! mode.servers.is_empty() {
    parts += [servers_option(mode.servers, mode.server_lifetime)?]
  }

  if ! mode.withdrawn.is_empty() {
    parts += [servers_option(mode.withdrawn, 0)?]
  }

  if ! mode.search.is_empty() {
    parts += [names_option(mode.search, mode.search_lifetime)?]
  }

  Ok(bytes.concat(parts))
}

type LinkIdentity = {ifindex: Int, mac: Bytes}

# The namespace's own view of the link: /sys still shows the host's links
# inside an unshared network namespace.
proc identity_of(interface: Str) -> Result[LinkIdentity, Error] {
  for link in linux.network_dump()?.links {
    if link.name == interface {
      if let mac = link.address {
        return Ok({ifindex: link.ifindex, mac})
      }
    }
  }

  fail f"no Ethernet link named {interface}"
}

proc question(packet: Bytes) -> Result[Record, Error] {
  fail "short DNS query" when packet.len() < 17
  var offset = 12
  let labels: List[Str] = collect {
    while true {
      fail "DNS name overruns the query" when offset >= packet.len()
      let length = packet.byte_at(offset) ?? 0
      offset += 1
      break when length == 0

      fail "compressed or long DNS label" when length > 63 or offset + length > packet.len()
      yield packet[offset..offset + length] as Str
      offset += length
    }
  }
  fail "DNS question is truncated" when offset + 4 > packet.len()
  Ok({name: labels.join(".").lower(), qtype: bytes.unpack_be(packet, 2, offset)?, end: offset + 4})
}

proc answer(packet: Bytes, fixed: Str) -> Result[Bytes, Error] {
  let asked = question(packet)?
  let name = asked.name.require(Str)?
  let qtype = asked.qtype.require(Int)?
  let end = asked.end.require(Int)?
  let known = name == DNS_NAME or fixed != ""
  let matched = known and qtype == 28
  let rcode = if known { 0 } else { 3 }
  let header = bytes.concat(
    [packet[0..2], bytes.from_ints([129, 128 + rcode, 0, 1, 0, if matched { 1 } else { 0 }, 0, 0, 0, 0])?],
  )
  let record = if matched {
    bytes.concat([bytes.from_ints([192, 12, 0, 28, 0, 1, 0, 0, 0, 60, 0, 16])?, address_bytes(if fixed == "" { DNS_ANSWER } else { fixed })?])
  } else {
    b""
  }
  Ok(bytes.concat([header, packet[12..end], record]))
}

proc main(interface: Str, control: Path, ...resolvers: List[Str]) [fs, net, process, time, error] {
  let c = linux.net_constants()
  let parent = process.parent_pid()?
  let identity = identity_of(interface)?
  let {ifindex, mac, ..} = identity
  let router = linux.socket(c.AF_INET6, c.SOCK_RAW, c.IPPROTO_ICMPV6)?
  linux.setsockopt_int(router, c.IPPROTO_IPV6, c.IPV6_MULTICAST_HOPS, 255)
  linux.setsockopt_int(router, c.IPPROTO_IPV6, c.IPV6_MULTICAST_IF, ifindex)
  var servers: Map[Str] = {}
  var answers: Map[Str] = {}
  let waits: List[Wait] = collect {
    for item in resolvers {
      let pair = item.split("=")
      let fd = linux.socket(c.AF_INET6, c.SOCK_DGRAM)?
      linux.bind(fd, {family: "inet6", address: pair[0], port: 53, scope_id: 0})
      yield {fd, events: ["readable"]}
      servers[f"{fd}"] = pair[0]
      answers[f"{fd}"] = pair[1] when pair.len() > 1
    }
  }
  var mode = json.read(control)?.require(RouterMode)?
  var sent_seq = -1
  var next_send = 0
  emit({record: "ready", ifindex})
  while process.parent_pid()? == parent {
    let now = time.monotonic()?
    if now >= next_send {
      mode = json.read(control)?.require(RouterMode)?
      next_send = now + 1000000000
      match linux.sendto(
        router,
        advertisement(mode, mac)?,
        {family: "inet6", address: "ff02::1", port: 0, scope_id: ifindex},
      ) {
        Ok(_) => {
          if mode.seq != sent_seq {
            sent_seq = mode.seq
            emit({record: "ra", seq: mode.seq})
          }
        }
        Err(problem) => emit({record: "send-error", error: problem.message})
      }
    }

    if waits.is_empty() {
      time.sleep(100ms)
      continue
    }

    for ready in unix.poll_fds(waits, timeout: 100ms)? {
      continue unless "readable" in ready.events
      let received = linux.recvfrom(ready.fd, 4096)?
      let server = servers.get(f"{ready.fd}") ?? ""
      match answer(received.data, answers.get(f"{ready.fd}") ?? "") {
        Ok(response) => {
          let _ = linux.sendto(ready.fd, response, received.address)?
          emit({record: "dns", server, client: received.address.address, name: question(received.data)?.name})
        }
        Err(problem) => emit({record: "dns-error", server, error: problem.message})
      }
    }
  }
}
