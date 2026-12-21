##! IPv6 policy of laputa-net and laputa-net-ipv6: the packaged settings, the router-advertisement
##! resolver listener, the IPv6 status verdict, and the firewall's IPv6 rules.
use installer.package_roots_host as installer_roots
use lib.dhcp_dns
use lib.nettools
use packages.laputa-net-ipv6.ra-eth0 as ra_service
use packages.laputa-net-ipv6.ra_resolver as ra
use packages.laputa-net.dhcp-eth0 as dhcp_service
use profiles.qemu-maintained as maintained

const SECOND = 1000000000

proc u16le(value: Int) -> Result[Bytes, Error] {
  let big = bytes.pack_be(value, 2)?
  Ok(bytes.from_ints([big.byte_at(1) ?? 0, big.byte_at(0) ?? 0])?)
}

proc u32le(value: Int) -> Result[Bytes, Error] {
  let big = bytes.pack_be(value, 4)?
  Ok(bytes.from_ints([big.byte_at(3) ?? 0, big.byte_at(2) ?? 0, big.byte_at(1) ?? 0, big.byte_at(0) ?? 0])?)
}

proc address(text: Str) [error] -> Result[Bytes, Error] {
  Ok(nettools.ipv6_parse(text) ?? b"")
}

proc rdnss(lifetime: Int, servers: List[Str]) -> Result[Bytes, Error] {
  let addresses = [address(server)? for server in servers]
  Ok(
    bytes.concat(
      [bytes.from_ints([25, 1 + 2 * servers.len(), 0, 0])?, bytes.pack_be(lifetime, 4)?, bytes.concat(addresses)],
    ),
  )
}

proc dnssl(lifetime: Int, labels: List[Str]) -> Result[Bytes, Error] {
  let encoded: List[Bytes] = collect {
    for label in labels {
      yield @[bytes.from_ints([label.byte_len()])?, bytes.from_text(label)]
    }

    yield bytes.from_ints([0])?
  }
  let body = bytes.concat(encoded)
  let padding = (8 - (8 + body.len()) % 8) % 8
  let units = (8 + body.len() + padding) / 8
  Ok(bytes.concat([bytes.from_ints([31, units, 0, 0])?, bytes.pack_be(lifetime, 4)?, body, bytes.zero(padding)?]))
}

proc useropt(ifindex: Int, icmp_type: Int, options: Bytes) -> Result[Bytes, Error] {
  let header = bytes.concat(
    [bytes.from_ints([10, 0])?, u16le(options.len())?, u32le(ifindex)?, bytes.from_ints([icmp_type, 0, 0, 0, 0, 0, 0, 0])?],
  )
  let source = bytes.concat([u16le(20)?, u16le(1)?, address("fe80::1")?])
  Ok(bytes.concat([header, options, source]))
}

proc netlink(kind: Int, payload: Bytes) -> Result[Bytes, Error] {
  let length = 16 + payload.len()
  let padding = (4 - length % 4) % 4
  Ok(bytes.concat([u32le(length)?, u16le(kind)?, u16le(0)?, u32le(0)?, u32le(0)?, payload, bytes.zero(padding)?]))
}

proc advertisement(ifindex: Int) -> Result[Bytes, Error] {
  let mtu = bytes.concat([bytes.from_ints([5, 1, 0, 0])?, bytes.pack_be(1460, 4)?])
  let options = bytes.concat([mtu, rdnss(600, ["2001:db8:6::53", "fe80::53"])?, dnssl(1200, ["ipv6-test", "laputa"])?])
  netlink(ra.RTM_NEWNDUSEROPT, useropt(ifindex, 134, options)?)
}

test test_router_advertised_servers_and_search_names_are_parsed [error] {
  let found = ra.parse_datagram(advertisement(2)?)?
  assert found.len() == 2
  assert found[0] == {ifindex: 2, kind: ra.Rdnss, lifetime: 600, values: ["2001:db8:6::53", "fe80::53"]}
  assert found[1] == {ifindex: 2, kind: ra.Dnssl, lifetime: 1200, values: ["ipv6-test.laputa"]}
}

