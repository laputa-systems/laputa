##! Scripted stateful DHCPv6 server for the lease drill (RFC 8415). It shares no
##! code with the client under test. It joins the servers' group on one
##! interface, grants the one address its control file names, logs one JSON line
##! per client message, and exits when its parent does.
use lib.icmp
use lib.nettools

## What the server currently grants. With `answer` false it only listens.
export type LeaseMode = {
  seq: Int,
  answer: Bool,
  address: Str,
  preferred: Int,
  valid: Int,
  t1: Int,
  t2: Int,
  servers: List[Str],
  search: List[Str],
}

const SERVER_PORT = 547
const GROUP = "ff02::1:2"
const CLIENT = 1
const SERVER = 2
const IA_NA = 3
const IA_ADDRESS = 5
const STATUS = 13
const DNS_SERVERS = 23
const DOMAIN_SEARCH = 24
const ADVERTISE = 2
const REPLY = 7
const KINDS: Map[Str] = {"1": "solicit", "3": "request", "4": "confirm", "5": "renew", "6": "rebind", "8": "release", "9": "decline"}
const NAMES_SERVER = ["request", "renew", "release", "decline"]

type Asked = {kind: Str, xid: Bytes, client: Bytes, server: Bytes?, iaid: Bytes?, address: Str}

pure server_duid() -> Result[Bytes, Error] {
  bytes.from_ints([0, 3, 0, 1, 2, 0, 0, 0, 0, 254])
}

proc emit(value: Any) {
  let line = bytes.from_text(json.encode(value)? + "\n")
  var sent = 0
  while sent < line.len() {
    sent += unix.write_fd(1, line[sent..line.len()])?
  }
}

pure address_bytes(text: Str) -> Result[Bytes, Error] {
  guard let value = nettools.ipv6_parse(text) else {
    fail f"not an IPv6 address: {text}"
  }

  Ok(value)
}

pure option(code: Int, body: Bytes) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_be(code, 2)?, bytes.pack_be(body.len(), 2)?, body]))
}

pure options_of(data: Bytes) -> Result[Map[Bytes], Error] {
  var found: Map[Bytes] = {}
  var offset = 0
  while offset < data.len() {
    fail "truncated option header" when offset + 4 > data.len()
    let code = bytes.unpack_be(data, 2, offset)?
    let size = bytes.unpack_be(data, 2, offset + 2)?
    fail "option overruns the message" when offset + 4 + size > data.len()
    found[f"{code}"] = data[offset + 4..offset + 4 + size]
    offset += 4 + size
  }

  Ok(found)
}

pure asked_of(data: Bytes) -> Result[Asked, Error] {
  fail "short message" when data.len() < 4
  let options = options_of(data[4..data.len()])?
  let association = options.get(f"{IA_NA}") ?? b""
  var address = ""
  if association.len() > 12 {
    let inner = options_of(association[12..association.len()])?
    if let Ok(entry) = inner.get(f"{IA_ADDRESS}") {
      fail "short address option" when entry.len() < 24
      address = icmp.ipv6_text(entry[0..16])
    }
  }

  let server: Bytes? = if let Ok(value) = options.get(f"{SERVER}") { value } else { null }
  let iaid: Bytes? = if association.len() >= 12 { association[0..4] } else { null }
  Ok(
    {
      kind: KINDS.get(f"{data.byte_at(0) ?? 0}") ?? "unknown",
      xid: data[1..4],
      client: options.get(f"{CLIENT}")?,
      server,
      iaid,
      address,
    },
  )
}

pure problem_of(asked: Asked) -> Result[Str, Error] {
  return Ok("a kind no client of this drill sends") when asked.kind == "unknown" or asked.kind == "release"
  if asked.kind in NAMES_SERVER {
    return Ok(if asked.server == server_duid()? { "" } else { "does not name this server" })
  }

  Ok(if asked.server == null { "" } else { "names a server where none belongs" })
}

