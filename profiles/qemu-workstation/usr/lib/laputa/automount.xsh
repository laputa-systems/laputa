#!/bin/xsh
##! Mounts the USB drives that were just plugged in, where /etc/laputa/automount exists. The devices service runs it as root after a block device has come.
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

# Mount what came since the last time. Each drive gets one try, so one that was unmounted or refused stays as it is until it is plugged in again.
proc mount_new(uid: Int, gid: Int) -> Result[List[Str], Error] {
  let turn = fs.lock(p"/run/laputa-drives.lock", mode: 0o600)?
  defer fs.unlock(turn)
  let media = usb_drives.open_media()?
  defer media.close()
  var said = [f"{name} was pulled out before it was ejected." for name in usb_drives.clear_pulled(media)?]
  let seen = (SEEN.read_text() ?? "").lines()
  let system = usb_drives.read_system()?
  let present = [drive for drive in system.drives if drive.port != null and drive.sequence != ""]
  SEEN.write_atomic([f"{drive.sequence}\n" for drive in present].join(""))
  return said when open_desktop(uid)? == null
  for drive in present {
    continue when drive.sequence in seen
    if let reason = usb_drives.kept_back(system, drive) {
      print f"{drive.name} is kept back: {reason}"
      continue
    }
    for volume in drive.volumes {
      match usb_drives.mount_volume(media, volume.name, uid, gid) {
        Ok(place) => said += [f"{volume.name} is mounted at {place}"]
        Err(problem) => eprint f"{volume.name}: {problem.message}"
      }
    }
  }
  said
}

proc main() [fs, net, env, process, error, io] {
  return unless ENABLED.exists()?
  let account = user.lookup(ACCOUNT)?
  let said = mount_new(account.uid, account.gid)?
  return when said.is_empty()
  print said.join("\n")
  notify(account.uid, said.join(" "))
}
main()
