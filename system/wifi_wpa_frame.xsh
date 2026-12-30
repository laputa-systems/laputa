##! Parsing of RSN EAPOL-Key frames.

## Parsed key fields and the exact declared bytes covered by the MIC.
export type KeyFrame = {version: Int, info: Int, key_length: Int, replay: Bytes, nonce: Bytes, iv: Bytes, rsc: Bytes, mic: Bytes, data: Bytes, authenticated: Bytes}

## Supported authenticator messages.
export enum MessageKind { PairwiseStart, PairwiseInstall, GroupInstall }

## Station response to an authenticator message.
export enum ResponseKind { PairwiseProof, PairwiseProofRenewal, PairwiseComplete, GroupComplete }

## A CCMP group key and the RSN element carried by decrypted key data.
export type KeyData = {rsn: Bytes?, gtk: Bytes?, index: Int?}

## BIP-CMAC-128 management key and initial packet number.
export type ManagementKey = {index: Int, ipn: Bytes, key: Bytes}

## Group keys and authenticated security elements from the four-way handshake.
export type ProtectedData = {keys: KeyData, rsnxe: Bytes?, igtk: ManagementKey?}

## The protection of an access point which this station can join.
export enum Suite { Psk, Sae }

pure be16(value: Bytes) -> Int {
  (value.byte_at(0) ?? 0) * 256 + (value.byte_at(1) ?? 0)
}

const CCMP = b"\x00\x0f\xac\x04"
const BIP_CMAC_128 = b"\x00\x0f\xac\x06"
const MFP_REQUIRED = 64
const MFP_CAPABLE = 128
const SPP_AMSDU_REQUIRED = 2048

## Reads an RSN element from an access point. Null for a malformed element, for more than one suite of a kind, and for a cipher, key management or required feature which this station lacks. Other capabilities are the access point's own offers and do not matter.
export pure rsn_suite(element: Bytes) -> Suite? {
  return null when element.len() < 20 or element.byte_at(0) != 48 or element.byte_at(1) != element.len() - 2
  return null when element[2..8] != bytes.concat([b"\x01\x00", CCMP]) or element[8..14] != bytes.concat([b"\x01\x00", CCMP])
  let suite: Suite = match element[14..20] {
    b"\x01\x00\x00\x0f\xac\x02" => .Psk
    b"\x01\x00\x00\x0f\xac\x08" => .Sae
    else => { return null }
  }
  let rest = element[20..]
  return null when rest.len() not in [0, 2, 4, 8]
  let capabilities = (rest.byte_at(1) ?? 0) * 256 + (rest.byte_at(0) ?? 0)
  return null when capabilities.bit_and(SPP_AMSDU_REQUIRED) != 0
  return null when rest.len() >= 4 and rest[2..4] != b"\x00\x00"
  let protection = capabilities.bit_and(MFP_REQUIRED + MFP_CAPABLE)
  match suite {
    Psk => { return null when protection.bit_and(MFP_REQUIRED) != 0 }
    Sae => { return null when protection != MFP_REQUIRED + MFP_CAPABLE or (rest.len() == 8 and rest[4..] != BIP_CMAC_128) }
  }
  suite
}

## Parses the declared EAPOL frame while excluding Ethernet padding from authenticated bytes.
export pure parse_key(raw: Bytes) -> KeyFrame? {
  return null when raw.len() < 99
  let version = raw.byte_at(0) ?? 0
  return null when version < 1 or version > 3 or raw.byte_at(1) != 3 or raw.byte_at(4) != 2
  let data_length = be16(raw[97..99])
  let total = 99 + data_length
  return null when raw.len() < total or be16(raw[2..4]) != total - 4
  KeyFrame(version:, info: be16(raw[5..7]), key_length: be16(raw[7..9]), replay: raw[9..17], nonce: raw[17..49], iv: raw[49..65], rsc: raw[65..73], mic: raw[81..97], data: raw[99..total], authenticated: raw[..total])
}

## Classifies supported RSN-PSK frames from the authenticator; null is unsupported.
export pure message_kind(frame: KeyFrame) -> MessageKind? {
  return null when frame.info.bit_and(7) != 2
  let info = frame.info.bit_and(65528)
  if info == 136 or info == 648 {
    return null when frame.mic != b"\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
    return .PairwiseStart
  }
  return .PairwiseInstall when info == 5064
  return .GroupInstall when info.bit_and(65487) == 4992
  null
}

