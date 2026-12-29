##! Tests the DHCPv6 client's service record, paths, status words and firewall
##! admission, and what a stop and a restart leave behind.
use lib.dhcp_dns
use packages.laputa-net-ipv6.dhcp6-eth0 as dhcp6_service
use packages.laputa-net-ipv6.dhcp6_client as client
use packages.laputa-net-ipv6.dhcp6_machine as machine
use packages.laputa-net-ipv6.ra-eth0 as ra_service
use packages.laputa-net.dhcp-eth0 as dhcp_service

const IFA_F_NOPREFIXROUTE = 512
const LEASED = "2001:db8:6::100"
const RESOLVER = "2001:db8:6::53"

test test_the_client_is_an_optional_boot_longrun_with_notify [error] {
  let service = dhcp6_service.service
  assert service.name == "dhcp6-eth0"
  assert service.kind == "longrun"
  assert service.targets == ["boot"]
  assert service.readiness == "notify"
  assert service.restart.mode == "always"
  assert ! ("dependencies" in service.keys())
  assert dhcp6_service.dhcp6_argv() == ["xsh", "/usr/lib/laputa-net-ipv6/dhcp6-client.xsh", "eth0"]
}

test test_the_status_reads_the_files_the_client_and_coordinator_own [error] {
  let paths = dhcp_service.resolver_paths()
  assert dhcp6_service.CONTRIBUTION_FILE == fp"{paths.run_dir}/dns/{client.dhcp6_contribution_name("eth0")}.dns"
  assert dhcp6_service.RECORD_FILE == fp"{client.DHCP6_RUN_DIR}/eth0.json"
}

test test_the_status_names_the_lease_state [error] {
  let lease: dhcp6_service.Dhcp6LeaseReport = {address: LEASED, valid_until: 90000, renew_at: 30000, servers: 2, search: 1}
  let observed: dhcp6_service.Dhcp6Observation = {phase: "bound", lease, held: dhcp6_service.Usable, published: true, now: 10000}
  let text = dhcp6_service.dhcp6_report(observed)
  assert text == "dhcp6=leased phase=bound address=2001:db8:6::100/128 valid=80 renew=20 servers=2 search=1 resolver=published source=dhcp6", text
  assert dhcp6_service.dhcp6_verdict({...observed, held: dhcp6_service.Unsettled}) == "checking"
  assert dhcp6_service.dhcp6_verdict({...observed, held: dhcp6_service.Absent}) == "missing"
  assert dhcp6_service.dhcp6_verdict({...observed, now: 90000}) == "waiting"
  let idle = dhcp6_service.dhcp6_report({phase: "soliciting", lease: null, held: dhcp6_service.Absent, published: false, now: 0})
  assert idle == "dhcp6=waiting phase=soliciting resolver=none source=dhcp6", idle
}

test test_the_router_status_does_not_count_the_lease_as_a_static_address [error] {
  assert ra_service.is_dhcp6_lease(128, IFA_F_NOPREFIXROUTE)
  assert ! ra_service.is_dhcp6_lease(64, IFA_F_NOPREFIXROUTE)
  assert ! ra_service.is_dhcp6_lease(128, 0)
}

test test_the_firewall_admits_udp_only_from_link_local_dhcpv6_servers [fs, error] {
  let rules = [line.trim() for line in p"packages/crabtables/nftables.conf".read_text()?.split("\n")]
  let forward = [index for index in range(rules.len()) if rules[index] == "chain forward {"]
  assert forward.len() == 1, json.encode(rules)?
  let input = rules[..forward[0]]
  assert [rule for rule in input if "udp" in rule] == ["udp dport 52840-52903 accept", "ip6 saddr fe80::/10 udp sport 547 udp dport 546 accept"]
  assert [rule for rule in input if rule.ends_with("accept")].len() == 10, json.encode(input)?
}

proc started(xsh_bin: Path, root: Path, run_name: Str) [fs, process, time, error] -> Result[ProcessHandle, Error] {
  let argv = [xsh_bin.display(), p"tests/system/fixtures/dhcp6-client.xsh".display(), root.display()]
  let child = spawn process.command_argv(xsh_bin, argv, stdout: fp"{root}/{run_name}.log", stderr: fp"{root}/{run_name}.err")?
  var waited = 0
  while ! (RESOLVER in (fp"{root}/etc/resolv.conf".read_text() ?? "")) and waited < 20000 {
    time.sleep(50ms)
    waited += 50
  }
  if RESOLVER not in (fp"{root}/etc/resolv.conf".read_text() ?? "") {
    child.cancel(signal: "KILL")
    fail f"the client did not publish: {fp"{root}/{run_name}.err".read_text() ?? ""}"
  }
  Ok(child)
}

proc stopped(root: Path, child: ProcessHandle, run_name: Str) [fs, process, time, error] {
  process.kill(child.pid, signal: "TERM")
  let done = process.wait_timeout([child], 2s)?
  assert done != null, "the client did not stop within dhcp6-eth0's stop timeout"
  assert done.status.shell_code()? == 0, "the client did not exit 0"
  assert RESOLVER not in fp"{root}/etc/resolv.conf".read_text()?
  assert ! fp"{root}/run/dns/lo.dhcp6.dns".exists()?
  let log = fp"{root}/{run_name}.log".read_text()?
  assert "stopping on TERM; kept the address and withdrew the contribution: published" in log, log
  assert "removed" not in log, log
}

test test_a_stop_withdraws_the_resolvers_and_a_restart_takes_the_lease_back [fs, process, time, env, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "dhcp6-stop")?
  for name in ["run", "etc", "dhcp6"] {
    fp"{root}/{name}".mkdir()
  }
  let lease: machine.Dhcp6Lease = {
    server: b"\x00\x03\x00\x01\x02\x00\x00\x00\x00\x01",
    address: LEASED,
    preferred_until: null,
    valid_until: null,
    renew_at: null,
    rebind_at: null,
    servers: [RESOLVER],
    search: ["ipv6-test.laputa"],
  }
  let holder = machine.dhcp6_client({duid: b"\x00\x03\x00\x01\x02\x00\x00\x00\x00\x02", iaid: 7}, lease)
  let record_file = fp"{root}/dhcp6/lo.json"
  record_file.write_atomic(json.encode(client.dhcp6_record(holder, "bound"))?)

  for run_name in ["first", "second"] {
    let child = started(ctx.xsh_bin, root, run_name)?
    stopped(root, child, run_name)
    let kept = client.dhcp6_restored(record_file.read_text()?)?
    assert kept.lease == lease, run_name
    assert json.get(json.decode(record_file.read_text()?)?, ["phase"], "").require(Str)? == "stopped"
  }
}
