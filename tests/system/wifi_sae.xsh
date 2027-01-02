use lib.nl80211 as nl
use system.wifi_sae as sae
use system.wifi_pmf as pmf
use system.wifi_station as station
use system.wifi_rsn as rsn

const AP = b"\x02\x00\x00\x00\x00\x00"
const LOCAL = b"\x02\x00\x00\x00\x01\x00"
const SAE_WMM_RSN = b"\x30\x14\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x08\xcc\x00"

test test_sae_renewal_requires_independent_sockets [process, net, time, env, error] {
  let owner = nl.Client(fd: 10, family: 27)
  let events = nl.Client(fd: 11, family: 27)
  let client = nl.Client(fd: 12, family: 27)
  let interface = nl.Interface(name: "wlan0", index: 7, phy: 1)
  let state = pmf.State(pmk: b"", pmkid: b"", ap: AP, local: LOCAL, observed: pmf.SAE_RSN, pending: null, installed: null)
  let session = sae.Session(owner:, interface:, state:)
  assert sae.renew(owner, events, session, 0) is Err(rsn.RsnError.SharedSocket {..})
  assert sae.renew(client, owner, session, 0) is Err(rsn.RsnError.SharedSocket {..})
  assert sae.renew(client, client, session, 0) is Err(rsn.RsnError.SharedSocket {..})
  assert sae.renew(client, events, session, 0) is Err(rsn.RsnError.HandshakeTimeout {..})
}

proc advert(elements: Bytes) [error] -> Result[nl.Message, Error] {
  let bss = bytes.concat([nl.attr(1, AP)?, nl.attr_u32(2, 2412)?, nl.attr_u16(5, 17)?,
    nl.attr(6, bytes.concat([b"\x00\x04home", elements]))?, nl.attr_u32(10, 5)?])
  nl.Message(cmd: nl.CMD.new_scan_results, attrs: [nl.Attr(kind: 47, data: bss)])
}

test test_sae_requires_exact_h2e_and_pmf_offer [error] {
  let elements = pmf.association_elements()
  let offer = advert(elements)?
  let chosen = sae.candidate(offer, b"home")
  assert chosen != null and chosen.rsn == pmf.SAE_RSN
  assert station.rsn_candidate(offer, b"home", pmf.SAE_RSN) == null
  assert sae.candidate(offer, b"away") == null
  let wmm = sae.candidate(advert(bytes.concat([SAE_WMM_RSN, pmf.H2E]))?, b"home")
  assert wmm != null and wmm.rsn == SAE_WMM_RSN
  for changed in [
    pmf.SAE_RSN, bytes.concat([elements, pmf.H2E]), bytes.concat([elements, pmf.SAE_RSN]),
    bytes.concat([pmf.SAE_RSN, b"\xf4\x01\x00"]), bytes.concat([elements[..20], b"\x80", elements[21..]]),
    bytes.concat([elements[..19], b"\x02", elements[20..]]), bytes.concat([elements, b"\xdd\x04\x00\x50\xf2\x01"]),
  ] {
    assert sae.candidate(advert(changed)?, b"home") == null
  }
  let attrs = nl.parse_attrs(bytes.concat(sae.association_attrs(7, chosen.network)?), 0)
  assert nl.pick_uint(attrs, 66) == 1 and nl.pick_uint(attrs, 76) == 1027080
  assert nl.pick_uint(attrs, 73) == 1027076 and nl.pick_uint(attrs, 74) == 1027076
  assert nl.pick(attrs, 42) == elements
  for flag in [68, 204, 264] { assert nl.pick(attrs, flag) == b"" }
}

test test_mixed_offer_prefers_sae_without_psk_fallback [error] {
  let mixed = b"\x30\x18\x01\x00\x00\x0f\xac\x04\x01\x00\x00\x0f\xac\x04\x02\x00\x00\x0f\xac\x02\x00\x0f\xac\x08\x8c\x00"
  let h2e = advert(bytes.concat([mixed, pmf.H2E]))?
  let chosen = sae.candidate(h2e, b"home")
  assert chosen != null and chosen.rsn == mixed
  assert rsn.candidate(h2e, b"home") == null
  let no_h2e = advert(mixed)?
  assert sae.candidate(no_h2e, b"home") == null and rsn.candidate(no_h2e, b"home") == null
}

test test_sae_transactions_require_correct_peer_group_and_status [error] {
  let header = bytes.concat([b"\xb0\x00\x00\x00", LOCAL, AP, AP, b"\x00\x00\x03\x00"])
  let commit = bytes.concat([header, b"\x01\x00\x7e\x00\x13\x00", bytes.zero(96)?])
  assert sae.auth_response(commit, AP, LOCAL, 1) == bytes.zero(96)?
  assert sae.auth_response(commit, LOCAL, AP, 1) == null
  assert sae.auth_response(commit, AP, LOCAL, 2) == null
  assert sae.auth_response(commit[..127], AP, LOCAL, 1) == null
  for offset in [0, 4, 10, 16, 24, 26, 28, 30] {
    let altered = bytes.concat([commit[..offset], b"\x00", commit[offset + 1..]])
    assert sae.auth_response(altered, AP, LOCAL, 1) == null
  }
  assert sae.token_request(commit, AP, LOCAL) == null
  let confirm = bytes.concat([header, b"\x02\x00\x00\x00\x01\x00", bytes.zero(32)?])
  assert sae.auth_response(confirm, AP, LOCAL, 2) == confirm[30..]
  assert sae.auth_response(bytes.concat([confirm[..28], b"\x0f", confirm[29..]]), AP, LOCAL, 2) == null
}

test test_sae_token_request_is_an_exact_h2e_container [error] {
  let header = bytes.concat([b"\xb0\x00\x00\x00", LOCAL, AP, AP, b"\x00\x00\x03\x00\x01\x00\x4c\x00\x13\x00"])
  let container = bytes.concat([b"\xff\x21\x5d", bytes.zero(32)?])
  let request = bytes.concat([header, container])
  assert sae.token_request(request, AP, LOCAL) == container
  assert sae.auth_response(request, AP, LOCAL, 1) == null
  assert sae.token_request(request, LOCAL, AP) == null
  for offset in [0, 4, 10, 16, 24, 26, 28, 30, 32, 33, 34] {
    let altered = bytes.concat([request[..offset], b"\x00", request[offset + 1..]])
    assert sae.token_request(altered, AP, LOCAL) == null
  }
  for malformed in [header, bytes.concat([header, b"\xff\x01\x5d"]), bytes.concat([header, bytes.zero(32)?]),
    request[..request.len() - 1], bytes.concat([request, b"\x00"])] {
    assert sae.token_request(malformed, AP, LOCAL) == null
  }
}
