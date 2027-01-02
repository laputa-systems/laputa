use lib.nl80211 as nl
use system.wifi_pmf as pmf
use system.wifi_rsn as rsn
use system.wifi_wpa_frame as frame

const AP = b"\x02\x00\x00\x00\x00\x00"
const LOCAL = b"\x02\x00\x00\x00\x01\x00"
const SAE_WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x08\xcc\x00"

test test_sae_four_way_matches_independent_openssl_vector [error] {
  let nonce = b"\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11\x11"
  let snonce = b"\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22\x22"
  let pmk = b"33333333333333333333333333333333"
  let first = bytes.concat([b"\x02\x03\x00\x5f\x02\x00\x88\x00\x10", bytes.zero(7)?, b"\x01", nonce, bytes.zero(50)?])
  let pmkid = b"synthetic pmk id"
  let initial = pmf.State(pmk:, pmkid:, ap: AP, local: LOCAL, observed: pmf.SAE_RSN, pending: null, installed: null)
  let start = pmf.receive(7, initial, rsn.ControlFrame(first, false), snonce)?
  assert start != null
  guard let proof = start.next.pending else { fail "expected pending pairwise proof" }
  guard let reply = nl.pick(nl.parse_attrs(bytes.concat(start.requests[0].attrs), 0), 51) else { fail "expected pairwise response" }
  assert proof.ptk.kck.hex() == "bda3c70eb9e9d3b121f050d016c47740"
  assert proof.ptk.kek.hex() == "a8bbd2b6423eb5060c6a2876e8cafda3"
  assert proof.ptk.tk.hex() == "15bb0597478042b75471f00ce908b9ad"
  assert reply[5..7] == b"\x01\x08" and reply[99..] == pmf.association_elements()
  let wrong_suite = bytes.concat([first[..6], b"\x8a", first[7..]])
  assert pmf.receive(7, initial, rsn.ControlFrame(wrong_suite, false), snonce)? == null
  let tag = b"\xf7\x86\x01\x9a\x1c\x00\xb5\xb6\x68\x13\xe6\x7e\xa6\x04\x69\x45"
  let wrapped = b"\xb3\x80\x5b\xd1\xb9\xc0\x4a\xf4\x5e\xdf\x14\x3b\x0e\xfe\x6a\xdd\x62\x38\xeb\x1f\xd3\x32\x68\xcb\x5c\xc6\x95\xa9\xe6\x5f\xbc\x23\x14\xe5\xee\xbf\xe2\x83\x0d\xf7\x87\x59\x9f\x40\x33\x95\xc0\x2d\x64\xfc\x47\x28\xe4\x98\x74\xf8\x47\xaf\xbc\x0e\x00\x52\x38\x94\x64\x80\x0b\x66\xc1\x8a\xc6\x2d\x83\x81\x95\x99\xa2\xe9\x21\xd2\x1f\x04\x0d\xa6\xf6\x9e\xb7\x2d"
  let third = bytes.concat([b"\x02\x03\x00\xb7\x02\x13\xc8\x00\x10", bytes.zero(7)?, b"\x02", nonce, bytes.zero(32)?, tag, b"\x00\x58", wrapped])
  let installed = pmf.receive(7, start.next, rsn.ControlFrame(third, false), b"")?
  assert installed != null
  let far_ahead = bytes.concat([first[..9], b"\xff\xff\xff\xff\xff\xff\xff\xff", b"5".repeat(32)?, first[49..]])
  var crowded: pmf.State = start.next
  for _ in range(20) {
    let answered = pmf.receive(7, crowded, rsn.ControlFrame(far_ahead, false), b"")?
    assert answered != null
    crowded = answered.next
  }
  assert pmf.receive(7, crowded, rsn.ControlFrame(third, false), b"")? == installed, "starts from anyone in range must not keep out message three"
  for nonce_field in [bytes.zero(32)?, snonce] {
    for info in [first[..17], third[..17]] {
      assert pmf.receive(7, start.next, rsn.ControlFrame(bytes.concat([info, nonce_field, if info == first[..17] { first[49..] } else { third[49..] }]), false), b"")? == null
    }
  }
  let requests = installed.requests
  assert installed.change == .Pairwise and installed.next.pending == null
  assert [r.cmd for r in requests] == [129, 11, 11, 11, 18]
  let management = nl.parse_attrs(bytes.concat(requests[3].attrs), 0)
  assert nl.pick_uint(management, 9) == 1027078 and nl.pick_uint(management, 8) == 4
  assert nl.pick(management, 10) == b"\x01\x02\x03\x04\x05\x06"
  assert nl.pick(management, 7) == b"UUUUUUUUUUUUUUUU"
  assert pmf.receive(7, {...start.next, observed: SAE_WMM_RSN}, rsn.ControlFrame(third, false), b"") is Err(_)
  let missing_igtk = bytes.concat([third[..81], b"\x1f\xf6\x66\x74\x13\x0b\x87\x6c\x82\x2b\xbb\x93\x1e\xf5\xb6\x91", b"\x00\x58", b"\x04\xe0\x81\x62\xe4\x1e\xf4\x13\x20\xe5\x33\x19\xf1\x1c\x13\xe5\x5d\xe8\x03\x64\x4b\x4c\xc3\xfc\xfe\x5f\xd8\xa2\x4f\xe8\x29\x69\xd6\xa1\x52\xc3\xee\x3a\x80\x8d\x41\x66\xdd\x93\xf8\x91\xf1\xb6\x30\x26\xb9\x7d\xc8\x9c\xf1\x47\x17\x06\x44\x51\x56\x10\x84\xc6\x91\x62\x36\xa4\x14\xbf\x97\xb6\x03\x4b\x8b\xcf\x9f\x92\x60\xde\xbb\xa2\x21\xfe\x18\x6c\x1a\xf6"])
  let unsigned = bytes.concat([third[..81], bytes.zero(16)?, missing_igtk[97..]])
  assert crypto.aes128_cmac(proof.ptk.kck, unsigned)? == missing_igtk[81..97]
  assert pmf.receive(7, start.next, rsn.ControlFrame(missing_igtk, false), b"") is Err(_)
  assert pmf.receive(7, installed.next, rsn.ControlFrame(third, false), b"")? == null
  let retry_frame = signed_counter(third, proof.ptk.kck, 3)?
  let repeated = pmf.receive(7, installed.next, rsn.ControlFrame(retry_frame, false), b"")?
  assert repeated != null
  assert repeated.change == .Idle and repeated.requests.len() == 1 and repeated.requests[0].cmd == 129
  assert pmf.receive(7, repeated.next, rsn.ControlFrame(retry_frame, false), b"")? == null
  let renew = bytes.concat([first[..5], b"\x02\x88", first[7..9], bytes.pack_be(4, 8)?, first[17..]])
  let new_nonce = b"44444444444444444444444444444444"
  assert pmf.receive(7, repeated.next, rsn.ControlFrame(renew, false), new_nonce)? == null
  assert pmf.receive(7, repeated.next, rsn.ControlFrame(renew, true), snonce) is Err(_)
  let pending = pmf.receive(7, repeated.next, rsn.ControlFrame(renew, true), new_nonce)?
  assert pending != null
  let again = pmf.receive(7, pending.next, rsn.ControlFrame(renew, true), b"")?
  assert again != null
  assert pending.requests == again.requests and pending.next.installed == repeated.next.installed
  let attempt_three = pmf.receive(7, again.next, rsn.ControlFrame(renew, true), b"")?
  assert attempt_three != null
  let attempt_four = pmf.receive(7, attempt_three.next, rsn.ControlFrame(renew, true), b"")?
  assert attempt_four != null
  assert pmf.receive(7, attempt_four.next, rsn.ControlFrame(renew, true), b"") is Err(rsn.RsnError.HandshakeTimeout {..})
  let tx = nl.parse_attrs(bytes.concat(pending.requests[0].attrs), 0)
  assert nl.pick(tx, 103) == null
  guard let second = nl.pick(tx, 51) else { fail "missing renewal response" }
  assert second[5..7] == b"\x03\x08"
  let old = pmf.receive(7, pending.next, rsn.ControlFrame(signed_counter(third, proof.ptk.kck, 5)?, true), b"")?
  assert old != null
  assert old.next.pending == pending.next.pending and old.change == .Idle and old.requests.len() == 1
  let other_start = bytes.concat([first[..17], b"\x12", first[18..]])
  let interposed = pmf.receive(7, start.next, rsn.ControlFrame(other_start, false), b"")?
  assert interposed != null
  let accepted = pmf.receive(7, interposed.next, rsn.ControlFrame(third, false), b"")?
  assert accepted != null
  assert accepted.next.installed == installed.next.installed
  check_group_rekey(old.next, proof.ptk.kck)
  for changed in [16, 17, 81, 99] {
    let altered = bytes.concat([third[..changed], b"\x00", third[changed + 1..]])
    assert pmf.receive(7, start.next, rsn.ControlFrame(altered, false), b"")? == null
  }
}

