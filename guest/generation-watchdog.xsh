##! Keep the kernel's watchdog, which is this program's standard output, from resetting the machine: until state is mounted, and for as long as generation argv[0] is running without being confirmed. Then stop the watchdog.
use system.activation
use system.installed_activation
use system.installed_state

const interval = 10s
# What makes the kernel stop the watchdog when the device is closed.
const release = "V"

# A record that cannot be read is no decision, so the watchdog stays on.
proc undecided(generation: Str) -> Bool {
  if let Ok(record) = activation.activation_status(installed_activation.generations_directory(installed_state.installed_state_root)) {
    record.pending != null and record.pending.id == generation
  } else {
    true
  }
}

proc main(generation: Str) [fs, time, error, io] {
  while undecided(generation) {
    io.write_stdout("\n")
    io.flush_stdout()
    time.sleep(interval)
  }

  io.write_stdout(release)
}
