##! Experimental WPA2-PSK CCMP station over the Linux nl80211 control port.
use lib.nl80211 as nl
use system.wifi_station as station
use system.wifi_wpa_frame as frame
use system.wifi_wpa_handshake as handshake

const CMD_CONNECT = 46
const CMD_CONTROL_PORT_FRAME = 129
const CMD_NEW_KEY = 11
const CMD_SET_STATION = 18
const ATTR_KEY_DATA = 7
const ATTR_KEY_IDX = 8
const ATTR_KEY_CIPHER = 9
const ATTR_KEY_SEQ = 10
const ATTR_IE = 42
const ATTR_FRAME = 51
const ATTR_STA_FLAGS2 = 67
const ATTR_CONTROL_PORT = 68
const ATTR_PRIVACY = 70
const ATTR_CIPHER_SUITES_PAIRWISE = 73
const ATTR_CIPHER_SUITE_GROUP = 74
const ATTR_WPA_VERSIONS = 75
const ATTR_AKM_SUITES = 76
const ATTR_CONTROL_PORT_ETHERTYPE = 102
const ATTR_CONTROL_PORT_NO_ENCRYPT = 103
const ATTR_CONTROL_PORT_OVER_NL80211 = 264
const ETH_P_PAE = 34958
const CCMP = 1027076
const PSK = 1027074
const HANDSHAKE_NS = 15000000000

## Owner teardown also covers AP disappearance during authentication.
export error RsnError = HandshakeTimeout(message: Str) | AssociationLost(message: Str) | SharedSocket(message: Str)

## Private link context. The caller owns one socket until the session ends.
export type Session = {owner: nl.Client, interface: nl.Interface, state: handshake.StationState}

## A completed install, or an idle link whose deadline elapsed before a new exchange.
export enum Change { Pairwise, GroupKey, Idle }

## The next committed session replaces the input, including on an idle return.
export type Renewal = {session: Session, change: Change}

## The AP's exact RSN element is authenticated in message 3.
export type ProtectedCandidate = {network: station.Candidate, rsn: Bytes}

## An EAPOL packet with kernel-reported link encryption.
export type ControlFrame = {payload: Bytes, encrypted: Bool}

## One acknowledged driver request. Key data and EAPOL frames must stay private.
export type DriverRequest = {cmd: Int, attrs: List[Bytes]}

## Selects a fresh single-suite WPA2-PSK CCMP access point which does not require management protection.
export pure candidate(message: nl.Message, wanted: Bytes) -> ProtectedCandidate? {
  let offer = station.element(message, 48)
  return null when offer == null
  let suite = frame.offer_suite(offer)
  return null when suite == null
  return null unless suite is .OfferedPsk(_)
  let network = station.rsn_candidate(message, wanted, offer)
  return null when network == null
  ProtectedCandidate(network:, rsn: offer)
}

## Requests a private association with a closed, userspace-controlled data port.
export proc association_attrs(index: Int, network: station.Candidate, mode: frame.PskMode = .Legacy) [error] -> Result[List[Bytes], Error] {
  let base = station.connect_attrs(index, network)?
  let akm = if mode == .Sha256 or mode == .Sha256Pmf { 1027078 } else { PSK }
  var attrs = [@base, nl.attr(ATTR_IE, handshake.station_rsn(mode))?, nl.attr_flag(ATTR_PRIVACY)?,
   nl.attr_u32(ATTR_WPA_VERSIONS, 2)?, nl.attr_u32(ATTR_CIPHER_SUITES_PAIRWISE, CCMP)?,
   nl.attr_u32(ATTR_CIPHER_SUITE_GROUP, CCMP)?, nl.attr_u32(ATTR_AKM_SUITES, akm)?,
   nl.attr_flag(ATTR_CONTROL_PORT)?, nl.attr_flag(ATTR_CONTROL_PORT_OVER_NL80211)?]
  if mode == .LegacyPmf or mode == .Sha256Pmf { attrs += [nl.attr_u32(66, 1)?] }
  attrs
}

