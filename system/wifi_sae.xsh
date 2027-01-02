##! Experimental mac80211 SAE group 19 station with mandatory H2E and PMF.
use lib.nl80211 as nl
use system.wifi_station as station
use system.wifi_rsn as rsn
use system.wifi_pmf as pmf
use system.wifi_wpa_frame as frame

const AUTHENTICATE = 37
const ASSOCIATE = 38
const DEAUTHENTICATE = 39
const ATTR_FRAME = 51
const ATTR_USE_MFP = 66
const ATTR_AUTH_DATA = 156

## Selects a fresh SAE-only AP which requires PMF and advertises hash-to-element.
export pure candidate(message: nl.Message, wanted: Bytes) -> rsn.ProtectedCandidate? {
  let offer = station.element(message, 48)
  return null when offer == null or frame.rsn_suite(offer) != .Sae
  let network = station.rsn_candidate(message, wanted, offer, expected_rsnxe: pmf.H2E)
  return null when network == null
  rsn.ProtectedCandidate(network:, rsn: offer)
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

pure from_peer(raw: Bytes, ap: Bytes, local: Bytes, transaction: Int) -> Bool {
  return false when raw.len() < 30 or raw.byte_at(0) != 176 or (raw.byte_at(1) ?? 0).bit_and(3) != 0
  return false when raw[4..10] != local or raw[10..16] != ap or raw[16..22] != ap
  raw[24..26] == b"\x03\x00" and nl.uint(raw[26..28]) == transaction
}

## Extracts a group 19 H2E commit or confirm only from this station's SAE transaction.
export pure auth_response(raw: Bytes, ap: Bytes, local: Bytes, transaction: Int) -> Bytes? {
  return null unless from_peer(raw, ap, local, transaction)
  if transaction == 1 {
    return null when raw.len() != 128 or raw[28..32] != b"\x7e\x00\x13\x00"
    return raw[32..]
  }
  return null when transaction != 2 or raw.len() != 64 or raw[28..30] != b"\x00\x00"
  raw[30..]
}

## The Anti-Clogging Token Container of an AP which wants the group 19 commit repeated with it.
export pure token_request(raw: Bytes, ap: Bytes, local: Bytes) -> Bytes? {
  return null unless from_peer(raw, ap, local, 1)
  return null when raw.len() < 36 or raw[28..32] != b"\x4c\x00\x13\x00"
  let container = raw[32..]
  return null when container.byte_at(0) != 255 or container.byte_at(1) != container.len() - 2 or container.byte_at(2) != 93
  container
}

enum Answer { Accepted(Bytes), TokenRequired(Bytes) }

proc exchange(client: nl.Client, events: nl.Client, index: Int, network: station.Candidate, local: Bytes, transaction: Int, body: Bytes) [process, net, time, error] -> Result[Answer, Error] {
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
    return Err(rsn.RsnError.HandshakeTimeout("SAE authentication timed out")) when nl.pick(attrs, 65) != null
    let raw = nl.pick(attrs, ATTR_FRAME)
    continue when raw == null
    let response = auth_response(raw, network.bssid, local, transaction)
    return Accepted(response) when response != null
    let token = if transaction == 1 { token_request(raw, network.bssid, local) } else { null }
    return TokenRequired(token) when token != null
  }
  Err(rsn.RsnError.HandshakeTimeout(f"no valid SAE response to transaction {transaction}"))
}

# An AP may change its token key between the request and the repeated commit.
const COMMIT_ATTEMPTS = 3

proc commit(client: nl.Client, events: nl.Client, index: Int, network: station.Candidate, local: Bytes, element: Bytes) [process, net, time, error] -> Result[Bytes, Error] {
  var token = b""
  for _ in range(COMMIT_ATTEMPTS) {
    match exchange(client, events, index, network, local, 1, bytes.concat([b"\x01\x00\x7e\x00\x13\x00", element, token]))? {
      Accepted(peer) => return peer
      TokenRequired(container) => { token = container }
    }
  }
  Err(rsn.RsnError.HandshakeTimeout("access point kept asking for an anti-clogging token"))
}

const HANDSHAKE_NS = 15000000000

## A private association. The caller closes the owner on every exit.
export type Session = {owner: nl.Client, interface: nl.Interface, state: pmf.State}

## Replace the previous session even on an idle return, which may advance replay state.
export type Renewal = {session: Session, change: rsn.Change}

proc require_association(client: nl.Client, session: Session) [process, error] {
  guard station.associated(client, session.interface, session.state.ap) else {
    return Err(rsn.RsnError.AssociationLost("wireless association lost"))
  }
}

