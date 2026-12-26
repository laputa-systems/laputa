##! Supervises the service that lends the screen and the input devices to the compositor.
## The service record.
export let service = {
  name: "seat",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-seat/seat.xsh"], env: {PATH: "/usr/bin:/bin"}),
  dependencies: {need: ["devices"]},
  targets: ["boot"],
  readiness: "notify",
  restart: {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000},
}
