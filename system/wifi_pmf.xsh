##! SAE pairwise and group exchanges with mandatory BIP-CMAC-128 management protection.
use lib.nl80211 as nl
use system.wifi_rsn as rsn
use system.wifi_wpa_keys as keys
use system.wifi_wpa_frame as frame

## Single-suite SAE, CCMP-128, MFPC and MFPR with the default BIP-CMAC-128 cipher.
export const SAE_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x08\xc0\x00"

## Same offer with sixteen PTKSA replay counters.
export const SAE_WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x08\xcc\x00"

## Hash-to-element is the only supported password element method.
export const H2E = b"\xf4\x01\x20"

## Private link context. The installed keys remain active while the station proves a new pairwise key.
export type State = {pmk: Bytes, pmkid: Bytes, ap: Bytes, local: Bytes, observed: Bytes, pending: Proof?, installed: Installed?}

## Pending proof of a new pairwise key. Repeated starts share the same station nonce.
export type Proof = {ptk: keys.PairwiseKeys, anonce: Bytes, snonce: Bytes, attempts: Int}

## Last authenticated counter, traffic keys and group key slots.
export type Installed = {ptk: keys.PairwiseKeys, anonce: Bytes, snonce: Bytes, replay: Bytes, gtk: Bytes, index: Int, igtk: frame.ManagementKey}

## Commit the next state only after the kernel acknowledges every request.
export type Step = {next: State, requests: List[rsn.DriverRequest], change: rsn.Change}

## The association request and message two must carry identical security elements.
export pure association_elements() -> Bytes {
  bytes.concat([SAE_RSN, H2E])
}

proc pairwise(pmk: Bytes, ap: Bytes, local: Bytes, anonce: Bytes, snonce: Bytes) [error] -> Result[keys.PairwiseKeys, Error] {
  guard pmk.len() == 32 and ap.len() == 6 and local.len() == 6 and ap != local else { fail "invalid SAE key context" }
  guard snonce.len() == 32 and snonce != bytes.zero(32)? and anonce != bytes.zero(32)? and snonce != anonce else { fail "invalid SAE nonce" }
  let context = bytes.concat([b"Pairwise key expansion", keys.sorted_pair(ap, local), keys.sorted_pair(anonce, snonce), b"\x80\x01"])
  let first = crypto.hmac_sha256(pmk, bytes.concat([b"\x01\x00", context]))?.base64().base64_decode()?
  let second = crypto.hmac_sha256(pmk, bytes.concat([b"\x02\x00", context]))?.base64().base64_decode()?
  keys.PairwiseKeys(kck: first[..16], kek: first[16..], tk: second[..16])
}

proc sign(key: Bytes, unsigned: Bytes) [error] -> Result[Bytes, Error] {
  bytes.concat([unsigned[..81], crypto.aes128_cmac(key, unsigned)?, unsigned[97..]])
}

proc transmit(index: Int, ap: Bytes, reply: Bytes, encrypted: Bool) [error] -> Result[rsn.DriverRequest, Error] {
  var attrs = [nl.attr_u32(nl.ATTRS.ifindex, index)?, nl.attr(nl.ATTRS.mac, ap)?, nl.attr_u16(102, 34958)?, nl.attr(51, reply)?]
  if ! encrypted { attrs += [nl.attr_flag(103)?] }
  rsn.DriverRequest(129, attrs)
}

proc group_request(device: Bytes, id: Int, cipher: Int, sequence: Bytes, key: Bytes) [error] -> Result[rsn.DriverRequest, Error] {
  rsn.DriverRequest(11, [device, nl.attr_u8(8, id)?, nl.attr_u32(9, cipher)?, nl.attr(10, sequence)?, nl.attr(7, key)?])
}

proc prove(index: Int, state: State, start: frame.KeyFrame, fresh: Bytes) [error] -> Result[Step?, Error] {
  let installed = state.installed
  return null unless start.info == 136 or (installed != null and start.info == 648)
  return null unless start.key_length == 16 and start.mic == bytes.zero(16)?
  return null unless start.data.is_empty() or start.data == bytes.concat([b"\xdd\x14\x00\x0f\xac\x04", state.pmkid])
  let snonce = if state.pending != null { state.pending.snonce } else { fresh }
  return null when start.nonce == bytes.zero(32)? or start.nonce == snonce
  let attempts = if state.pending != null { state.pending.attempts + 1 } else { 1 }
  # Anyone can send starts before the first install, where the deadline of the exchange is the bound. Later ones come encrypted from the access point.
  guard installed == null or attempts <= 4 else { return Err(rsn.RsnError.HandshakeTimeout("SAE pairwise retry limit exceeded")) }
  guard installed == null or snonce != installed.snonce else { fail "reused SAE station nonce" }
  let ptk = pairwise(state.pmk, state.ap, state.local, start.nonce, snonce)?
  let kind: frame.ResponseKind = if installed == null { .PairwiseProof } else { .PairwiseProofRenewal }
  let unsigned = frame.sae_response(start, kind, snonce, association_elements())?
  let response = transmit(index, state.ap, sign(ptk.kck, unsigned)?, installed != null)?
  let pending = Proof(ptk:, anonce: start.nonce, snonce:, attempts:)
  Step({...state, pending: pending}, [response], .Idle)
}

