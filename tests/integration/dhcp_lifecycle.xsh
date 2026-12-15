##! Drive the maintained qemu-maintained guest through the IPv4 DHCP lifecycle.
##!
##! The test owns one unprivileged user+network namespace, one tap, a scripted
##! DHCPv4/DNS server, and a virtio-serial control agent running as root in the
##! guest. It never uses the network under test for control, so lease expiry and
##! link loss cannot remove the test channel.
##!
##! The guest agent is installed only on the disposable state disk. The profile
##! and the immutable generation image are unchanged.
use guest_drill

type Resolution = {exit: Int, stdout: Str, stderr: Str}

type ServiceState = {name: Str, state: Str}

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

proc sample_while(agent: Int, seconds: Int) [net, process, time, error] -> Result[List[guest_drill.Observation]] {
  let deadline = guest_drill.deadline_after(seconds)?
  let samples: List[guest_drill.Observation] = collect {
    while time.monotonic()? < deadline {
      yield guest_drill.observe(agent)?
      time.sleep(50ms)
    }
  }
  Ok(samples)
}

proc assert_no_duplicates(samples: List[guest_drill.Observation], ifindex: Int, label: Str) [error] {
  for sample in samples {
    let held = guest_drill.addresses(sample, ifindex)
    assert held.len() <= 1, f"{label}: duplicate addresses {json.encode(held)?}"
    assert guest_drill.default_count(sample, ifindex) <= 1, f"{label}: duplicate default routes {json.encode(guest_drill.routes(sample, ifindex))?}"
    let servers = guest_drill.nameservers(sample)
    assert servers.len() == set.from(servers).len(), f"{label}: duplicate nameservers {servers.join(", ")}"
  }
}

pure answered(entry: guest_drill.Entry, reply: guest_drill.ReplyType) -> Bool {
  entry.reply == reply
}

pure is_renewal(entry: guest_drill.Entry, broadcast: Bool) -> Bool {
  entry.kind == 3 and entry.requested_ip == null and entry.ciaddr == guest_drill.LEASE_A and guest_drill.is_broadcast_destination(
    entry.destination,
  ) == broadcast and answered(entry, guest_drill.Ack)
}

