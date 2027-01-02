use lib.nl80211 as nl
use system.wifi_controller as ctl
use system.wifi_pmf as pmf
use system.wifi_rsn as rsn
use system.wifi_sae as sae
use system.wifi_saved as saved
use system.wifi_station as station
use system.wifi_wpa_frame as frame
use system.wifi_wpa_handshake as handshake
use system.wifi_wpa_keys as keys

const AP = b"\x02\x00\x00\x00\x00\x00"
const LOCAL = b"\x02\x00\x00\x00\x01\x00"

type Sockets = {owner: nl.Client, client: nl.Client, events: nl.Client}

proc control_event(payload: Bytes, encrypted: Bool) -> Result[Record, Error] {
  let attrs = [nl.attr_u32(nl.ATTRS.ifindex, 7)?, nl.attr(nl.ATTRS.mac, AP)?, nl.attr_u16(102, 34958)?, nl.attr(51, payload)?]
  let clear = if encrypted { b"" } else { nl.attr_flag(103)? }
  {op: "netlink_event", type: 28, payload: bytes.concat([bytes.from_ints([129, 0, 0, 0])?, @attrs, clear]).base64()}
}

# Sockets of a station which is associated and has received GENUINE after frames that anyone in range could have sent.
proc attacked(ctx: TestContext, genuine: Bytes) -> Result[Sockets, Error] {
  let bss = bytes.concat([nl.attr(1, AP)?, nl.attr_u32(9, 1)?])
  let associated = bytes.concat([bytes.from_ints([nl.CMD.new_scan_results, 0, 0, 0])?, nl.attr(47, bss)?])
  let replayed = bytes.concat([genuine[..9], bytes.zero(8)?, genuine[17..]])
  let start = bytes.concat([b"\x02\x03\x00\x5f\x02\x00\x8a\x00\x10", b"\xff\xff\xff\xff\xff\xff\xff\xff", b"5".repeat(32)?, bytes.zero(50)?])
  let sae_start = bytes.concat([start[..6], b"\x88", start[7..]])
  let forged = bytes.concat([genuine[..81], b"5".repeat(16)?, genuine[97..]])
  let fixture = test.temp_file(ctx, name: "attack.jsonl", contents: b"")?
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: [{type: 28, payload: associated.base64()}]},
    {op: "netlink_request", type: 28, cmd: 129, replies: []},
    {op: "netlink_request", type: 28, cmd: 11, replies: []},
    @[control_event(item, false)? for item in [b"malformed", replayed, start, sae_start, forged, genuine[..98]]],
    @[control_event(item, true)? for item in [b"malformed", replayed, forged, genuine[..98]]],
    control_event(genuine, true)?,
  ])?)
  test.linux_fake(ctx, {netlink_fixture: fixture})
  Sockets(owner: nl.connect()?, client: nl.connect()?, events: nl.connect()?)
}

proc link_state(ptk: keys.PairwiseKeys) -> handshake.StationState {
  handshake.StationState(pmk: b"1".repeat(32)?, authenticator: AP, station: LOCAL, rsn: handshake.STATION_RSN, mode: .Legacy, snonce: null, last_snonce: b"2".repeat(32)?, confirmed: ptk, anonce: b"3".repeat(32)?, replay: bytes.pack_be(3, 8)?, installed_tk: ptk.tk, installed_gtk: b"4".repeat(16)?, installed_igtk: null, authorized: true)
}