proc control_exchange(client: nl.Client, events: nl.Client?, session: Session, idle_deadline: Int) [process, env, net, time, error] -> Result[Renewal, Error] {
  let owner = session.owner
  let interface = session.interface
  var state = session.state
  var deadline = idle_deadline
  var waits = [{fd: owner.fd, events: ["readable"]}]
  if events != null { waits += [{fd: events.fd, events: ["readable"]}] }
  loop {
    let now = time.monotonic()?
    break when now >= deadline
    let timeout = time.millis((deadline - now - 1) / 1000000 + 1)
    let ready = [entry.fd for entry in unix.poll_fds(waits, timeout)?]
    if events != null and events.fd in ready {
      match nl.receive_event(events) {
        Ok(event) => {
          if event != null and nl.pick_uint(event.attrs, nl.ATTRS.ifindex) == interface.index {
            require_association(client, session)
          }
        }
        Err(nl.IwError.Errno {code: 105, ..}) => {
          # Events were lost. An unsuccessful query is not proof that the link is gone.
          if let Ok(associated) = station.associated(client, interface, state.ap) {
            return Err(rsn.RsnError.AssociationLost("wireless association lost")) unless associated
          }
        }
        Err(problem) => { return Err(problem) }
      }
    }
    continue when owner.fd not in ready
    let received = linux.recvfrom(owner.fd, 65536)?
    guard received.address.family == "netlink" and received.size == received.data.len() else { fail "invalid control port datagram" }
    let packet = rsn.control_frame(received.address.port, received.data, owner.family, interface.index, state.ap)
    continue when packet == null
    let step = pmf.receive(interface.index, state, packet, random.secure_bytes(32)?)?
    continue when step == null
    if step.change != .Idle { require_association(client, session) }
    for request in step.requests {
      let _ = nl.request(client, request.cmd, request.attrs)?
    }
    if state.installed != null and state.pending == null and step.next.pending != null {
      deadline = time.monotonic()? + HANDSHAKE_NS
    }
    state = step.next
    if state.pending == null and step.change != .Idle {
      return Renewal(session: {...session, state: state}, change: step.change)
    }
  }
  if state.installed != null and state.pending == null {
    require_association(client, session)
    return Renewal({...session, state: state}, .Idle)
  }
  Err(rsn.RsnError.HandshakeTimeout("SAE handshake timed out"))
}

## Waits until a monotonic nanosecond deadline for renewal or loss. A started pairwise
## exchange gets 15 seconds to finish. Propagate errors to the owner scope for teardown.
export proc renew(client: nl.Client, events: nl.Client, session: Session, idle_deadline: Int) [process, env, net, time, error] -> Result[Renewal, Error] {
  guard events.fd != client.fd and events.fd != session.owner.fd and client.fd != session.owner.fd else {
    return Err(rsn.RsnError.SharedSocket("station control, requests and MLME need separate sockets"))
  }
  control_exchange(client, events, session, idle_deadline)
}

proc authenticate(client: nl.Client, owner: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, local: Bytes, password: Bytes) [process, env, net, time, error] -> Result[Session, Error] {
  let network = selected.network
  let ap = network.bssid
  let events = nl.connect()?
  defer { nl.disconnect(events) }
  guard let mlme = nl.multicast_groups(events)?.get("mlme") else { fail "missing MLME events" }
  nl.subscribe(events, mlme)
  let start = crypto.sae_p256_start(password, network.ssid, local, ap, true)?
  let peer = commit(client, events, interface.index, network, local, start.commit)?
  let confirm = crypto.sae_p256_confirm(start.state, peer, 1)?
  let answer = match exchange(client, events, interface.index, network, local, 2, bytes.concat([b"\x02\x00\x00\x00\x01\x00", confirm]))? {
    Accepted(value) => value
    TokenRequired(_) => { fail "unexpected SAE token request" }
  }
  let session = crypto.sae_p256_finish(start.state, peer, nl.uint(answer[..2]), answer[2..])?
  let _ = nl.request(owner, ASSOCIATE, association_attrs(interface.index, network)?)?
  let state = pmf.State(pmk: session.pmk, pmkid: session.pmkid, ap:, local:, observed: selected.rsn, pending: null, installed: null)
  let joined = control_exchange(client, null, Session(owner:, interface:, state:), time.monotonic()? + HANDSHAKE_NS)?
  joined.session
}

## Returns a dedicated association owner. Defer nl.disconnect(session.owner) immediately.
export proc join(client: nl.Client, interface: nl.Interface, selected: rsn.ProtectedCandidate, password: Bytes) [process, env, net, time, error] -> Result[Session, Error] {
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
    Ok(link) => {
      committed = true
      return link
    }
    Err(problem) => {
      # Closing the owner alone cannot end a pending mac80211 authentication.
      if nl.request(owner, DEAUTHENTICATE, [device, nl.attr(nl.ATTRS.mac, selected.network.bssid)?, nl.attr_u16(54, 3)?]) is Err(_) {
        fail f"{problem.message} (kernel did not acknowledge SAE teardown)"
      }
      return Err(problem)
    }
  }
}
