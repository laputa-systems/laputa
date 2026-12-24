##! Prove SSH administration of the maintained guest over its declared DHCPv4 lease.
##!
##! The test owns one unprivileged user+network namespace, one tap, a scripted
##! DHCPv4 server, and a virtio-serial control agent running as root in the guest.
##! The guest reaches the address this server declares; the host side is the tap
##! address inside the same namespace. SSH therefore travels over the network
##! under test, not a control channel.
##!
##! After each network disruption the test proves a fresh, host-key-verified
##! native SSH connection recovers on the declared lease address, and reads the
##! guest's own lease and IPv6 status over that connection. This network has no
##! IPv6 router, so the IPv6 assertions prove the packaged autoconfiguration
##! policy is in force on eth0, including the re-enumerated NIC, that no global
##! address or advertised route appears without a router, and that `ra-eth0`
##! reports that state as `ipv6=waiting` rather than as a silently empty cohort.
##!
##! The guest control agent is installed only on the disposable state disk. The
##! profile and the immutable generation image are unchanged.
use guest_drill
use ssh_drill

const DECLARED_PREFIX = 24

type Ipv6 = {
  policy: Bool,
  all_switch: Str,
  default_switch: Str,
  eth0: Map[Str],
  global: List[Any],
  defaults: List[Any],
  enumeration: Bool,
}

proc log(message: Str) {
  print f"[ssh-recovery] {message}"
}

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
      {name: "unshare", path: process.which("unshare") ?? p"/nonexistent"},
      @guest_drill.host_requirements()?,
    ],
  )?
  missing += guest_drill.host_arch_problem()?
  missing += ssh_drill.missing_ssh_requirements(drill, keygen)?

  guest_drill.skip_if_missing(missing)
}

proc expect_ssh_failure(session: ssh_drill.SshEndpoint, operation: Str, seconds: Int) [fs, process, env, time, error] {
  let deadline = guest_drill.deadline_after(seconds)?
  var failed = false
  while ! failed and time.monotonic()? < deadline {
    failed = ! ssh_drill.ssh_probe(session, operation)?.status.ok
    if ! failed {
      time.sleep(1s)
    }
  }

  assert failed, f"SSH {operation} on {guest_drill.LEASE_A} unexpectedly stayed available"
}

proc assert_leveraged_status(text: Str, label: Str) [error] {
  assert f"address={guest_drill.LEASE_A}/{DECLARED_PREFIX}" in text, f"{label}: the guest status does not name the declared address {guest_drill.LEASE_A}/{DECLARED_PREFIX}: {text}"
  assert "ipv6=waiting" in text, f"{label}: the guest status does not report IPv6 as waiting for a router: {text}"
  assert "dhcp6=waiting" in text, f"{label}: the guest status does not report DHCPv6 as waiting for a server: {text}"
  assert "policy=installed" in text and "sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1" in text, f"{label}: the guest status does not report the applied IPv6 policy: {text}"
  assert "slaac=0" in text and "routes=0" in text and "enumerated=1" in text, f"{label}: the guest status does not report a complete IPv6 cohort without a router: {text}"
}

proc assert_ipv6_policy(agent: Int, label: Str) [net, process, error] {
  let state = guest_drill.agent_request(agent, {op: "ipv6"})?.require(Ipv6)?
  let shown = json.encode(state)?
  assert state.policy, f"{label}: the packaged IPv6 policy drop-in is absent"
  assert state.all_switch == "0" and state.default_switch == "0", f"{label}: IPv6 is disabled on all/default: {shown}"
  assert (state.eth0.get("accept_ra") ?? "") == "1" and (state.eth0.get("autoconf") ?? "") == "1", f"{label}: eth0 does not accept router advertisements: {shown}"
  assert state.global.is_empty(), f"{label}: the guest holds a global IPv6 address without a router: {shown}"
  assert state.defaults.is_empty(), f"{label}: the guest holds an IPv6 default route without a router: {shown}"
  assert state.enumeration, f"{label}: the network observation was incomplete: {shown}"
}

proc wait_declared(agent: Int, ifindex: Int, seconds: Duration, what: Str) [net, process, time, error] {
  let outcome = retry backoff 200ms..200ms within seconds {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound" and guest_drill.has_address(item, ifindex, guest_drill.LEASE_A), f"state {guest_drill.state_of(item)}"
    true
  }
  let _ = outcome ?? { |last| return Err(guest_drill.timed_out(what, last)) }
}

proc last_line(text: Str) [error] -> Result[Str] {
  let lines = text.lines()
  assert ! lines.is_empty(), "the guest status printed no line"
  Ok(lines[-1])
}