test test_other_messages_and_options_yield_nothing [error] {
  let redirect = netlink(ra.RTM_NEWNDUSEROPT, useropt(2, 137, rdnss(600, ["2001:db8::1"])?)?)?
  assert ra.parse_datagram(redirect)?.is_empty()
  let other = netlink(24, bytes.zero(28)?)?
  assert ra.parse_datagram(other)?.is_empty()
}

test test_damaged_notifications_are_errors_not_empty_knowledge [error] {
  let whole = advertisement(2)?
  assert ra.parse_datagram(whole[0..whole.len() - 40]) is Err(_)
  assert ra.parse_datagram(netlink(4, bytes.zero(20)?)?) is Err(_)
  let zero_length = netlink(ra.RTM_NEWNDUSEROPT, useropt(2, 134, bytes.zero(8)?)?)?
  assert ra.parse_datagram(zero_length) is Err(_)
  assert ra.dns_names(bytes.from_ints([192, 12])?) is Err(_)
  assert ra.dns_names(bytes.from_ints([3, 97, 98])?) is Err(_)
}

test test_lifetimes_refresh_withdraw_and_expire [error] {
  let now = 1000 * SECOND
  let item: ra.Advertised = ra.Advertised(ifindex: 2, kind: ra.Rdnss, lifetime: 600, values: ["2001:db8:6::53"])
  var known = ra.learn(ra.NOTHING, item, now)
  let first: List[ra.Learned] = [{value: "2001:db8:6::53", expires: now + 600 * SECOND}]
  assert known.servers == first
  assert ra.next_expiry(known) == now + 600 * SECOND
  known = ra.learn(known, {...item, values: ["2001:db8:6::54"]}, now + SECOND)
  assert [entry.value for entry in known.servers] == ["2001:db8:6::53", "2001:db8:6::54"]
  assert ra.expire(known, now + 600 * SECOND).servers.len() == 1
  let left: List[ra.Learned] = [{value: "2001:db8:6::54", expires: now + 601 * SECOND}]
  assert ra.learn(known, {...item, lifetime: 0}, now).servers == left
  let forever = ra.learn(ra.NOTHING, {...item, lifetime: ra.INFINITE_LIFETIME}, now)
  assert ra.next_expiry(forever) == null
  assert ra.expire(forever, now + 100000 * SECOND).servers.len() == 1
}

test test_contribution_names_its_own_file_and_skips_unusable_servers [error] {
  let now = 0
  var known = ra.learn(
    ra.NOTHING,
    {
      ifindex: 2,
      kind: ra.Rdnss,
      lifetime: 60,
      values: ["fe80::53", "2001:db8:6::53", "ff02::fb", "2001:db8:6::54", "2001:db8:6::55", "2001:db8:6::56"],
    },
    now,
  )
  known = ra.learn(known, {ifindex: 2, kind: ra.Dnssl, lifetime: 60, values: ["ipv6-test.laputa"]}, now)
  let wanted = ra.contribution("eth0", known)
  assert wanted == {
    interface: "eth0.ra",
    servers: ["2001:db8:6::53", "2001:db8:6::54", "2001:db8:6::55"],
    search: ["ipv6-test.laputa"],
  }
  assert ra.contribution("eth0", ra.NOTHING) == null
  assert ! ra.usable_server("::")
  assert ! ra.usable_server("fe80::1")
  assert ra.usable_server("fd20:ce::254")
}

pure observation(settings: List[Str], slaac: Int, defaults: Int) -> ra_service.Ipv6Observation {
  {policy: true, settings, enumerated: true, slaac, static: 0, defaults, mtu: 1460, servers: 1, search: 1}
}

