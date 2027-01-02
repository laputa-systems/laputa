##! WPA2-PSK key derivation through the XSH cryptographic provider.

use system.wifi_wpa_frame as frame

## Session keys for EAPOL authentication, key unwrap, and CCMP traffic.
export type PairwiseKeys = {kck: Bytes, kek: Bytes, tk: Bytes}

## Derives a WPA2 PMK from a passphrase and the exact SSID bytes.
export proc passphrase_pmk(passphrase: Bytes, ssid: Bytes) [error] -> Result[Bytes, Error] {
  guard passphrase.len() >= 8 and passphrase.len() <= 63 else { fail "invalid WPA2 passphrase length" }
  guard ! ssid.is_empty() and ssid.len() <= 32 else { fail "invalid SSID length" }
  crypto.pbkdf2_hmac_sha1(passphrase, ssid, 4096, 32)
}

## Orders two equal-length MAC addresses or nonces for the 802.11 pairwise key context.
export pure sorted_pair(a: Bytes, b: Bytes) -> Bytes {
  for i in range(a.len()) {
    let left = a.byte_at(i) ?? 0
    let right = b.byte_at(i) ?? 0
    return bytes.concat([a, b]) when left < right
    return bytes.concat([b, a]) when left > right
  }
  bytes.concat([a, b])
}

## Derives WPA2-PSK CCMP keys from the PMK, addresses and fresh nonces.
export proc pairwise_keys(pmk: Bytes, authenticator: Bytes, station: Bytes, anonce: Bytes, snonce: Bytes) [error] -> Result[PairwiseKeys, Error] {
  guard pmk.len() == 32 and authenticator.len() == 6 and station.len() == 6 else { fail "invalid WPA2 key input length" }
  guard anonce.len() == 32 and snonce.len() == 32 else { fail "invalid WPA2 nonce length" }
  let context = bytes.concat([sorted_pair(authenticator, station), sorted_pair(anonce, snonce)])
  var output = b""
  for counter in range(3) {
    let message = bytes.concat([b"Pairwise key expansion\x00", context, bytes.from_ints([counter])?])
    output = bytes.concat([output, crypto.hmac_sha1(pmk, message)?])
  }
  PairwiseKeys(kck: output[..16], kek: output[16..32], tk: output[32..48])
}

## Verifies a received EAPOL-Key frame using its original bytes and a constant-time provider operation.
export proc verify_mic(key: Bytes, incoming: frame.KeyFrame) [error] -> Result[Bool, Error] {
  guard key.len() == 16 and incoming.authenticated.len() >= 99 else { fail "invalid EAPOL MIC input" }
  let unsigned = bytes.concat([incoming.authenticated[..81], bytes.zero(16)?, incoming.authenticated[97..]])
  crypto.hmac_sha1_128_verify(key, unsigned, incoming.mic)
}

## Signs an unsigned, declared EAPOL-Key response.
export proc sign_response(key: Bytes, unsigned: Bytes) [error] -> Result[Bytes, Error] {
  guard key.len() == 16 else { fail "invalid EAPOL MIC key length" }
  let parsed = frame.parse_key(unsigned)
  guard parsed != null and parsed.authenticated.len() == unsigned.len() else { fail "invalid EAPOL response" }
  guard parsed.mic == bytes.zero(16)? else { fail "EAPOL response already has a MIC" }
  let tag = crypto.hmac_sha1(key, unsigned)?
  bytes.concat([unsigned[..81], tag[..16], unsigned[97..]])
}

## Authenticates and unwraps a key-install message; pairwise messages must repeat the observed RSN element.
export proc authenticated_key_data(keys: PairwiseKeys, incoming: frame.KeyFrame, observed_rsn: Bytes) [error] -> Result[frame.KeyData, Error] {
  let kind = frame.message_kind(incoming)
  guard kind == .PairwiseInstall or kind == .GroupInstall else { fail "not an EAPOL key-install message" }
  guard kind != .PairwiseInstall or incoming.key_length == 16 else { fail "invalid pairwise cipher key length" }
  guard kind != .GroupInstall or incoming.key_length == 0 or incoming.key_length == 16 else { fail "invalid group cipher key length" }
  guard ! observed_rsn.is_empty() else { fail "missing observed RSN element" }
  guard verify_mic(keys.kck, incoming) else { fail "invalid EAPOL MIC" }
  let plain = crypto.aes128_key_unwrap(keys.kek, incoming.data)?
  let data = frame.parse_key_data(plain)
  guard data != null and data.gtk != null else { fail "invalid EAPOL group key data" }
  guard kind != .PairwiseInstall or data.rsn == observed_rsn else { fail "EAPOL RSN element differs from the access point" }
  data
}
