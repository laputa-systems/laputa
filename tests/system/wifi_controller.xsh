use lib.nl80211 as nl
use profiles.qemu-workstation.usr.lib.laputa.wifi
use system.wifi_controller as ctl
use system.wifi_name as names
use system.wifi_pmf as pmf
use system.wifi_saved as saved
use system.wifi_wpa_handshake as wpa

const FIRST = b"\x02\x00\x00\x00\x01\x00"
const SECOND = b"\x02\x00\x00\x00\x02\x00"
const WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x0c\x00"
const SAE_WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x08\xcc\x00"

proc beacon(ap: Bytes, mbm: Int, ie: Bytes) -> Result[nl.Message, Error] {
  let attrs = bytes.concat([
    nl.attr(1, ap)?,
    nl.attr_u32(2, 2412)?,
    nl.attr_u16(5, if ie.is_empty() { 1 } else { 17 })?,
    nl.attr(6, bytes.concat([b"\x00\x04home", ie]))?,
    nl.attr_u32(7, 4294967296 + mbm)?,
    nl.attr_u32(10, 1)?,
  ])
  nl.Message(nl.CMD.new_scan_results, [nl.Attr(47, attrs)])
}

test test_scan_refuses_open_and_partial_security [error] {
  for ie in [b"", pmf.SAE_RSN, pmf.H2E, bytes.concat([WMM_RSN, pmf.H2E]), bytes.concat([wpa.STATION_RSN, b"\x00\x04home"])] {
    assert ctl.offer(beacon(FIRST, -4000, ie)?) == null
  }
}

test test_prefer_other_bss_after_loss_without_switching_suites [error] {
  let first = ctl.offer(beacon(FIRST, -4000, wpa.STATION_RSN)?)
  let second = ctl.offer(beacon(SECOND, -5500, WMM_RSN)?)
  let sae = ctl.offer(beacon(SECOND, -3500, bytes.concat([SAE_WMM_RSN, pmf.H2E]))?)
  guard first != null and second != null and sae != null else { fail "valid offers missed" }
  let psk = saved.Network(b"home", .Psk)
  assert first.signal == -40 and second.signal == -55
  assert ctl.select([sae, second, first], psk, []) == first
  assert ctl.select([first, sae, second], psk, [FIRST]) == second
  assert ctl.select([sae, second, first], psk, [FIRST]) == second
  assert ctl.select([first, sae], psk, [FIRST]) == first
  assert ctl.select([first, second], saved.Network(b"home", .Sae), [FIRST]) == null
  assert ctl.select([first, sae], saved.Network(b"home", .Sae), [FIRST]) == sae
  assert ctl.select([first], saved.Network(b"Home", .Psk), []) == null
}

test test_ordinary_access_points_are_listed [error] {
  for capabilities in [b"\x28\x00", b"\x80\x00", b"\x8c\x00", b"\x01\x00"] {
    let element = bytes.concat([wpa.STATION_RSN[..20], capabilities])
    let found = ctl.offer(beacon(FIRST, -4000, element)?)
    assert found != null and found.network.security == .Psk and found.candidate.rsn == element, capabilities.hex()
  }
  let explicit = bytes.concat([b"\x30\x1a", pmf.SAE_RSN[2..], b"\x00\x00\x00\x0f\xac\x06"])
  let secure = ctl.offer(beacon(FIRST, -4000, bytes.concat([explicit, pmf.H2E]))?)
  assert secure != null and secure.network.security == .Sae and secure.candidate.rsn == explicit
}

type Air = {ssid: Bytes, ap: Int, mbm: Int}

const SCAN_GROUP = 5
const MLME_GROUP = 6

proc on_air(item: Air) -> Result[Bytes, Error] {
  let elements = bytes.concat([b"\x00", bytes.pack_be(item.ssid.len(), 1)?, item.ssid, wpa.STATION_RSN])
  let bss = bytes.concat([
    nl.attr(1, bytes.concat([b"\x02\x00\x00\x00\x00", bytes.pack_be(item.ap, 1)?]))?, nl.attr_u32(2, 2412)?,
    nl.attr_u16(5, 17)?, nl.attr(6, elements)?, nl.attr_u32(7, 4294967296 + item.mbm)?, nl.attr_u32(10, 1)?,
  ])
  bytes.concat([bytes.from_ints([nl.CMD.new_scan_results, 0, 0, 0])?, nl.attr(47, bss)?])
}

