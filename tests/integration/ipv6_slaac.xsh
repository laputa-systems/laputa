##! Drive the maintained qemu-maintained guest on an IPv6-only network.
##!
##! The test owns one unprivileged user+network namespace, one tap, a scripted
##! IPv6 router and resolver (fixtures/ipv6-router.xsh), and a virtio-serial
##! control agent running as root in the guest. There is no DHCPv4 server, so
##! IPv4 stays unconfigured and is reported on its own. The router advertises a
##! /64 prefix, MTU 1460, RDNSS and DNSSL; the test proves the guest forms a
##! SLAAC address, takes the advertised default route and MTU, carries the
##! advertised resolvers into /etc/resolv.conf through ra-eth0, resolves over
##! IPv6, admits SSH and drops other ports in its IPv6 firewall, and follows
##! resolver renumbering, router withdrawal, resolver expiry and a listener
##! restart. The guest agent is installed only on the disposable state disk.
use guest_drill

const AUTOCONFIGURED = "the SLAAC address, advertised route, MTU and resolver"
const RENUMBERED = "the renumbered resolver"
const WITHDRAWN = "router withdrawal"
const RESTORED = "the restored default route"
const EXPIRED = "resolver expiry"
const READVERTISED = "the re-advertised resolver"
const TAP = "ltap6"
const ROUTER = "2001:db8:6::1"
const PREFIX = "2001:db8:6::"
const DNS_A = "2001:db8:6::53"
const DNS_B = "2001:db8:6::54"
const GUEST = "2001:db8:6::ff:fe00:1"
const SEARCH = "ipv6-test.laputa"
const DNS_NAME = "slaac-test.laputa"
const DNS_ANSWER = "2001:db8:6::71"
const MTU = 1460
const IFA_F_TENTATIVE = 64
const IFA_F_PERMANENT = 128
const RTPROT_RA = 9

type RouterMode = {
  seq: Int,
  router_lifetime: Int,
  mtu: Int,
  prefix: Str,
  servers: List[Str],
  server_lifetime: Int,
  withdrawn: List[Str],
  search: List[Str],
  search_lifetime: Int,
}

type Router = {child: ProcessHandle, log: Path, control: Path}

type Global = {local: Str, prefix: Int, flags: Int, valid: Int?}

type Default = {gateway: Str?, protocol: Int, ifindex: Int?, priority: Int?}

type Ipv6 = {
  policy: Bool,
  all_switch: Str,
  default_switch: Str,
  eth0: Map[Str],
  default: Map[Str],
  ifindex: Int,
  mtu: Int?,
  mtu6: Str,
  global: List[Global],
  link_local: Int,
  defaults: List[Default],
  resolv: Str,
  ra_status: Str,
  ra_service: Any,
  ra_log: Str,
  enumeration: Bool,
}

type Resolution = {exit: Int, stdout: Str, stderr: Str}

proc require_prerequisites(drill: guest_drill.Drill) [fs, process, env, error] {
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
  guest_drill.skip_if_missing(missing)
}

proc provision_state(drill: guest_drill.Drill, scratch: Path) [fs, process, env, error] -> Result[Path] {
  let staging = fp"{scratch}/slaac-staging"
  let state = fp"{scratch}/slaac.ext4"
  guest_drill.stage_base(
    drill,
    staging,
    [
      {path: "var/lib/dhcpc", mode: 0o700},
      {path: "var/lib/laputa", mode: 0o755},
      {path: "var/log", mode: 0o755},
    ],
  )
  guest_drill.install_agent(drill, staging)
  guest_drill.apply_state(drill, staging)
  state.remove()
  let formatted = run.capture --text /sbin/mkfs.ext4 -q -F -d $staging $state 256M
  if ! formatted.status.ok {
    fail f"mkfs.ext4 failed: {formatted.stderr}"
  }

  state.chmod(0o600)
  staging.remove()
  Ok(state)
}

