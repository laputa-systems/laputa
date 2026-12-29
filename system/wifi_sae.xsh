##! Experimental mac80211 SAE group 19 station with mandatory H2E and PMF.
use lib.nl80211 as nl
use system.wifi_station as station
use system.wifi_rsn as rsn
use system.wifi_pmf as pmf

const AUTHENTICATE = 37
const ASSOCIATE = 38
const DEAUTHENTICATE = 39
const ATTR_FRAME = 51
const ATTR_USE_MFP = 66
const ATTR_AUTH_DATA = 156

## Selects a fresh SAE-only AP which requires PMF and advertises hash-to-element.
export pure candidate(message: nl.Message, wanted: Bytes) -> rsn.ProtectedCandidate? {
  for offer in [pmf.SAE_RSN, pmf.SAE_WMM_RSN] {
    let network = station.rsn_candidate(message, wanted, offer, rsnxe: pmf.H2E)
    return rsn.ProtectedCandidate(network:, rsn: offer) when network != null
  }
  null
}

## Uses a separate event socket subscribed to scan notifications.
export proc scan(client: nl.Client, events: nl.Client, interface: nl.Interface, wanted: Bytes) [process, net, time, error] -> Result[rsn.ProtectedCandidate?, Error] {
  for message in station.scan_results(client, events, interface)? {
    let selected = candidate(message, wanted)
    return selected when selected != null
  }
  null
}

proc target(index: Int, network: station.Candidate) [error] -> Result[List[Bytes], Error] {
  [nl.attr_u32(nl.ATTRS.ifindex, index)?, nl.attr(nl.ATTRS.mac, network.bssid)?,
   nl.attr_u32(nl.ATTRS.freq, network.frequency)?, nl.attr(52, network.ssid)?]
}

## The kernel owns the association lifetime and keeps the data port closed until authorization.
export proc association_attrs(index: Int, network: station.Candidate) [error] -> Result[List[Bytes], Error] {
  let base = target(index, network)?
  [@base, nl.attr_flag(204)?, nl.attr_u32(75, 2)?, nl.attr_u32(73, 1027076)?,
   nl.attr_u32(74, 1027076)?, nl.attr_u32(76, 1027080)?, nl.attr(42, pmf.association_elements())?,
   nl.attr_u32(ATTR_USE_MFP, 1)?, nl.attr_flag(68)?, nl.attr_flag(264)?]
}

## Extracts a group 19 H2E commit or confirm only from this station's SAE transaction.
export pure auth_response(raw: Bytes, ap: Bytes, local: Bytes, transaction: Int) -> Bytes? {
  return null when raw.len() < 30 or raw.byte_at(0) != 176 or (raw.byte_at(1) ?? 0).bit_and(3) != 0
  return null when raw[4..10] != local or raw[10..16] != ap or raw[16..22] != ap
  return null when raw[24..26] != b"\x03\x00" or nl.uint(raw[26..28]) != transaction
  if transaction == 1 {
    return null when raw.len() != 128 or raw[28..32] != b"\x7e\x00\x13\x00"
    return raw[32..]
  }
  return null when transaction != 2 or raw.len() != 64 or raw[28..30] != b"\x00\x00"
  raw[30..]
}

proc exchange(client: nl.Client, events: nl.Client, index: Int, network: station.Candidate, local: Bytes, transaction: Int, body: Bytes) [process, net, time, error] -> Result[Bytes, Error] {
  let base = target(index, network)?
  let _ = nl.request(client, AUTHENTICATE, [@base, nl.attr_u32(53, 4)?, nl.attr(ATTR_AUTH_DATA, body)?])?
  let deadline = time.monotonic()? + 5000000000
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd: events.fd, events: ["readable"]}], 250ms)?
    continue when ready.is_empty()
    let event = linux.recvfrom(events.fd, 65536)?
    let wire = event.data
    continue when event.address.family != "netlink" or event.address.port != 0 or event.size != wire.len()
    continue when wire.len() < 20 or nl.uint(wire[..4]) != wire.len() or nl.uint(wire[4..6]) != events.family
    continue when wire.byte_at(16) != AUTHENTICATE or ! station.valid_attributes(wire[20..])
    let attrs = nl.parse_attrs(wire, 20)
    continue when nl.pick_uint(attrs, nl.ATTRS.ifindex) != index
    fail "SAE authentication timed out" when nl.pick(attrs, 65) != null
    let raw = nl.pick(attrs, ATTR_FRAME)
    continue when raw == null
    let response = auth_response(raw, network.bssid, local, transaction)
    return response when response != null
  }
  fail f"no valid SAE response to transaction {transaction}"
}

