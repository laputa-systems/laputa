##! Supervises the sound routing of the desktop.
## Service declaration.
export let service = {
  name: "audio",
  kind: "longrun",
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
  run /usr/bin/volume "save"
}

## The ALSA device that plays the desktop's sound.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  let device = p"/run/laputa-audio/playing".read_text() ?? "none"
  Ok(f"playing={device.trim()}")
}
