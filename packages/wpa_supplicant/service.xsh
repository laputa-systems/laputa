##! xinit service module for wpa_supplicant on the first Wi-Fi interface, wlan0. It runs in the foreground, where its supervisor sees it end.
##! With `-M` it also starts without that interface and takes it when the kernel adds one, so a machine without Wi-Fi has an idle process and no restarts.
## The xinit service record.
export let service = {
  name: "wpa_supplicant",
  kind: "longrun",
  command: process.command_argv(
    p"/usr/bin/wpa_supplicant",
    ["/usr/bin/wpa_supplicant", "-M", "-i", "wlan0", "-D", "nl80211", "-c", "/etc/wpa_supplicant/wpa_supplicant.conf"],
    env: {PATH: "/usr/bin:/bin"},
  ),
  targets: ["boot"],
  restart: {mode: "always", delay_ms: 500, max_delay_ms: 30000, stable_after_ms: 10000},
  logging: "append",
}
