use system.wifi_saved as saved
use system.wifi_service_protocol as protocol

test test_legacy_requests_are_exact_and_bounded [error] {
  let req = {request: "join", ssid: "686f6d65", password: "fixture password", protection: "wpa2"}
  assert protocol.decode(bytes.from_text(json.encode(req)?))? == .Join(saved.Network(b"home", .Psk), b"fixture password")
  assert protocol.decode(bytes.from_text(json.encode({...req, protection: "wpa3"})?))? == .Join(saved.Network(b"home", .Sae), b"fixture password")
  assert protocol.decode(b"{\"request\":\"forget\",\"ssid\":\"686f6d65\",\"password\":null}")? == .Forget(b"home")
  assert protocol.decode(b"{\"request\":\"look\",\"ssid\":null,\"password\":null}")? == .Look
  for invalid in [
    json.encode({...req, request: "forget"})?,
    json.encode({...req, request: "look"})?,
    json.encode({...req, request: "restart"})?,
    json.encode({...req, security: "psk"})?,
    json.encode({...req, protection: "password"})?,
    json.encode({...req, protection: null})?,
    "{\"request\":\"join\",\"ssid\":\"686f6d65\",\"password\":\"fixture password\"}",
    "{\"request\":\"look\",\"protection\":\"wpa3\"}",
    json.encode({...req, ssid: "686F6D65"})?,
    json.encode({...req, ssid: "00"})?,
    "fixture password",
  ] {
    assert protocol.decode(bytes.from_text(invalid)) is Err(protocol.ControlError.Invalid)
  }
  assert protocol.decode(bytes.zero(513)?) is Err(protocol.ControlError.Oversize)
}

test test_root_step_rejects_args_or_long_input_without_echo [fs, process, error] { |ctx|
  let secret = "fixture password"
  let log = fp"{ctx.temp_root}/stdout"
  let errors = fp"{ctx.temp_root}/stderr"
  for extra in [[], ["unexpected"]] {
    let argv = [ctx.xsh_bin.display(), "system/wifi_control.xsh", "--", @extra]
    let command = process.command_argv(ctx.xsh_bin, argv, stdin: bytes.from_text(secret.repeat(48)?), stdout: log, stderr: errors)
    let status = process.run(command)?
    assert ! status.ok and log.read_bytes()?.is_empty()
    assert errors.read_text()?.trim() == "wifi: station unavailable or request refused"
  }
}
