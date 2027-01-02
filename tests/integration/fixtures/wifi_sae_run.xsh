##! Isolated WPA3-Personal station drill against a temporary hostapd reference peer.
use tests.integration.fixtures.wifi_rsn_lab as lab

cli main(image: Path, kernel: Path, hostapd: Path, libcrypto: Path, runtime: Path, core: Path, memory = "4G", minutes = 6) [fs, process, net, time, io, error] {
  let fixtures = path.absolute(process.script_path()?)?.resolve()?.parent()
  let root = fixtures.parent().parent().parent()
  let result = lab.run_lab(image, kernel, hostapd, runtime, core, true, fp"{fixtures}/wifi_sae_launch.xsh", [
    {from: fp"{fixtures}/wifi_sae_guest.xsh", to: "wifi_sae_guest.xsh"},
    {from: libcrypto, to: "libcrypto.so.3"},
    @[{from: fp"{root}/system/{name}.xsh", to: f"{name}.xsh"} for name in ["wifi_station", "wifi_rsn", "wifi_wpa_frame", "wifi_wpa_handshake", "wifi_wpa_keys", "wifi_pmf", "wifi_sae"]],
  ], memory, minutes)?
  print f"SAE station passed in {result.elapsed_ms} ms"
}
