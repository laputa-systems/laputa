##! Prove the maintained guest's stateful DHCPv6 lease on an IPv6-only network.
##!
##! The host side is a tap in a private user and network namespace, a scripted
##! router (fixtures/ipv6-router.xsh) that advertises M=1, a prefix without the
##! autonomous flag and no resolver, and a scripted DHCPv6 server
##! (fixtures/dhcp6-server.xsh). No DHCPv4 server runs. The guest can therefore
##! get its global address and resolvers only from DHCPv6, and its default route
##! only from the router.
##!
##! The drill proves that a silent server does not hold back boot, that an
##! address in use is declined, the lease and resolvers, SSH to the leased
##! address, renewal in place, the loss and return of the server, a lost link,
##! a service stop and start under a live SSH session, and the firewall. The
##! state of IPv4 is reported on its own line.
use guest_drill
use ipv6_drill
use ssh_drill

## The address the scripted DHCPv6 server leases.
export const LEASE = "2001:db8:6::1000"
const TAKEN = "2001:db8:6::dad"
const GUEST_LINK_LOCAL = "fe80::ff:fe00:1"
const HOST_LINK_LOCAL = "fe80::1"
const SEARCH = "lease-test.laputa"
const IFA_F_DEPRECATED = 32
const IFA_F_TENTATIVE = 64
const IFA_F_PERMANENT = 128
const IFA_F_NOPREFIXROUTE = 512
const EAGAIN = 11
const ECONNREFUSED = 111
const T1 = 12
const T2 = 24
const PREFERRED = 30
const VALID = 40

## What the scripted DHCPv6 server grants; fixtures/dhcp6-server.xsh reads it.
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

## The scripted DHCPv6 server process.
export type LeaseServer = {child: ProcessHandle, log: Path, control: Path}

type Heard = {
  record: Str,
  kind: Str,
  xid: Str,
  client: Str,
  names_server: Bool,
  address: Str,
  source: Str,
  port: Int,
  answered: Bool,
  seq: Int,
  at: Int,
  problem: Str,
}

type Client = {status: Str, service: Any, record: Any, log: Str}

type View = {net: ipv6_drill.Ipv6State, client: Client}

enum Want { Armed, Leased(Str), Lost, Stopped }

proc require_prerequisites(drill: guest_drill.Drill, keygen: Path) [fs, process, env, error] {
  var missing = guest_drill.missing_requirements(
    [
      {name: "xsh", path: drill.xsh},
      {name: "core", path: drill.core},
      {name: "bundle", path: drill.bundle},
      {name: "kernel", path: fp"{drill.bundle}/vmlinuz"},
      {name: "disk", path: fp"{drill.bundle}/disk.img"},
      {name: "agent fixture", path: guest_drill.agent_fixture(drill)},
      {name: "apply fixture", path: guest_drill.apply_fixture(drill)},
      @guest_drill.host_requirements()?,
    ],
  )?
  missing += guest_drill.host_arch_problem()?
  missing += ssh_drill.missing_ssh_requirements(drill, keygen)?
  guest_drill.skip_if_missing(missing)
}

## A router that leaves addresses and resolvers to DHCPv6.
export pure managed_router() -> ipv6_drill.RouterMode {
  {
    seq: 0,
    router_lifetime: 1800,
    mtu: ipv6_drill.MTU,
    prefix: ipv6_drill.PREFIX,
    managed: true,
    autonomous: false,
    servers: [],
    server_lifetime: 0,
    withdrawn: [],
    search: [],
    search_lifetime: 0,
  }
}

## A lease short enough to watch its renewal.
export pure short_lease(seq: Int, address: Str, server: Str) -> LeaseMode {
  {seq, answer: true, address, preferred: PREFERRED, valid: VALID, t1: T1, t2: T2, servers: [server], search: [SEARCH]}
}

pure long_lease(seq: Int) -> LeaseMode {
  {...short_lease(seq, LEASE, ipv6_drill.DNS_A), preferred: 3600, valid: 7200, t1: 1800, t2: 2880}
}

proc set_lease(server: LeaseServer, mode: LeaseMode) [fs, error] {
  server.control.write_atomic(json.encode(mode)?)
}