test test_a_wpa2_link_survives_frames_from_anyone_in_range [fs, process, net, env, time, error] { |ctx|
  let ptk = keys.PairwiseKeys(kck: b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", kek: b"\xde\x24\xe1\x1d\x72\xbc\x87\x57\x92\x4e\x4e\xda\x89\x29\x52\x0f", tk: b"6".repeat(16)?)
  let wrapped = b"\x18\xf8\xda\xba\x1c\xdf\x21\x9c\x25\x0f\xf7\x19\xd5\x3b\xd3\x05\xd2\xb9\x9e\x29\xef\xc5\x53\xe4\x4a\xb4\xd3\x2c\xa7\x08\x00\x23"
  let rotation = keys.sign_response(ptk.kck, bytes.concat([b"\x02\x03\x00\x7f\x02\x13\x82\x00\x00", bytes.pack_be(4, 8)?, bytes.zero(80)?, b"\x00\x20", wrapped]))?
  let sockets = attacked(ctx, rotation)?
  let session = rsn.Session(owner: sockets.owner, interface: nl.Interface(name: "wlan0", index: 7, phy: 1), state: link_state(ptk))
  let renewed = rsn.renew(sockets.client, sockets.events, session, time.monotonic()? + 10000000000)?
  assert renewed.change == .GroupKey
  assert renewed.session.state == {...session.state, replay: bytes.pack_be(4, 8)?, installed_gtk: b"\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20"}
}

test test_a_wpa3_link_survives_frames_from_anyone_in_range [fs, process, net, env, time, error] { |ctx|
  let ptk = keys.PairwiseKeys(kck: b"\xbd\xa3\xc7\x0e\xb9\xe9\xd3\xb1\x21\xf0\x50\xd0\x16\xc4\x77\x40", kek: b"\xa8\xbb\xd2\xb6\x42\x3e\xb5\x06\x0c\x6a\x28\x76\xe8\xca\xfd\xa3", tk: b"6".repeat(16)?)
  let wrapped = b"\xee\x93\x2e\x4f\xe5\x76\x4b\x58\x2b\x44\xdf\xf7\x86\x00\x1f\xab\x30\x78\xf0\xfe\x2c\x72\x8e\xc6\x27\xe0\xd0\x21\xf0\x4d\x5b\x94"
  let unsigned = bytes.concat([b"\x02\x03\x00\x7f\x02\x13\x80\x00\x00", bytes.pack_be(4, 8)?, bytes.zero(80)?, b"\x00\x20", wrapped])
  let rotation = bytes.concat([unsigned[..81], crypto.aes128_cmac(ptk.kck, unsigned)?, unsigned[97..]])
  let sockets = attacked(ctx, rotation)?
  let igtk = frame.ManagementKey(index: 4, ipn: bytes.zero(6)?, key: b"7".repeat(16)?)
  let installed = pmf.Installed(ptk:, anonce: b"3".repeat(32)?, snonce: b"2".repeat(32)?, replay: bytes.pack_be(3, 8)?, gtk: b"4".repeat(16)?, index: 1, igtk:)
  let state = pmf.State(pmk: b"1".repeat(32)?, pmkid: b"0".repeat(16)?, ap: AP, local: LOCAL, observed: pmf.SAE_RSN, pending: null, installed:)
  let session = sae.Session(owner: sockets.owner, interface: nl.Interface(name: "wlan0", index: 7, phy: 1), state:)
  let renewed = sae.renew(sockets.client, sockets.events, session, time.monotonic()? + 10000000000)?
  assert renewed.change == .GroupKey
  assert renewed.session.state == {...state, installed: {...installed, replay: bytes.pack_be(4, 8)?, gtk: b"f".repeat(16)?, index: 2}}
}

# An overflow and a renewal arrive on the live link before the scan notification.
test test_group_renewal_and_event_overflow_during_a_scan [fs, process, net, env, time, error] { |ctx|
  let ptk = keys.PairwiseKeys(kck: b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", kek: b"\xde\x24\xe1\x1d\x72\xbc\x87\x57\x92\x4e\x4e\xda\x89\x29\x52\x0f", tk: b"6".repeat(16)?)
  let wrapped = b"\x18\xf8\xda\xba\x1c\xdf\x21\x9c\x25\x0f\xf7\x19\xd5\x3b\xd3\x05\xd2\xb9\x9e\x29\xef\xc5\x53\xe4\x4a\xb4\xd3\x2c\xa7\x08\x00\x23"
  let rotation = keys.sign_response(ptk.kck, bytes.concat([b"\x02\x03\x00\x7f\x02\x13\x82\x00\x00", bytes.pack_be(4, 8)?, bytes.zero(80)?, b"\x00\x20", wrapped]))?
  let bss = bytes.concat([nl.attr(1, AP)?, nl.attr_u32(9, 1)?])
  let associated = bytes.concat([b"\x22\x00\x00\x00", nl.attr(47, bss)?])
  let groups = nl.attr_nested(5, [nl.attr_str(1, "scan")?, nl.attr_u32(2, 5)?])?
  let family = bytes.concat([b"\x01\x02\x00\x00", nl.attr_nested(7, [groups])?])
  let done = bytes.concat([bytes.from_ints([nl.CMD.new_scan_results, 0, 0, 0])?, nl.attr_u32(nl.ATTRS.ifindex, 7)?])
  let attrs = [nl.attr_u32(nl.ATTRS.ifindex, 7)?, nl.attr(nl.ATTRS.mac, AP)?, nl.attr_u16(102, 34958)?, nl.attr(51, rotation)?]
  let fixture = test.temp_file(ctx, name: "pending-scan.jsonl", contents: b"")?
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 16, replies: [{type: 16, payload: family.base64()}]},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: [{type: 28, payload: associated.base64()}]},
    {op: "netlink_request", type: 28, cmd: nl.CMD.trigger_scan, replies: []},
    {op: "netlink_request", type: 28, cmd: 129, replies: []},
    {op: "netlink_request", type: 28, cmd: 11, replies: []},
    {op: "netlink_event", type: 28, group: 6, errno: 105},
    {op: "netlink_event", type: 28, group: 5, payload: done.base64()},
    {op: "netlink_event", type: 28, payload: bytes.concat([b"\x81\x00\x00\x00", @attrs]).base64()},
  ])?)
  test.linux_fake(ctx, {netlink_fixture: fixture})
  let owner = nl.connect()?
  let client = nl.connect()?
  let events = nl.connect()?
  nl.subscribe(events, 6)
  let interface = nl.Interface(name: "wlan0", index: 7, phy: 1)
  let candidate = station.Candidate(ssid: b"home", bssid: AP, frequency: 2412)
  let offer = ctl.Offer(network: saved.Network(b"home", .Psk), candidate: rsn.ProtectedCandidate(candidate, handshake.STATION_RSN), signal: -40)
  let session = rsn.Session(owner:, interface:, state: link_state(ptk))
  let c = ctl.Controller(client:, events:, interface:, directory: ctx.temp_root, link: ctl.Link(offer, .Psk(session), time.monotonic()? + 10000000000), avoid: [], retry: 0)
  let scanned = ctl.scan(c)?
  defer { ctl.close(scanned.controller) }
  assert scanned.offers != null and scanned.controller.link != null
  match scanned.controller.link.session {
    ctl.Psk(updated) => {
      assert updated.state.replay == bytes.pack_be(4, 8)?
      assert updated.state.installed_gtk == b"\x11\x12\x13\x14\x15\x16\x17\x18\x19\x1a\x1b\x1c\x1d\x1e\x1f\x20"
    }
    ctl.Sae(_) => { fail "unexpected session" }
  }
}

