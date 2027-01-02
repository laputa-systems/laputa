use system.wifi_controller as ctl
use system.wifi_rsn as rsn
use system.wifi_saved as store
use system.wifi_service_protocol as protocol
use system.wifi_station as station

const PSK = store.Network(b"home", .Psk)
const SAE = store.Network(b"home", .Sae)

pure offer(network: store.Network, strength: Int) -> ctl.Offer {
  let ap = station.Candidate(ssid: network.ssid, bssid: b"\x02\x00\x00\x00\x01\x00", frequency: 2412)
  ctl.Offer(network:, candidate: rsn.ProtectedCandidate(ap, b""), signal: strength)
}

test test_same_name_requires_one_suite [error] {
  assert protocol.resolve(b"home", [PSK, PSK])? == PSK
  assert protocol.resolve(b"home", [SAE, SAE])? == SAE
  assert protocol.resolve(b"home", [PSK, SAE]) is Err(protocol.ControlError.Ambiguous)
  assert protocol.resolve(b"home", [SAE, PSK]) is Err(protocol.ControlError.Ambiguous)
  assert protocol.resolve(b"Home", [PSK]) is Err(protocol.ControlError.Unavailable)
  assert protocol.confirm(PSK, [PSK, PSK])? == PSK
  assert protocol.confirm(SAE, [SAE])? == SAE
  assert protocol.confirm(SAE, [PSK]) is Err(protocol.ControlError.Unavailable)
  assert protocol.confirm(PSK, [SAE]) is Err(protocol.ControlError.Unavailable)
  assert protocol.confirm(SAE, [PSK, SAE]) is Err(protocol.ControlError.Ambiguous)
}

test test_overview_hides_secrets_and_collapses_bss [error] {
  let psk = offer(PSK, -61)
  let sae = offer(SAE, -40)
  let normal = protocol.overview([psk, offer(PSK, -55)], [PSK], psk)
  assert normal.saved == ["686f6d65"] and normal.connected == "686f6d65"
  assert normal.networks == [protocol.Network(ssid: "686f6d65", signal: -55, protection: "wpa2")]
  assert protocol.overview([sae], [], null).networks[0].protection == "wpa3"
  assert protocol.overview([psk, sae], [], null).networks[0].protection == "other"
  assert protocol.overview([psk], [SAE], null).networks[0].protection == "other"
  let absent = protocol.overview([], [SAE], null)
  assert absent.connected == "" and absent.networks.is_empty() and absent.saved == normal.saved
}

test test_socket_requires_complete_bounded_input [fs, net, process, time, error] { |ctx|
  let path = fp"{ctx.temp_root}/station.sock"
  let listener = unix.listen_stream(path)?
  defer unix.close_fd(listener)
  for raw in [b"{\"request\":\"look\"}", bytes.zero(513)?] {
    let client = unix.connect_stream(path, 1s)?
    defer unix.close_fd(client)
    let peer = unix.accept_stream(listener, 1s)?
    defer unix.close_fd(peer)
    assert protocol.receive(peer, time.monotonic()? + 10000000) is Err(protocol.ControlError.Timeout)
    unix.write_all_fd(client, raw)
    linux.shutdown(client, linux.net_constants().SHUT_WR)
    let result = protocol.receive(peer, time.monotonic()? + 1000000000)
    if raw.len() > 512 {
      assert result is Err(protocol.ControlError.Oversize)
    } else {
      assert result == Ok(protocol.Look)
    }
  }
}