pure is_saved_lease_request(entry: guest_drill.Entry, mark: Int) -> Bool {
  entry.at >= mark and entry.kind == 3 and entry.requested_ip == guest_drill.LEASE_B and entry.server_id == null and answered(
    entry,
    guest_drill.Ack,
  )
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

proc lifecycle_checks(
  agent: Int,
  guest: guest_drill.Guest,
  server: guest_drill.LeaseServer,
) [fs, net, process, time, error] {
  let initial = retry backoff 200ms..200ms within 180s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound", f"state {guest_drill.state_of(item)}"
    item
  }
  let observation = initial ?? { |last| return Err(guest_drill.timed_out("the initial lease", last)) }
  var ifindex = guest_drill.ifindex_of(observation)
  guest_drill.assert_config(
    observation,
    ifindex,
    guest_drill.LEASE_A,
    guest_drill.SERVER_IP,
    guest_drill.ROUTE_OLD,
    "initial",
  )
  assert guest_drill.service_field(observation, "state") == "running", f"dhcp-eth0 is {json.encode(observation.service)?}"
  assert ! observation.leases.is_empty(), "the client published no lease file"
  var resolved = guest_drill.agent_request(agent, {op: "resolve", name: guest_drill.DNS_NAME})?.require(Resolution)?
  assert resolved.exit == 0 and guest_drill.DNS_A_ANSWER in resolved.stdout, f"initial resolver query failed: {json.encode(resolved)?}"
  assert guest_drill.resolver_queried(server, guest_drill.DNS_A_ANSWER)?, "the guest did not query the controlled resolver"
  guest_drill.log(
    f"PASS initial bind: {guest_drill.LEASE_A}/24, resolver {guest_drill.DNS_A_ANSWER}, routes {guest_drill.route_label(guest_drill.ROUTE_OLD)}",
  )

  guest_drill.set_mode(server, .RenewChange)
  var renewed = false
  var changed: guest_drill.Observation? = null
  var deadline = guest_drill.deadline_after(40)?
  let transition: List[guest_drill.Observation] = collect {
    while changed == null {
      if let Ok(item) = guest_drill.observe(agent) {
        yield item
        if renewed and guest_drill.nameservers(item) == [guest_drill.DNS_B_IP] and guest_drill.route_present(
          item,
          ifindex,
          guest_drill.ROUTE_NEW,
        ) {
          changed = item
        }
      }

      if ! renewed and ! [entry for entry in guest_drill.server_entries(server)? if is_renewal(entry, false)].is_empty() {
        renewed = true
        deadline = guest_drill.deadline_after(20)?
      }

      if changed == null {
        let waiting = if renewed { "the renewed resolver and route" } else { "the unicast renewal" }
        assert time.monotonic()? < deadline, f"timed out waiting for {waiting}"
        time.sleep(50ms)
      }
    }
  }
  guard let moved = changed else { fail "the renewal was not observed" }
  for sample in transition {
    let servers = guest_drill.nameservers(sample)
    assert ! (guest_drill.SERVER_IP in servers and guest_drill.DNS_B_IP in servers), "the resolver owner exposed both nameservers during the renewal"
    assert guest_drill.default_count(sample, ifindex) <= 1, "the renewal exposed duplicate default routes"
  }

  assert ! guest_drill.route_present(moved, ifindex, guest_drill.ROUTE_OLD), "the old route survived the renewal"
  assert guest_drill.nameservers(moved) == [guest_drill.DNS_B_IP], f"the resolver did not move: {guest_drill.nameservers(moved).join(", ")}"
  assert guest_drill.default_count(moved, ifindex) == 1, f"duplicate default routes after renewal: {json.encode(guest_drill.routes(moved, ifindex))?}"
  resolved = guest_drill.agent_request(agent, {op: "resolve", name: guest_drill.DNS_NAME})?.require(Resolution)?
  assert resolved.exit == 0 and guest_drill.DNS_B_ANSWER in resolved.stdout, f"renewed resolver query failed: {json.encode(resolved)?}"
  assert guest_drill.resolver_queried(server, guest_drill.DNS_B_ANSWER)?, "the guest did not query the renewed resolver"
  guest_drill.log(
    f"PASS renewal: DNS {guest_drill.DNS_B_IP} -> {guest_drill.DNS_B_ANSWER}, route {guest_drill.route_label(guest_drill.ROUTE_NEW)}, old route gone",
  )

  guest_drill.set_mode(server, .SilentRenew)
  let rebinding = retry backoff 200ms..200ms within 40s {
    assert ! [entry for entry in guest_drill.server_entries(server)? if is_renewal(entry, true)].is_empty(), "none"
    true
  }
  let _ = rebinding ?? { |last| return Err(guest_drill.timed_out("a broadcast rebind", last)) }
  let bound_again = retry backoff 200ms..200ms within 10s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound", f"state {guest_drill.state_of(item)}"
    item
  }
  let rebound = bound_again ?? { |last| return Err(guest_drill.timed_out("the rebind", last)) }
  guest_drill.assert_config(
    rebound,
    ifindex,
    guest_drill.LEASE_A,
    guest_drill.DNS_B_IP,
    guest_drill.ROUTE_NEW,
    "rebind",
  )
  guest_drill.log("PASS rebind: broadcast request answered, lease and configuration kept")

  guest_drill.set_mode(server, .NakRenew)
  let refused = retry backoff 200ms..200ms within 30s {
    assert ! [entry for entry in guest_drill.server_entries(server)? if answered(entry, guest_drill.Nak)].is_empty(), "none"
    true
  }
  let _ = refused ?? { |last| return Err(guest_drill.timed_out("a NAK", last)) }
  let withdrawal = retry backoff 200ms..200ms within 12s {
    let item = guest_drill.observe(agent)?
    assert ! guest_drill.has_address(item, ifindex, guest_drill.LEASE_A) and ! guest_drill.route_present(
      item,
      ifindex,
      guest_drill.ROUTE_NEW,
    ) and guest_drill.DNS_B_IP not in guest_drill.nameservers(item), "configuration still present"
    item
  }
  let withdrawn = withdrawal ?? { |last| return Err(guest_drill.timed_out("the NAK withdrawal", last)) }
  assert ! guest_drill.route_present(withdrawn, ifindex, guest_drill.ROUTE_NEW), "the NAK left an owned route behind"
  assert guest_drill.DNS_B_IP not in guest_drill.nameservers(withdrawn), "the NAK left the DHCP resolver contribution behind"
  guest_drill.log("PASS NAK: owned address, route and resolver contribution withdrawn")

  let replacement = retry backoff 200ms..200ms within 30s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound" and guest_drill.has_address(item, ifindex, guest_drill.LEASE_B), f"state {guest_drill.state_of(item)}"
    item
  }
  let selected = replacement ?? { |last| return Err(guest_drill.timed_out("the replacement lease", last)) }
  guest_drill.assert_config(
    selected,
    ifindex,
    guest_drill.LEASE_B,
    guest_drill.DNS_B_IP,
    guest_drill.ROUTE_B,
    "replacement",
  )
  assert ! guest_drill.has_address(selected, ifindex, guest_drill.LEASE_A), "the replaced address survived the NAK"
  guest_drill.log(
    f"PASS replacement: {guest_drill.LEASE_B}/24 with {guest_drill.route_label(guest_drill.ROUTE_B)}, old address absent",
  )

  guest_drill.set_mode(server, .Expire)
  let expiry = retry backoff 200ms..200ms within 30s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.addresses(item, ifindex).is_empty(), "the address is still held"
    # The client drops the address before the resolver contribution and reports rebinding in between.
    assert guest_drill.state_of(item) != "rebinding", "expiry is still being processed"
    item
  }
  let expired = expiry ?? { |last| return Err(guest_drill.timed_out("lease expiry", last)) }
  assert guest_drill.state_of(expired) != "bound", "the client stayed bound past expiry"
  assert ! guest_drill.route_present(expired, ifindex, guest_drill.ROUTE_B), "the expired lease left its route behind"
  assert guest_drill.default_count(expired, ifindex) == 0, "the expired lease left a default route behind"
  assert guest_drill.DNS_B_IP not in guest_drill.nameservers(expired), "the expired lease left the DHCP resolver contribution behind"
  guest_drill.log("PASS expiry: owned address, default route and classless route withdrawn")

  guest_drill.set_mode(server, .NormalLong)
  let steadied = retry backoff 200ms..200ms within 40s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound" and ! guest_drill.addresses(item, ifindex).is_empty(), f"state {guest_drill.state_of(item)}"
    item
  }
  let steady = steadied ?? { |last| return Err(guest_drill.timed_out("a steady lease", last)) }
  guest_drill.assert_config(steady, ifindex, guest_drill.LEASE_B, guest_drill.SERVER_IP, guest_drill.ROUTE_B, "steady")
  let leases_before = steady.leases
  let pid_before = guest_drill.service_pid(steady)
  let restarts_before = guest_drill.service_restarts(steady)
  let restart_mark = time.boottime()?
  let killed = guest_drill.agent_request(agent, {op: "restart-dhcp"})?
  assert json.get(killed, ["killed"], 0).require(Int)? != 0, "the daemon was not signalled"
  let requested = retry backoff 200ms..200ms within 30s {
    assert ! [entry for entry in guest_drill.server_entries(server)? if is_saved_lease_request(entry, restart_mark)].is_empty(), "none"
    true
  }
  let _ = requested ?? { |last| return Err(guest_drill.timed_out("a saved-lease request", last)) }
  let restarted = retry backoff 200ms..200ms within 30s {
    let item = guest_drill.observe(agent)?
    let pid = guest_drill.service_pid(item)
    assert guest_drill.state_of(item) == "bound" and pid != 0 and pid != pid_before, f"state {guest_drill.state_of(item)} pid {pid}"
    item
  }
  let after_restart = restarted ?? { |last| return Err(guest_drill.timed_out("the restarted client", last)) }
  assert guest_drill.service_restarts(after_restart) > restarts_before, "xinit did not record a restart"
  assert after_restart.leases == leases_before, f"the saved lease changed: {leases_before.join(", ")} -> {after_restart.leases.join(", ")}"
  guest_drill.assert_config(
    after_restart,
    ifindex,
    guest_drill.LEASE_B,
    guest_drill.SERVER_IP,
    guest_drill.ROUTE_B,
    "restart",
  )
  guest_drill.log("PASS daemon restart: INIT-REBOOT used the saved lease and the address did not change")

  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: false})
  let dropped = retry backoff 200ms..200ms within 15s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) in ["no_link", "init", "selecting"] or item.carrier.trim() == "0", f"state {guest_drill.state_of(item)}"
    item
  }
  let no_link = dropped ?? { |last| return Err(guest_drill.timed_out("link loss", last)) }
  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: true})
  let linked = retry backoff 200ms..200ms within 40s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound" and guest_drill.has_address(item, ifindex, guest_drill.LEASE_B), f"state {guest_drill.state_of(item)}"
    item
  }
  let relinked = linked ?? { |last| return Err(guest_drill.timed_out("the link-up rebind", last)) }
  guest_drill.assert_config(
    relinked,
    ifindex,
    guest_drill.LEASE_B,
    guest_drill.SERVER_IP,
    guest_drill.ROUTE_B,
    "link up",
  )
  guest_drill.log(f"PASS link loss: state {guest_drill.state_of(no_link)} -> bound {guest_drill.LEASE_B}")

  let old_index = guest_drill.ifindex_of(relinked)
  let _ = guest_drill.agent_request(agent, {op: "nic-cycle"})?
  let enumerated = retry backoff 200ms..200ms within 60s {
    let item = guest_drill.observe(agent)?
    let index = guest_drill.ifindex_of(item)
    assert index != 0 and index != old_index and guest_drill.state_of(item) == "bound" and guest_drill.has_address(
      item,
      index,
      guest_drill.LEASE_B,
    ), f"state {guest_drill.state_of(item)} ifindex {index}"
    item
  }
  let reappeared = enumerated ?? { |last| return Err(guest_drill.timed_out("the re-enumerated NIC lease", last)) }
  let new_index = guest_drill.ifindex_of(reappeared)
  guest_drill.assert_config(
    reappeared,
    new_index,
    guest_drill.LEASE_B,
    guest_drill.SERVER_IP,
    guest_drill.ROUTE_B,
    "NIC reappearance",
  )
  guest_drill.log(f"PASS NIC reappearance: ifindex {old_index} -> {new_index}, lease {guest_drill.LEASE_B} rebuilt")

  ifindex = new_index
  let pause_start = time.boottime()?
  guest_drill.qmp_execute(guest.qmp, "stop")
  time.sleep(5s)
  guest_drill.qmp_execute(guest.qmp, "cont")
  time.sleep(2s)
  let resumed = guest_drill.observe(agent)?
  assert guest_drill.state_of(resumed) == "bound", f"the lease was not bound after pause/resume: {guest_drill.state_of(resumed)}"
  assert guest_drill.has_address(resumed, ifindex, guest_drill.LEASE_B), "the address disappeared across pause/resume"
  let now = time.boottime()?
  let during = [entry for entry in guest_drill.server_entries(server)? if pause_start <= entry.at and entry.at <= now]
  assert [entry for entry in during if entry.kind == 1].is_empty(), "the client restarted discovery across pause/resume"
  guest_drill.log("PASS pause/resume: the lease stayed bound with no fresh discovery")

  let samples = sample_while(agent, 2)?
  assert_no_duplicates(samples, ifindex, "steady state")
  guest_drill.log("PASS no duplicate or stale configuration in the steady-state sample")
  print "PASS dhcp lifecycle: renew, rebind, NAK, expiry, restart, link loss, NIC reappearance, pause/resume"
}

