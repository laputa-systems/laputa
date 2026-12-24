##! Check a guest's network on Google Cloud, one address family at a time. The
##! operator of an image from tests/integration/cloud_image.xsh runs it over SSH:
##!   ssh GUEST xsh /dev/stdin <guest/cloud-network-check.xsh
##!
##! It prints one line per observed fact and a DIFFERENCE line for each fact
##! that is not what the scripted networks of tests/integration/dhcp_host_route.xsh
##! and tests/integration/dhcp6_lease.xsh give. A difference is information; only
##! a FAIL line, for a function that does not work, makes the exit status 1. It
##! restarts the guest's network clients, one after the other.

const LINK = "eth0"
const TARGET = "www.googleapis.com"
const RENEWAL_LIMIT_MS = 240000
const RECOVERY_LIMIT_MS = 90000
const ADVERTISEMENT_WAIT_MS = 14000

const ND_USEROPT_GROUP = 524288
const OPTION_PREFIX = 3
const RTM_NEWNDUSEROPT = 68
const IFLA_AF_SPEC = 26
const AF_INET6 = 10
const IF_RA_OTHERCONF = 128
const IF_RA_MANAGED = 64
const IF_RA_RCVD = 32
const RTPROT_RA = 9
const TABLE_MAIN = 254
const RTN_UNICAST = 1

const IMITATED: Map[Str] = {
  "ipv4 address": "192.0.2.100/32",
  "ipv4 server": "192.0.2.1",
  "ipv4 routes": "0.0.0.0/0 via 198.51.100.1, 198.51.100.1/32 on-link",
  "ipv4 mtu": "1460",
  "ipv4 lease": "20 s",
  "ipv4 t1": "6 s",
  "ipv4 t2": "15 s",
  "ipv4 resolvers": "198.51.100.1",
  "ipv6 address": "2001:db8:6::1000/128",
  "ipv6 preferred": "30 s",
  "ipv6 valid": "40 s",
  "ipv6 t1": "12 s",
  "ipv6 t2": "24 s",
  "ipv6 resolvers": "2001:db8:6::53",
  "ipv6 search": "lease-test.laputa",
  "ipv6 default route": "link-local gateway, protocol ra, preference medium",
  "ipv6 router lifetime": "1800 s",
  "ipv6 advertised flags": "managed other",
  "ipv6 advertised mtu": "1460",
  "ipv6 hop limit": "64",
  "ipv6 advertised prefixes": "2001:db8:6::/64 on-link valid 86400 s preferred 14400 s",
  "ipv6 other advertised options": "none",
}

type Fact = {name: Str, value: Str}
type Report = {facts: List[Fact], failures: List[Str]}
type State = {state: Str}
type Bound = {
  state: Str,
  address: Str?,
  prefix: Int?,
  server: Str?,
  renew_at: Int?,
  rebind_at: Int?,
  expire_at: Int?,
  trouble: Str?,
  wall_ms: Int,
}
type Lease6 = {
  address: Str,
  preferred_until: Int?,
  valid_until: Int?,
  renew_at: Int?,
  rebind_at: Int?,
  servers: List[Str],
  search: List[Str],
}
type Record6 = {phase: Str, lease: Lease6?}
type Service = {state: Str, pid: Int?, ready: Bool?, restarts: Int?}
type Nested = {kind: Int, data: Bytes}
type Heard = {prefixes: List[Str], options: List[Str]}
type Grant = {renew_at: Int?, ends: Int?}
enum Ip: Str { V4 = "ipv4", V6 = "ipv6" }
type Family = {ip: Ip, record: Str, services: List[Str]}

const NOTHING_HEARD: Heard = Heard(prefixes: [], options: [])
const IPV4 = {ip: V4, record: "A", services: ["dhcp-eth0"]}
const IPV6 = {ip: V6, record: "AAAA", services: ["ra-eth0", "dhcp6-eth0"]}

proc now_ms() -> Result[Int, Error] {
  Ok(time.boottime()? / 1000000)
}

pure seconds(milliseconds: Int?) -> Str {
  if let value = milliseconds { f"{(value + 500) / 1000} s" } else { "forever" }
}

pure since(instant: Int?, start: Int) -> Int? {
  if let value = instant { value - start } else { null }
}

pure listed(items: List[Str]) -> Str {
  if items.is_empty() { "none" } else { (items |> sort).join(", ") }
}

