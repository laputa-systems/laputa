##! Explicit open-network station operations over nl80211; the owner socket must stay open.
use lib.nl80211 as nl

const BSS = 47
const BSS_BSSID = 1
const BSS_FREQUENCY = 2
const BSS_CAPABILITY = 5
const BSS_ELEMENTS = 6
const BSS_STATUS = 9
const BSS_AGE = 10
const CMD_CONNECT = 46
const CMD_DISCONNECT = 48
const ATTR_SSID = 52
const ATTR_AUTH_TYPE = 53
const ATTR_REASON = 54
const ATTR_SOCKET_OWNER = 204

## Association failures distinguished from transport errors.
export error StationError = AssociationTimeout(message: Str)

## One recently observed open access point.
export type Candidate = {ssid: Bytes, bssid: Bytes, frequency: Int}

pure valid_attributes(data: Bytes) -> Bool {
  var offset = 0
  while offset < data.len() {
    return false when offset + 4 > data.len()
    let length = nl.uint(data.slice(offset, 2))
    return false when length < 4 or offset + length > data.len()
    offset += (length + 3) / 4 * 4
  }
  offset == data.len()
}

## Returns a recent open BSS matching the exact SSID bytes, or null.
export pure open_candidate(message: nl.Message, wanted: Bytes) -> Candidate? {
  return null when wanted.is_empty() or wanted.len() > 32
  let raw = nl.pick(message.attrs, BSS)
  return null when raw == null or ! valid_attributes(raw)
  let attrs = nl.parse_attrs(raw, 0)
  for kind in [BSS_BSSID, BSS_FREQUENCY, BSS_CAPABILITY, BSS_AGE, BSS_ELEMENTS] {
    return null when [item for item in attrs if item.kind == kind].len() != 1
  }
  let bssid = nl.pick(attrs, BSS_BSSID)
  let freq_bytes = nl.pick(attrs, BSS_FREQUENCY)
  let cap = nl.pick(attrs, BSS_CAPABILITY)
  let age_bytes = nl.pick(attrs, BSS_AGE)
  let elements = nl.pick(attrs, BSS_ELEMENTS)
  return null when bssid == null or bssid.len() != 6 or bssid == b"\x00\x00\x00\x00\x00\x00" or (bssid.byte_at(0) ?? 1).bit_and(1) != 0
  return null when freq_bytes == null or freq_bytes.len() != 4 or cap == null or cap.len() != 2 or nl.uint(cap).bit_and(16) != 0
  return null when age_bytes == null or age_bytes.len() != 4 or nl.uint(age_bytes) > 15000 or elements == null
  let freq = nl.uint(freq_bytes)
  return null when freq <= 0
  var offset = 0
  var ssid = null
  while offset < elements.len() {
    return null when offset + 2 > elements.len()
    let kind = elements.byte_at(offset) ?? 0
    let length = elements.byte_at(offset + 1) ?? 0
    return null when offset + 2 + length > elements.len()
    let body = elements[offset + 2..offset + 2 + length]
    if kind == 0 {
      return null when ssid != null
      ssid = body
    }
    return null when kind == 48 or kind == 244
    if kind == 221 and body.len() >= 4 {
      return null when body[..4] == b"\x00\x50\xf2\x01" or body[..4] == b"\x50\x6f\x9a\x1c"
    }
    offset += 2 + length
  }
  return null when ssid == null or ssid != wanted
  Candidate(ssid: wanted, bssid:, frequency: freq)
}

## Builds the open association attributes for one interface and BSS.
export proc connect_attrs(index: Int, candidate: Candidate) [error] -> Result[List[Bytes], Error] {
  [nl.attr_u32(nl.ATTRS.ifindex, index)?, nl.attr(ATTR_SSID, candidate.ssid)?,
   nl.attr(nl.ATTRS.mac, candidate.bssid)?, nl.attr_u32(nl.ATTRS.freq, candidate.frequency)?,
   nl.attr_u32(ATTR_AUTH_TYPE, 0)?, nl.attr_flag(ATTR_SOCKET_OWNER)?]
}