test test_ipv6_status_names_the_policy_state_explicitly [error] {
  let wanted = ["0", "0", "1", "1", "1"]
  assert ra_service.ipv6_verdict(observation(wanted, 1, 1)) == "autoconfigured"
  assert ra_service.ipv6_verdict(observation(wanted, 1, 0)) == "waiting"
  assert ra_service.ipv6_verdict(observation(wanted, 0, 0)) == "waiting"
  assert ra_service.ipv6_verdict(observation(["1", "0", "1", "1", "1"], 0, 0)) == "unexpected"
  assert ra_service.ipv6_verdict({...observation(wanted, 1, 1), policy: false}) == "unexpected"
  assert ra_service.ipv6_verdict({...observation(wanted, 1, 1), enumerated: false}) == "unexpected"
  let text = ra_service.ipv6_report(observation(wanted, 1, 1))
  assert text == "ipv6=autoconfigured policy=installed sysctl=disable_ipv6:0,forwarding:0,accept_ra:1,autoconf:1,accept_ra_mtu:1 slaac=1 static=0 routes=1 mtu=1460 servers=1 search=1 enumerated=1 source=ra", text
}

test test_resolver_listener_is_an_optional_boot_longrun_with_notify [error] {
  let service = ra_service.service
  assert service.name == "ra-eth0"
  assert service.kind == "longrun"
  assert service.targets == ["boot"]
  assert service.readiness == "notify"
  assert service.restart.mode == "always"
  assert ! ("dependencies" in service.keys())
  assert ra_service.ra_argv() == ["xsh", "/usr/lib/laputa-net-ipv6/ra-resolver.xsh", "eth0"]
}

test test_package_policy_enables_router_advertisements_and_slaac [fs, error] {
  let lines = [
    line.trim()
    for line in p"packages/laputa-net-ipv6/ipv6.conf".read_text()?.split("\n")
    if ! line.trim().is_empty() and ! line.trim().starts_with("#")
  ]
  assert lines == [
    "net.ipv6.conf.all.disable_ipv6 = 0",
    "net.ipv6.conf.default.disable_ipv6 = 0",
    "net.ipv6.conf.all.forwarding = 0",
    "net.ipv6.conf.default.forwarding = 0",
    "net.ipv6.conf.all.accept_ra = 1",
    "net.ipv6.conf.default.accept_ra = 1",
    "net.ipv6.conf.all.autoconf = 1",
    "net.ipv6.conf.default.autoconf = 1",
    "net.ipv6.conf.default.accept_ra_mtu = 1",
    "net.ipv6.conf.default.use_tempaddr = 0",
  ], json.encode(lines)?
  for setting in ra_service.POLICY {
    assert f"net.ipv6.conf.default.{setting.key} = {setting.value}" in lines, setting.key
  }
}

test test_tailscale_no_longer_switches_ipv6_off [fs, error] {
  let recipe = p"packages/tailscale/PKGBUILD.xsh".read_text()?
  assert "sysctl.d" not in recipe
  assert "disable_ipv6" not in recipe
}

test test_firewall_admits_only_the_icmpv6_a_host_needs [fs, error] {
  let rules = [line.trim() for line in p"packages/crabtables/nftables.conf".read_text()?.split("\n")]
  assert "type filter hook input priority filter; policy drop;" in rules
  assert "meta l4proto icmpv6 accept" not in rules
  assert "tcp dport 22 accept" in rules
  assert "meta l4proto icmp accept" in rules
  assert "icmpv6 type { destination-unreachable, packet-too-big, time-exceeded, parameter-problem, echo-request } accept" in rules
  assert "icmpv6 type { nd-router-advert, nd-neighbor-solicit, nd-neighbor-advert } ip6 hoplimit 255 accept" in rules
  assert "icmpv6 type mld-listener-query ip6 saddr fe80::/10 accept" in rules
}

pure setting_keys(text: Str) -> List[Str] {
  [
    line.split("=")[0].trim()
    for line in text.split("\n")
    if line.trim() != "" and ! line.trim().starts_with("#")
  ]
}

test test_ipv6_is_on_only_where_the_firewall_is_installed [fs, error] {
  let recipe = p"packages/laputa-net/PKGBUILD.xsh".read_text()?
  assert "ra-eth0" not in recipe
  assert "laputa-net-ipv6" not in recipe
  let ipv6_recipe = p"packages/laputa-net-ipv6/PKGBUILD.xsh".read_text()?
  assert "export const runtime_only_deps = [\"xinit\", \"xsh\", \"laputa-net\", \"crabtables\"]" in ipv6_recipe
  assert "\"laputa-net-ipv6\"" not in installer_roots.installer_roots()
  assert "\"crabtables\"" not in installer_roots.installer_roots()
  assert "laputa-net" in installer_roots.installer_roots()
  assert "laputa-net-ipv6" in maintained.profile.package_roots
  assert "crabtables" in maintained.profile.package_roots
}

