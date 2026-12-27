##! Gives device nodes their group and mode, at boot and as devices arrive. A new block device starts automount.xsh.
## The service record.
export let service = {
  name: "devices",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-devices/devices.xsh", "--", "watch", "desktop", "/usr/lib/laputa/automount.xsh"], env: {PATH: "/usr/bin:/bin"}),
  targets: ["boot"],
  readiness: "notify",
  restart: {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000},
}