pure nested(data: Bytes) -> List[Nested] {
  var offset = 0
  let found: List[Nested] = collect {
    while offset + 4 <= data.len() {
      let length = bytes.unpack_le(data, 2, offset) ?? 0
      break when length < 4 or offset + length > data.len()
      let kind = (bytes.unpack_le(data, 2, offset + 2) ?? 0).bit_and(16383)
      yield {kind, data: data[offset + 4..offset + length]}
      offset += (length + 3) / 4 * 4
    }
  }

  found
}

pure attribute(items: List[Nested], kind: Int) -> Bytes {
  for item in items {
    return item.data when item.kind == kind
  }

  b""
}

pure group_text(raw: Bytes) -> Str {
  let digits = raw.hex()
  var start = 0
  while start < 3 and digits.byte_slice(start, length: 1) == "0" {
    start += 1
  }

  digits.byte_slice(start, length: 4 - start)
}

pure ipv6_text(raw: Bytes) -> Str {
  let groups = [bytes.unpack_be(raw, 2, index * 2) ?? 0 for index in range(8)]
  var last = 8
  while last > 0 and groups[last - 1] == 0 {
    last -= 1
  }

  let shown = [group_text(raw[index * 2..index * 2 + 2]) for index in range(last)].join(":")
  if last == 8 { shown } else { f"{shown}::" }
}

pure prefix_line(option: Bytes) -> Str {
  let flags = option.byte_at(1) ?? 0
  let on_link = if flags.bit_and(128) != 0 { " on-link" } else { "" }
  let autonomous = if flags.bit_and(64) != 0 { " autonomous" } else { "" }
  f"{ipv6_text(option[14..30])}/{option.byte_at(0) ?? 0}{on_link}{autonomous} valid {bytes.unpack_be(option, 4, 2) ?? 0} s preferred {bytes.unpack_be(option, 4, 6) ?? 0} s"
}

pure options_of(payload: Bytes) -> List[Nested] {
  var offset = 16
  let found: List[Nested] = collect {
    while offset + 2 <= payload.len() {
      let size = (payload.byte_at(offset + 1) ?? 0) * 8
      break when size == 0 or offset + size > payload.len()
      yield {kind: payload.byte_at(offset) ?? 0, data: payload[offset + 2..offset + size]}
      offset += size
    }
  }

  found
}

pure option_line(option: Nested) -> Str {
  let names: Map[Str] = {"24": "route information", "25": "RDNSS", "31": "DNSSL", "37": "captive portal", "38": "PREF64"}
  f"{names.get(f"{option.kind}") ?? "type"} {option.kind} {option.data.hex()}"
}

# The kernel hands its route-netlink listeners what an advertisement carried.
# Restarting ra-eth0 makes it solicit one, so the wait does not depend on how
# often the router speaks by itself.
proc hear_advertisement() -> Result[Heard, Error] {
  let fd = linux.netlink_open(linux.net_constants().NETLINK_ROUTE, groups: ND_USEROPT_GROUP)?
  defer unix.close_fd(fd)
  let _ = xinit(["restart", "ra-eth0"])?
  let deadline = now_ms()? + ADVERTISEMENT_WAIT_MS
  var heard = NOTHING_HEARD
  while now_ms()? < deadline {
    continue unless "readable" in unix.poll_fd(fd, ["readable"], 500)?
    let datagram = linux.recvfrom(fd, 65536)?.data
    var offset = 0
    while offset + 16 <= datagram.len() {
      let length = bytes.unpack_le(datagram, 4, offset) ?? 0
      break when length < 16 or offset + length > datagram.len()
      let kind = bytes.unpack_le(datagram, 2, offset + 4) ?? 0
      let payload = datagram[offset + 16..offset + length]
      offset += (length + 3) / 4 * 4
      continue when kind != RTM_NEWNDUSEROPT
      for option in options_of(payload) {
        if option.kind == OPTION_PREFIX and option.data.len() == 30 {
          let line = prefix_line(option.data)
          heard.prefixes += [line] unless line in heard.prefixes
        } else {
          let line = option_line(option)
          heard.options += [line] unless line in heard.options
        }
      }
    }
  }

  Ok(heard)
}

proc xinit(argv: List[Str]) [process, env, fs, error] -> Result[Str, Error] {
  let output = run.capture --text --timeout=60s /usr/bin/xinit @argv
  fail f"xinit {argv.join(" ")} failed: {output.stderr.trim()}" unless output.status.ok
  Ok(output.stdout.trim())
}

proc service(name: Str) -> Result[Service, Error] {
  json.read(fp"/run/xinit/{name}.json")?.require()
}

proc bound() -> Result[Bound, Error] {
  let document = json.read(fp"/run/dhcpc/{LINK}.status")?
  let state = document.require(State)?.state
  fail f"the DHCPv4 client is {state}" when state != "bound"
  document.require()
}