proc create_tap() [process, env, error] {
  let ip = guest_drill.host_ip()?
  run $ip tuntap add dev $TAP mode tap
  for address in [ROUTER, DNS_A, DNS_B] {
    run $ip -6 addr add f"{address}/64" dev $TAP nodad
  }

  run $ip link set dev $TAP up
}

pure mode(
  seq: Int,
  router_lifetime: Int,
  servers: List[Str],
  server_lifetime: Int,
  withdrawn: List[Str],
) -> RouterMode {
  {
    seq,
    router_lifetime,
    mtu: MTU,
    prefix: PREFIX,
    servers,
    server_lifetime,
    withdrawn,
    search: [SEARCH],
    search_lifetime: 600,
  }
}

proc set_mode(router: Router, value: RouterMode) [fs, error] {
  router.control.write_atomic(json.encode(value)?)
}

proc start_router(drill: guest_drill.Drill, scratch: Path) [fs, process, env, time, error] -> Result[Router, Error] {
  let control = fp"{scratch}/router-mode.json"
  let log_path = fp"{scratch}/router.log"
  let error_path = fp"{scratch}/router.err"
  control.write_atomic(json.encode(mode(0, 1800, [DNS_A], 600, []))?)
  log_path.write("")
  let interpreter = p"/proc/self/exe".readlink()?
  let program = fp"{drill.root}/tests/integration/fixtures/ipv6-router.xsh"
  let argv = [f"{interpreter}", f"{program}", "--", TAP, f"{control}", DNS_A, DNS_B]
  let child = spawn process.command_argv(interpreter, argv, stdout: log_path, stderr: error_path, same_group: true)?
  let router: Router = Router(child:, log: log_path, control:)
  let deadline = guest_drill.deadline_after(20)?
  while "\"ready\"" not in log_path.read_text()? {
    if time.monotonic()? >= deadline {
      fail f"the IPv6 router did not start: {error_path.read_text()?}"
    }

    time.sleep(50ms)
  }

  Ok(router)
}

proc router_records(router: Router, record: Str) [fs, error] -> Result[List[Any], Error] {
  let lines = router.log.read_lines()?
  Ok([json.decode(line)? for line in lines if f"\"record\":\"{record}\"" in line])
}

proc queried(router: Router, server: Str) [fs, error] -> Result[Bool, Error] {
  for item in router_records(router, "dns")? {
    if json.get(item, ["server"], "") == server and json.get(item, ["client"], "") == GUEST and json.get(
      item,
      ["name"],
      "",
    ) == DNS_NAME {
      return Ok(true)
    }
  }

  Ok(false)
}

proc ipv6(agent: Int) [net, process, error] -> Result[Ipv6, Error] {
  guest_drill.agent_request(agent, {op: "ipv6"})?.require()
}

pure slaac_address(state: Ipv6) -> Global? {
  for item in state.global {
    if item.local == GUEST and item.prefix == 64 and item.flags.bit_and(IFA_F_PERMANENT) == 0 and item.flags.bit_and(IFA_F_TENTATIVE) == 0 {
      return item
    }
  }

  null
}

pure advertised_defaults(state: Ipv6) -> List[Default] {
  [item for item in state.defaults if item.protocol == RTPROT_RA and item.ifindex == state.ifindex and (item.gateway ?? "").starts_with(
    "fe80:",
  )]
}

pure nameservers(state: Ipv6) -> List[Str] {
  [line.words()[1] for line in state.resolv.lines() if line.trim().starts_with("nameserver ")]
}

pure ra_line(state: Ipv6) -> Str {
  let lines = [line for line in state.ra_status.lines() if "ipv6=" in line]
  if lines.is_empty() { state.ra_status } else { lines[-1] }
}