## Start the scripted DHCPv6 server on the router's tap as its own process.
export proc start_dhcp6(drill: guest_drill.Drill, scratch: Path, first: LeaseMode) [fs, process, env, time, error] -> Result[LeaseServer, Error] {
  let control = fp"{scratch}/dhcp6-mode.json"
  let log_path = fp"{scratch}/dhcp6-server.log"
  let error_path = fp"{scratch}/dhcp6-server.err"
  control.write_atomic(json.encode(first)?)
  log_path.write("")
  let interpreter = p"/proc/self/exe".readlink()?
  let program = fp"{drill.root}/tests/integration/fixtures/dhcp6-server.xsh"
  let argv = [f"{interpreter}", f"{program}", "--", ipv6_drill.ROUTER_TAP, f"{control}"]
  let child = spawn process.command_argv(interpreter, argv, stdout: log_path, stderr: error_path, same_group: true)?
  let deadline = guest_drill.deadline_after(20)?
  while "\"ready\"" not in log_path.read_text()? {
    if time.monotonic()? >= deadline {
      child.cancel(signal: "KILL")
      fail f"the DHCPv6 server did not start: {error_path.read_text()?}"
    }

    time.sleep(50ms)
  }

  Ok({child, log: log_path, control})
}

proc heard(server: LeaseServer) [fs, error] -> Result[List[Heard], Error] {
  let text = server.log.read_text()?
  var lines = text.lines()
  if ! text.ends_with("\n") and ! lines.is_empty() {
    lines = lines[..lines.len() - 1]
  }

  Ok([json.decode(line)?.require(Heard)? for line in lines if "\"record\":\"ready\"" not in line])
}

pure of_kind(messages: List[Heard], kind: Str) -> List[Heard] {
  [message for message in messages if message.kind == kind]
}

proc view(agent: Int) [net, process, error] -> Result[View, Error] {
  Ok(
    {
      net: ipv6_drill.ipv6_state(agent)?,
      client: guest_drill.agent_request(agent, {op: "dhcp6"})?.require(Client)?,
    },
  )
}

pure client_line(client: Client) -> Str {
  let lines = [line for line in client.status.lines() if "dhcp6=" in line]
  if lines.is_empty() { client.status } else { lines[-1] }
}

pure client_pid(client: Client) -> Int {
  json.get(client.service, ["pid"], 0).require(Int) ?? 0
}

pure service_state(client: Client) -> Str {
  json.get(client.service, ["state"], "").require(Str) ?? ""
}

pure leased(state: ipv6_drill.Ipv6State) -> ipv6_drill.Global? {
  for item in state.global {
    return item when item.local == LEASE
  }

  null
}

pure problems_with(state: ipv6_drill.Ipv6State) -> List[Str] {
  guard let held = leased(state) else {
    return [f"{LEASE} is absent"]
  }

  collect {
    yield "another global address is present" when state.global.len() != 1
    yield f"the address has prefix length {held.prefix}" when held.prefix != 128
    yield "the address is permanent" when held.flags.bit_and(IFA_F_PERMANENT) != 0
    yield "the address is tentative" when held.flags.bit_and(IFA_F_TENTATIVE) != 0
    yield "the address is deprecated" when held.flags.bit_and(IFA_F_DEPRECATED) != 0
    yield "the address lacks IFA_F_NOPREFIXROUTE" when held.flags.bit_and(IFA_F_NOPREFIXROUTE) == 0
    yield "the address has no finite lifetimes" when held.valid == null or held.preferred == null
    yield "the main table holds a host route" when state.host_routes != 0
    yield f"{state.defaults.len()} default routes" when state.defaults.len() != 1
    yield "the default route is not the advertised one" when ipv6_drill.advertised_defaults(state).len() != 1
  }
}