proc leased6() -> Result[Lease6, Error] {
  let record = json.read(fp"/run/dhcp6/{LINK}.json")?.require(Record6)?
  guard let lease = record.lease else { fail f"the DHCPv6 client has no lease and is {record.phase}" }
  Ok(lease)
}

pure link_of(dump: LinuxNetworkDump) -> Result[LinuxNetworkLink, Error] {
  for link in dump.links {
    return Ok(link) when link.name == LINK
  }

  fail f"there is no {LINK}"
}

pure routes_of(dump: LinuxNetworkDump, family: Str, ifindex: Int) -> List[LinuxNetworkRoute] {
  [
    route for route in dump.routes
    if route.family == family and route.output_ifindex == ifindex and route.table == TABLE_MAIN and route.route_type == RTN_UNICAST
  ]
}

pure route_text(route: LinuxNetworkRoute) -> Str {
  let any = if route.family == "inet" { "0.0.0.0" } else { "::" }
  let hop = if let gateway = route.gateway { f"via {gateway}" } else { "on-link" }
  f"{route.destination ?? any}/{route.destination_prefix_length} {hop}"
}

proc resolvers(ip: Ip) -> Result[List[Str], Error] {
  let lines = p"/etc/resolv.conf".read_lines()?
  let servers = [line.words()[1] for line in lines if line.starts_with("nameserver ") and line.words().len() > 1]
  Ok([server for server in servers if ":" in server == (ip == V6)])
}

# When the client last wrote its status, which is when the server last granted
# the lease, on the boot clock that the lease's instants use.
proc published_at(status: Bound) -> Result[Int, Error] {
  Ok(now_ms()? - (time.now() - status.wall_ms))
}

proc ipv4_facts() -> Result[List[Fact], Error] {
  let status = bound()?
  let start = published_at(status)?
  let dump = linux.network_dump()?
  let link = link_of(dump)?
  Ok([
    {name: "address", value: f"{status.address ?? "none"}/{status.prefix ?? 0}"},
    {name: "server", value: status.server ?? "none"},
    {name: "routes", value: listed([route_text(route) for route in routes_of(dump, "inet", link.ifindex)])},
    {name: "mtu", value: f"{link.mtu ?? 0}"},
    {name: "lease", value: seconds(since(status.expire_at, start))},
    {name: "t1", value: seconds(since(status.renew_at, start))},
    {name: "t2", value: seconds(since(status.rebind_at, start))},
    {name: "resolvers", value: listed(resolvers(V4)?)},
  ])
}

# The client writes its record when the record changes, which for a bound lease
# is when the server last granted it. The kernel's own stamp of the address
# does not count the time the firmware took, which the lease's instants do.
proc granted_at() -> Result[Int, Error] {
  let record = fp"/run/dhcp6/{LINK}.json"
  let phase = json.read(record)?.require(Record6)?.phase
  fail f"the DHCPv6 client is {phase}" when phase != "bound"
  Ok(now_ms()? - (time.now() - fs.stat(record)?.mtime_ns / 1000000))
}

pure preference(route: LinuxNetworkRoute) -> Str {
  for item in route.attributes {
    if item.kind.bit_and(16383) == 20 {
      return match item.data.byte_at(0) {
        1 => "high"
        3 => "low"
        else => "medium"
      }
    }
  }

  "medium"
}

pure router_lifetime(route: LinuxNetworkRoute) -> Str {
  for item in route.attributes {
    if item.kind.bit_and(16383) == 12 and item.data.len() >= 12 {
      let left = bytes.unpack_le(item.data, 4, 8) ?? 0
      return if left == 0 { "forever" } else { f"{(left + 99) / 100} s" }
    }
  }

  "unknown"
}

