##! WPA2-PSK CCMP station handshake transitions.

use system.wifi_wpa_frame as frame
use system.wifi_wpa_keys as keys

## Station RSN element for PSK and CCMP with no advertised capabilities.
export const STATION_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"

## Accepted AP element with 16 PTKSA and one GTKSA replay counter.
export const WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x0c\x00"

## Private connection context and authenticated handshake progress.
export type StationState = {pmk: Bytes, authenticator: Bytes, station: Bytes, rsn: Bytes, snonce: Bytes?, last_snonce: Bytes?, confirmed: keys.PairwiseKeys?, anonce: Bytes?, replay: Bytes?, installed_tk: Bytes?, installed_gtk: Bytes?, authorized: Bool}

## A proposed response and ordered driver effects; commit next only after every effect succeeds, otherwise disconnect.
export type StationStep = {next: StationState, reply: Bytes, reply_in_clear: Bool, pairwise: Bytes?, group: Bytes?, group_index: Int?, group_rsc: Bytes?, authorize: Bool}

## Creates a station for the single-suite PSK/CCMP RSN element with management protection disabled.
export proc start(pmk: Bytes, authenticator: Bytes, station: Bytes, rsn: Bytes) [error] -> Result[StationState, Error] {
  guard pmk.len() == 32 and authenticator.len() == 6 and station.len() == 6 else { fail "invalid station key context" }
  guard ! crypto.constant_time_equal(pmk, bytes.zero(32)?) else { fail "invalid pairwise master key" }
  guard authenticator != station else { fail "station and authenticator addresses must differ" }
  guard authenticator != bytes.zero(6)? and station != bytes.zero(6)? else { fail "invalid station address" }
  guard (authenticator.byte_at(0) ?? 1).bit_and(1) == 0 and (station.byte_at(0) ?? 1).bit_and(1) == 0 else { fail "station addresses must be unicast" }
  guard rsn == STATION_RSN or rsn == WMM_RSN else { fail "unsupported RSN suites or capabilities" }
  StationState(pmk:, authenticator:, station:, rsn:, snonce: null, last_snonce: null, confirmed: null, anonce: null, replay: null, installed_tk: null, installed_gtk: null, authorized: false)
}

## Processes a frame already bound to the associated authenticator. The caller supplies truthful encryption metadata and a fresh OS-secure 32-byte nonce when starting a pairwise exchange.
## Null means that anyone in range could have sent the frame: drop it and keep the state. Only one which the access point authenticated may fail and end the link.
export proc receive(state: StationState, raw: Bytes, fresh_nonce: Bytes, encrypted: Bool) [error] -> Result[StationStep?, Error] {
  let incoming = frame.parse_key(raw)
  return null when incoming == null
  let kind = frame.message_kind(incoming)
  return null when kind == null or (state.replay != null and ! frame.replay_after(incoming.replay, state.replay))
  if kind == .PairwiseStart {
    return null when (state.installed_tk != null and ! encrypted) or incoming.nonce == bytes.zero(32)?
    if state.snonce == null {
      guard fresh_nonce.len() == 32 else { fail "missing secure station nonce" }
      guard fresh_nonce != bytes.zero(32)? else { fail "invalid station nonce" }
      guard state.last_snonce == null or state.last_snonce != fresh_nonce else { fail "reused station nonce" }
    }
    let snonce = state.snonce ?? fresh_nonce
    let candidate = keys.pairwise_keys(state.pmk, state.authenticator, state.station, incoming.nonce, snonce)?
    let response_kind: frame.ResponseKind = if state.confirmed == null { .PairwiseProof } else { .PairwiseProofRenewal }
    let unsigned = frame.response(incoming, response_kind, snonce, STATION_RSN)?
    let reply = keys.sign_response(candidate.kck, unsigned)?
    let next = StationState(pmk: state.pmk, authenticator: state.authenticator, station: state.station, rsn: state.rsn, snonce:, last_snonce: state.last_snonce, confirmed: state.confirmed, anonce: state.anonce, replay: state.replay, installed_tk: state.installed_tk, installed_gtk: state.installed_gtk, authorized: state.authorized)
    return StationStep(next:, reply:, reply_in_clear: ! encrypted, pairwise: null, group: null, group_index: null, group_rsc: null, authorize: false)
  }
  var selected = null
  var new_pairwise = false
  if kind == .PairwiseInstall and state.snonce != null {
    let candidate = keys.pairwise_keys(state.pmk, state.authenticator, state.station, incoming.nonce, state.snonce)?
    if keys.verify_mic(candidate.kck, incoming) {
      selected = candidate
      new_pairwise = true
    }
  }
  if selected == null and state.confirmed != null {
    if keys.verify_mic(state.confirmed.kck, incoming) { selected = state.confirmed }
  }
  return null when selected == null
  let data = keys.authenticated_key_data(selected, incoming, state.rsn)?
  guard data.gtk != null and data.index != null else { fail "missing group key" }
  if kind == .PairwiseInstall and ! new_pairwise {
    guard state.anonce == incoming.nonce else { fail "pairwise nonce changed" }
  }
  let response_kind: frame.ResponseKind = if kind == .PairwiseInstall { .PairwiseComplete } else { .GroupComplete }
  let unsigned = frame.response(incoming, response_kind, bytes.zero(32)?, b"")?
  let reply = keys.sign_response(selected.kck, unsigned)?
  var pairwise = null
  if kind == .PairwiseInstall and (state.installed_tk == null or ! crypto.constant_time_equal(state.installed_tk, selected.tk)) {
    pairwise = selected.tk
  }
  var group = null
  var group_index = null
  if state.installed_gtk == null or ! crypto.constant_time_equal(state.installed_gtk, data.gtk) {
    group = data.gtk
    group_index = data.index
  }
  let authorize = ! state.authorized
  let next = StationState(pmk: state.pmk, authenticator: state.authenticator, station: state.station, rsn: state.rsn, snonce: if new_pairwise { null } else { state.snonce }, last_snonce: if new_pairwise { state.snonce } else { state.last_snonce }, confirmed: selected, anonce: if new_pairwise { incoming.nonce } else { state.anonce }, replay: incoming.replay, installed_tk: if pairwise != null { pairwise } else { state.installed_tk }, installed_gtk: if group != null { group } else { state.installed_gtk }, authorized: true)
  let group_rsc = if group != null { incoming.rsc[..6] } else { null }
  StationStep(next:, reply:, reply_in_clear: ! encrypted, pairwise:, group:, group_index:, group_rsc:, authorize:)
}
