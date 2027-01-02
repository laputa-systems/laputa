##! xinit service for the native Wi-Fi station on wlan0. The process sleeps until there is such an interface.
## The service record.
export let service = {
  name: "laputa-station",
  kind: "longrun",
  command: process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", "/usr/lib/laputa/when-link.xsh", "wlan0", "/usr/bin/xsh", "/usr/lib/laputa-station/system/wifi_service.xsh"],
    env: {PATH: "/usr/bin:/bin", XSH_MODULE_PATH: "/usr/lib/laputa-station:/usr/lib/xsh/core"},
  ),
  targets: ["boot"],
  restart: {mode: "always", delay_ms: 500, max_delay_ms: 30000, stable_after_ms: 10000},
  logging: "append",
}
