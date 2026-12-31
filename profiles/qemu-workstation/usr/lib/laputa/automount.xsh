#!/bin/xsh
##! Mounts the USB drives that were just plugged in, where /etc/laputa/automount exists. The devices service runs it as root when it starts and after a block device has come.
use usb_drives

const ENABLED = p"/etc/laputa/automount"
const SEEN = p"/run/laputa-automount"
const ACCOUNT = "laputa"
const NOTIFICATION_BYTES = 256

# The control socket of the desktop of UID, or null unless it runs and isn't locked.
proc open_desktop(uid: Int) -> Result[Path?, Error] {
  let runtime = fp"/run/user/{uid}"
  return null unless runtime.exists()?
  let names = [entry.name for entry in fs.children(runtime, stat: false)? if entry.name.starts_with("tinyland-")]
  let sockets = [name for name in names if name.ends_with(".sock")]
  return null when sockets.is_empty() or ! [name for name in names if name.ends_with(".locked")].is_empty()
  fp"{runtime}/{sockets[0]}"
}

# Say it in the status bar, with no more rights than the desktop's user has. The service's log has it even when no bar is shown.
proc notify(uid: Int, said: Str) {
  guard let socket = open_desktop(uid)? else { return }
  let shown = said.byte_slice(0, NOTIFICATION_BYTES)
  let _ = try run.capture --text TINYLAND_CONTROL=$socket /usr/bin/su -p $ACCOUNT /usr/bin/notify $shown
}

# The numbers of the USB drives that weren't there at the last run. The first run since boot finds none: what is there then was not just plugged in.
proc note_new() -> Result[List[Str], Error] {
  let present = [drive.sequence for drive in usb_drives.read_system()?.drives if drive.port != null and drive.sequence != ""]
  let seen = SEEN.read_text()
  SEEN.write_atomic([f"{sequence}\n" for sequence in present].join(""))
  match seen {
    Ok(text) => [sequence for sequence in present if sequence not in text.lines()]
    Err(_) => []
  }
}

# Mount the drives with the numbers FRESH. Each gets this one try, so what was unmounted or refused stays as it is until it is plugged in again.
proc mount_fresh(fresh: List[Str], uid: Int, gid: Int) -> Result[List[Str], Error] {
  let turn = fs.lock(p"/run/laputa-drives.lock", mode: 0o600)?
  defer fs.unlock(turn)
  let media = usb_drives.open_media()?
  defer media.close()
  var said = [f"{name} was pulled out before it was ejected." for name in usb_drives.clear_pulled(media)?]
  return said when open_desktop(uid)? == null
  let system = usb_drives.read_system()?
  for drive in system.drives {
    continue unless drive.sequence in fresh
    if let reason = usb_drives.kept_back(system, drive) {
      print f"{drive.name} is kept back: {reason}"
      continue
    }
    for volume in drive.volumes {
      match usb_drives.mount_volume(media, volume.name, uid, gid) {
        Ok(place) => said += [f"{volume.name} is mounted at {place}"]
        Err(problem) => eprint --flush f"{volume.name}: {problem.message}"
      }
    }
  }
  said
}

proc main() [fs, net, env, process, error, io] {
  # Also without the setting, so that switching it on mounts nothing that is plugged in already.
  let fresh = note_new()?
  return unless ENABLED.exists()? and ! fresh.is_empty()
  let account = user.lookup(ACCOUNT)?
  let said = mount_fresh(fresh, account.uid, account.gid)?
  return when said.is_empty()
  print said.join("\n")
  notify(account.uid, said.join(" "))
}
main()