## Accepts only unicast kernel events for this family, interface and authenticator.
export pure control_frame(sender: Int, data: Bytes, family: Int, index: Int, bssid: Bytes) -> ControlFrame? {
  return null when sender != 0 or data.len() < 20 or nl.uint(data[..4]) != data.len()
  return null when nl.uint(data[4..6]) != family or data.byte_at(16) != CMD_CONTROL_PORT_FRAME
  return null unless station.valid_attributes(data[20..])
  let attrs = nl.parse_attrs(data, 20)
  for kind in [nl.ATTRS.ifindex, nl.ATTRS.mac, ATTR_CONTROL_PORT_ETHERTYPE, ATTR_FRAME] {
    return null when [attr for attr in attrs if attr.kind == kind].len() != 1
  }
  let device = nl.pick(attrs, nl.ATTRS.ifindex)
  let protocol = nl.pick(attrs, ATTR_CONTROL_PORT_ETHERTYPE)
  return null when device == null or device.len() != 4 or nl.uint(device) != index or nl.pick(attrs, nl.ATTRS.mac) != bssid
  return null when protocol == null or protocol.len() != 2 or nl.uint(protocol) != ETH_P_PAE
  let clear = [attr for attr in attrs if attr.kind == ATTR_CONTROL_PORT_NO_ENCRYPT]
  return null when clear.len() > 1 or (! clear.is_empty() and ! clear[0].data.is_empty())
  let payload = nl.pick(attrs, ATTR_FRAME)
  return null when payload == null
  ControlFrame(payload:, encrypted: clear.is_empty())
}

## Sends the reply before changing link keys. Only the last request may open the data port.
export proc driver_requests(index: Int, step: handshake.StationStep) [error] -> Result[List[DriverRequest], Error] {
  let device = nl.attr_u32(nl.ATTRS.ifindex, index)?
  let peer = nl.attr(nl.ATTRS.mac, step.next.authenticator)?
  var tx = [device, peer, nl.attr_u16(ATTR_CONTROL_PORT_ETHERTYPE, ETH_P_PAE)?, nl.attr(ATTR_FRAME, step.reply)?]
  if step.reply_in_clear { tx += [nl.attr_flag(ATTR_CONTROL_PORT_NO_ENCRYPT)?] }
  var requests = [DriverRequest(CMD_CONTROL_PORT_FRAME, tx)]
  if step.pairwise != null {
    requests += [DriverRequest(CMD_NEW_KEY, [
      device, peer, nl.attr_u8(ATTR_KEY_IDX, 0)?, nl.attr_u32(ATTR_KEY_CIPHER, CCMP)?,
      nl.attr(ATTR_KEY_DATA, step.pairwise)?,
    ])]
  }
  if step.group != null {
    guard step.group_index != null and step.group_rsc != null else { fail "incomplete group key" }
    requests += [DriverRequest(CMD_NEW_KEY, [
      device, nl.attr_u8(ATTR_KEY_IDX, step.group_index)?, nl.attr_u32(ATTR_KEY_CIPHER, CCMP)?,
      nl.attr(ATTR_KEY_SEQ, step.group_rsc)?, nl.attr(ATTR_KEY_DATA, step.group)?,
    ])]
  }
  if step.igtk != null {
    requests += [DriverRequest(CMD_NEW_KEY, [
      device, nl.attr_u8(ATTR_KEY_IDX, step.igtk.index)?, nl.attr_u32(ATTR_KEY_CIPHER, 1027078)?,
      nl.attr(ATTR_KEY_SEQ, step.igtk.ipn)?, nl.attr(ATTR_KEY_DATA, step.igtk.key)?,
    ])]
  }
  if step.authorize {
    guard step.pairwise != null and step.group != null else { fail "authorization requires both keys" }
    guard (step.next.mode != .LegacyPmf and step.next.mode != .Sha256Pmf) or step.igtk != null else { fail "authorization requires a management key" }
    let authorized = bytes.pack_le(2, 4)?
    requests += [DriverRequest(CMD_SET_STATION, [device, peer, nl.attr(ATTR_STA_FLAGS2, bytes.concat([authorized, authorized]))?])]
  }
  requests
}

