##! laputa-update: install the newest release from the release head this machine follows.
use system.installed_activation
use system.release_head
use pm.distribution
use system.updater

const usage = """usage: laputa-update COMMAND
  check             show the newest release this machine can install
  install [GENERATION] [--save-files] [--stop-at STEP]
                    download it and boot it once; run laputa-generation confirm
                    there to keep it. GENERATION names one of the releases on
                    offer, also one that did not stay before
  verify            fail when this system can read a release head and cannot use
                    it; laputa-generation confirm runs this

Everything that can stop an update is checked before the download. install can be
run again after an interruption, and goes on with what was downloaded.

--save-files and --stop-at are those of laputa-generation activate."""

enum Action { Check, Install, Verify }
type Request = {command: Action, generation: Str, save: Bool, stop_at: installed_activation.ActivationStop?}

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
  if words.len() == 1 and words[0] in ["check", "verify"] and ! save and stop_at == null {
    return Ok(Request(command: if words[0] == "check" { .Check } else { .Verify }, generation: "", save:, stop_at:))
  }
  return Ok(null) unless words.len() in [1, 2] and words[0] == "install"
  Ok(Request(command: .Install, generation: if words.len() == 2 { words[1] } else { "" }, save:, stop_at:))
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
  let arch = system.uname()?.machine
  let now = time.now() / 1000
  if request.command == .Verify {
    return when config == null
    let checked = updater.check(found, config, arch, now, tries: 1)
    # Without a network nothing is known about this system.
    return when checked is Ok(_) or checked is Err(distribution.UpdateError.Unreachable)
    let _ = checked?
    return
  }
  guard config != null else { fail f"this system has no update settings; {updater.config_paths[0]} can name them" }
  let offer = updater.check(found, config, arch, now, wanted: request.generation)?
  let release = offer.release
  if release == null {
    print $offer.note
    return
  }
  if request.command == .Check {
    print f"generation {release.generation} can be installed"
    return
  }

  let id = updater.install(found, config, release, request.stop_at, request.save)?
  print installed_activation.next_boot_text(found, id)?
  eprint $installed_activation.damaged_copy_warning when installed_activation.running_image_damaged(found)?
}
