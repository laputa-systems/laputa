#!/bin/xsh
##! The root step of the drives command, which runs it through doas. Its only input is one request on standard input: list, mount [NAME] or eject [NAME].
use usb_drives

const REQUEST_BYTES = 64

proc read_request() -> Result[usb_drives.Request, Error] {
  var text = b""
  while text.len() <= REQUEST_BYTES {
    let part = unix.read_fd(0, REQUEST_BYTES + 1 - text.len())?
    break when part.is_empty()
    text = bytes.concat([text, part])
  }
  guard text.len() <= REQUEST_BYTES else { fail "the request is too long" }
  usb_drives.parse_request(text.utf8()?)?
}

pure size_text(count: Int) -> Str {
  return f"{count / 1000000} MB" when count < 10000000000

  f"{count / 1000000000} GB"
}

proc list(system: usb_drives.System) {
  let drives = [drive for drive in system.drives if drive.port != null]
  print "No USB drive is connected." when drives.is_empty()
  for drive in drives {
    let kept = usb_drives.kept_back(system, drive)
    print f"{drive.name:<8} {size_text(drive.bytes):>8}  {drive.model}{if let reason = kept { f", kept back: {reason}" } else { "" }}"
    continue when kept != null
    for volume in drive.volumes {
      let state = match usb_drives.volume_kind(volume.name) {
        Ok(kind) => if usb_drives.is_mounted(system, volume) { f"{kind}, mounted at {usb_drives.MEDIA}/{volume.name}" } else { kind }
        Err(problem) => problem.message
      }
      print f"  {volume.name:<6} {size_text(volume.bytes):>8}  {state}{if volume.label == "" { "" } else { f", named {usb_drives.shown_text(volume.label)}" }}"
    }
  }
}

# The names NAME stands for: itself, or all that CHOICES offers.
proc chosen(name: Str, choices: List[Str]) -> Result[List[Str], Error] {
  return [name] when name != ""
  guard ! choices.is_empty() else { fail "there is no USB drive to use" }
  choices
}

proc serve(request: usb_drives.Request) -> Result[Bool, Error] {
  let media = usb_drives.open_media()?
  defer media.close()
  for name in usb_drives.clear_pulled(media)? {
    print f"{name} was pulled out before it was ejected. What was written last may be missing."
  }
  let system = usb_drives.read_system()?
  let usable = [drive for drive in system.drives if usb_drives.kept_back(system, drive) == null]
  var done = 0
  match request {
    usb_drives.ListDrives => {
      list(system)
      done = 1
    }
    usb_drives.MountVolume(name) => {
      let account = user.lookup(env.get("DOAS_USER")?)?
      let volumes: List[Str] = collect { for drive in usable { yield @[volume.name for volume in drive.volumes] } }
      for each in chosen(name, volumes)? {
        match usb_drives.mount_volume(media, each, account.uid, account.gid) {
          Ok(place) => {
            print f"{each} is mounted at {place}"
            done += 1
          }
          Err(problem) => eprint f"{each}: {problem.message}"
        }
      }
    }
    usb_drives.EjectDrive(name) => {
      let names = chosen(name, [drive.name for drive in usable])?
      for each in names {
        match usb_drives.eject_drive(media, each) {
          Ok(drive) => {
            print f"{drive} can be unplugged"
            done += 1
          }
          Err(problem) => eprint f"{each}: {problem.message}"
        }
      }
      return done == names.len()
    }
  }
  done > 0
}

proc main() [fs, net, env, process, error, io] {
  let request = read_request()
  let served = match request {
    Ok(asked) => {
      let turn = fs.lock(p"/run/laputa-drives.lock", mode: 0o600)?
      defer fs.unlock(turn)
      serve(asked)
    }
    Err(problem) => Err(problem)
  }
  match served {
    Ok(ok) => { exit if ok { 0 } else { 1 } }
    Err(problem) => {
      eprint f"drives: {problem.message}"
      exit 1
    }
  }
}
main()
