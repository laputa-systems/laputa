##! laputa-generation: activate, confirm, and roll back generations on an installed disk.
use system.activation
use system.installed_activation

const usage = """usage: laputa-generation COMMAND [--save-files] [--stop-at STEP]
  status            show the running, current, fallback, and pending generations
  activate BUNDLE   install the generation in the directory BUNDLE and boot it once
  confirm           keep the running generation; without this the next boot returns
                    to the one before it
  rollback          return to the previous generation at the next boot; after a
                    confirm, it boots once and has to be confirmed in turn

An update keeps /etc, /home and /var. activate and rollback stop and name the
files saved anywhere else before they would be left behind or overwritten.
--save-files copies those files to /var/laputa-saved first and goes on.

--stop-at halts a command at one step of writing the slot or a loader, so a proof
can cut the power there."""

proc print_status(system: installed_activation.InstalledSystem) {
  let record = activation.activation_status(system.state_dir)?
  let pending = if let candidate = record.pending { f"{candidate.id} after {record.boot_attempts} boots" } else { "none" }
  print f"running {system.generation} on {system.running.device}"
  print f"current {record.current.id}"
  print f"fallback {record.fallback.id}"
  print f"pending {pending}"
  if let failure = record.failure {
    print f"failed {failure.generation.id} after {failure.attempts} boots"
  }
}

proc main(...argv: List[Str]) [fs, process, time, error, io] {
  var words: List[Str] = []
  var stop_at: installed_activation.ActivationStop? = null
  var save = false
  var index = 0
  while index < argv.len() {
    if argv[index] == "--stop-at" and index + 1 < argv.len() {
      stop_at = installed_activation.parse_activation_stop(argv[index + 1])?
      index += 2
    } else if argv[index] == "--save-files" {
      save = true
      index += 1
    } else {
      words += [argv[index]]
      index += 1
    }
  }

  let command = if words.is_empty() { "" } else { words[0] }
  let expected = if command == "activate" { 2 } else { 1 }
  guard command in ["status", "activate", "confirm", "rollback"] and words.len() == expected and (stop_at == null or command != "status") and (! save or command in ["activate", "rollback"]) else {
    io.write_stderr(f"{usage}\n")
    exit 2
  }

  let found = installed_activation.installed_system()?
  guard found != null else { fail "this system was not booted from an installed disk's loader" }

  match command {
    "activate" => {
      let id = installed_activation.activate_bundle(found, path.absolute(fp"{words[1]}")?, stop_at, save)?
      print f"generation {id} boots next, once; run laputa-generation confirm there to keep it"
      if installed_activation.running_image_damaged(found)? {
        eprint "The stored copy of the running generation is damaged. If the new one does not work, the machine still returns to this one by itself, but after laputa-generation confirm there is no way back to it."
      }
    }
    "confirm" => print f"generation {installed_activation.confirm_running(found, stop_at)?} is current"
    "rollback" => print f"generation {installed_activation.roll_back(found, stop_at, save)?} boots next"
    else => print_status(found)
  }
}