pure satisfied(want: Str, state: Ipv6) -> Bool {
  let servers = nameservers(state)
  return slaac_address(state) != null and ! advertised_defaults(state).is_empty() and state.mtu6 == f"{MTU}" and DNS_A in servers and f"search {SEARCH}" in state.resolv and "ipv6=autoconfigured" in state.ra_status when want == AUTOCONFIGURED
  return DNS_B in servers and DNS_A not in servers when want == RENUMBERED
  return advertised_defaults(state).is_empty() and "ipv6=waiting" in state.ra_status when want == WITHDRAWN
  return advertised_defaults(state).len() == 1 and "ipv6=autoconfigured" in state.ra_status when want == RESTORED
  return DNS_B not in servers and "servers=0" in state.ra_status when want == EXPIRED
  DNS_B in servers
}

proc wait_ipv6(agent: Int, seconds: Duration, want: Str) [net, process, time, error] -> Result[Ipv6, Error] {
  let outcome = retry backoff 250ms..250ms within seconds {
    let state = ipv6(agent)?
    assert satisfied(want, state), f"{want}: {json.encode(state)?}"
    state
  }
  let reached = outcome ?? { |last| return Err(guest_drill.timed_out(want, last)) }
  Ok(reached)
}

proc wait_stopped(agent: Int) [net, process, time, error] -> Result[Ipv6, Error] {
  let outcome = retry backoff 250ms..250ms within 10s {
    let state = ipv6(agent)?
    let pid = json.get(state.ra_service, ["pid"], 0).require(Int)?
    assert pid == 0 and nameservers(state).is_empty(), f"the stopped listener: {json.encode(state)?}"
    state
  }
  let reached = outcome ?? { |last| return Err(guest_drill.timed_out("the stopped listener", last)) }
  Ok(reached)
}

proc wait_restarted(agent: Int, old_pid: Int) [net, process, time, error] -> Result[Ipv6, Error] {
  let outcome = retry backoff 250ms..250ms within 30s {
    let state = ipv6(agent)?
    let pid = json.get(state.ra_service, ["pid"], 0).require(Int)?
    assert pid != old_pid and pid != 0 and DNS_B in nameservers(state) and "ipv6=autoconfigured" in state.ra_status, f"the restarted listener: {json.encode(state)?}"
    state
  }
  let reached = outcome ?? { |last| return Err(guest_drill.timed_out("the restarted listener", last)) }
  Ok(reached)
}

proc tcp_probe(address: Str, port: Int, limit_ms: Int) [net, process, error] -> Result[Str, Error] {
  let c = linux.net_constants()
  let fd = linux.socket(c.AF_INET6, c.SOCK_STREAM.bit_or(c.SOCK_NONBLOCK))?
  defer unix.close_fd(fd)
  match linux.connect(fd, {family: "inet6", address, port, scope_id: 0}) {
    Ok(_) => return Ok("connected")
    Err(problem) => return Ok(f"errno {problem.errno ?? -1}") unless (problem.errno ?? 0) == 115
  }

  return Ok("timeout") when unix.poll_fd(fd, ["writable"], limit_ms)?.is_empty()
  let code = linux.getsockopt_int(fd, c.SOL_SOCKET, c.SO_ERROR)?
  return Ok("connected") when code == 0
  return Ok("refused") when code == 111
  Ok(f"errno {code}")
}

proc resolve(agent: Int) [net, process, error] -> Result[Resolution, Error] {
  guest_drill.agent_request(agent, {op: "resolve6", name: DNS_NAME})?.require()
}

