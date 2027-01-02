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

test test_wpa2_and_mixed_akm_offers_are_strict [error] {
  let legacy = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x02\x00\x00"
  let required = bytes.concat([legacy[..20], b"\xc0\x00"])
  let sha = bytes.concat([legacy[..19], b"\x06\xc0\x00"])
  assert wpa.offer_suite(legacy) == wpa.OfferedPsk(.Legacy)
  assert wpa.offer_suite(required) == wpa.OfferedPsk(.LegacyPmf)
  assert wpa.offer_suite(sha) == wpa.OfferedPsk(.Sha256Pmf)
  let two = b"\x30\x18\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x02\x00\x00\x0f\xac\x02\x00\x0f\xac\x06\xc0\x00"
  assert wpa.offer_suite(two) == wpa.OfferedPsk(.Sha256Pmf)
  let mixed = bytes.concat([two[..23], b"\x08", two[24..]])
  assert wpa.offer_suite(mixed) == .OfferedSae
  assert wpa.offer_suite(bytes.concat([mixed[..24], b"\x40\x00"])) == null
  assert wpa.offer_suite(bytes.concat([two[..23], b"\x02", two[24..]])) == null
  assert wpa.offer_suite(bytes.concat([two[..23], b"\x07", two[24..]])) == null
  assert wpa.offer_suite(two[..two.len() - 1]) == null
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

test test_rsn_element_is_read_by_meaning [error] {
  let ccmp = b"\x01\x00\x00\x0f\xac\x04"
  let psk = b"\x01\x00\x00\x0f\xac\x02"
  let sae = b"\x01\x00\x00\x0f\xac\x08"
  let suites = bytes.concat([b"\x01\x00\x00\x0f\xac\x04", ccmp])
  for item in [
    {body: bytes.concat([suites, psk]), offer: wpa.OfferedPsk(.Legacy)},
    {body: bytes.concat([suites, b"\x01\x00\x00\x0f\xac\x06"]), offer: wpa.OfferedPsk(.Sha256)},
    {body: bytes.concat([suites, psk, b"\xc0\x00"]), offer: wpa.OfferedPsk(.LegacyPmf)},
    {body: bytes.concat([suites, psk, b"\xbd\x37"]), offer: wpa.OfferedPsk(.LegacyPmf)},
    {body: bytes.concat([suites, psk, b"\x80\x00\x00\x00\x00\x0f\xac\x06"]), offer: wpa.OfferedPsk(.LegacyPmf)},
  ] {
    assert wpa.offer_suite(bytes.concat([b"\x30", bytes.pack_be(item.body.len(), 1)?, item.body])) == item.offer, item.body.hex()
  }
  for body in [
    bytes.concat([suites, sae, b"\xc1\x00\x00\x00"]),
    bytes.concat([suites, sae, b"\xec\x00\x00\x00\x00\x0f\xac\x06"]),
    bytes.concat([suites, b"\x02\x00\x00\x0f\xac\x02\x00\x0f\xac\x08", b"\x80\x00"]),
  ] {
    assert wpa.offer_suite(bytes.concat([b"\x30", bytes.pack_be(body.len(), 1)?, body])) == .OfferedSae, body.hex()
  }
  let tkip = b"\x01\x00\x00\x0f\xac\x02"
  for body in [
    bytes.concat([suites, psk, b"\x40\x00"]), bytes.concat([suites, psk, b"\x00\x08"]),
    bytes.concat([suites, sae, b"\x80\x00"]), bytes.concat([suites, sae, b"\x40\x00"]), bytes.concat([suites, sae]),
    bytes.concat([suites, sae, b"\xc0\x00\x00\x00\x00\x0f\xac\x0b"]), bytes.concat([suites, sae, b"\xc0\x00\x01\x00"]),
    bytes.concat([tkip, ccmp, psk]), bytes.concat([ccmp, tkip, psk]), bytes.concat([b"\x02\x00", ccmp[2..], ccmp, psk]),
    bytes.concat([suites, b"\x02\x00\x00\x0f\xac\x02\x00\x0f\xac\x08"]), bytes.concat([suites, b"\x01\x00\x00\x0f\xac\x01"]),
    bytes.concat([suites, psk, b"\x00"]), bytes.concat([suites, psk, b"\x00\x00\x00"]), suites, b"",
  ] {
    assert wpa.offer_suite(bytes.concat([b"\x30", bytes.pack_be(body.len(), 1)?, body])) == null, body.hex()
  }
  let valid = bytes.concat([b"\x30\x14", suites, psk, b"\x00\x00"])
  assert wpa.offer_suite(valid) == wpa.OfferedPsk(.Legacy)
  assert wpa.offer_suite(valid[..21]) == null and wpa.offer_suite(bytes.concat([b"\xf4", valid[1..]])) == null
}