# The access points a station asks the kernel to join, one for each retry, when every one of them refuses.
proc attempts(ctx: TestContext, name: Str, known: List[Bytes], air: List[Air], count: Int) [fs, process, net, env, time, error] -> Result[List[Int], Error] {
  let directory = test.temp_dir(ctx, name:)?
  directory.chmod(0o700)
  for ssid in known {
    let network = saved.Network(ssid, .Psk)
    saved.commit(directory, saved.prepare(directory, .Join(network, b"synthetic password"), [network])?)
  }
  let device = bytes.concat([bytes.from_ints([7, 0, 0, 0])?, nl.attr_u32(nl.ATTRS.ifindex, 1)?, nl.attr_u32(1, 0)?, nl.attr_str(4, "wlan0")?, nl.attr(nl.ATTRS.mac, SECOND)?])
  let groups = [nl.attr_nested(item.id, [nl.attr_str(1, item.name)?, nl.attr_u32(2, item.id)?])? for item in [{name: "scan", id: SCAN_GROUP}, {name: "mlme", id: MLME_GROUP}]]
  let family = bytes.concat([bytes.from_ints([1, 2, 0, 0])?, nl.attr_nested(7, groups)?])
  let done = bytes.concat([bytes.from_ints([nl.CMD.new_scan_results, 0, 0, 0])?, nl.attr_u32(nl.ATTRS.ifindex, 1)?])
  let fixture = test.temp_file(ctx, name: f"{name}.jsonl", contents: b"")?
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 16, replies: [{type: 16, payload: family.base64()}]},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_interface, replies: [{type: 28, payload: device.base64()}]},
    {op: "netlink_request", type: 28, cmd: nl.CMD.trigger_scan, replies: []},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: [{type: 28, payload: on_air(item)?.base64()} for item in air]},
    {op: "netlink_request", type: 28, cmd: 46, errno: 111},
    @[{op: "netlink_event", type: 28, group: SCAN_GROUP, payload: done.base64()} for _ in range(count)],
  ])?)
  let calls = test.temp_file(ctx, name: f"{name}.calls", contents: b"")?
  test.linux_fake(ctx, {netlink_fixture: fixture, log: calls})
  var c = ctl.open("wlan0", directory)?
  for _ in range(count) {
    c = ctl.tick({...c, retry: 1}, time.monotonic()?)?.controller
  }
  ctl.close(c)
  let sent = [json.get(json.decode(line)?, ["payload"])?.require(Str)?.base64_decode()? for line in calls.read_lines()? if "\"op\":\"netlink_request\"" in line]
  [(nl.pick(nl.parse_attrs(payload, 4), nl.ATTRS.mac) ?? b"").byte_at(5) ?? 0 for payload in sent if payload.byte_at(0) == 46]
}

test test_every_network_and_access_point_gets_its_turn [fs, process, net, env, time, error] { |ctx|
  let networks = [Air(b"cafe", ap: 3, mbm: -3000), Air(b"home", ap: 1, mbm: -4000), Air(b"work", ap: 2, mbm: -5000)]
  assert attempts(ctx, "networks", [b"cafe", b"work", b"home"], networks, 6)? == [1, 2, 3, 1, 2, 3]
  let points = [Air(b"home", ap: 3, mbm: -6000), Air(b"home", ap: 1, mbm: -4000), Air(b"home", ap: 2, mbm: -5000)]
  assert attempts(ctx, "points", [b"home"], points, 6)? == [1, 2, 3, 1, 2, 3]
  let both = [Air(b"home", ap: 1, mbm: -4000), Air(b"home", ap: 3, mbm: -5000), Air(b"work", ap: 2, mbm: -6000)]
  assert attempts(ctx, "both", [b"work", b"home"], both, 6)? == [1, 2, 3, 1, 2, 3], "another access point of a network that failed waits for the other networks"
}

test test_public_ssid_rules [error] {
  for name in ["", "6c6162", "6C6162", "6162ff", "00", "20", "61e2808b62", "c3a9", "61".repeat(32)?, "61".repeat(33)?] {
    assert names.name_of(name) == wifi.name_of(name)
    if let text = names.name_of(name) { assert names.hex_of(text)? == name }
  }
}

test test_a_replaced_interface_ends_the_station [fs, process, net, error] { |ctx|
  let calls = test.temp_file(ctx, name: "calls", contents: b"")?
  test.linux_fake(ctx, {log: calls})
  let index = p"/sys/class/net/lo/ifindex".read_text()?.trim() as Int
  let c = ctl.Controller(client: nl.Client(fd: -1, family: 0), events: nl.Client(fd: -2, family: 0), interface: nl.Interface(name: "lo", index:, phy: 1), directory: p"/", link: null, avoid: [], retry: 0)
  ctl.attend(c)
  assert "link_up" in calls.read_text()?
  assert ctl.attend({...c, interface: nl.Interface(name: "lo", index: index + 1, phy: 1)}) is Err(_)
  assert ctl.attend({...c, interface: nl.Interface(name: "absent0", index:, phy: 1)}) is Err(_)
}

test test_idle_empty_store_does_not_scan_and_corruption_is_reported [fs, process, net, env, time, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "empty")?
  directory.chmod(0o700)
  let interface = nl.Interface(name: "fixture", index: 1, phy: 1)
  let c = ctl.Controller(client: nl.Client(fd: -1, family: 0), events: nl.Client(fd: -2, family: 0), interface:, directory:, link: null, avoid: [], retry: 0)
  let now = time.monotonic()?
  let idle = ctl.tick(c, now)?
  assert idle.ok and ctl.current(idle.controller) == null and idle.controller.retry > now
  assert ctl.tick(idle.controller, now)? == idle
  fp"{directory}/networks".write("invalid", mode: 0o600)
  let failed = ctl.tick(c, now)?
  assert ! failed.ok and ctl.current(failed.controller) == null and failed.controller.retry > now
  assert saved.networks(directory) is Err(saved.SavedError.InvalidStore)
}
