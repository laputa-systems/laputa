use lib.nl80211 as nl
use system.wifi_pmf as pmf
use system.wifi_wpa_frame as frame

const AP = b"\x02\x00\x00\x00\x00\x00"
const LOCAL = b"\x02\x00\x00\x00\x01\x00"

test test_sae_four_way_matches_independent_openssl_vector [error] {
  let nonce = b"\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11"
  let snonce = b"\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22"
  let pmk = b"33333333333333333333333333333333"
  let first = bytes.concat([b"\x02\x03\x00\x5f\x02\x00\x88\x00\x10", bytes.zero(7)?, b"\x01", nonce, bytes.zero(50)?])
  let pmkid = b"synthetic pmk id"
  let proof = pmf.prove(first, pmk, pmkid, AP, LOCAL, snonce)?
  assert proof.ptk.kck.hex() == "bda3c70eb9e9d3b121f050d016c47740"
  assert proof.ptk.kek.hex() == "a8bbd2b6423eb5060c6a2876e8cafda3"
  assert proof.ptk.tk.hex() == "15bb0597478042b75471f00ce908b9ad"
  assert proof.reply[5..7] == b"\x01\x08" and proof.reply[99..] == pmf.association_elements()
  let wrong_suite = bytes.concat([first[..6], b"\x8a", first[7..]])
  assert pmf.prove(wrong_suite, pmk, pmkid, AP, LOCAL, snonce) is Err(_)
  let tag = b"\xf7\x86\x01\x9a\x1c\x00\xb5\xb6\x68\x13\xe6\x7e\xa6\x04\x69\x45"
  let wrapped = b"\xb3\x80\x5b\xd1\xb9\xc0\x4a\xf4\x5e\xdf\x14\x3b\x0e\xfe\x6a\xdd\x62\x38\xeb\x1f\xd3\x32\x68\xcb\x5c\xc6\x95\xa9\xe6\x5f\xbc\x23\x14\xe5\xee\xbf\xe2\x83\x0d\xf7\x87\x59\x9f\x40\x33\x95\xc0\x2d\x64\xfc\x47\x28\xe4\x98\x74\xf8\x47\xaf\xbc\x0e\x00\x52\x38\x94\x64\x80\x0b\x66\xc1\x8a\xc6\x2d\x83\x81\x95\x99\xa2\xe9\x21\xd2\x1f\x04\x0d\xa6\xf6\x9e\xb7\x2d"
  let third = bytes.concat([b"\x02\x03\x00\xb7\x02\x13\xc8\x00\x10", bytes.zero(7)?, b"\x02", nonce, bytes.zero(32)?, tag, b"\x00\x58", wrapped])
  let requests = pmf.complete(7, AP, pmf.SAE_RSN, proof, third)?
  assert [r.cmd for r in requests] == [129, 11, 11, 11, 18]
  let management = nl.parse_attrs(bytes.concat(requests[3].attrs), 0)
  assert nl.pick_uint(management, 9) == 1027078 and nl.pick_uint(management, 8) == 4
  assert nl.pick(management, 10) == b"\x01\x02\x03\x04\x05\x06"
  assert nl.pick(management, 7) == b"UUUUUUUUUUUUUUUU"
  assert pmf.complete(7, AP, pmf.SAE_WMM_RSN, proof, third) is Err(_)
  let missing_igtk = bytes.concat([third[..81], b"\x1f\xf6\x66\x74\x13\x0b\x87\x6c\x82\x2b\xbb\x93\x1e\xf5\xb6\x91", b"\x00\x58", b"\x04\xe0\x81\x62\xe4\x1e\xf4\x13\x20\xe5\x33\x19\xf1\x1c\x13\xe5\x5d\xe8\x03\x64\x4b\x4c\xc3\xfc\xfe\x5f\xd8\xa2\x4f\xe8\x29\x69\xd6\xa1\x52\xc3\xee\x3a\x80\x8d\x41\x66\xdd\x93\xf8\x91\xf1\xb6\x30\x26\xb9\x7d\xc8\x9c\xf1\x47\x17\x06\x44\x51\x56\x10\x84\xc6\x91\x62\x36\xa4\x14\xbf\x97\xb6\x03\x4b\x8b\xcf\x9f\x92\x60\xde\xbb\xa2\x21\xfe\x18\x6c\x1a\xf6"])
  let unsigned = bytes.concat([third[..81], bytes.zero(16)?, missing_igtk[97..]])
  assert crypto.aes128_cmac(proof.ptk.kck, unsigned)? == missing_igtk[81..97]
  assert pmf.complete(7, AP, pmf.SAE_RSN, proof, missing_igtk) is Err(_)
  for changed in [16, 17, 81, 99] {
    let altered = bytes.concat([third[..changed], b"\x00", third[changed + 1..]])
    assert pmf.complete(7, AP, pmf.SAE_RSN, proof, altered) is Err(_)
  }
}

test test_management_key_is_unique_and_indexed [error] {
  let header = b"\xdd\x1c\x00\x0f\xac\x09"
  let body = b"\x05\x00\x01\x02\x03\x04\x05\x06UUUUUUUUUUUUUUUU"
  let valid = bytes.concat([header, body])
  let parsed = frame.parse_protected_data(valid)
  assert parsed != null and parsed.igtk != null and parsed.igtk.index == 5
  for invalid in [
    bytes.concat([valid, valid]), valid[..29], bytes.concat([header, b"\x03", body[1..]]),
    bytes.concat([header, body[..8], bytes.zero(16)?]), bytes.concat([pmf.H2E, pmf.H2E]),
  ] {
    assert frame.parse_protected_data(invalid) == null
  }
}