pure names_bytes(names: List[Str]) -> Result[Bytes, Error] {
  let parts: List[Bytes] = collect {
    for name in names {
      for label in name.split(".") {
        yield @[bytes.from_ints([label.byte_len()])?, bytes.from_text(label)]
      }

      yield bytes.from_ints([0])?
    }
  }
  Ok(bytes.concat(parts))
}

pure answer_to(asked: Asked, mode: LeaseMode) -> Result[Bytes, Error] {
  var parts = [
    bytes.from_ints([if asked.kind == "solicit" { ADVERTISE } else { REPLY }])?,
    asked.xid,
    option(CLIENT, asked.client)?,
    option(SERVER, server_duid()?)?,
  ]
  if asked.kind == "confirm" or asked.kind == "decline" {
    parts += [option(STATUS, bytes.pack_be(0, 2)?)?]
    return Ok(bytes.concat(parts))
  }

  guard let iaid = asked.iaid else {
    fail f"{asked.kind} without an IA_NA"
  }

  let granted = option(
    IA_ADDRESS,
    bytes.concat([address_bytes(mode.address)?, bytes.pack_be(mode.preferred, 4)?, bytes.pack_be(mode.valid, 4)?]),
  )?
  parts += [
    option(IA_NA, bytes.concat([iaid, bytes.pack_be(mode.t1, 4)?, bytes.pack_be(mode.t2, 4)?, granted]))?,
    option(DNS_SERVERS, bytes.concat([address_bytes(server)? for server in mode.servers]))?,
    option(DOMAIN_SEARCH, names_bytes(mode.search)?)?,
  ]
  Ok(bytes.concat(parts))
}

proc ifindex_of(interface: Str) -> Result[Int, Error] {
  for link in linux.network_dump()?.links {
    return Ok(link.ifindex) when link.name == interface
  }

  fail f"no link named {interface}"
}

proc main(interface: Str, control: Path) [fs, net, process, time, error] {
  let c = linux.net_constants()
  let parent = process.parent_pid()?
  let ifindex = ifindex_of(interface)?
  let socket = linux.socket(c.AF_INET6, c.SOCK_DGRAM)?
  linux.setsockopt_int(socket, c.IPPROTO_IPV6, c.IPV6_V6ONLY, 1)
  linux.setsockopt_int(socket, c.SOL_SOCKET, c.SO_REUSEADDR, 1)
  linux.bind(socket, {family: "inet6", address: "::", port: SERVER_PORT, scope_id: 0})
  linux.setsockopt_bytes(
    socket,
    c.IPPROTO_IPV6,
    c.IPV6_JOIN_GROUP,
    bytes.concat([address_bytes(GROUP)?, bytes.pack_le(ifindex, 4)?]),
  )
  emit({record: "ready", ifindex})
  while process.parent_pid()? == parent {
    for ready in unix.poll_fds([{fd: socket, events: ["readable"]}], timeout: 200ms)? {
      continue unless "readable" in ready.events
      let received = linux.recvfrom(socket, 4096)?
      let mode = json.read(control)?.require(LeaseMode)?
      let at = time.boottime()? / 1000000
      let outcome = try {
        let asked = asked_of(received.data)?
        let problem = problem_of(asked)?
        let answered = mode.answer and problem == ""
        if answered {
          let _ = linux.sendto(socket, answer_to(asked, mode)?, received.address)?
        }

        emit({
          record: if problem == "" { "message" } else { "reject" },
          kind: asked.kind,
          xid: asked.xid.hex(),
          client: asked.client.hex(),
          names_server: asked.server != null,
          address: asked.address,
          source: received.address.address,
          port: received.address.port,
          answered,
          seq: mode.seq,
          at,
          problem,
        })
      }
      if let Err(problem) = outcome {
        emit({
          record: "reject",
          kind: "malformed",
          xid: "",
          client: "",
          names_server: false,
          address: "",
          source: received.address.address,
          port: received.address.port,
          answered: false,
          seq: mode.seq,
          at,
          problem: problem.message,
        })
      }
    }
  }
}
