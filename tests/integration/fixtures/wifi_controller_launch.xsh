##! Run only this station drill with the candidate XSH and core modules.
const ROOT = p"/usr/lib/laputa-drill"
for directory in ["lib", "system"] {
  fp"{ROOT}/{directory}".mkdir()
  let modules = if directory == "lib" { ["gnu", "nl80211"] } else { ["wifi_station", "wifi_rsn", "wifi_wpa_frame", "wifi_wpa_handshake", "wifi_wpa_keys", "wifi_pmf", "wifi_sae", "wifi_name", "wifi_saved", "wifi_controller"] }
  for name in modules {
    fp"{ROOT}/{name}.xsh".copy(to: fp"{ROOT}/{directory}/{name}.xsh")
  }
}
env ({XSH_MODULE_PATH: f"{ROOT}"}) {
  run fp"{ROOT}/xsh" fp"{ROOT}/wifi_controller_guest.xsh"
}