proc slaac_checks(agent: Int, router: Router) [fs, net, process, time, error] {
  let initial = wait_ipv6(agent, 180s, AUTOCONFIGURED)?
  assert initial.policy, "the packaged IPv6 policy drop-in is absent"
  let wanted: Map[Str] = {disable_ipv6: "0", forwarding: "0", accept_ra: "1", autoconf: "1", accept_ra_mtu: "1"}
  for {key, value} in wanted {
    assert (initial.eth0.get(key) ?? "") == value, f"eth0 {key} is {initial.eth0.get(key) ?? "?"}, want {value}"
    assert (initial.default.get(key) ?? "") == value, f"default {key} is {initial.default.get(key) ?? "?"}, want {value}"
  }

  assert (initial.default.get("use_tempaddr") ?? "") == "0", f"default use_tempaddr {json.encode(initial.default)?}"
  assert initial.global.len() == 1, f"the guest holds more than its SLAAC address: {json.encode(initial.global)?}"
  assert advertised_defaults(initial).len() == 1, f"duplicate advertised defaults: {json.encode(initial.defaults)?}"
  assert initial.link_local >= 1, "eth0 has no link-local address"
  let status = ra_line(initial)
  for needle in [
    "policy=installed",
    "sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1",
    "slaac=1",
    "routes=1",
    f"mtu={MTU}",
    "servers=1",
    "search=1",
    "enumerated=1",
  ] {
    assert needle in status, f"ra-eth0 status lacks {needle}: {status}"
  }

  guest_drill.log(
    f"PASS IPv6 SLAAC: {GUEST}/64 (valid {slaac_address(initial)?.valid ?? -1} s), default via {advertised_defaults(initial)[0].gateway ?? "?"} (protocol ra), IPv6 MTU {initial.mtu6} from the advertisement (link MTU {initial.mtu ?? -1})",
  )
  guest_drill.log(f"PASS IPv6 status: {status}")

  let resolved = resolve(agent)?
  assert resolved.exit == 0 and DNS_ANSWER in resolved.stdout, f"IPv6 resolution failed: {json.encode(resolved)?}"
  assert queried(router, DNS_A)?, "the guest did not query the advertised resolver over IPv6"
  guest_drill.log(f"PASS IPv6 resolver: {DNS_NAME} -> {DNS_ANSWER} through advertised {DNS_A}, search {SEARCH}")
}

proc ipv4_checks(agent: Int) [net, process, error] {
  let observation = guest_drill.observe(agent)?
  let ifindex = guest_drill.ifindex_of(observation)
  assert guest_drill.service_field(observation, "state") == "running", f"dhcp-eth0 is {json.encode(observation.service)?}"
  assert guest_drill.service_field(observation, "ready") == true, f"dhcp-eth0 is not armed: {json.encode(observation.service)?}"
  assert guest_drill.state_of(observation) != "bound", "the IPv6-only guest reports an IPv4 lease"
  assert guest_drill.addresses(observation, ifindex).is_empty(), "the IPv6-only guest holds an IPv4 address on eth0"
  assert guest_drill.default_count(observation, ifindex) == 0, "the IPv6-only guest holds an IPv4 default route"
  guest_drill.log(
    f"PASS IPv4 on the IPv6-only network: dhcp-eth0 running and armed, state {guest_drill.state_of(observation)}, no address or default route",
  )
}

proc firewall_checks() [net, process, error] {
  let ssh = tcp_probe(GUEST, 22, 3000)?
  assert ssh == "connected" or ssh == "refused", f"TCP 22 over IPv6 was {ssh}; the firewall must admit it"
  let other = tcp_probe(GUEST, 2222, 3000)?
  assert other == "timeout", f"TCP 2222 over IPv6 was {other}; the input policy must drop it"
  guest_drill.log(f"PASS IPv6 firewall: TCP 22 admitted ({ssh}), TCP 2222 dropped (timeout)")
}