proc recovery_checks(
  session: ssh_drill.SshEndpoint,
  agent: Int,
  guest: guest_drill.Guest,
  server: guest_drill.LeaseServer,
) [fs, net, process, env, time, error] {
  let initial = retry backoff 200ms..200ms within 180s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) == "bound", f"state {guest_drill.state_of(item)}"
    item
  }
  let observation = initial ?? { |last| return Err(guest_drill.timed_out("the initial lease", last)) }
  let ifindex = guest_drill.ifindex_of(observation)
  guest_drill.assert_config(
    observation,
    ifindex,
    guest_drill.LEASE_A,
    guest_drill.SERVER_IP,
    guest_drill.ROUTE_OLD,
    "initial",
  )
  log(f"PASS initial lease: {guest_drill.LEASE_A}/{DECLARED_PREFIX} from {guest_drill.SERVER_IP}")

  assert_ipv6_policy(agent, "initial")
  log("PASS IPv6 policy: drop-in installed, autoconfiguration on, no global address or route without a router")

  let _ = ssh_drill.expect_ssh(session, "probe", "ssh-probe-ok", 180)?
  log(f"PASS SSH: verified host key {session.pin} on the DHCP-assigned address {guest_drill.LEASE_A}")

  var status = ssh_drill.expect_ssh(session, "status", "dhcp-eth0", 30)?
  assert_leveraged_status(status, "initial")
  log(f"PASS status over SSH: {last_line(status)?}")

  let info = ssh_drill.ssh_checked(session, "info")?
  assert session.pin in info.stdout, f"SSH info did not report the pinned host key: {info.stdout}"
  log("PASS SSH session reports the pinned host key from the guest side")

  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: false})
  let dropped = retry backoff 200ms..200ms within 15s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.state_of(item) in ["no_link", "init", "selecting"] or item.carrier.trim() == "0", f"state {guest_drill.state_of(item)}"
    item
  }
  let down = dropped ?? { |last| return Err(guest_drill.timed_out("link loss", last)) }
  expect_ssh_failure(session, "probe", 20)
  guest_drill.qmp_execute(guest.qmp, "set_link", {name: "net0", up: true})
  wait_declared(agent, ifindex, 40s, "the link-up rebind")
  status = ssh_drill.expect_ssh(session, "status", "dhcp-eth0", 120)?
  assert_leveraged_status(status, "link loss")
  log(
    f"PASS link loss: state {guest_drill.state_of(down)} dropped SSH, lease and SSH recovered on {guest_drill.LEASE_A}",
  )

  guest_drill.set_mode(server, .Expire)
  let expiry = retry backoff 200ms..200ms within 45s {
    let item = guest_drill.observe(agent)?
    assert guest_drill.addresses(item, ifindex).is_empty(), "the address is still held"
    item
  }
  let expired = expiry ?? { |last| return Err(guest_drill.timed_out("lease expiry", last)) }
  expect_ssh_failure(session, "probe", 20)
  guest_drill.set_mode(server, .LeaseA)
  wait_declared(agent, ifindex, 40s, "re-acquisition after expiry")
  status = ssh_drill.expect_ssh(session, "status", "dhcp-eth0", 120)?
  assert_leveraged_status(status, "expiry")
  assert guest_drill.addresses(expired, ifindex).is_empty(), "the expired lease kept its address"
  log(
    f"PASS expiry and re-acquisition: the declared address was withdrawn, then SSH recovered on {guest_drill.LEASE_A}",
  )

  let before = guest_drill.service_pid(guest_drill.observe(agent)?)
  let killed = guest_drill.agent_request(agent, {op: "restart-dhcp"})?
  assert json.get(killed, ["killed"], 0).require(Int)? != 0, "the DHCP daemon was not signalled"
  let restarted = retry backoff 200ms..200ms within 40s {
    let item = guest_drill.observe(agent)?
    let pid = guest_drill.service_pid(item)
    assert pid != 0 and pid != before and guest_drill.state_of(item) == "bound", f"state {guest_drill.state_of(item)} pid {pid}"
    true
  }
  let _ = restarted ?? { |last| return Err(guest_drill.timed_out("the restarted DHCP client", last)) }
  status = ssh_drill.expect_ssh(session, "status", "dhcp-eth0", 120)?
  assert_leveraged_status(status, "daemon restart")
  log(f"PASS daemon restart: dhcp-eth0 restarted, the saved lease kept {guest_drill.LEASE_A}, SSH recovered")

  let old_index = guest_drill.ifindex_of(guest_drill.observe(agent)?)
  let _ = guest_drill.agent_request(agent, {op: "nic-cycle"})?
  let enumerated = retry backoff 200ms..200ms within 90s {
    let item = guest_drill.observe(agent)?
    let index = guest_drill.ifindex_of(item)
    assert index != 0 and index != old_index and guest_drill.state_of(item) == "bound" and guest_drill.has_address(
      item,
      index,
      guest_drill.LEASE_A,
    ), f"state {guest_drill.state_of(item)} ifindex {index}"
    item
  }
  let reappeared = enumerated ?? { |last| return Err(guest_drill.timed_out("the re-enumerated NIC lease", last)) }
  let new_index = guest_drill.ifindex_of(reappeared)
  status = ssh_drill.expect_ssh(session, "status", "dhcp-eth0", 120)?
  assert_leveraged_status(status, "NIC reappearance")
  log(f"PASS NIC reappearance: ifindex {old_index} -> {new_index}, SSH recovered on {guest_drill.LEASE_A}")

  assert_ipv6_policy(agent, "steady state")
  log("PASS IPv6 policy unchanged after every disruption")
  print "PASS ssh network recovery: verified SSH on the DHCP address survived link loss, lease expiry, daemon restart and NIC reappearance, with IPv6 explicitly waiting for a router"
}

