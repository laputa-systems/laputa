##! WPA2-PSK CCMP station handshake transitions.

use system.wifi_wpa_frame as frame
use system.wifi_wpa_keys as keys

## Station RSN element for PSK and CCMP with no advertised capabilities.
export const STATION_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"

## Private connection context and authenticated handshake progress.
export type StationState = {pmk: Bytes, authenticator: Bytes, station: Bytes, rsn: Bytes, mode: frame.PskMode, snonce: Bytes?, last_snonce: Bytes?, confirmed: keys.PairwiseKeys?, anonce: Bytes?, replay: Bytes?, installed_tk: Bytes?, installed_gtk: Bytes?, installed_igtk: frame.ManagementKey?, authorized: Bool}

## A proposed response and ordered driver effects; commit next only after every effect succeeds, otherwise disconnect.
export type StationStep = {next: StationState, reply: Bytes, reply_in_clear: Bool, pairwise: Bytes?, group: Bytes?, group_index: Int?, group_rsc: Bytes?, igtk: frame.ManagementKey?, authorize: Bool}

## Creates a station for an access point with this PSK/CCMP RSN element.
export proc start(pmk: Bytes, authenticator: Bytes, station: Bytes, rsn: Bytes) [error] -> Result[StationState, Error] {
  guard pmk.len() == 32 and authenticator.len() == 6 and station.len() == 6 else { fail "invalid station key context" }
  guard ! crypto.constant_time_equal(pmk, bytes.zero(32)?) else { fail "invalid pairwise master key" }
  guard authenticator != station else { fail "station and authenticator addresses must differ" }
  guard authenticator != bytes.zero(6)? and station != bytes.zero(6)? else { fail "invalid station address" }
  guard (authenticator.byte_at(0) ?? 1).bit_and(1) == 0 and (station.byte_at(0) ?? 1).bit_and(1) == 0 else { fail "station addresses must be unicast" }
  let suite = frame.offer_suite(rsn)
  guard suite != null else { fail "unsupported RSN suites or capabilities" }
  let mode = match suite {
    frame.OfferedPsk(value) => value
    frame.OfferedSae => { fail "unsupported RSN suites or capabilities" }
  }
  StationState(pmk:, authenticator:, station:, rsn:, mode:, snonce: null, last_snonce: null, confirmed: null, anonce: null, replay: null, installed_tk: null, installed_gtk: null, installed_igtk: null, authorized: false)
}

## The negotiated station RSN element, repeated exactly in message two.
export pure station_rsn(mode: frame.PskMode) -> Bytes {
  let akm = if mode == .Sha256 or mode == .Sha256Pmf { b"\x06" } else { b"\x02" }
  let capability = if mode == .LegacyPmf or mode == .Sha256Pmf { b"\x80" } else { b"\x00" }
  bytes.concat([STATION_RSN[..19], akm, capability, b"\x00"])
}

pure uses_sha256(mode: frame.PskMode) -> Bool { mode == .Sha256 or mode == .Sha256Pmf }
pure uses_pmf(mode: frame.PskMode) -> Bool { mode == .LegacyPmf or mode == .Sha256Pmf }

proc derive(state: StationState, anonce: Bytes, snonce: Bytes) -> Result[keys.PairwiseKeys, Error] {
  if uses_sha256(state.mode) {
    keys.sha256_pairwise_keys(state.pmk, state.authenticator, state.station, anonce, snonce)
  } else {
    keys.pairwise_keys(state.pmk, state.authenticator, state.station, anonce, snonce)
  }
}

proc verify(mode: frame.PskMode, key: Bytes, incoming: frame.KeyFrame) -> Result[Bool, Error] {
  if uses_sha256(mode) { keys.verify_cmac(key, incoming) } else { keys.verify_mic(key, incoming) }
}

proc reply(mode: frame.PskMode, key: Bytes, incoming: frame.KeyFrame, kind: frame.ResponseKind, nonce: Bytes, data: Bytes) -> Result[Bytes, Error] {
  if uses_sha256(mode) {
    keys.sign_cmac(key, frame.sha256_response(incoming, kind, nonce, data)?)
  } else {
    keys.sign_response(key, frame.response(incoming, kind, nonce, data)?)
  }
}

