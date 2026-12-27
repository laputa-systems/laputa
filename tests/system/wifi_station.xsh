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

test test_station_requires_separate_event_socket [process, net, time, error] {
  let client = nl.Client(fd: 1, family: 1)
  let interface = nl.Interface(name: "wlan0", index: 1, phy: 1)
  let candidate = station.Candidate(ssid: b"home", bssid: b"\x02\x00\x00\x00\x01\x00", frequency: 2412)
  assert station.join(client, client, interface, candidate) is Err(_)
  assert station.wait_disconnected(client, client, interface, candidate.bssid) is Err(_)
}