proc ipv6_facts(heard: Heard) -> Result[List[Fact], Error] {
  let lease = leased6()?
  let dump = linux.network_dump()?
  let link = link_of(dump)?
  let start = granted_at()?
  let defaults = [route for route in routes_of(dump, "inet6", link.ifindex) if route.destination_prefix_length == 0]
  fail f"{defaults.len()} IPv6 default routes, expected one" when defaults.len() != 1
  let route = defaults[0]
  let gateway = if (route.gateway ?? "").starts_with("fe80:") { "link-local" } else { route.gateway ?? "no" }
  let protocol = if route.protocol == RTPROT_RA { "ra" } else { f"{route.protocol}" }

  var link_items: List[Nested] = []
  for item in link.attributes {
    if item.kind.bit_and(16383) == IFLA_AF_SPEC {
      link_items = nested(attribute(nested(item.data), AF_INET6))
    }
  }

  let flags = bytes.unpack_le(attribute(link_items, 1), 4, 0) ?? 0
  fail "the kernel has received no router advertisement" when flags.bit_and(IF_RA_RCVD) == 0
  let flag_names: List[Str] = collect {
    yield "managed" when flags.bit_and(IF_RA_MANAGED) != 0
    yield "other" when flags.bit_and(IF_RA_OTHERCONF) != 0
  }
  let advertised_mtu = bytes.unpack_le(attribute(link_items, 9), 4, 0) ?? 0
  Ok([
    {name: "address", value: f"{lease.address}/{held_prefix(dump, lease.address)}"},
    {name: "preferred", value: seconds(since(lease.preferred_until, start))},
    {name: "valid", value: seconds(since(lease.valid_until, start))},
    {name: "t1", value: seconds(since(lease.renew_at, start))},
    {name: "t2", value: seconds(since(lease.rebind_at, start))},
    {name: "resolvers", value: listed(resolvers(V6)?)},
    {name: "search", value: listed(lease.search)},
    {name: "default route", value: f"{gateway} gateway, protocol {protocol}, preference {preference(route)}"},
    {name: "router lifetime", value: router_lifetime(route)},
    {name: "advertised flags", value: if flag_names.is_empty() { "none" } else { flag_names.join(" ") }},
    {name: "advertised mtu", value: if advertised_mtu == 0 { "none" } else { f"{advertised_mtu}" }},
    {name: "hop limit", value: fp"/proc/sys/net/ipv6/conf/{LINK}/hop_limit".read_text()?.trim()},
    {name: "advertised prefixes", value: listed(heard.prefixes)},
    {name: "other advertised options", value: listed(heard.options)},
  ])
}

pure held_prefix(dump: LinuxNetworkDump, address: Str) -> Int {
  for entry in dump.addresses {
    return entry.prefix_length when entry.address == address
  }

  0
}

proc https(address: Str) -> Result[Str, Error] {
  with connection = net.connect(address, 443, timeout: 10s)? {
    connection.tls_connect(TARGET, timeout: 15s)
    connection.send(bytes.from_text(f"GET /generate_204 HTTP/1.1\r\nHost: {TARGET}\r\nConnection: close\r\n\r\n"), timeout: 10s)
    let reply = connection.recv(4096, timeout: 15s)?
    let status = reply.lines()[0].utf8()?.trim()
    fail f"the reply starts with {status}" unless status.starts_with("HTTP/1.1 ")
    status
  }
}

proc family_works(family: Family) [fs, net, process, time, error] -> Result[Str, Error] {
  let own = resolvers(family.ip)?
  let asked = if own.is_empty() { dns.nameservers()? } else { own }
  fail "resolv.conf names no server" when asked.is_empty()
  var addresses = []
  for server in asked {
    let answers = dns.lookup(TARGET, family.record, server, timeout: 10s)?
    let found = [answer.value for answer in answers if answer.record == family.record]
    fail f"{server} gave no {family.record} record for {TARGET}" when found.is_empty()
    addresses = found
  }

  let status = https(addresses[0])?
  Ok(f"{TARGET} is {addresses[0]} by {asked.join(" and ")}; HTTPS with a verified certificate answered {status}")
}

proc renewal(ip: Ip) -> Result[Str, Error] {
  let first = grant(ip)?
  guard let due = first.renew_at else { return Ok("NOT OBSERVED: the lease never ends") }
  let left = due - now_ms()?
  return Ok(f"NOT OBSERVED: due in {seconds(left)}, and this check waits at most {seconds(RENEWAL_LIMIT_MS)}") when left > RENEWAL_LIMIT_MS
  let deadline = due + 30000
  while now_ms()? < deadline {
    let next = grant(ip)?
    if (next.ends ?? 0) > (first.ends ?? 0) + 1000 {
      return Ok(f"the server extended the lease by {seconds((next.ends ?? 0) - (first.ends ?? 0))}")
    }

    time.sleep(200ms)
  }

  fail f"the lease was not extended within 30 s of its renewal time"
}

proc grant(ip: Ip) -> Result[Grant, Error] {
  if ip == V4 {
    let status = bound()?
    return Ok({renew_at: status.renew_at, ends: status.expire_at})
  }

  let lease = leased6()?
  Ok({renew_at: lease.renew_at, ends: lease.valid_until})
}