## Scans until completion and returns a matching open BSS, or null if absent.
export proc scan(client: nl.Client, events: nl.Client, interface: nl.Interface, wanted: Bytes) [process, net, time, error] -> Result[Candidate?, Error] {
  let request = nl.ScanRequest(ssids: [], freqs: [], elements: b"", duration: null, mandatory: false, flags: 0, passive: false)
  let _ = nl.request(client, nl.CMD.trigger_scan, nl.scan_attrs(interface.index, request)?)?
  let deadline = time.monotonic()? + 30000000000
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd: events.fd, events: ["readable"]}], 500ms)?
    continue when ready.is_empty()
    let event = nl.receive_event(events)?
    continue when event == null or nl.pick_uint(event.attrs, nl.ATTRS.ifindex) != interface.index
    fail "wireless scan aborted" when event.cmd == nl.CMD.scan_aborted
    if event.cmd == nl.CMD.new_scan_results {
      let results = nl.request(client, nl.CMD.get_scan, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?], dump: true)?
      for message in results {
        let candidate = open_candidate(message, wanted)
        return candidate when candidate != null
      }
      return null
    }
  }
  fail "wireless scan timed out"
}

## Reports whether the interface is associated with this BSSID.
export proc associated(client: nl.Client, interface: nl.Interface, bssid: Bytes) [process, error] -> Result[Bool, Error] {
  let results = nl.request(client, nl.CMD.get_scan, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?], dump: true)?
  for message in results {
    let raw = nl.pick(message.attrs, BSS)
    continue when raw == null or ! valid_attributes(raw)
    let attrs = nl.parse_attrs(raw, 0)
    return true when nl.pick(attrs, BSS_BSSID) == bssid and nl.pick_uint(attrs, BSS_STATUS) == 1
  }
  false
}

pure contains_candidate(results: List[nl.Message], candidate: Candidate) -> Bool {
  for message in results {
    return true when open_candidate(message, candidate.ssid) == candidate
  }
  false
}

## Associates with the selected open BSS. The caller owns the client socket and must close it on failure or cancellation. The separate event socket must already subscribe to the mlme multicast group.
export proc join(client: nl.Client, events: nl.Client, interface: nl.Interface, candidate: Candidate) [process, net, time, error] -> Result[Unit, Error] {
  guard client.fd != events.fd else { fail "station events need a separate socket" }
  let results = nl.request(client, nl.CMD.get_scan, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?], dump: true)?
  guard contains_candidate(results, candidate) else { fail "the selected open access point is no longer in the scan results" }
  let _ = nl.request(client, CMD_CONNECT, connect_attrs(interface.index, candidate)?)?
  let deadline = time.monotonic()? + 30000000000
  return when associated(client, interface, candidate.bssid)
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd: events.fd, events: ["readable"]}], 500ms)?
    if ! ready.is_empty() {
      let _ = nl.receive_event(events)?
      return when associated(client, interface, candidate.bssid)
    }
  }
  return when associated(client, interface, candidate.bssid)
  Err(StationError.AssociationTimeout("wireless association timed out"))
}

## Waits for an association to end. The separate event socket must already subscribe to the mlme multicast group.
export proc wait_disconnected(client: nl.Client, events: nl.Client, interface: nl.Interface, bssid: Bytes) [process, net, time, error] -> Result[Unit, Error] {
  guard client.fd != events.fd else { fail "station events need a separate socket" }
  let deadline = time.monotonic()? + 10000000000
  return unless associated(client, interface, bssid)
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd: events.fd, events: ["readable"]}], 500ms)?
    if ! ready.is_empty() {
      let _ = nl.receive_event(events)?
      return unless associated(client, interface, bssid)
    }
  }
  return unless associated(client, interface, bssid)
  fail "wireless disconnect timed out"
}

## Requests disconnection and waits until the association is gone. The event socket must already subscribe to the mlme multicast group.
export proc leave(client: nl.Client, events: nl.Client, interface: nl.Interface, candidate: Candidate) [process, net, time, error] -> Result[Unit, Error] {
  let _ = nl.request(client, CMD_DISCONNECT, [nl.attr_u32(nl.ATTRS.ifindex, interface.index)?, nl.attr_u16(ATTR_REASON, 3)?])?
  wait_disconnected(client, events, interface, candidate.bssid)
}
