use system.wifi_wpa_frame as frame
use system.wifi_wpa_handshake as handshake
use system.wifi_wpa_keys as keys

proc group_message(counter: Int, wrapped: Bytes) -> Result[Bytes, Error] {
  let header = bytes.concat([b"\x02\x03\x00\x7f\x02\x13\x82\x00\x00", bytes.pack_be(counter, 8)?, bytes.zero(80)?, b"\x00\x20", wrapped])
  keys.sign_response(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", header)
}

test test_station_rejects_invalid_context [error] {
  let pmk = bytes.concat([bytes.zero(31)?, b"\x01"])
  let ap = b"\x02\x00\x00\x00\x00\x00"
  let sta = b"\x02\x00\x00\x00\x01\x00"
  let rsn = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"
  let wmm_rsn = bytes.concat([rsn[..20], b"\x0c\x00"])
  assert handshake.STATION_RSN == rsn and handshake.WMM_RSN == wmm_rsn
  assert handshake.start(pmk, ap, sta, rsn) is Ok(_)
  assert handshake.start(pmk, ap, sta, wmm_rsn) is Ok(_)
  assert handshake.start(pmk, ap, sta, bytes.concat([rsn[..20], b"\x04\x00"])) is Err(_)
  assert handshake.start(pmk, ap, sta, bytes.concat([rsn[..20], b"\x8c\x00"])) is Err(_)
  assert handshake.start(pmk, ap, sta, bytes.concat([rsn[..7], b"\x02", rsn[8..]])) is Err(_)
  assert handshake.start(bytes.zero(32)?, ap, sta, rsn) is Err(_)
  assert handshake.start(pmk, ap, sta, rsn[..21]) is Err(_)
  assert handshake.start(pmk, ap, ap, rsn) is Err(_)
  assert handshake.start(pmk, b"\x01\x00\x00\x00\x00\x00", sta, rsn) is Err(_)
}

test test_hwsim_pairwise_and_replay [error] {
  let pmk = keys.passphrase_pmk(b"correct-horse-battery", b"gokrazy-hwsim")?
  let rsn = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"
  let initial = handshake.start(pmk, b"\x02\x00\x00\x00\x00\x00", b"\x02\x00\x00\x00\x01\x00", rsn)?
  let m1 = b"\x02\x03\x00\x5f\x02\x00\x8a\x00\x10\x00\x00\x00\x00\x00\x00\x00\x01\x56\x4e\x5b\x4d\x2b\x06\x19\x74\xe7\x22\xc8\x2a\x31\x93\x77\x07\x95\xf8\xcd\xd5\x60\xf0\x4b\xbb\x49\x95\x46\x92\xe2\x11\x40\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00"
  let m3 = b"\x02\x03\x00\x97\x02\x13\xca\x00\x10\x00\x00\x00\x00\x00\x00\x00\x02\x56\x4e\x5b\x4d\x2b\x06\x19\x74\xe7\x22\xc8\x2a\x31\x93\x77\x07\x95\xf8\xcd\xd5\x60\xf0\x4b\xbb\x49\x95\x46\x92\xe2\x11\x40\xff\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x00\x1f\x35\x25\x09\x24\x90\x09\x32\xeb\x45\x11\xe2\x35\xa7\x00\x5f\x00\x38\x8a\x69\xa2\xf5\xac\xe5\xff\xb0\xb9\x91\x3b\x34\x02\x29\x17\xf6\x94\x56\x4d\xa0\x20\x4c\xd5\xd9\xcb\x26\x30\x53\x6e\xde\xd9\x26\xf8\x31\xcb\x12\x18\x10\xb1\x18\xf7\x59\xa7\xd6\xb5\x32\x2f\x7b\x12\xdf\x4a\x0e\x36\xd4\x62\x94"
  let first = handshake.receive(initial, m1, b"\x9c\xf6\x4f\xb3\x40\xbd\x8a\xa3\x2c\x69\x4f\x90\x17\xd1\x82\xdb\xea\x4b\xa3\x9d\x89\x67\x58\x4c\xc3\xce\xf8\x54\xc8\xd0\x11\xec", false)?
  assert first != null
  let reply2 = frame.parse_key(first.reply)
  assert reply2 != null and reply2.info == 266
  assert reply2.data == rsn
  assert first.pairwise == null and first.group == null and ! first.authorize
  let wmm_rsn = bytes.concat([rsn[..20], b"\x0c\x00"])
  let wmm_initial = handshake.start(pmk, b"\x02\x00\x00\x00\x00\x00", b"\x02\x00\x00\x00\x01\x00", wmm_rsn)?
  assert wmm_initial.rsn == wmm_rsn
  let wmm_first = handshake.receive(wmm_initial, m1, b"\x9c\xf6\x4f\xb3\x40\xbd\x8a\xa3\x2c\x69\x4f\x90\x17\xd1\x82\xdb\xea\x4b\xa3\x9d\x89\x67\x58\x4c\xc3\xce\xf8\x54\xc8\xd0\x11\xec", false)?
  assert wmm_first != null
  let wmm_reply = frame.parse_key(wmm_first.reply)
  assert wmm_reply != null and wmm_reply.data == rsn
  assert keys.verify_mic(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", wmm_reply)?
  assert handshake.receive(wmm_first.next, m3, b"", false) is Err(_)
  let wmm_wrapped = b"\x60\x57\xf5\xfc\x35\x29\xd4\xc8\xf8\x60\x84\x06\x34\x02\xe1\x03\xea\x5a\x70\x4a\xb4\x38\xbe\xc0\x0e\x8b\x4a\x66\x6f\xe4\xf6\xec\xc5\x5c\xb3\xd9\xa8\xe6\xe5\xfa\xc0\xf7\xbc\x13\xa1\x41\x6c\xc5\x17\x61\xb5\xd2\x0e\x84\x11\xcd"
  let wmm_unsigned = bytes.concat([m3[..81], bytes.zero(16)?, m3[97..99], wmm_wrapped])
  let wmm_m3 = keys.sign_response(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", wmm_unsigned)?
  assert handshake.receive(first.next, wmm_m3, b"", false) is Err(_)
  let wmm_final = handshake.receive(wmm_first.next, wmm_m3, b"", false)?
  assert wmm_final != null
  assert wmm_final.pairwise != null and wmm_final.group != null and wmm_final.authorize
  let final = handshake.receive(first.next, m3, b"", false)?
  assert final != null
  assert wmm_final.pairwise == final.pairwise and wmm_final.group == final.group
  assert final.pairwise != null and final.pairwise.hex() == "471a633c6e1b312cb7823a488ac158a9"
  assert final.group != null and final.group.hex() == "ee430eef973a301d3bd34911c922f931"
  assert final.group_index == 1 and final.authorize
  let reply4 = frame.parse_key(final.reply)
  assert reply4 != null and reply4.info == 778
  assert handshake.receive(final.next, m3, b"", false)? == null
  let changed = frame.parse_key(bytes.concat([m3[..110], b"\x00", m3[111..]]))
  assert changed != null and handshake.receive(first.next, changed.authenticated, b"", false)? == null
  let corrupt_key_data = bytes.concat([m3[..81], bytes.zero(16)?, m3[97..110], b"\x00", m3[111..]])
  let authentic_corruption = keys.sign_response(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", corrupt_key_data)?
  let corrupt_frame = frame.parse_key(authentic_corruption)
  assert corrupt_frame != null
  assert keys.verify_mic(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", corrupt_frame)?
  assert crypto.aes128_key_unwrap(b"\xde\x24\xe1\x1d\x72\xbc\x87\x57\x92\x4e\x4e\xda\x89\x29\x52\x0f", corrupt_frame.data) is Err(_)
  assert handshake.receive(first.next, authentic_corruption, b"", false) is Err(_)
  let same = group_message(3, b"\xea\x16\xbc\x50\x9e\xa5\xed\x70\xc9\x64\x6b\xf1\x4f\x3c\x5f\xf3\x5b\x9d\x52\x76\xf4\x2b\x91\xa9\x06\x49\x46\x21\xba\xb6\x37\xf9")?
  let repeated = handshake.receive(final.next, same, b"", true)?
  assert repeated != null
  assert repeated.group == null and repeated.pairwise == null and ! repeated.authorize
  let rotated = group_message(4, b"\x18\xf8\xda\xba\x1c\xdf\x21\x9c\x25\x0f\xf7\x19\xd5\x3b\xd3\x05\xd2\xb9\x9e\x29\xef\xc5\x53\xe4\x4a\xb4\xd3\x2c\xa7\x08\x00\x23")?
  let invalid = bytes.concat([rotated[..9], b"\xff\xff\xff\xff\xff\xff\xff\xff", rotated[17..]])
  assert handshake.receive(repeated.next, invalid, b"", true)? == null
  let renewal = handshake.receive(repeated.next, rotated, b"", true)?
  assert renewal != null
  assert renewal.group_index == 2 and renewal.group != null
  assert renewal.group.hex() == "1112131415161718191a1b1c1d1e1f20"
  assert renewal.pairwise == null and ! renewal.authorize
  assert handshake.receive(renewal.next, rotated, b"", true)? == null
  let restart = bytes.concat([m1[..9], bytes.pack_be(5, 8)?, m1[17..]])
  let reused = b"\x9c\xf6\x4f\xb3\x40\xbd\x8a\xa3\x2c\x69\x4f\x90\x17\xd1\x82\xdb\xea\x4b\xa3\x9d\x89\x67\x58\x4c\xc3\xce\xf8\x54\xc8\xd0\x11\xec"
  assert handshake.receive(renewal.next, restart, reused, true) is Err(_)
  let fresh = bytes.concat([bytes.zero(31)?, b"\x01"])
  assert handshake.receive(renewal.next, restart, fresh, false)? == null
  let pending = handshake.receive(renewal.next, restart, fresh, true)?
  assert pending != null
  assert pending.next.snonce == fresh
  let retransmit = keys.sign_response(b"\xe6\x9a\xd0\x4f\x76\xd5\xa0\xe3\xde\xd4\xb3\x38\x9b\xdb\x3d\x0c", bytes.concat([m3[..9], bytes.pack_be(6, 8)?, m3[17..81], bytes.zero(16)?, m3[97..]]))?
  let old_install = handshake.receive(pending.next, retransmit, b"", false)?
  assert old_install != null
  assert old_install.pairwise == null and old_install.next.snonce == fresh
  let wrapped = b"\x28\x08\x15\xf3\xc4\x84\xe3\x10\xf6\x4b\x13\x8d\x31\x5f\x10\xc7\x4f\xf4\x20\x41\x3b\x4f\x18\x1c\x54\x62\x41\x35\xc8\x79\xbb\x94\x5c\x69\x58\x63\x05\x4c\x0c\x53\x2d\x28\x23\xaf\x00\x47\x5d\x4e\xa3\x68\x0b\x35\xda\x96\x9c\xe4"
  let unsigned = bytes.concat([b"\x02\x03\x00\x97\x02\x13\xca\x00\x10", bytes.pack_be(7, 8)?, bytes.zero(31)?, b"\x02", bytes.zero(48)?, b"\x00\x38", wrapped])
  let rekey = keys.sign_response(b"\x6d\x25\xa0\xd4\xda\xda\x96\x79\x37\x9d\x66\xf9\xf6\x8d\x4b\x11", unsigned)?
  let pairwise_renewal = handshake.receive(old_install.next, rekey, b"", true)?
  assert pairwise_renewal != null
  assert pairwise_renewal.pairwise != null
  assert pairwise_renewal.pairwise.hex() == "37bde97a02a24417303f008fc19de9c2"
  assert pairwise_renewal.group_index == 2 and ! pairwise_renewal.authorize
  assert pairwise_renewal.next.snonce == null
}
