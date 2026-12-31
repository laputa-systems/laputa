##! Supervises the sound routing of the desktop.
const ACCESS = {
  read: ["/usr", "/proc/asound", "/proc/sys/kernel/random"],
  write: ["/dev/snd", "/run/laputa-audio", "/var/lib/laputa-audio"],
  network: false,
}

## Service declaration.
export let service = {
  name: "audio",
  kind: "longrun",
  confine: ACCESS,
  command: process.command_argv(p"/usr/bin/xsh", ["xsh", "/usr/lib/laputa-audio/audio.xsh"], env: {PATH: "/usr/bin:/bin"}),
  dependencies: {uses: ["devices"]},
  targets: ["boot"],
  ready_timeout_ms: 20000,
  restart: {mode: "always", delay_ms: 1000, max_delay_ms: 30000, stable_after_ms: 10000},
}

## Ready once the saved levels are back on the cards.
export proc ready() [fs, process, env, time, error] -> Result[Bool, Error] {
  p"/run/laputa-audio/ready".exists()
}

## Save the levels, which the service itself does only some seconds after a change. A killed service leaves
## its readiness behind, which must not answer for the next one.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {
  p"/run/laputa-audio/ready".remove()
  let save = process.command_argv(p"/usr/bin/volume", ["volume", "save"])
  let command = process.with_confinement(save, read: [fp"{path}" for path in ACCESS.read], write: [fp"{path}" for path in ACCESS.write], tcp: ACCESS.network)
  guard process.run(command)?.ok else { fail "volume save failed" }
}

## The ALSA device that plays the desktop's sound.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let device = p"/run/laputa-audio/playing".read_text() ?? "none"
  Ok(f"playing={device.trim()}")
}
