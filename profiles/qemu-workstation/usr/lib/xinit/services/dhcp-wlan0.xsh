##! xinit service for the DHCPv4 client on the Wi-Fi interface. The process sleeps until there is one, and nothing waits for it or for a lease.
##! Its default route has a higher metric than the wired one, which `dhcp-eth0` gives the default of 100, so a cable wins.
const INTERFACE = "wlan0"
const METRIC = 600

## The service record.
export let service = {
  name: "dhcp-wlan0",
  kind: "longrun",
  command: process.command_argv(
    p"/usr/bin/xsh",
    [
      "xsh", "/usr/lib/laputa/when-link.xsh", INTERFACE,
      "/usr/bin/dhcpc", "--lease-dir", "/var/lib/dhcpc", "--run-dir", "/run/dhcpc", "--resolv-dir", "/etc", "--resolv-name", "resolv.conf", "--static-file", "/etc/dhcpc/resolv.static",
      "--metric", f"{METRIC}", INTERFACE,
    ],
    env: {PATH: "/usr/bin:/bin"},
  ),
  targets: ["boot"],
  stop_timeout_ms: 2000,
  restart: {mode: "always", delay_ms: 500, max_delay_ms: 30000, stable_after_ms: 10000},
  logging: "append",
}
