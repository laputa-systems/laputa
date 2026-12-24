##! Prove the maintained guest on the IPv4 lease Google Cloud gives a VM: a /32
##! address, a gateway outside it that only the classless routes reach, and an
##! MTU of 1460.
##!
##! The drill owns one unprivileged user+network namespace, one tap, a scripted
##! DHCPv4/DNS server and a virtio-serial agent. It reports IPv4 only; the same
##! guest's IPv6 state has its own line, since nothing on this network advertises.
use guest_drill
use ipv6_drill

const ON_LINK = {destination: guest_drill.OFF_PREFIX_GATEWAY, prefix: 32}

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

proc provision_state(drill: guest_drill.Drill, scratch: Path, name: Str) [fs, process, env, error] -> Result[Path] {
  let staging = fp"{scratch}/{name}-staging"
  let state = fp"{scratch}/{name}.ext4"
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

pure default_gateways(observation: guest_drill.Observation, ifindex: Int) -> List[Str] {
  [item.gateway ?? "on-link" for item in guest_drill.routes(observation, ifindex) if item.prefix == 0 and item.destination == null]
}

proc assert_host_route(agent: Int, label: Str) [net, process, error] {
  let observation = guest_drill.observe(agent)?
  let ifindex = guest_drill.ifindex_of(observation)
  let held = guest_drill.addresses(observation, ifindex)
  let owned = json.encode(guest_drill.routes(observation, ifindex))?
  guest_drill.assert_config(
    observation,
    ifindex,
    guest_drill.LEASE_A,
    guest_drill.OFF_PREFIX_GATEWAY,
    ON_LINK,
    label,
  )
  assert [item.prefix for item in held] == [32], f"{label}: the lease is not a /32: {json.encode(held)?}"
  assert default_gateways(observation, ifindex) == [guest_drill.OFF_PREFIX_GATEWAY], f"{label}: the default route does not use the off-prefix gateway: {owned}"
  let to_gateway = [
    item for item in guest_drill.routes(observation, ifindex)
    if item.destination == ON_LINK.destination and item.prefix == ON_LINK.prefix
  ]
  assert to_gateway.len() == 1 and [item for item in to_gateway if item.gateway != null].is_empty(), f"{label}: the gateway is not on-link: {owned}"
  let mtu = ipv6_drill.ipv6_state(agent)?.mtu
  assert mtu == guest_drill.HOST_ROUTE_MTU, f"{label}: eth0 has MTU {mtu ?? 0}, expected {guest_drill.HOST_ROUTE_MTU}"
}

proc assert_resolves(agent: Int, label: Str) [net, process, error] {
  let resolved = guest_drill.agent_request(agent, {op: "resolve", name: guest_drill.DNS_NAME})?.require(ipv6_drill.Resolution)?
  assert resolved.exit == 0 and guest_drill.DNS_A_ANSWER in resolved.stdout, f"{label}: the lookup through the off-prefix gateway failed: {json.encode(resolved)?}"
}

pure is_routed_renewal(entry: guest_drill.Entry) -> Bool {
  entry.kind == 3 and entry.requested_ip == null and entry.ciaddr == guest_drill.LEASE_A and entry.reply == guest_drill.Ack and ! guest_drill.is_broadcast_destination(
    entry.destination,
  )
}

proc host_route_checks(agent: Int, server: guest_drill.LeaseServer) [fs, net, process, time, error] {
  let bound = retry backoff 200ms..200ms within 180s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound", f"state {guest_drill.state_of(item)}"
  }
  guard let _ = bound else {
    |last| return Err(guest_drill.timed_out("the /32 lease", last))
  }
  assert_host_route(agent, "initial")
  guest_drill.log(f"PASS IPv4 host-route lease: {guest_drill.LEASE_A}/32, on-link {guest_drill.OFF_PREFIX_GATEWAY}/32, one default route through it, MTU {guest_drill.HOST_ROUTE_MTU}")
  assert_resolves(agent, "initial")
  guest_drill.log(f"PASS IPv4 name lookup through the resolver at {guest_drill.OFF_PREFIX_GATEWAY}")

  let mark = time.boottime()?
  let renewed = retry backoff 250ms..250ms within 40s {
    let renewals = [entry for entry in guest_drill.server_entries(server)? if entry.at >= mark and is_routed_renewal(entry)]
    assert renewals.len() >= 2, f"saw {renewals.len()} unicast renewals"
  }
  guard let _ = renewed else {
    |last| return Err(guest_drill.timed_out("two unicast renewals", last))
  }
  let discovers = [entry for entry in guest_drill.server_entries(server)? if entry.at >= mark and entry.kind == 1]
  assert discovers.is_empty(), "the client restarted discovery instead of renewing"
  assert_host_route(agent, "renewed")
  assert_resolves(agent, "renewed")
  guest_drill.log(f"PASS IPv4 renewal: two unicast renewals reached {guest_drill.SERVER_IP} through the default route; address, routes and MTU unchanged")

  let state = ipv6_drill.ipv6_state(agent)?
  assert state.global.is_empty() and state.defaults.is_empty(), f"IPv6 is configured on a network without a router: {json.encode(state.global)?}"
  guest_drill.log("PASS IPv6 on this network, reported separately: no router, no global address, no default route")
}

proc debug_state(agent: Int, server: guest_drill.LeaseServer) [fs, net, process, error] {
  let attempt = try {
    let observation = guest_drill.agent_request(agent, {op: "status"})?
    print ("DEBUG observation " + guest_drill.head_text(json.encode(observation)?, 4000))
    print ("DEBUG server " + guest_drill.server_tail(server)?)
    let service_log = guest_drill.agent_request(agent, {op: "log"})?.require(Str)?
    print ("DEBUG service log " + guest_drill.tail_text(service_log, 6000))
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let scratch = guest_drill.scratch_dir(drill, "dhcp-host-route.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  guest_drill.create_tap(drill, guest_drill.TAP, guest_drill.SERVER_IP, guest_drill.OFF_PREFIX_GATEWAY)
  defer guest_drill.delete_tap(guest_drill.TAP)
  let server = guest_drill.start_server(
    drill,
    scratch,
    guest_drill.TAP,
    .HostRoute,
    [f"{guest_drill.OFF_PREFIX_GATEWAY}={guest_drill.DNS_A_ANSWER}"],
  )?
  let state = provision_state(drill, scratch, "host-route-state")?
  let console = fp"{scratch}/host-route-console.log"
  let guest = guest_drill.launch(drill, scratch, "host-route", state, guest_drill.TAP, console)?
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.agent_ping(agent)
  let checked = try { host_route_checks(agent, server)? }
  if let Err(problem) = checked {
    debug_state(agent, server)
    return Err(problem)
  }

  guest_drill.panic_guard(console)
  guest_drill.stop_guest(guest)
  server.child.cancel()
  print "PASS IPv4 host route: /32 lease, off-prefix gateway from classless routes, MTU 1460, lookup, renewal"
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {...guest_drill.DRILL_OPTIONS, ip_tool: guest_drill.IP_TOOL_OPTION}, command: "dhcp_host_route.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    guest_drill.enter_netns("LAPUTA_DHCP_HOST_ROUTE_NETNS", argv)
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