proc valid_mic(ptk: keys.PairwiseKeys, incoming: frame.KeyFrame) [error] -> Result[Bool, Error] {
  let unsigned = bytes.concat([incoming.authenticated[..81], bytes.zero(16)?, incoming.authenticated[97..]])
  crypto.constant_time_equal(crypto.aes128_cmac(ptk.kck, unsigned)?, incoming.mic)
}

proc authenticate(state: State, incoming: frame.KeyFrame, pair: Bool) [error] -> Result[Proof?, Error] {
  let pending = state.pending
  if pair and pending != null and incoming.nonce != bytes.zero(32)? and incoming.nonce != pending.snonce {
    # Only message three authenticates the AP nonce. An intervening start must not replace that proof.
    let candidate = if incoming.nonce == pending.anonce { pending.ptk } else {
      pairwise(state.pmk, state.ap, state.local, incoming.nonce, pending.snonce)?
    }
    if valid_mic(candidate, incoming) {
      return {...pending, ptk: candidate, anonce: incoming.nonce}
    }
  }
  let active = state.installed
  return null when active == null or ! valid_mic(active.ptk, incoming)?
  guard ! pair or incoming.nonce == active.anonce else { fail "SAE pairwise nonce changed" }
  Proof(ptk: active.ptk, anonce: active.anonce, snonce: active.snonce, attempts: 0)
}

## Handles one AP-bound frame. A retried authenticated install advances the counter and replies without resetting installed keys.
## Null means that anyone in range could have sent the frame: drop it and keep the state. Only one which the access point authenticated may fail and end the link.
export proc receive(index: Int, state: State, packet: rsn.ControlFrame, fresh: Bytes) [error] -> Result[Step?, Error] {
  guard state.observed == SAE_RSN or state.observed == SAE_WMM_RSN else { fail "unsupported SAE suite" }
  let incoming = frame.parse_key(packet.payload)
  return null when incoming == null
  let active = state.installed
  return null when active != null and ! frame.replay_after(incoming.replay, active.replay)
  if incoming.info == 136 or incoming.info == 648 {
    return null when packet.encrypted != (active != null)
    return prove(index, state, incoming, fresh)
  }
  let pair = incoming.info == 5064
  return null unless pair or (incoming.info == 4992 and active != null and packet.encrypted)
  let proof = authenticate(state, incoming, pair)?
  return null when proof == null
  guard incoming.key_length == 16 or (! pair and incoming.key_length == 0) else { fail "invalid SAE key length" }
  guard let data = frame.parse_protected_data(crypto.aes128_key_unwrap(proof.ptk.kek, incoming.data)?) else { fail "malformed SAE key data" }
  guard let gtk = data.keys.gtk else { fail "missing SAE group key" }
  guard let slot = data.keys.index else { fail "missing SAE key index" }
  if pair {
    guard data.keys.rsn == state.observed and data.rsnxe == H2E else { fail "SAE security elements changed" }
    guard data.igtk != null else { fail "missing management key" }
  } else {
    guard data.keys.rsn == null and data.rsnxe == null else { fail "unexpected group security elements" }
  }
  let management = if data.igtk == null and active != null { active.igtk } else { data.igtk }
  guard management != null else { fail "missing management key" }
  let kind: frame.ResponseKind = if pair { .PairwiseComplete } else { .GroupComplete }
  let last = frame.sae_response(incoming, kind, bytes.zero(32)?, b"")?
  let device = nl.attr_u32(nl.ATTRS.ifindex, index)?
  let peer = nl.attr(nl.ATTRS.mac, state.ap)?
  var requests = [transmit(index, state.ap, sign(proof.ptk.kck, last)?, packet.encrypted)?]
  let new_pair = pair and (active == null or ! crypto.constant_time_equal(active.ptk.tk, proof.ptk.tk))
  guard active == null or packet.encrypted or ! new_pair else { fail "unprotected SAE pairwise renewal" }
  if new_pair {
    requests += [rsn.DriverRequest(11, [device, peer, nl.attr_u8(8, 0)?, nl.attr_u32(9, 1027076)?, nl.attr(7, proof.ptk.tk)?])]
  }
  let new_data = active == null or ! crypto.constant_time_equal(active.gtk, gtk)
  let new_mgmt = active == null or ! crypto.constant_time_equal(active.igtk.key, management.key)
  if active != null {
    guard new_data or active.index == slot else { fail "SAE data key moved slots" }
    guard new_mgmt or active.igtk.index == management.index else { fail "SAE management key moved slots" }
  }
  if new_data {
    requests += [group_request(device, slot, 1027076, incoming.rsc[..6], gtk)?]
  }
  if new_mgmt {
    requests += [group_request(device, management.index, 1027078, management.ipn, management.key)?]
  }
  if active == null {
    let authorized = bytes.pack_le(2, 4)?
    requests += [rsn.DriverRequest(18, [device, peer, nl.attr(67, bytes.concat([authorized, authorized]))?])]
  }
  let installed = Installed(ptk: proof.ptk, anonce: proof.anonce, snonce: proof.snonce, replay: incoming.replay, gtk:, index: slot, igtk: management)
  let pending = if new_pair { null } else { state.pending }
  let change: rsn.Change = if new_pair { .Pairwise } else if new_data or new_mgmt { .GroupKey } else { .Idle }
  Step({...state, installed: installed, pending: pending}, requests, change)
}