proc lifecycle_checks(agent: Int, router: Router) [fs, net, process, time, error] {
  set_mode(router, mode(1, 1800, [DNS_B], 600, [DNS_A]))
  let renumbered = wait_ipv6(agent, 30s, RENUMBERED)?
  let resolved = resolve(agent)?
  assert resolved.exit == 0 and DNS_ANSWER in resolved.stdout and queried(router, DNS_B)?, f"resolution through the renumbered resolver failed: {json.encode(resolved)?}"
  guest_drill.log(
    f"PASS resolver renumbering: {DNS_A} withdrawn (lifetime 0), {DNS_B} published and queried; resolv.conf {nameservers(renumbered).join(",")}",
  )

  set_mode(router, mode(2, 0, [DNS_B], 600, []))
  let withdrawn = wait_ipv6(agent, 30s, WITHDRAWN)?
  assert slaac_address(withdrawn) != null, "the SLAAC address vanished with the router's default lifetime"
  guest_drill.log(f"PASS router withdrawal: default route removed, address kept, status {ra_line(withdrawn)}")
  set_mode(router, mode(3, 1800, [DNS_B], 600, []))
  let _ = wait_ipv6(agent, 30s, RESTORED)?
  guest_drill.log("PASS router return: one advertised default route again")

  set_mode(router, mode(4, 1800, [DNS_B], 4, []))
  time.sleep(3s)
  set_mode(router, mode(5, 1800, [], 0, []))
  let expired = wait_ipv6(agent, 30s, EXPIRED)?
  assert f"search {SEARCH}" in expired.resolv, "the search name expired with the server"
  guest_drill.log(f"PASS resolver expiry: {DNS_B} left resolv.conf when its 4 s lifetime ended; search {SEARCH} kept")

  set_mode(router, mode(6, 1800, [DNS_B], 600, []))
  let before = wait_ipv6(agent, 30s, READVERTISED)?
  let old_pid = json.get(before.ra_service, ["pid"], 0).require(Int)?
  let stopped_by = guest_drill.agent_request(agent, {op: "ra-service", action: "stop"})?
  let stopped = wait_stopped(agent)?
  assert "stopping on TERM; withdrew the contribution: published" in stopped.ra_log, f"the stopped listener did not withdraw: {json.encode(stopped_by)?} {guest_drill.tail_text(stopped.ra_log, 2000)}"
  guest_drill.log(f"PASS listener stop: xinit stop sent TERM, {DNS_B} left resolv.conf before any restart")
  let _ = guest_drill.agent_request(agent, {op: "ra-service", action: "start"})?
  let after = wait_restarted(agent, old_pid)?
  guest_drill.log(
    f"PASS listener start: pid {old_pid} -> {json.get(after.ra_service, ["pid"], 0).require(Int)?}, {DNS_B} learned again",
  )
}

proc debug_state(agent: Int, router: Router) [fs, net, process, error] {
  let attempt = try {
    print ("DEBUG ipv6 " + guest_drill.head_text(json.encode(guest_drill.agent_request(agent, {op: "ipv6"})?)?, 8000))
    print ("DEBUG router " + guest_drill.tail_text(router.log.read_text()?, 3000))
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let scratch = guest_drill.scratch_dir(drill, "ipv6-slaac.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  create_tap()
  defer guest_drill.delete_tap(TAP)
  let router = start_router(drill, scratch)?
  defer router.child.cancel()
  let state = provision_state(drill, scratch)?
  let console = fp"{scratch}/slaac-console.log"
  let guest = guest_drill.launch(drill, scratch, "slaac", state, TAP, console)?
  guest_drill.log("waiting for the guest control agent")
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.agent_ping(agent)
  let checked = try {
    slaac_checks(agent, router)
    ipv4_checks(agent)
    firewall_checks()
    lifecycle_checks(agent, router)?
  }
  if let Err(problem) = checked {
    debug_state(agent, router)
    return Err(problem)
  }

  guest_drill.panic_guard(console)
  print "PASS ipv6 slaac: SLAAC address, advertised route and MTU, advertised resolvers, IPv6 firewall, renumbering, withdrawal, expiry and listener stop and start; IPv4 unconfigured and reported separately"
  guest_drill.stop_guest(guest)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, guest_drill.DRILL_OPTIONS, command: "ipv6_slaac.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(options.xsh, options.core, options.bundle, p"", options.keep)?
    guest_drill.enter_netns("LAPUTA_IPV6_SLAAC_NETNS", argv)
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
