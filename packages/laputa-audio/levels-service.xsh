##! Saves sound levels to /var/lib/alsa/asound.state when they change and when the system stops.
## Service declaration.
export let service = {
  name: "audio-levels",
  kind: "longrun",
  command: process.command_argv(
    p"/usr/bin/alsactl",
    ["alsactl", "--period=10", "--pid-file=/run/laputa-audio/levels.pid", "daemon"],
    env: {PATH: "/usr/bin:/bin"},
  ),
  dependencies: {need: ["audio"]},
  targets: ["boot"],
  restart: {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000},
}

## alsactl does not save when it is told to stop.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {
  run /usr/bin/alsactl "store"
}