pure unmet(want: Want, seen: View) -> List[Str] {
  let servers = ipv6_drill.ipv6_nameservers(seen.net)
  match want {
    Leased(server) => {
      let network = problems_with(seen.net)
      let own: List[Str] = collect {
        yield f"status {client_line(seen.client)}" unless "dhcp6=leased" in seen.client.status and f"address={LEASE}/128" in seen.client.status
        yield f"resolvers {servers.join(",")}" when servers != [server]
        yield "the search name is absent" unless f"search {SEARCH}" in seen.net.resolv
      }
      [@network, @own]
    }
    Armed => collect {
      yield f"service {service_state(seen.client)}" when service_state(seen.client) != "running"
      yield "the service is not ready" when json.get(seen.client.service, ["ready"], false) != true
      yield f"status {client_line(seen.client)}" unless "dhcp6=waiting phase=soliciting" in seen.client.status
      yield "a global address is present" unless seen.net.global.is_empty()
      yield f"resolvers {servers.join(",")}" unless servers.is_empty()
      yield "no single advertised default route" when ipv6_drill.advertised_defaults(seen.net).len() != 1
      yield f"ra-eth0 {seen.net.ra_status}" unless "ipv6=waiting" in seen.net.ra_status and "slaac=0" in seen.net.ra_status and "routes=1" in seen.net.ra_status
    }
    Lost => collect {
      yield "a global address is present" unless seen.net.global.is_empty()
      yield f"resolvers {servers.join(",")}" unless servers.is_empty()
      yield f"status {client_line(seen.client)}" unless "dhcp6=waiting" in seen.client.status
      yield "no single advertised default route" when ipv6_drill.advertised_defaults(seen.net).len() != 1
    }
    Stopped => {
      let network = problems_with(seen.net)
      let own: List[Str] = collect {
        yield f"pid {client_pid(seen.client)}" when client_pid(seen.client) != 0
        yield f"resolvers {servers.join(",")}" unless servers.is_empty()
      }
      [@network, @own]
    }
  }
}

proc wait_view(agent: Int, seconds: Duration, what: Str, want: Want) [net, process, time, error] -> Result[View, Error] {
  let outcome = retry backoff 250ms..250ms within seconds {
    let seen = view(agent)?
    let missing = unmet(want, seen)
    assert missing.is_empty(), f"{missing.join("; ")}; global {json.encode(seen.net.global)?}, client log {guest_drill.tail_text(seen.client.log, 1500)}"
    seen
  }
  let reached = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
  Ok(reached)
}

proc wait_heard(
  server: LeaseServer,
  kind: Str,
  earlier: Int,
  seconds: Duration,
) [fs, time, error] -> Result[Heard, Error] {
  let outcome = retry backoff 100ms..100ms within seconds {
    let found = of_kind(heard(server)?, kind)
    assert found.len() > earlier, f"{found.len()} {kind} messages, wanted more than {earlier}"
    found[-1]
  }
  let message = outcome ?? { |last| return Err(guest_drill.timed_out(f"a {kind} message", last)) }
  Ok(message)
}

proc boot_checks(agent: Int, server: LeaseServer, scope_id: Int) [fs, net, process, time, error] {
  let armed = wait_view(agent, 120s, "the armed client without a server", .Armed)?
  let _ = wait_heard(server, "solicit", 1, 30s)?
  let solicits = of_kind(heard(server)?, "solicit")
  assert [message for message in solicits if message.answered].is_empty(), "the silent server answered"
  let outcome = retry backoff 500ms..500ms within 60s {
    let state = ipv6_drill.tcp_probe(GUEST_LINK_LOCAL, 22, 3000, scope_id)?
    assert state == "connected", state
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out("oxish without a DHCPv6 server", last)) }
  guest_drill.log(
    f"PASS boot without a DHCPv6 server: dhcp6-eth0 running and ready after {solicits.len()} unanswered Solicits, oxish reachable, status {client_line(armed.client)}",
  )
}

proc conflict_checks(agent: Int, server: LeaseServer) [fs, net, process, time, error] {
  set_lease(server, short_lease(1, TAKEN, ipv6_drill.DNS_A))
  let declined = wait_heard(server, "decline", 0, 240s)?
  assert declined.names_server and declined.address == TAKEN, f"the Decline is wrong: {json.encode(declined)?}"
  let after = view(agent)?
  assert after.net.global.is_empty(), f"the conflicting address stayed: {json.encode(after.net.global)?}"
  assert ipv6_drill.ipv6_nameservers(after.net).is_empty(), "the resolvers of a declined lease stayed"
  guest_drill.log(f"PASS address in use: duplicate address detection failed for {TAKEN}, the client declined and dropped it")
}