proc check_group_rekey(state: pmf.State, kck: Bytes) [error] {
  let wrapped = b"\xee\x93\x2e\x4f\xe5\x76\x4b\x58\x2b\x44\xdf\xf7\x86\x00\x1f\xab\x30\x78\xf0\xfe\x2c\x72\x8e\xc6\x27\xe0\xd0\x21\xf0\x4d\x5b\x94"
  let unsigned = bytes.concat([b"\x02\x03\x00\x7f\x02\x13\x80\x00\x00", bytes.zero(88)?, b"\x00\x20", wrapped])
  let raw = signed_counter(unsigned, kck, 6)?
  assert pmf.receive(7, state, rsn.ControlFrame(raw, false), b"")? == null
  let rotated = pmf.receive(7, state, rsn.ControlFrame(raw, true), b"")?
  assert rotated != null
  assert rotated.change == .GroupKey and [r.cmd for r in rotated.requests] == [129, 11]
  guard let before = state.installed else { fail "missing original pairwise key" }
  guard let after = rotated.next.installed else { fail "missing renewed group key" }
  assert before.igtk == after.igtk and before.ptk == after.ptk and rotated.next.pending == state.pending
  assert after.index == 2 and after.gtk == b"ffffffffffffffff"
  let tx = nl.parse_attrs(bytes.concat(rotated.requests[0].attrs), 0)
  assert nl.pick(tx, 103) == null
  guard let reply = nl.pick(tx, 51) else { fail "missing group acknowledgement" }
  assert reply[5..7] == b"\x03\x00"
  let repeated = pmf.receive(7, rotated.next, rsn.ControlFrame(signed_counter(raw, kck, 7)?, true), b"")?
  assert repeated != null
  assert repeated.change == .Idle and repeated.requests.len() == 1
  assert pmf.receive(7, repeated.next, rsn.ControlFrame(raw, true), b"")? == null
}

proc signed_counter(raw: Bytes, key: Bytes, counter: Int) [error] -> Result[Bytes, Error] {
  let unsigned = bytes.concat([raw[..9], bytes.pack_be(counter, 8)?, raw[17..81], bytes.zero(16)?, raw[97..]])
  bytes.concat([unsigned[..81], crypto.aes128_cmac(key, unsigned)?, unsigned[97..]])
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
