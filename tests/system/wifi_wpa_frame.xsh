use system.wifi_wpa_frame as wpa

proc frame(info: Bytes, data: Bytes) -> Result[Bytes, Error] {
  bytes.concat([b"\x02\x03\x00\x5f\x02", info, b"\x00\x10", bytes.zero(88)?, b"\x00\x00", data])
}

test test_eapol_key_frame_validates_lengths_and_type [error] {
  let raw = frame(b"\x00\x8a", b"")?
  let parsed = wpa.parse_key(raw)
  assert parsed != null
  assert parsed.info == 138
  assert parsed.replay == bytes.zero(8)?
  assert parsed.authenticated == raw
  assert wpa.parse_key(raw[..98]) == null
  assert wpa.parse_key(bytes.concat([raw[..3], b"\x60", raw[4..]])) == null
  assert wpa.parse_key(bytes.concat([raw[..1], b"\x00", raw[2..]])) == null
  assert wpa.parse_key(bytes.concat([raw[..4], b"\x01", raw[5..]])) == null
  assert wpa.parse_key(bytes.concat([raw[..98], b"\x01"])) == null
  let padded = wpa.parse_key(bytes.concat([raw, b"\x00\x00"]))
  assert padded != null and padded.authenticated == raw
}

test test_classifies_only_supported_ap_messages [error] {
  let m1 = wpa.parse_key(frame(b"\x00\x8a", b"")?)
  let m3 = wpa.parse_key(frame(b"\x13\xca", b"")?)
  let group = wpa.parse_key(frame(b"\x13\x82", b"")?)
  let unknown = wpa.parse_key(frame(b"\x00\x0a", b"")?)
  assert m1 != null and wpa.message_kind(m1) == .PairwiseStart
  assert m3 != null and wpa.message_kind(m3) == .PairwiseInstall
  assert group != null and wpa.message_kind(group) == .GroupInstall
  assert unknown != null and wpa.message_kind(unknown) == null
  let raw = frame(b"\x00\x8a", b"")?
  let forged = wpa.parse_key(bytes.concat([raw[..81], b"\x01", raw[82..]]))
  assert forged != null and wpa.message_kind(forged) == null
}

test test_unsigned_replay_counter_order {
  assert wpa.replay_after(b"\x80\x00\x00\x00\x00\x00\x00\x00", b"\x7f\xff\xff\xff\xff\xff\xff\xff")
  assert ! wpa.replay_after(b"\x00\x00\x00\x00\x00\x00\x00\x01", b"\x00\x00\x00\x00\x00\x00\x00\x01")
  assert ! wpa.replay_after(b"\xff", b"\x00")
}

test test_station_response_preserves_counter_and_encodes_lengths [error] {
  let raw = frame(b"\x00\x8a", b"")?
  let incoming = wpa.parse_key(bytes.concat([raw[..9], b"\x80\x00\x00\x00\x00\x00\x00\x01", raw[17..]]))
  assert incoming != null
  let reply = wpa.response(incoming, .PairwiseProof, bytes.zero(32)?, b"\x30\x02\x01\x00")?
  let parsed = wpa.parse_key(reply)
  assert parsed != null and parsed.info == 266 and parsed.replay == incoming.replay
  assert parsed.data == b"\x30\x02\x01\x00" and parsed.mic == bytes.zero(16)?
  assert wpa.response(incoming, .GroupComplete, b"", b"") is Err(_)
}

test test_group_key_elements_reject_duplicates_and_invalid_padding {
  let rsn = b"\x30\x02\x01\x00"
  let gtk = b"\xdd\x16\x00\x0f\xac\x01\x01\x00\x01\x02\x03\x04\x05\x06\x07\x08\x09\x0a\x0b\x0c\x0d\x0e\x0f\x10"
  let parsed = wpa.parse_key_data(bytes.concat([rsn, gtk, b"\xdd\x00\x00"]))
  assert parsed != null and parsed.rsn == rsn and parsed.index == 1
  assert parsed.gtk == gtk[8..]
  assert wpa.parse_key_data(bytes.concat([gtk, gtk])) == null
  assert wpa.parse_key_data(bytes.concat([rsn, rsn])) == null
  assert wpa.parse_key_data(bytes.concat([gtk, b"\xdd\x00\x01"])) == null
  assert wpa.parse_key_data(gtk[..gtk.len() - 1]) == null
}