proc lease_checks(agent: Int, server: LeaseServer, router: ipv6_drill.Router) [fs, net, process, time, error] {
  set_lease(server, short_lease(2, LEASE, ipv6_drill.DNS_A))
  let seen = wait_view(agent, 180s, "the DHCPv6 lease", .Leased(ipv6_drill.DNS_A))?
  guard let held = leased(seen.net) else {
    fail "the leased address vanished"
  }

  assert (held.valid ?? 0) <= VALID and (held.preferred ?? 0) <= PREFERRED, f"the lifetimes exceed the grant: {json.encode(held)?}"
  assert "ipv6=waiting" in seen.net.ra_status and "slaac=0" in seen.net.ra_status, f"ra-eth0 claims the DHCPv6 address: {seen.net.ra_status}"
  let requests = of_kind(heard(server)?, "request")
  let last = requests[-1]
  assert last.names_server and last.port == 546 and last.source == GUEST_LINK_LOCAL, f"the Request is wrong: {json.encode(last)?}"
  guest_drill.log(
    f"PASS DHCPv6 lease: {LEASE}/128 flags {held.flags} (valid {held.valid ?? -1} s, preferred {held.preferred ?? -1} s), one default route from the router, status {client_line(seen.client)}",
  )

  let resolved = ipv6_drill.resolve_name(agent)?
  assert resolved.exit == 0 and ipv6_drill.DNS_ANSWER in resolved.stdout, f"resolution failed: {json.encode(resolved)?}"
  assert ipv6_drill.router_queried(router, ipv6_drill.DNS_A, LEASE)?, "the guest did not query the leased resolver from the leased address"
  guest_drill.log(f"PASS DHCPv6 resolver: {ipv6_drill.DNS_NAME} through {ipv6_drill.DNS_A} from {LEASE}, search {SEARCH}")
}

proc renewal_checks(agent: Int, server: LeaseServer) [fs, net, process, time, error] {
  set_lease(server, short_lease(3, LEASE, ipv6_drill.DNS_B))
  let earlier = of_kind(heard(server)?, "renew").len()
  let deadline = guest_drill.deadline_after(VALID + T2)?
  var lowest = VALID
  var refreshed: ipv6_drill.Global? = null
  while refreshed == null {
    fail f"no renewal refreshed the address; lowest valid lifetime {lowest} s" when time.monotonic()? >= deadline
    let state = ipv6_drill.ipv6_state(agent)?
    guard let held = leased(state) else {
      fail "the address vanished during renewal"
    }

    let valid = held.valid ?? 0
    if valid > lowest + 5 {
      refreshed = held
    } else if valid < lowest {
      lowest = valid
    }

    time.sleep(250ms)
  }

  let renew = of_kind(heard(server)?, "renew")[earlier]
  let before = [message for message in heard(server)? if message.answered and message.at < renew.at and message.kind in ["request", "renew"]]
  let waited = renew.at - before[-1].at
  assert renew.names_server and renew.address == LEASE and renew.answered, f"the Renew is wrong: {json.encode(renew)?}"
  assert waited >= (T1 - 1) * 1000 and waited < T2 * 1000, f"the Renew came {waited} ms after the previous grant, outside T1 {T1} s to T2 {T2} s"
  let now_valid = if let held = refreshed { held.valid } else { null }
  let seen = wait_view(agent, 10s, "the renewed resolvers", .Leased(ipv6_drill.DNS_B))?
  guest_drill.log(
    f"PASS renewal: Renew {waited} ms after the grant (T1 {T1} s), valid lifetime {lowest} -> {now_valid ?? -1} s in place, resolver now {ipv6_drill.ipv6_nameservers(seen.net).join(",")}",
  )
}