test test_the_autoconf_drop_in_overrides_every_key_of_the_ipv6_off_drop_in [fs, error] {
  assert "30-ipv6-autoconf.conf" > "20-ipv6.conf"
  let off = p"packages/laputa-net/ipv6.conf".read_text()?
  assert "net.ipv6.conf.all.disable_ipv6 = 1" in off
  assert "net.ipv6.conf.default.disable_ipv6 = 1" in off
  let on = setting_keys(p"packages/laputa-net-ipv6/ipv6.conf".read_text()?)
  for key in setting_keys(off) {
    assert key in on, key
  }
}

test test_solicitations_resume_after_a_lost_notification_even_with_servers_known [error] {
  assert ra.solicitation_wanted(true, false, false, 0)
  assert ! ra.solicitation_wanted(true, true, false, 0)
  assert ra.solicitation_wanted(true, true, true, 0)
  assert ra.solicitation_wanted(true, true, true, ra.SOLICITATIONS - 1)
  assert ! ra.solicitation_wanted(true, true, true, ra.SOLICITATIONS)
  assert ! ra.solicitation_wanted(true, false, false, ra.SOLICITATIONS)
  assert ! ra.solicitation_wanted(false, false, true, 0)
}

test test_the_listener_uses_the_dhcp_service_coordinator_layout [error] {
  let paths = dhcp_service.resolver_paths()
  let layout = ra.coordinator_layout(paths)
  let argv = dhcp_service.dhcp_argv()
  for pair in [["--run-dir", f"{layout.run_dir}"], ["--resolv-dir", f"{layout.destination_dir}"], ["--resolv-name", layout.destination], ["--static-file", f"{paths.static_file}"]] {
    let at = [index for index in range(argv.len() - 1) if argv[index] == pair[0]]
    assert at.len() == 1 and argv[at[0] + 1] == pair[1], pair[0]
  }
  assert layout.static_path == paths.static_file
  assert ra_service.CONTRIBUTION_FILE == fp"{paths.run_dir}/dns/{ra.contribution_interface("eth0")}.dns"
}

test test_a_stop_signal_withdraws_the_contribution_and_exits_zero [fs, process, time, env, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "ra-stop")?
  fp"{root}/run".mkdir()
  fp"{root}/etc".mkdir()
  let layout = {run_dir: fp"{root}/run", destination_dir: fp"{root}/etc", destination: "resolv.conf", static_path: null, lock_wait_ms: dhcp_dns.LOCK_WAIT_MS}
  let log = fp"{root}/listener.log"
  let argv = [ctx.xsh_bin.display(), p"tests/system/fixtures/ra-listener.xsh".display(), root.display()]
  let listener = spawn process.command_argv(ctx.xsh_bin, argv, stdout: log, stderr: fp"{root}/listener.err")?
  var waited = 0
  while ! ("withdrew the earlier contribution" in (log.read_text() ?? "")) and waited < 20000 {
    time.sleep(50ms)
    waited += 50
  }
  assert "withdrew the earlier contribution" in log.read_text()?, fp"{root}/listener.err".read_text() ?? ""
  let _ = dhcp_dns.update(layout, "lo.ra", {interface: "lo.ra", servers: ["2001:db8:6::53"], search: []})?
  assert "2001:db8:6::53" in fp"{root}/etc/resolv.conf".read_text()?
  process.kill(listener.pid, signal: "TERM")
  let done = process.wait_timeout([listener], 2s)?
  assert done != null, "the listener did not stop within ra-eth0's stop timeout"
  assert "2001:db8:6::53" not in fp"{root}/etc/resolv.conf".read_text()?
  assert ! fp"{root}/run/dns/lo.ra.dns".exists()?
  assert "stopping on TERM; withdrew the contribution: published" in log.read_text()?
}
