use system.wifi_wpa_frame as frame
use system.wifi_wpa_keys as wpa

test test_pmk_matches_ieee_vector_and_checks_input_lengths [error] {
  let pmk = wpa.passphrase_pmk(b"password", b"IEEE")?
  assert pmk.hex() == "f42c6fc52df0ebef9ebb4b90b38a5f902e83fe1b135a70e23aed762e9710a12e"
  assert wpa.passphrase_pmk(b"short", b"IEEE") is Err(_)
  assert wpa.passphrase_pmk(b"password", b"") is Err(_)
}

test test_ptk_matches_independent_wpa2_vector [error] {
  let pmk = b"\xde\xf4\x3e\x55\x67\xe0\x1c\xa6\x64\x92\x65\xf1\x9a\x29\x0e\xef\xf8\xbd\x88\x8f\x6c\x1d\x9c\xc9\xd1\x0f\x04\xbd\x37\x8f\x3c\xad"
  let aa = b"\xc0\xff\xd4\xa8\xdb\xc1"
  let spa = b"\x00\x90\x4c\x01\xc1\x07"
  let anonce = b"\xbe\x7a\x1c\xa2\x84\x34\x7b\x5b\xd6\x7d\xbd\x2d\xfd\xb4\xd9\x9f\x1a\xfa\xe0\xb8\x8b\xa1\x8e\x00\x87\x18\x41\x7e\x4b\x27\xef\x5f"
  let snonce = b"\x40\x4b\x01\x2f\xfb\x43\xed\x0f\xb4\x3e\xa1\xf2\x87\xc9\x1f\x25\x06\xd2\x1b\x4a\x92\xd7\x4b\x5e\xa5\x0c\x94\x33\x50\xce\x86\x71"
  let keys = wpa.pairwise_keys(pmk, aa, spa, anonce, snonce)?
  assert keys.kck.hex() == "c5f09e930ec8c0b15e02a9bb08d1d07c"
  assert keys.kek.hex() == "b4ad15f6067969a8372d0118689da13e"
  assert keys.tk.hex() == "168c2d4397b22a825e93070d197b143d"
  assert wpa.pairwise_keys(pmk, spa, aa, snonce, anonce)? == keys
  assert wpa.pairwise_keys(b"", aa, spa, anonce, snonce) is Err(_)
}

test test_mic_covers_declared_frame_bytes [error] {
  let original = bytes.concat([b"\x02\x03\x00\x5f\x02\x00\x8a\x00\x10", bytes.zero(90)?])
  let incoming = frame.parse_key(original)
  assert incoming != null
  let unsigned = frame.response(incoming, .PairwiseComplete, bytes.zero(32)?, b"")?
  let key = b"\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10"
  let signed = wpa.sign_response(key, unsigned)?
  let parsed = frame.parse_key(signed)
  assert parsed != null and wpa.verify_mic(key, parsed)?
  let changed = frame.parse_key(bytes.concat([signed[..16], b"\x01", signed[17..]]))
  assert changed != null and ! wpa.verify_mic(key, changed)?
  assert wpa.sign_response(key, signed) is Err(_)
}

test test_hostapd_hwsim_message_authenticates_and_unwraps [error] {
  let raw = b"\x02\x03\x00\x97\x02\x13\xca\x00\x10\x00\x00\x00\x00\x00\x00\x00\x02\x56\x4e\x5b\x4d\x2b\x06\x19\x74\xe7\x22\xc8\x2a\x31\x93\x77\x07\x95\xf8\xcd\xd5\x60\xf0\x4b\xbb\x49\x95\x46\x92\xe2\x11\x40\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x1f\x35\x25\x09\x24\x90\x09\x32\xeb\x45\x11\xe2\x35\xa7\x00\x5f\x00\x38\x8a\x69\xa2\xf5\xac\xe5\xff\xb0\xb9\x91\x3b\x34\x02\x29\x17\xf6\x94\x56\x4d\xa0\x20\x4c\xd5\xd9\xcb\x26\x30\x53\x6e\xde\xd9\x26\xf8\x31\xcb\x12\x18\x10\xb1\x18\xf7\x59\xa7\xd6\xb5\x32\x2f\x7b\x12\xdf\x4a\x0e\x36\xd4\x62\x94"
  let keys = wpa.PairwiseKeys(kck: b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", kek: b"\xde\x24\xe1\x1d\x72\xbc\x87\x57\x92\x4e\x4e\xda\x89\x29\x52\x0f", tk: b"\x47\x1a\x63\x3c\x6e\x1b\x31\x2c\xb7\x82\x3a\x48\x8a\xc1\x58\xa9")
  let rsn = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"
  let incoming = frame.parse_key(raw)
  assert incoming != null
  let data = wpa.authenticated_key_data(keys, incoming, rsn)?
  assert data.index == 1 and data.gtk != null
  assert data.gtk.hex() == "ee430eef973a301d3bd34911c922f931"
  assert wpa.authenticated_key_data(keys, incoming, b"invalid") is Err(_)
  let tampered = frame.parse_key(bytes.concat([raw[..110], b"\x00", raw[111..]]))
  assert tampered != null and wpa.authenticated_key_data(keys, tampered, rsn) is Err(_)
}
