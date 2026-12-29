##! Initial SAE four-way exchange with mandatory BIP-CMAC-128 management protection.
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

## Private pending proof, consumed once when processing message three.
export type Proof = {ptk: keys.PairwiseKeys, anonce: Bytes, replay: Bytes, reply: Bytes}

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

## Validates the first EAPOL-Key, binding an optional PMKID to this SAE exchange.
export proc prove(raw: Bytes, pmk: Bytes, pmkid: Bytes, ap: Bytes, local: Bytes, snonce: Bytes) [error] -> Result[Proof, Error] {
  let start = frame.parse_key(raw)
  guard start != null and start.info == 136 and start.key_length == 16 and start.mic == bytes.zero(16)? else { fail "invalid SAE pairwise start" }
  guard pmkid.len() == 16 and (start.data.is_empty() or start.data == bytes.concat([b"\xdd\x14\x00\x0f\xac\x04", pmkid])) else { fail "unexpected SAE PMK identifier" }
  let ptk = pairwise(pmk, ap, local, start.nonce, snonce)?
  let unsigned = frame.sae_response(start, .PairwiseProof, snonce, association_elements())?
  Proof(ptk:, anonce: start.nonce, replay: start.replay, reply: sign(ptk.kck, unsigned)?)
}

## Sends an unencrypted control-port reply before opening the data port.
export proc transmit(index: Int, ap: Bytes, reply: Bytes) [error] -> Result[rsn.DriverRequest, Error] {
  rsn.DriverRequest(129, [nl.attr_u32(nl.ATTRS.ifindex, index)?, nl.attr(nl.ATTRS.mac, ap)?, nl.attr_u16(102, 34958)?, nl.attr(51, reply)?, nl.attr_flag(103)?])
}

proc group_request(device: Bytes, id: Int, cipher: Int, sequence: Bytes, key: Bytes) [error] -> Result[rsn.DriverRequest, Error] {
  rsn.DriverRequest(11, [device, nl.attr_u8(8, id)?, nl.attr_u32(9, cipher)?, nl.attr(10, sequence)?, nl.attr(7, key)?])
}

## Authenticates the exact offer and installs PTK, GTK and IGTK before authorization.
export proc complete(index: Int, ap: Bytes, observed: Bytes, proof: Proof, raw: Bytes) [error] -> Result[List[rsn.DriverRequest], Error] {
  guard observed == SAE_RSN or observed == SAE_WMM_RSN else { fail "unsupported SAE suite" }
  let incoming = frame.parse_key(raw)
  guard incoming != null and incoming.info == 5064 and incoming.key_length == 16 else { fail "invalid SAE key install" }
  guard incoming.nonce == proof.anonce and frame.replay_after(incoming.replay, proof.replay) else { fail "unexpected SAE nonce or replay counter" }
  let unsigned = bytes.concat([incoming.authenticated[..81], bytes.zero(16)?, incoming.authenticated[97..]])
  guard crypto.constant_time_equal(crypto.aes128_cmac(proof.ptk.kck, unsigned)?, incoming.mic) else { fail "invalid SAE key MIC" }
  let data = frame.parse_protected_data(crypto.aes128_key_unwrap(proof.ptk.kek, incoming.data)?)
  guard data != null and data.keys.rsn == observed and data.rsnxe == H2E else { fail "SAE security elements changed" }
  let igtk = data.igtk
  guard data.keys.gtk != null and data.keys.index != null and igtk != null else { fail "incomplete protected group keys" }
  let last = frame.sae_response(incoming, .PairwiseComplete, bytes.zero(32)?, b"")?
  let device = nl.attr_u32(nl.ATTRS.ifindex, index)?
  let peer = nl.attr(nl.ATTRS.mac, ap)?
  let authorized = bytes.pack_le(2, 4)?
  [
    transmit(index, ap, sign(proof.ptk.kck, last)?)?,
    rsn.DriverRequest(11, [device, peer, nl.attr_u8(8, 0)?, nl.attr_u32(9, 1027076)?, nl.attr(7, proof.ptk.tk)?]),
    group_request(device, data.keys.index, 1027076, incoming.rsc[..6], data.keys.gtk)?,
    group_request(device, igtk.index, 1027078, igtk.ipn, igtk.key)?,
    rsn.DriverRequest(18, [device, peer, nl.attr(67, bytes.concat([authorized, authorized]))?]),
  ]
}