## Processes a frame already bound to the associated authenticator. The caller supplies truthful encryption metadata and a fresh OS-secure 32-byte nonce when starting a pairwise exchange.
## Null means that anyone in range could have sent the frame: drop it and keep the state. Only one which the access point authenticated may fail and end the link.
export proc receive(state: StationState, raw: Bytes, fresh_nonce: Bytes, encrypted: Bool) [error] -> Result[StationStep?, Error] {
  let incoming = frame.parse_key(raw)
  return null when incoming == null
  let kind = if uses_sha256(state.mode) { frame.sha256_message_kind(incoming) } else { frame.message_kind(incoming) }
  return null when kind == null or (state.replay != null and ! frame.replay_after(incoming.replay, state.replay))
  return null when uses_pmf(state.mode) and kind == .GroupInstall and ! encrypted
  if kind == .PairwiseStart {
    return null when (state.installed_tk != null and ! encrypted) or incoming.nonce == bytes.zero(32)?
    if state.snonce == null {
      guard fresh_nonce.len() == 32 else { fail "missing secure station nonce" }
      guard fresh_nonce != bytes.zero(32)? else { fail "invalid station nonce" }
      guard state.last_snonce == null or state.last_snonce != fresh_nonce else { fail "reused station nonce" }
    }
    let snonce = state.snonce ?? fresh_nonce
    let candidate = derive(state, incoming.nonce, snonce)?
    let response_kind: frame.ResponseKind = if state.confirmed == null { .PairwiseProof } else { .PairwiseProofRenewal }
    let answer = reply(state.mode, candidate.kck, incoming, response_kind, snonce, station_rsn(state.mode))?
    let next = {...state, snonce: snonce}
    return StationStep(next:, reply: answer, reply_in_clear: ! encrypted, pairwise: null, group: null, group_index: null, group_rsc: null, igtk: null, authorize: false)
  }
  var selected = null
  var new_pairwise = false
  if kind == .PairwiseInstall and state.snonce != null {
    let candidate = derive(state, incoming.nonce, state.snonce)?
    if verify(state.mode, candidate.kck, incoming) {
      selected = candidate
      new_pairwise = true
    }
  }
  if selected == null and state.confirmed != null {
    if verify(state.mode, state.confirmed.kck, incoming) { selected = state.confirmed }
  }
  guard let chosen = selected else { return null }
  let protected = if state.mode == .Legacy {
    frame.ProtectedData(keys: keys.authenticated_key_data(chosen, incoming, state.rsn)?, rsnxe: null, igtk: null)
  } else {
    guard kind != .PairwiseInstall or incoming.key_length == 16 else { fail "invalid pairwise cipher key length" }
    guard kind != .GroupInstall or incoming.key_length == 0 or incoming.key_length == 16 else { fail "invalid group cipher key length" }
    guard let decoded = frame.parse_protected_data(crypto.aes128_key_unwrap(chosen.kek, incoming.data)?) else { fail "invalid EAPOL group key data" }
    guard kind != .PairwiseInstall or decoded.keys.rsn == state.rsn else { fail "EAPOL RSN element differs from the access point" }
    guard decoded.rsnxe == null else { fail "unexpected RSN extension" }
    decoded
  }
  let data = protected.keys
  guard data.gtk != null and data.index != null else { fail "missing group key" }
  if uses_pmf(state.mode) and kind == .PairwiseInstall {
    guard protected.igtk != null else { fail "missing management key" }
  }
  let management = if protected.igtk != null { protected.igtk } else { state.installed_igtk }
  guard ! uses_pmf(state.mode) or management != null else { fail "missing management key" }
  if kind == .PairwiseInstall and ! new_pairwise {
    guard state.anonce == incoming.nonce else { fail "pairwise nonce changed" }
  }
  let response_kind: frame.ResponseKind = if kind == .PairwiseInstall { .PairwiseComplete } else { .GroupComplete }
  let answer = reply(state.mode, chosen.kck, incoming, response_kind, bytes.zero(32)?, b"")?
  var pairwise = null
  if kind == .PairwiseInstall and (state.installed_tk == null or ! crypto.constant_time_equal(state.installed_tk, chosen.tk)) {
    pairwise = chosen.tk
  }
  var group = null
  var group_index = null
  if state.installed_gtk == null or ! crypto.constant_time_equal(state.installed_gtk, data.gtk) {
    group = data.gtk
    group_index = data.index
  }
  var igtk = null
  if uses_pmf(state.mode) and management != null {
    if state.installed_igtk == null or ! crypto.constant_time_equal(state.installed_igtk.key, management.key) {
      igtk = management
    } else {
      guard state.installed_igtk.index == management.index else { fail "management key moved slots" }
    }
  }
  let authorize = ! state.authorized
  let next = {...state, snonce: if new_pairwise { null } else { state.snonce }, last_snonce: if new_pairwise { state.snonce } else { state.last_snonce }, confirmed: chosen, anonce: if new_pairwise { incoming.nonce } else { state.anonce }, replay: incoming.replay, installed_tk: if pairwise != null { pairwise } else { state.installed_tk }, installed_gtk: if group != null { group } else { state.installed_gtk }, installed_igtk: management, authorized: true}
  let group_rsc = if group != null { incoming.rsc[..6] } else { null }
  StationStep(next:, reply: answer, reply_in_clear: ! encrypted, pairwise:, group:, group_index:, group_rsc:, igtk:, authorize:)
}