proc loss_checks(agent: Int, server: LeaseServer) [fs, net, process, time, error] {
  set_lease(server, {...short_lease(4, LEASE, ipv6_drill.DNS_B), answer: false})
  let _ = wait_view(agent, (VALID + 30) * 1s, "the expired lease", .Lost)?
  let unanswered = [message for message in heard(server)? if message.seq == 4]
  let renews = of_kind(unanswered, "renew")
  let rebinds = of_kind(unanswered, "rebind")
  assert ! renews.is_empty() and ! rebinds.is_empty(), f"expected Renew then Rebind: {[message.kind for message in unanswered].join(",")}"
  assert renews[-1].at <= rebinds[0].at and ! rebinds[0].names_server and rebinds[0].address == LEASE, f"the Rebind is wrong: {json.encode(rebinds[0])?}"
  guest_drill.log(
    f"PASS server loss: {renews.len()} Renew then {rebinds.len()} Rebind unanswered, address and resolvers gone at expiry, advertised default route kept",
  )

  set_lease(server, long_lease(5))
  let back = wait_view(agent, 60s, "the lease from the returned server", .Leased(ipv6_drill.DNS_A))?
  guest_drill.log(f"PASS server return: status {client_line(back.client)}")
}

proc link_checks(agent: Int, server: LeaseServer, guest: guest_drill.Guest) [fs, net, process, time, error] {
  let confirms = of_kind(heard(server)?, "confirm").len()
  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: false})
  let dropped = retry backoff 200ms..200ms within 15s {
    let seen = view(agent)?
    assert "phase=offline" in seen.client.status, client_line(seen.client)
    seen
  }
  let down = dropped ?? { |last| return Err(guest_drill.timed_out("the lost link", last)) }
  assert leased(down.net) != null, "the address left with the link"
  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: true})
  let confirm = wait_heard(server, "confirm", confirms, 40s)?
  assert confirm.answered and confirm.address == LEASE and ! confirm.names_server, f"the Confirm is wrong: {json.encode(confirm)?}"
  let _ = wait_view(agent, 40s, "the confirmed lease", .Leased(ipv6_drill.DNS_A))?
  guest_drill.log("PASS link loss: the lease stayed on the interface and one Confirm validated it on the returned link")
}

proc ssh_checks(session: ssh_drill.SshEndpoint) [fs, process, env, time, error] {
  let _ = ssh_drill.expect_ssh(session, "probe", "ssh-probe-ok", 60)?
  let status = ssh_drill.expect_ssh(session, "status", "dhcp6=leased", 30)?
  assert f"address={LEASE}/128" in status and "ipv6=waiting" in status and "dhcp-eth0" in status, f"the status over SSH does not report the three owners: {status}"
  guest_drill.log(f"PASS SSH over IPv6: verified host key {session.pin} on {LEASE}; status over SSH\n{status.trim()}")
}

proc restart_checks(agent: Int, server: LeaseServer, session: ssh_drill.SshEndpoint, scope_id: Int) [fs, net, process, env, time, error] {
  let go = fp"{session.scratch}/held-go"
  let out = fp"{session.scratch}/held.out"
  let err = fp"{session.scratch}/held.err"
  out.write("")
  let argv = [
    f"{session.drill.xsh}",
    f"{ssh_drill.probe_fixture(session.drill)}",
    "--",
    session.host,
    "22",
    f"{session.scratch}/provision/client",
    session.pin,
    "hold",
    f"{go}",
  ]
  let overlay: Map[Bytes] = {[item.key]: bytes.from_text(item.value) for item in guest_drill.xsh_env(session.drill)}
  let held = spawn process.command_argv(session.drill.xsh, argv, env: overlay, stdout: out, stderr: err, same_group: true)?
  defer held.cancel()
  wait_text(out, err, "ssh-held", "the held SSH session")

  let before = view(agent)?
  let old_pid = client_pid(before.client)
  let confirms = of_kind(heard(server)?, "confirm").len()
  let solicits = of_kind(heard(server)?, "solicit").len()
  let stopped_by = guest_drill.agent_request(agent, {op: "dhcp6-service", action: "stop"})?
  let stopped = wait_view(agent, 15s, "the stopped client", .Stopped)?
  assert "stopping on TERM; kept the address and withdrew the contribution: published" in stopped.client.log, f"the client did not stop cleanly: {json.encode(stopped_by)?} {guest_drill.tail_text(stopped.client.log, 2000)}"
  guest_drill.log(f"PASS client stop: {LEASE} stays under the kernel's lifetimes, its resolvers left resolv.conf")

  firewall_checks(scope_id)

  let _ = guest_drill.agent_request(agent, {op: "dhcp6-service", action: "start"})?
  let after = wait_view(agent, 40s, "the restarted client", .Leased(ipv6_drill.DNS_A))?
  assert client_pid(after.client) != old_pid and client_pid(after.client) != 0, "the client did not restart"
  let _ = wait_heard(server, "confirm", confirms, 20s)?
  assert of_kind(heard(server)?, "solicit").len() == solicits, "the restarted client solicited a lease it already held"
  go.write("go\n")
  wait_text(out, err, "ssh-held-again", "the SSH session after the restart")
  guest_drill.log(f"PASS client start: pid {old_pid} -> {client_pid(after.client)}, the recorded lease confirmed, one SSH session spanned stop and start")
}