test test_idle_link_checks_association_only_at_slow_deadline [fs, process, net, env, time, error] { |ctx|
  let bss = bytes.concat([nl.attr(1, AP)?, nl.attr_u32(9, 1)?])
  let associated = bytes.concat([b"\x22\x00\x00\x00", nl.attr(47, bss)?])
  let fixture = test.temp_file(ctx, name: "idle-link.jsonl", contents: b"")?
  let healthy = json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: [{type: 28, payload: associated.base64()}]},
  ])?
  fixture.write(healthy)
  let calls = test.temp_file(ctx, name: "idle-link.calls", contents: b"")?
  test.linux_fake(ctx, {netlink_fixture: fixture, log: calls})
  let owner = nl.connect()?
  let client = nl.connect()?
  let events = nl.connect()?
  let interface = nl.Interface(name: "wlan0", index: 7, phy: 1)
  let ptk = keys.PairwiseKeys(kck: b"1".repeat(16)?, kek: b"2".repeat(16)?, tk: b"3".repeat(16)?)
  let session = rsn.Session(owner:, interface:, state: link_state(ptk))
  let candidate = station.Candidate(ssid: b"home", bssid: AP, frequency: 2412)
  let offer = ctl.Offer(network: saved.Network(b"home", .Psk), candidate: rsn.ProtectedCandidate(candidate, handshake.STATION_RSN), signal: -40)
  let link = ctl.Link(offer, .Psk(session), time.monotonic()? + 10000000000)
  var c = ctl.Controller(client:, events:, interface:, directory: ctx.temp_root, link:, avoid: [], retry: 0)
  for _ in range(20) { c = ctl.tick(c, time.monotonic()?)?.controller }
  assert c.link != null and "netlink_request" not in calls.read_text()?
  c = ctl.tick({...c, link: {...link, next_check: 0}}, time.monotonic()?)?.controller
  assert c.link != null and c.link.next_check > time.monotonic()?
  let requests = [line for line in calls.read_lines()? if "netlink_request" in line]
  assert requests.len() == 1
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, errno: 16},
  ])?)
  let busy = ctl.tick({...c, link: {...link, next_check: 0}}, time.monotonic()?)?
  assert busy.ok and busy.controller.link != null, "a query that fails is not a lost link"
  assert busy.controller.link.next_check < time.monotonic()? + 2000000000
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: []},
  ])?)
  let active = c.link
  let lost = ctl.tick({...c, link: {...active, next_check: 0}}, time.monotonic()?)?
  assert ! lost.ok and lost.controller.link == null
  ctl.close(lost.controller)
}
