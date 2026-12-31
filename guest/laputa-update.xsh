##! laputa-update: install the newest release from the release head this machine follows.
use system.installed_activation
use system.release_head
use system.updater

const usage = """usage: laputa-update COMMAND
  check             show the newest release this machine can install
  install [GENERATION] [--save-files] [--stop-at STEP]
                    download it and boot it once; run laputa-generation confirm
                    there to keep it. GENERATION names one of the releases on
                    offer, also one that did not stay before

Everything that can stop an update is checked before the download. install can be
run again after an interruption, and goes on with what was downloaded.

--save-files and --stop-at are those of laputa-generation activate."""

type Request = {command: Str, generation: Str, save: Bool, stop_at: installed_activation.ActivationStop?}

proc parse(argv: List[Str]) -> Result[Request?, Error] {
  var words: List[Str] = []
  var stop_at: installed_activation.ActivationStop? = null
  var save = false
  var index = 0
  while index < argv.len() {
    if argv[index] == "--stop-at" and index + 1 < argv.len() {
      stop_at = installed_activation.parse_activation_stop(argv[index + 1])?
      index += 1
    } else if argv[index] == "--save-files" {
      save = true
    } else {
      words += [argv[index]]
    }
    index += 1
  }
  return Ok(Request(command: "check", generation: "", save:, stop_at:)) when words == ["check"] and ! save and stop_at == null
  return Ok(null) unless words.len() in [1, 2] and words[0] == "install"
  Ok(Request(command: "install", generation: if words.len() == 2 { words[1] } else { "" }, save:, stop_at:))
}

proc main(...argv: List[Str]) [fs, net, process, time, error, io] {
  let request = parse(argv)?
  guard request != null else {
    io.write_stderr(f"{usage}\n")
    exit 2
  }
  let found = installed_activation.installed_system()?
  guard found != null else { fail "this system was not booted from an installed disk's loader" }

  let config = updater.load_config()?
  let offer = updater.check(found, config, system.uname()?.machine, time.now() / 1000, wanted: request.generation)?
  let release = offer.release
  if release == null {
    print $offer.note
    return
  }
  if request.command == "check" {
    print f"generation {release.generation} can be installed"
    return
  }

  let id = updater.install(found, config, release, request.stop_at, request.save)?
  print installed_activation.next_boot_text(found, id)?
  eprint $installed_activation.damaged_copy_warning when installed_activation.running_image_damaged(found)?
}