## Compares two eight-byte replay counters as unsigned big-endian values.
export pure replay_after(next: Bytes, previous: Bytes) -> Bool {
  return false when next.len() != 8 or previous.len() != 8
  for i in range(8) {
    let a = next.byte_at(i) ?? 0
    let b = previous.byte_at(i) ?? 0
    return true when a > b
    return false when a < b
  }
  false
}

## Builds the exact unsigned response; the caller fills its 16-byte MIC before transmission.
export proc response(frame: KeyFrame, kind: ResponseKind, nonce: Bytes, data: Bytes) [error] -> Result[Bytes, Error] {
  unsigned_response(frame, kind, nonce, data, 2)
}

## SAE uses the AKM-defined key descriptor version (zero).
export proc sae_response(frame: KeyFrame, kind: ResponseKind, nonce: Bytes, data: Bytes) [error] -> Result[Bytes, Error] {
  unsigned_response(frame, kind, nonce, data, 0)
}

proc unsigned_response(frame: KeyFrame, kind: ResponseKind, nonce: Bytes, data: Bytes, descriptor: Int) [error] -> Result[Bytes, Error] {
  guard nonce.len() == 32 else { fail "invalid response nonce length" }
  guard data.len() <= 65440 else { fail "response key data is too long" }
  let info = match kind {
    PairwiseProof => 264 + descriptor
    PairwiseProofRenewal | PairwiseComplete => 776 + descriptor
    GroupComplete => 768 + descriptor
  }
  bytes.concat([bytes.pack_be(frame.version, 1)?, b"\x03", bytes.pack_be(95 + data.len(), 2)?, b"\x02", bytes.pack_be(info, 2)?, b"\x00\x00", frame.replay, nonce, bytes.zero(48)?, bytes.pack_be(data.len(), 2)?, data])
}

## Parses authenticated, unwrapped key elements; malformed or duplicate elements fail closed.
export pure parse_key_data(data: Bytes) -> KeyData? {
  let parsed = key_elements(data, false)
  return null when parsed == null
  parsed.keys
}

## Also validates the RSN extension and IGTK KDE for a PMF association.
export pure parse_protected_data(data: Bytes) -> ProtectedData? {
  key_elements(data, true)
}

pure all_zero(key: Bytes) -> Bool {
  var total = 0
  for i in range(key.len()) {
    total += key.byte_at(i) ?? 0
  }
  total == 0
}

pure key_elements(data: Bytes, pmf: Bool) -> ProtectedData? {
  var rsn = null
  var rsnxe = null
  var igtk = null
  var gtk = null
  var index = null
  var offset = 0
  while offset < data.len() {
    let kind = data.byte_at(offset) ?? 0
    if kind == 221 and (offset + 1 == data.len() or data.byte_at(offset + 1) == 0) {
      for i in range(data.len() - offset - 1) {
        return null when data.byte_at(offset + 1 + i) != 0
      }
      break
    }
    return null when offset + 2 > data.len()
    let length = data.byte_at(offset + 1) ?? 0
    let end = offset + 2 + length
    return null when end > data.len()
    let body = data[offset + 2..end]
    if kind == 48 {
      return null when rsn != null
      rsn = data[offset..end]
    }
    if pmf and kind == 244 {
      return null when rsnxe != null
      rsnxe = data[offset..end]
    }
    if pmf and kind == 221 and body.len() >= 4 and body[..4] == b"\x00\x0f\xac\x09" {
      return null when igtk != null or body.len() != 28
      let id = body.byte_at(4) ?? 0
      return null when (id != 4 and id != 5) or body.byte_at(5) != 0
      let key = body[12..28]
      return null when all_zero(key)
      igtk = ManagementKey(index: id, ipn: body[6..12], key:)
    }
    if kind == 221 and body.len() >= 4 and body[..4] == b"\x00\x0f\xac\x01" {
      return null when gtk != null or body.len() != 22
      let key_index = (body.byte_at(4) ?? 0).bit_and(3)
      return null when key_index == 0
      let key = body[6..22]
      return null when all_zero(key)
      gtk = key
      index = key_index
    }
    offset = end
  }
  ProtectedData(keys: KeyData(rsn:, gtk:, index:), rsnxe:, igtk:)
}
