use lib.nl80211 as nl
use system.wifi_rsn as rsn
use system.wifi_station as station
use system.wifi_wpa_frame as frame
use system.wifi_wpa_handshake as handshake

const PEER = b"\x02\x00\x00\x00\x01\x00"
const ELEMENT = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"

test test_controlled_association [error] {
  let candidate = station.Candidate(ssid: b"home", bssid: PEER, frequency: 2412)
  let attrs = nl.parse_attrs(bytes.concat(rsn.association_attrs(3, candidate)?), 0)
  for flag in [68, 70, 204, 264] { assert nl.pick(attrs, flag) == b"" }
  assert nl.pick(attrs, 42) == ELEMENT
  assert nl.pick(attrs, 6) == PEER
  assert nl.pick_uint(attrs, 75) == 2
  assert nl.pick(attrs, 73) == b"\x04\xac\x0f\x00" and nl.pick(attrs, 74) == b"\x04\xac\x0f\x00"
  assert nl.pick(attrs, 76) == b"\x02\xac\x0f\x00"
  assert nl.pick(attrs, 66) == null
  for mode in [handshake.start(bytes.concat([bytes.zero(31)?, b"\x01"]), PEER, b"\x02\x00\x00\x00\x00\x00", bytes.concat([ELEMENT[..20], b"\xc0\x00"]))?.mode,
    handshake.start(bytes.concat([bytes.zero(31)?, b"\x01"]), PEER, b"\x02\x00\x00\x00\x00\x00", bytes.concat([ELEMENT[..19], b"\x06\xc0\x00"]))?.mode] {
    let protected = nl.parse_attrs(bytes.concat(rsn.association_attrs(3, candidate, mode)?), 0)
    assert nl.pick_uint(protected, 66) == 1 and nl.pick(protected, 42) == handshake.station_rsn(mode)
    assert nl.pick_uint(protected, 76) == (if mode == .Sha256Pmf { 1027078 } else { 1027074 })
  }
}

proc control_event(extra: Bytes) -> Result[Bytes, Error] {
  let attrs = bytes.concat([nl.attr_u32(3, 7)?, nl.attr(6, PEER)?, nl.attr_u16(102, 34958)?, nl.attr(51, b"frame")?, extra])
  bytes.concat([bytes.pack_le(attrs.len() + 20, 4)?, bytes.pack_le(27, 2)?, bytes.zero(10)?, b"\x81\x00\x00\x00", attrs])
}

test test_control_port_binding_and_encryption [error] {
  let clear = control_event(nl.attr_flag(103)?)?
  assert rsn.control_frame(0, clear, 27, 7, PEER) == rsn.ControlFrame(b"frame", false)
  assert rsn.control_frame(0, control_event(b"")?, 27, 7, PEER) == rsn.ControlFrame(b"frame", true)
  assert rsn.control_frame(1, clear, 27, 7, PEER) == null
  assert rsn.control_frame(0, clear, 27, 8, PEER) == null
  assert rsn.control_frame(0, clear, 28, 7, PEER) == null
  assert rsn.control_frame(0, clear, 27, 7, bytes.zero(6)?) == null
  assert rsn.control_frame(0, clear[..30], 27, 7, PEER) == null
  assert rsn.control_frame(0, control_event(nl.attr(51, b"duplicate")?)?, 27, 7, PEER) == null
  assert rsn.control_frame(0, control_event(nl.attr_u8(103, 0)?)?, 27, 7, PEER) == null
  assert rsn.control_frame(0, control_event(b"\x00\x00\x67\x00")?, 27, 7, PEER) == null
}

test test_reply_then_keys_then_authorization [error] {
  let initial = handshake.start(bytes.concat([bytes.zero(31)?, b"\x01"]), PEER, b"\x02\x00\x00\x00\x00\x00", ELEMENT)?
  let first = handshake.StationStep(next: initial, reply: b"message", reply_in_clear: true, pairwise: null, group: null, group_index: null, group_rsc: null, igtk: null, authorize: false)
  let proof = rsn.driver_requests(3, first)?
  assert proof.len() == 1 and proof[0].cmd == 129
  assert nl.pick(nl.parse_attrs(bytes.concat(proof[0].attrs), 0), 103) == b""
  assert rsn.driver_requests(3, {...first, authorize: true}) is Err(_)
  let final = {...first, pairwise: b"0123456789abcdef", group: b"fedcba9876543210", group_index: 2, group_rsc: b"123456", authorize: true}
  let requests = rsn.driver_requests(3, final)?
  assert [item.cmd for item in requests] == [129, 11, 11, 18]
  let pairwise = nl.parse_attrs(bytes.concat(requests[1].attrs), 0)
  assert nl.pick(pairwise, 6) == PEER and nl.pick_uint(pairwise, 8) == 0 and nl.pick(pairwise, 7) == final.pairwise
  let multicast = nl.parse_attrs(bytes.concat(requests[2].attrs), 0)
  assert nl.pick(multicast, 6) == null and nl.pick_uint(multicast, 8) == 2 and nl.pick(multicast, 7) == final.group
  assert nl.pick(multicast, 10) == b"123456"
  let flags = nl.parse_attrs(bytes.concat(requests[3].attrs), 0)
  assert nl.pick(flags, 6) == PEER and nl.pick(flags, 67) == b"\x02\x00\x00\x00\x02\x00\x00\x00"
  let renewal = rsn.driver_requests(3, {...final, pairwise: null, authorize: false, reply_in_clear: false})?
  assert [item.cmd for item in renewal] == [129, 11]
  assert nl.pick(nl.parse_attrs(bytes.concat(renewal[0].attrs), 0), 103) == null
}

test test_renewal_requires_distinct_owner_request_and_event_sockets [process, net, time, env, error] {
  let owner = nl.Client(fd: 11, family: 27)
  let request = nl.Client(fd: 12, family: 27)
  let events = nl.Client(fd: 13, family: 27)
  let interface = nl.Interface(name: "wlan0", index: 7, phy: 1)
  let state = handshake.start(bytes.concat([bytes.zero(31)?, b"\x01"]), PEER, b"\x02\x00\x00\x00\x00\x00", ELEMENT)?
  let link = rsn.Session(owner:, interface:, state:)
  assert rsn.renew(owner, events, link, 0) is Err(rsn.RsnError.SharedSocket {..})
  assert rsn.renew(request, owner, link, 0) is Err(rsn.RsnError.SharedSocket {..})
  assert rsn.renew(request, request, link, 0) is Err(rsn.RsnError.SharedSocket {..})
}