proc require_association(client: nl.Client, session: Session) [process, error] {
  guard station.associated(client, session.interface, session.state.authenticator) else {
    return Err(RsnError.AssociationLost("wireless association lost"))
  }
}

proc exchange(client: nl.Client, events: nl.Client?, session: Session, idle_deadline: Int) [process, env, net, time, error] -> Result[Renewal, Error] {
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
          if let Ok(associated) = station.associated(client, interface, state.authenticator) {
            return Err(RsnError.AssociationLost("wireless association lost")) unless associated
          }
        }
        Err(problem) => { return Err(problem) }
      }
    }
    continue when owner.fd not in ready
    let received = linux.recvfrom(owner.fd, 65536)?
    guard received.address.family == "netlink" and received.size == received.data.len() else { fail "invalid control port datagram" }
    let packet = control_frame(received.address.port, received.data, owner.family, interface.index, state.authenticator)
    continue when packet == null
    let step = handshake.receive(state, packet.payload, random.secure_bytes(32)?, packet.encrypted)?
    continue when step == null
    if step.pairwise != null or step.group != null or step.igtk != null { require_association(client, session) }
    for request in driver_requests(interface.index, step)? {
      let _ = nl.request(client, request.cmd, request.attrs)?
    }
    if state.authorized and state.snonce == null and step.next.snonce != null {
      deadline = time.monotonic()? + HANDSHAKE_NS
    }
    state = step.next
    if state.authorized and state.snonce == null and (step.pairwise != null or step.group != null or step.igtk != null) {
      let change: Change = if step.pairwise != null { .Pairwise } else { .GroupKey }
      return Renewal(session: {...session, state: state}, change:)
    }
  }
  if state.authorized and state.snonce == null {
    return Renewal({...session, state: state}, .Idle)
  }
  Err(RsnError.HandshakeTimeout("WPA2 handshake timed out"))
}

## Waits until a monotonic nanosecond deadline for renewal or loss. A started pairwise
## exchange gets 15 seconds to finish. Propagate errors to the owner scope for teardown.
export proc renew(client: nl.Client, events: nl.Client, session: Session, idle_deadline: Int) [process, env, net, time, error] -> Result[Renewal, Error] {
  guard events.fd != client.fd and events.fd != session.owner.fd and client.fd != session.owner.fd else {
    return Err(RsnError.SharedSocket("station control, requests and MLME need separate sockets"))
  }
  exchange(client, events, session, idle_deadline)
}

## Opens a connection. Defer nl.disconnect(session.owner) immediately, including on renewal failure.
export proc join(client: nl.Client, interface: nl.Interface, selected: ProtectedCandidate, pmk: Bytes) [process, env, net, time, error] -> Result[Session, Error] {
  let device = nl.attr_u32(nl.ATTRS.ifindex, interface.index)?
  let info = nl.request(client, nl.CMD.get_interface, [device])?
  guard info.len() == 1 else { fail "missing station interface" }
  let mac = nl.pick(info[0].attrs, nl.ATTRS.mac)
  guard mac != null else { fail "missing station address" }
  let initial = handshake.start(pmk, selected.network.bssid, mac, selected.rsn)?
  let results = nl.request(client, nl.CMD.get_scan, [device], dump: true)?
  guard results |> any { candidate(., selected.network.ssid) == selected } else { fail "selected WPA2 access point is absent or changed" }
  let owner = nl.connect()?
  var committed = false
  defer { if ! committed { nl.disconnect(owner) } }
  let _ = nl.request(owner, CMD_CONNECT, association_attrs(interface.index, selected.network, initial.mode)?)?
  let joined = exchange(client, null, Session(owner:, interface:, state: initial), time.monotonic()? + HANDSHAKE_NS)?
  committed = true
  joined.session
}