proc lifecycle_phase(drill: guest_drill.Drill, scratch: Path) [fs, net, process, env, time, error] {
  guest_drill.create_tap(drill, guest_drill.TAP, guest_drill.SERVER_IP, guest_drill.DNS_B_IP)
  defer guest_drill.delete_tap(guest_drill.TAP)
  let server = guest_drill.start_server(
    drill,
    scratch,
    guest_drill.TAP,
    .Initial,
    [
      f"{guest_drill.SERVER_IP}={guest_drill.DNS_A_ANSWER}",
      f"{guest_drill.DNS_B_IP}={guest_drill.DNS_B_ANSWER}",
    ],
  )?
  let state = provision_state(drill, scratch, "lifecycle-state")?
  let console = fp"{scratch}/lifecycle-console.log"
  let guest = guest_drill.launch(drill, scratch, "lifecycle", state, guest_drill.TAP, console)?
  guest_drill.log("waiting for the guest control agent")
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.agent_ping(agent)
  guest_drill.log("guest control agent answered")
  let checked = try { lifecycle_checks(agent, guest, server)? }
  if let Err(problem) = checked {
    debug_state(agent, server)
    return Err(problem)
  }

  guest_drill.stop_guest(guest)
  server.child.cancel()
}

proc offline_phase(drill: guest_drill.Drill, scratch: Path) [fs, net, process, env, time, error] {
  guest_drill.create_tap(drill, "otap0", "192.0.3.1")
  defer guest_drill.delete_tap("otap0")
  let state = provision_state(drill, scratch, "offline-state")?
  let console = fp"{scratch}/offline-console.log"
  let guest = guest_drill.launch(drill, scratch, "offline", state, "otap0", console)?
  guest_drill.qmp_connect(guest.qmp)
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.agent_ping(agent)
  let armed = retry backoff 200ms..200ms within 300s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.service_field(item, "state") == "running" and item.health != null, f"service {json.encode(item.service)?}"
    item
  }
  let offline = armed ?? { |last| return Err(guest_drill.timed_out("offline service readiness and health", last)) }
  assert guest_drill.state_of(offline) != "bound", "the offline guest acquired a lease"
  assert guest_drill.service_field(offline, "ready") == true, f"dhcp-eth0 was not armed offline: {json.encode(offline.service)?}"
  assert guest_drill.addresses(offline, guest_drill.ifindex_of(offline)).is_empty(), "the offline guest configured an address"
  let health = offline.health
  assert json.get(health, ["format"], null) == "laputa-guest-health-1", f"the health report is malformed: {json.encode(health)?}"
  var states: Map[Str] = {
    item.name: item.state
    for item in json.get(health, ["services"], []).require(List[ServiceState])?
  }
  for required in ["logger", "oxish", "dhcp-eth0"] {
    let current = states.get(required) ?? "none"
    assert current == "running", f"offline service {required} is {current}: {json.encode(states)?}"
  }

  guest_drill.panic_guard(console)
  guest_drill.log("PASS offline boot: services running, dhcp-eth0 armed without a lease, health reported")
  print "PASS offline boot: the maintained guest boots and stays locally administrable without DHCP"
  guest_drill.stop_guest(guest)
}

proc run_drill(drill: guest_drill.Drill) [fs, net, process, env, time, error] {
  require_prerequisites(drill)
  let scratch = guest_drill.scratch_dir(drill, "dhcp-lifecycle.")?
  guest_drill.log(f"scratch {scratch}")
  defer guest_drill.finish_scratch(drill, scratch)
  lifecycle_phase(drill, scratch)
  offline_phase(drill, scratch)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {...guest_drill.DRILL_OPTIONS, ip_tool: guest_drill.IP_TOOL_OPTION}, command: "dhcp_lifecycle.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    guest_drill.enter_netns("LAPUTA_DHCP_LIFECYCLE_NETNS", argv)
    run_drill(drill)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
