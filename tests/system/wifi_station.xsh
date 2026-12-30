use system.wifi_station as station
use lib.nl80211 as nl

proc message_fields(bssid: Bytes, frequency: Bytes, age: Bytes, capability: Int, elements: Bytes) -> Result[nl.Message, Error] {
  let bss = bytes.concat([
    nl.attr(1, bssid)?,
    nl.attr(2, frequency)?,
    nl.attr_u16(5, capability)?,
    nl.attr(6, elements)?,
    nl.attr(10, age)?,
  ])
  nl.Message(cmd: nl.CMD.new_scan_results, attrs: [nl.Attr(kind: 47, data: bss)])
}

proc message(capability: Int, elements: Bytes) -> Result[nl.Message, Error] {
  message_fields(b"\x02\x00\x00\x00\x01\x00", b"\x6c\x09\x00\x00", b"\x0a\x00\x00\x00", capability, elements)
}

test test_open_candidate_rejects_protected_or_malformed_advertisements [error] {
  let open = b"\x00\x04home"
  let selected = station.open_candidate(message(1, open)?, bytes.from_text("home"))
  assert selected != null and selected.frequency == 2412 and selected.bssid == b"\x02\x00\x00\x00\x01\x00"
  assert station.open_candidate(message(17, open)?, bytes.from_text("home")) == null
  assert station.open_candidate(message(1, bytes.concat([open, b"\x30\x00"]))?, bytes.from_text("home")) == null
  assert station.open_candidate(message(1, bytes.concat([open, b"\xdd\x04\x00\x50\xf2\x01"]))?, bytes.from_text("home")) == null
  assert station.open_candidate(message(1, bytes.concat([open, b"\x00\x04home"]))?, bytes.from_text("home")) == null
  assert station.open_candidate(message(1, bytes.concat([open, b"\x01\x02\x01"]))?, bytes.from_text("home")) == null
  assert station.open_candidate(message(1, open)?, bytes.from_text("other")) == null
  assert station.open_candidate(message_fields(b"\x00\x00\x00\x00\x00\x00", b"\x6c\x09\x00\x00", b"\x0a\x00\x00\x00", 1, open)?, bytes.from_text("home")) == null
  assert station.open_candidate(message_fields(b"\x02\x00\x00\x00\x01\x00", b"\x6c", b"\x0a\x00\x00\x00", 1, open)?, bytes.from_text("home")) == null
  assert station.open_candidate(message_fields(b"\x02\x00\x00\x00\x01\x00", b"\x6c\x09\x00\x00", b"\x0a", 1, open)?, bytes.from_text("home")) == null
}

test test_a_scan_drops_what_the_kernel_saw_before_it [fs, process, net, time, error] { |ctx|
  let own = nl.attr_u32(nl.ATTRS.ifindex, 1)?
  let fixture = test.temp_file(ctx, name: "scan.jsonl", contents: b"")?
  fixture.write(json.encode_lines([
    {op: "genl_family", name: "nl80211", id: 28},
    {op: "netlink_request", type: 28, cmd: nl.CMD.trigger_scan, replies: []},
    {op: "netlink_request", type: 28, cmd: nl.CMD.get_scan, replies: []},
    {op: "netlink_event", type: 28, payload: bytes.concat([bytes.from_ints([nl.CMD.new_scan_results, 0, 0, 0])?, own]).base64()},
  ])?)
  let calls = test.temp_file(ctx, name: "calls", contents: b"")?
  test.linux_fake(ctx, {netlink_fixture: fixture, log: calls})
  let client = nl.connect()?
  let events = nl.connect()?
  assert station.scan_results(client, events, nl.Interface(name: "wlan0", index: 1, phy: 1))?.is_empty()
  nl.disconnect(client)
  nl.disconnect(events)
  let sent = [json.get(json.decode(line)?, ["payload"])?.require(Str)?.base64_decode()? for line in calls.read_lines()? if "\"op\":\"netlink_request\"" in line]
  assert sent.len() == 2 and b"\x08\x00\x9e\x00\x02\x00\x00\x00" in sent[0]
}

test test_station_requires_separate_event_socket [process, net, time, error] {
  let client = nl.Client(fd: 1, family: 1)
  let interface = nl.Interface(name: "wlan0", index: 1, phy: 1)
  let candidate = station.Candidate(ssid: b"home", bssid: b"\x02\x00\x00\x00\x01\x00", frequency: 2412)
  assert station.join(client, client, interface, candidate) is Err(_)
  assert station.wait_disconnected(client, client, interface, candidate.bssid) is Err(_)
}

test test_rsn_requires_private_network_with_exact_unique_element [error] {
  let ssid = b"\x00\x04home"
  let rsn = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"
  let private = bytes.concat([ssid, rsn])
  assert station.rsn_candidate(message(17, private)?, b"home", rsn) != null
  assert station.open_candidate(message(17, private)?, b"home") == null
  assert station.rsn_candidate(message(1, private)?, b"home", rsn) == null
  assert station.rsn_candidate(message(17, ssid)?, b"home", rsn) == null
  assert station.rsn_candidate(message(17, private)?, b"other", rsn) == null
  for extra in [rsn, b"\xf4\x01\x00", b"\xdd\x04\x00\x50\xf2\x01", b"\x00"] {
    assert station.rsn_candidate(message(17, bytes.concat([private, extra]))?, b"home", rsn) == null
  }
  let other = bytes.concat([ssid, rsn[..19], b"\x01\x00\x00"])
  assert station.rsn_candidate(message(17, other)?, b"home", rsn) == null
}