proc debug_state(agent: Int, server: guest_drill.LeaseServer) [fs, net, process, error] {
  let attempt = try {
    let observation = guest_drill.agent_request(agent, {op: "status"})?
    print ("DEBUG observation " + guest_drill.head_text(json.encode(observation)?, 4000))
    print ("DEBUG ipv6 " + json.encode(guest_drill.agent_request(agent, {op: "ipv6"})?)?)
    print ("DEBUG server " + guest_drill.server_tail(server)?)
  }
  if let Err(problem) = attempt {
    print f"DEBUG unavailable: {problem.message}"
  }
}

proc run_drill(drill: guest_drill.Drill, keygen: Path) [fs, net, process, env, time, error] {
  require_prerequisites(drill, keygen)
  let scratch = guest_drill.scratch_dir(drill, "ssh-recovery.")?
  log(f"scratch {scratch}")
  defer {
    guest_drill.socket_dir(drill)?.remove(missing_ok: true)
    if drill.keep {
      log(f"kept {scratch}")
    } else {
      scratch.remove()
    }
  }
  guest_drill.create_tap(drill, guest_drill.TAP, guest_drill.SERVER_IP)
  defer guest_drill.delete_tap(guest_drill.TAP)
  let server = guest_drill.start_server(drill, scratch, guest_drill.TAP, .LeaseA)?

  let provisioned = ssh_drill.provision_state(drill, scratch, keygen)?
  let session = {drill, scratch, pin: provisioned.fingerprint, host: guest_drill.LEASE_A}
  let console = fp"{scratch}/console.log"
  let guest = guest_drill.launch(drill, scratch, "recovery", provisioned.state, guest_drill.TAP, console)?
  log("waiting for the guest control agent")
  guest_drill.wait_console(console, "LAPUTA_DHCP_AGENT_READY", 420, ["LAPUTA_DHCP_AGENT_FAILED"])
  let agent = guest_drill.agent_connect(guest.control)?
  defer unix.close_fd(agent)
  guest_drill.qmp_connect(guest.qmp)
  guest_drill.agent_ping(agent)
  let checked = try { recovery_checks(session, agent, guest, server)? }
  if let Err(problem) = checked {
    debug_state(agent, server)
    guest_drill.stop_guest(guest)
    return Err(problem)
  }

  guest_drill.stop_guest(guest)
}

proc main(...argv: List[Str]) {
  let options = cli.parse(argv, {
    ...guest_drill.DRILL_OPTIONS,
    ip_tool: guest_drill.IP_TOOL_OPTION,
    artifact_store: {form: "--artifact-store PATH", kind: "Path", default: p""},
    oxish_keygen: {form: "--oxish-keygen PATH", kind: "Path", default: p""},
  }, command: "ssh_network_recovery.xsh")?
  let outcome = try {
    let drill = guest_drill.drill_tools(
      options.xsh,
      options.core,
      options.bundle,
      options.ip_tool,
      options.keep,
    )?
    let keygen = ssh_drill.find_oxish_keygen(drill, options.oxish_keygen, options.artifact_store)?
    guest_drill.enter_netns("LAPUTA_SSH_RECOVERY_NETNS", argv)
    run_drill(drill, keygen)?
  }
  if let Err(problem) = outcome {
    guest_drill.report_failure(problem)
    exit 1
  }
}
