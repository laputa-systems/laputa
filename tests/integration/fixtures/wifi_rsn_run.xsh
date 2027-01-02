##! Run the WPA2 station prototype against a simulated access point in an isolated Workstation guest.
use tests.integration.fixtures.wifi_rsn_lab as lab

cli main(image: Path, kernel: Path, access_point: Path, runtime: Path, core: Path, memory = "4G", minutes = 6, hostapd = false) [fs, process, net, time, io, error] {
  let fixtures = path.absolute(process.script_path()?)?.resolve()?.parent()
  let root = fixtures.parent().parent().parent()
  let result = lab.run_lab(image, kernel, access_point, runtime, core, hostapd, fp"{fixtures}/wifi_rsn_launch.xsh", [
    {from: fp"{fixtures}/wifi_rsn_guest.xsh", to: "wifi_rsn_guest.xsh"},
    @[{from: fp"{root}/system/{name}.xsh", to: f"{name}.xsh"} for name in ["wifi_station", "wifi_rsn", "wifi_wpa_frame", "wifi_wpa_handshake", "wifi_wpa_keys"]],
  ], memory, minutes)?
  print f"WPA2 station: ok in {result.elapsed_ms} ms"
}
