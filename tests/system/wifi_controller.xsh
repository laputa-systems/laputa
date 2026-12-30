use lib.nl80211 as nl
use profiles.qemu-workstation.usr.lib.laputa.wifi
use system.wifi_controller as ctl
use system.wifi_name as names
use system.wifi_pmf as pmf
use system.wifi_saved as saved
use system.wifi_wpa_handshake as wpa

const FIRST = b"\x02\x00\x00\x00\x01\x00"
const SECOND = b"\x02\x00\x00\x00\x02\x00"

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
  for ie in [b"", pmf.SAE_RSN, pmf.H2E, bytes.concat([wpa.WMM_RSN, pmf.H2E]), bytes.concat([wpa.STATION_RSN, b"\x00\x04home"])] {
    assert ctl.offer(beacon(FIRST, -4000, ie)?) == null
  }
}

test test_prefer_other_bss_after_loss_without_switching_suites [error] {
  let first = ctl.offer(beacon(FIRST, -4000, wpa.STATION_RSN)?)
  let second = ctl.offer(beacon(SECOND, -5500, wpa.WMM_RSN)?)
  let sae = ctl.offer(beacon(SECOND, -3500, bytes.concat([pmf.SAE_WMM_RSN, pmf.H2E]))?)
  guard first != null and second != null and sae != null else { fail "valid offers missed" }
  let psk = saved.Network(b"home", .Psk)
  assert first.signal == -40 and second.signal == -55
  assert ctl.select([sae, second, first], psk, null) == first
  assert ctl.select([first, sae, second], psk, FIRST) == second
  assert ctl.select([sae, second, first], psk, FIRST) == second
  assert ctl.select([first, sae], psk, FIRST) == first
  assert ctl.select([first, second], saved.Network(b"home", .Sae), FIRST) == null
  assert ctl.select([first, sae], saved.Network(b"home", .Sae), FIRST) == sae
  assert ctl.select([first], saved.Network(b"Home", .Psk), null) == null
}

test test_a_network_that_failed_leaves_the_others_their_turn [error] {
  let home = ctl.offer(beacon(FIRST, -4000, wpa.STATION_RSN)?)
  guard home != null else { fail "valid offer missed" }
  let candidate = home.candidate
  let again = {...home, candidate: {...candidate, network: {...candidate.network, bssid: SECOND}}}
  let work = {...again, network: saved.Network(b"work", .Psk)}
  assert ctl.untried([home, work], FIRST) == [work.network]
  assert ctl.untried([home, again], FIRST) == [], "another access point of the network that failed"
  assert ctl.untried([work], FIRST) == [work.network]
}

test test_public_ssid_rules_and_private_wire_requests [error] {
  for name in ["", "6c6162", "6C6162", "6162ff", "00", "20", "61e2808b62", "c3a9", "61".repeat(32)?, "61".repeat(33)?] {
    assert names.name_of(name) == wifi.name_of(name)
    if let text = names.name_of(name) { assert names.hex_of(text)? == name }
  }
  assert saved.decode_request(b"{\"request\":\"restart\"}")? == .Restart
  assert saved.decode_request(bytes.zero(513)?) is Err(saved.SavedError.BadRequest)
}

test test_idle_empty_store_does_not_scan_and_corruption_is_reported [fs, process, net, env, time, error] { |ctx|
  let directory = test.temp_dir(ctx, name: "empty")?
  directory.chmod(0o700)
  let interface = nl.Interface(name: "fixture", index: 1, phy: 1)
  let c = ctl.Controller(client: nl.Client(fd: -1, family: 0), events: nl.Client(fd: -2, family: 0), interface:, directory:, link: null, avoid: null, retry: 0)
  let now = time.monotonic()?
  let idle = ctl.tick(c, now)?
  assert idle.ok and ctl.current(idle.controller) == null and idle.controller.retry > now
  assert ctl.tick(idle.controller, now)? == idle
  fp"{directory}/networks".write("invalid", mode: 0o600)
  let failed = ctl.tick(c, now)?
  assert ! failed.ok and ctl.current(failed.controller) == null and failed.controller.retry > now
  assert saved.networks(directory) is Err(saved.SavedError.InvalidStore)
}