proc wait_text(out: Path, err: Path, needle: Str, what: Str) [fs, time, error] {
  let outcome = retry backoff 100ms..100ms within 40s {
    assert needle in out.read_text()?.lines(), f"{out.read_text()?} {err.read_text()?}"
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
}

# A refused datagram passed the guest's firewall and found no listener; one
# that times out was dropped.
proc udp_probe(source: Str, source_port: Int, port: Int, scope_id: Int) [net, process, time, error] -> Result[Str, Error] {
  let c = linux.net_constants()
  let fd = linux.socket(c.AF_INET6, c.SOCK_DGRAM.bit_or(c.SOCK_NONBLOCK))?
  defer unix.close_fd(fd)
  linux.setsockopt_int(fd, c.IPPROTO_IPV6, c.IPV6_V6ONLY, 1)
  linux.setsockopt_int(fd, c.SOL_SOCKET, c.SO_REUSEADDR, 1)
  linux.bind(fd, {family: "inet6", address: source, port: source_port, scope_id})
  linux.connect(fd, {family: "inet6", address: GUEST_LINK_LOCAL, port, scope_id})
  for _ in range(4) {
    match linux.sendto(fd, b"probe", {family: "inet6", address: GUEST_LINK_LOCAL, port, scope_id}) {
      Ok(_) => {}
      Err(problem) => return Ok(if problem.errno == ECONNREFUSED { "admitted" } else { f"errno {problem.errno ?? -1}" })
    }

    time.sleep(500ms)
    match linux.recvfrom(fd, 512) {
      Ok(_) => return Ok("answered")
      Err(problem) => {
        return Ok("admitted") when problem.errno == ECONNREFUSED
        return Ok(f"errno {problem.errno ?? -1}") when problem.errno != EAGAIN
      }
    }
  }

  Ok("dropped")
}

proc firewall_checks(scope_id: Int) [net, process, time, error] {
  let wrong_source_port = udp_probe(HOST_LINK_LOCAL, 548, 546, scope_id)?
  let global_source = udp_probe(ipv6_drill.ROUTER, 547, 546, scope_id)?
  let wrong_port = udp_probe(HOST_LINK_LOCAL, 547, 545, scope_id)?
  let server = udp_probe(HOST_LINK_LOCAL, 547, 546, scope_id)?
  let shown = f"fe80 547->546 {server}, fe80 548->546 {wrong_source_port}, global 547->546 {global_source}, fe80 547->545 {wrong_port}"
  assert server == "admitted" and wrong_source_port == "dropped" and global_source == "dropped" and wrong_port == "dropped", f"IPv6 firewall over UDP: {shown}"
  let ssh = ipv6_drill.tcp_probe(LEASE, 22, 3000)?
  let other = ipv6_drill.tcp_probe(LEASE, 2222, 3000)?
  assert ssh == "connected" and other == "timeout", f"IPv6 firewall over TCP: 22 {ssh}, 2222 {other}"
  guest_drill.log(f"PASS IPv6 firewall: UDP {shown}; TCP 22 {ssh}, 2222 {other}")
}

proc final_checks(agent: Int, server: LeaseServer) [fs, net, process, error] {
  let messages = heard(server)?
  let rejected = [message for message in messages if message.record != "message"]
  assert rejected.is_empty(), f"the server rejected client messages: {json.encode(rejected)?}"
  let clients: Map[Bool] = {[message.client]: true for message in messages}
  assert clients.len() == 1, "the client changed its DUID"
  let log_text = view(agent)?.client.log
  assert "dropped a message" not in log_text, f"the client dropped a server message: {guest_drill.tail_text(log_text, 2000)}"
  guest_drill.log(f"PASS protocol: {messages.len()} client messages, none rejected, one client DUID, no Release")
}

proc debug_state(agent: Int, router: ipv6_drill.Router, server: LeaseServer) [fs, net, process, error] {
  let attempt = try {
    print ("DEBUG router " + guest_drill.tail_text(router.log.read_text()?, 2000))
    print ("DEBUG server " + guest_drill.tail_text(server.log.read_text()?, 6000))
    print ("DEBUG guest " + guest_drill.tail_text(json.encode(view(agent)?)?, 12000))
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc tap_index() [process, error] -> Result[Int, Error] {
  for link in linux.network_dump()?.links {
    return Ok(link.ifindex) when link.name == ipv6_drill.ROUTER_TAP
  }

  fail "the tap is absent"
}

proc run_drill(drill: guest_drill.Drill, keygen: Path) [fs, net, process, env, time, error] {
  require_prerequisites(drill, keygen)
  let scratch = guest_drill.scratch_dir(drill, "dhcp6-lease.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  ipv6_drill.create_router_tap()
  defer guest_drill.delete_tap(ipv6_drill.ROUTER_TAP)
  let ip = guest_drill.host_ip()?
  run $ip -6 addr add f"{HOST_LINK_LOCAL}/64" dev $ipv6_drill.ROUTER_TAP nodad
  run $ip -6 addr add f"{TAKEN}/64" dev $ipv6_drill.ROUTER_TAP nodad
  let scope_id = tap_index()?
  let router = ipv6_drill.start_router(drill, scratch, managed_router())?
  defer router.child.cancel()
  let server = start_dhcp6(drill, scratch, {...short_lease(0, LEASE, ipv6_drill.DNS_A), answer: false})?
  defer server.child.cancel()
  let provisioned = ssh_drill.provision_state(drill, scratch, keygen)?
  let session: ssh_drill.SshEndpoint = {drill, scratch, pin: provisioned.fingerprint, host: LEASE}
  let console = fp"{scratch}/lease-console.log"
  let guest = guest_drill.launch(drill, scratch, "lease", provisioned.state, ipv6_drill.ROUTER_TAP, console)?
  guest_drill.log("waiting for the guest control agent")
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.agent_ping(agent)
  let checked = try {
    boot_checks(agent, server, scope_id)
    ipv6_drill.ipv4_checks(agent)
    conflict_checks(agent, server)
    lease_checks(agent, server, router)
    renewal_checks(agent, server)
    loss_checks(agent, server)
    ssh_checks(session)
    link_checks(agent, server, guest)
    restart_checks(agent, server, session, scope_id)
    final_checks(agent, server)?
  }
  if let Err(problem) = checked {
    debug_state(agent, router, server)
    guest_drill.stop_guest(guest)
    return Err(problem)
  }

  guest_drill.panic_guard(console)
  print "PASS dhcp6 lease: boot without a server, conflict and Decline, lease, resolvers, SSH, renewal, server loss and return, link loss, stop and start, IPv6 firewall; IPv4 unconfigured and reported separately"
  guest_drill.stop_guest(guest)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {
    ...guest_drill.DRILL_OPTIONS,
    artifact_store: {form: "--artifact-store PATH", kind: "Path", default: p""},
    oxish_keygen: {form: "--oxish-keygen PATH", kind: "Path", default: p""},
  }, command: "dhcp6_lease.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(options.xsh, options.core, options.bundle, p"", options.keep)?
    let keygen = ssh_drill.find_oxish_keygen(drill, options.oxish_keygen, options.artifact_store)?
    guest_drill.enter_netns("LAPUTA_DHCP6_LEASE_NETNS", argv)
    run_drill(drill, keygen)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
