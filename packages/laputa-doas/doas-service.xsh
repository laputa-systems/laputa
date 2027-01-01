##! Supervises the service that runs commands for doas.
## The service record.
export let service = {
  name: "doas",
  kind: "longrun",
  command: process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-doas/service.xsh"], env: {PATH: "/usr/bin:/bin"}),
  targets: ["boot"],
  readiness: "notify",
  # Commands and the processes that watch them outlive a restart. They have sessions of their own.
  stop_scope: "group",
  restart: {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000},
}