proc next_frame(client: nl.Client, owner: nl.Client, interface: nl.Interface, ap: Bytes) [process, net, time, error] -> Result[Bytes, Error] {
  let deadline = time.monotonic()? + 5000000000
  while time.monotonic()? < deadline {
    let ready = unix.poll_fds([{fd: owner.fd, events: ["readable"]}], 250ms)?
    continue when ready.is_empty()
    let packet = linux.recvfrom(owner.fd, 65536)?
    guard packet.address.family == "netlink" and packet.size == packet.data.len() else { fail "invalid SAE control datagram" }
    let frame = rsn.control_frame(packet.address.port, packet.data, owner.family, interface.index, ap)
    continue when frame == null
    guard ! frame.encrypted and station.associated(client, interface, ap) else { fail "unexpected SAE control frame" }
    return frame.payload
  }
  fail "SAE control port timed out"
}

proc authenticate(client: nl.Client, owner: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, local: Bytes, password: Bytes) [process, env, net, time, error] {
  let network = selected.network
  let ap = network.bssid
  let events = nl.connect()?
  defer { nl.disconnect(events) }
  guard let mlme = nl.multicast_groups(events)?.get("mlme") else { fail "missing MLME events" }
  nl.subscribe(events, mlme)
  let start = crypto.sae_p256_start(password, network.ssid, local, ap, true)?
  let peer = exchange(client, events, interface.index, network, local, 1, bytes.concat([b"\x01\x00\x7e\x00\x13\x00", start.commit]))?
  let confirm = crypto.sae_p256_confirm(start.state, peer, 1)?
  let answer = exchange(client, events, interface.index, network, local, 2, bytes.concat([b"\x02\x00\x00\x00\x01\x00", confirm]))?
  let session = crypto.sae_p256_finish(start.state, peer, nl.uint(answer[..2]), answer[2..])?
  let _ = nl.request(owner, ASSOCIATE, association_attrs(interface.index, network)?)?
  let first = next_frame(client, owner, interface, ap)?
  let proof = pmf.prove(first, session.pmk, session.pmkid, ap, local, random.secure_bytes(32)?)?
  let reply = pmf.transmit(interface.index, ap, proof.reply)?
  let _ = nl.request(client, reply.cmd, reply.attrs)?
  let third = next_frame(client, owner, interface, ap)?
  for request in pmf.complete(interface.index, ap, selected.rsn, proof, third)? {
    let _ = nl.request(client, request.cmd, request.attrs)?
  }
}

## Returns a dedicated association owner. Close it to disconnect after the initial exchange.
export proc join(client: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, password: Bytes) [process, env, net, time, error] -> Result[nl.Client, Error] {
  let device = nl.attr_u32(nl.ATTRS.ifindex, interface.index)?
  let info = nl.request(client, nl.CMD.get_interface, [device])?
  guard info.len() == 1 else { fail "missing SAE station interface" }
  let local = nl.pick(info[0].attrs, nl.ATTRS.mac)
  guard local != null and local.len() == 6 and local != selected.network.bssid else { fail "invalid SAE station address" }
  let results = nl.request(client, nl.CMD.get_scan, [device], dump: true)?
  guard results |> any { candidate(., selected.network.ssid) == selected } else { fail "selected SAE network changed" }
  let owner = nl.connect()?
  var committed = false
  defer { if ! committed { nl.disconnect(owner) } }
  match authenticate(client, owner, interface, selected, local, password) {
    Ok(_) => { committed = true }
    Err(problem) => {
      # Closing the owner alone cannot end a pending mac80211 authentication.
      if nl.request(owner, DEAUTHENTICATE, [device, nl.attr(nl.ATTRS.mac, selected.network.bssid)?, nl.attr_u16(54, 3)?]) is Err(_) {
        fail f"{problem.message} (kernel did not acknowledge SAE teardown)"
      }
      return Err(problem)
    }
  }
  owner
}