proc address_now(ip: Ip) -> Result[Str, Error] {
  let address = if ip == V4 { bound()?.address ?? "" } else { leased6()?.address }
  let dump = linux.network_dump()?
  let kind = if ip == V4 { "inet" } else { "inet6" }
  let link = link_of(dump)?
  let held = [entry for entry in dump.addresses if entry.ifindex == link.ifindex and (entry.local ?? entry.address ?? "") == address]
  fail f"{LINK} does not hold {address}" when held.is_empty()
  let defaults = [route for route in routes_of(dump, kind, link.ifindex) if route.destination_prefix_length == 0]
  fail f"{defaults.len()} default routes" when defaults.len() != 1
  Ok(address)
}

proc recovered(family: Family, name: Str, old: Int) -> Result[Str, Error] {
  let current = service(name)?
  fail f"{name} is {current.state}" when current.state != "running" or (current.pid ?? 0) == old or current.ready != true
  let address = address_now(family.ip)?
  let _ = family_works(family)?
  Ok(address)
}

proc restart(family: Family) -> Result[Str, Error] {
  let before = address_now(family.ip)?
  let name = family.services[-1]
  let old = service(name)?.pid ?? 0
  let start = now_ms()?
  let _ = xinit(["restart", name])?
  var last = "nothing was observed"
  while now_ms()? < start + RECOVERY_LIMIT_MS {
    match recovered(family, name, old) {
      Ok(address) => {
        let kept = if address == before { "the same address" } else { f"{address} instead of {before}" }
        return Ok(f"{name} has a new process, {kept}, one default route and HTTPS after {now_ms()? - start} ms")
      }
      Err(problem) => { last = problem.message }
    }
    time.sleep(500ms)
  }

  fail f"{name} did not recover in {seconds(RECOVERY_LIMIT_MS)}: {last}"
}

proc services(family: Family) -> Result[Str, Error] {
  let lines: List[Str] = collect {
    for name in [@family.services, "oxish"] {
      let current = service(name)?
      fail f"{name} is {current.state}" when current.state != "running" or current.ready == false
      yield xinit(["status", name])?
    }
  }
  Ok(lines.join("\n    "))
}

proc check(family: Family, heard: Heard) [fs, net, process, env, time, error] -> Report {
  var report: Report = Report(facts: [], failures: [])
  let ip = family.ip
  let renewed = try { renewal(ip)? }
  match renewed {
    Ok(text) => print f"{ip} renewal: {text}"
    Err(problem) => { report.failures += [f"renewal: {problem.message}"] }
  }

  let facts = try {
    if ip == V4 { ipv4_facts()? } else { ipv6_facts(heard)? }
  }
  match facts {
    Ok(found) => { report.facts = found }
    Err(problem) => { report.failures += [f"lease: {problem.message}"] }
  }

  for {key, value} in [
    {key: "services", value: try { services(family)? }},
    {key: "outbound", value: try { family_works(family)? }},
    {key: "restart", value: try { restart(family)? }},
  ] {
    match value {
      Ok(text) => print f"{ip} {key}: {text}"
      Err(problem) => { report.failures += [f"{key}: {problem.message}"] }
    }
  }

  report
}

proc show(ip: Ip, report: Report) -> Int {
  var differences = 0
  for fact in report.facts {
    print f"{ip} {fact.name}: {fact.value}"
  }

  for fact in report.facts {
    let imitated = IMITATED.get(f"{ip} {fact.name}") ?? "nothing"
    if fact.value != imitated {
      differences += 1
      print f"DIFFERENCE {ip} {fact.name}: this network gives {fact.value}; the scripted one gives {imitated}"
    }
  }

  for failure in report.failures {
    print f"FAIL {ip} {failure}"
  }

  differences
}

proc main() [fs, net, process, env, time, error] {
  let listened = try { hear_advertisement()? }
  let ipv4 = check(IPV4, NOTHING_HEARD)
  var ipv6 = check(IPV6, listened ?? NOTHING_HEARD)
  if let Err(problem) = listened {
    ipv6.failures += [f"router advertisement: {problem.message}"]
  }

  let differences4 = show(V4, ipv4)
  let differences6 = show(V6, ipv6)
  let verdict4 = if ipv4.failures.is_empty() { "PASS" } else { "FAIL" }
  let verdict6 = if ipv6.failures.is_empty() { "PASS" } else { "FAIL" }
  print f"IPV4 {verdict4}: {ipv4.failures.len()} failures, {differences4} differences"
  print f"IPV6 {verdict6}: {ipv6.failures.len()} failures, {differences6} differences"
  exit 1 unless ipv4.failures.is_empty() and ipv6.failures.is_empty()
}

main()
