##! The screens and input devices that the seat service opens for a compositor and takes back.

# Where the kernel keeps the major number in a device number.
const MAJOR_FROM = 256
const MAJOR_MASK = 4095

## What a device is. The kernel gives each kind its own major number.
export enum Kind: Str { Screen = "card", Input = "event" }

## An open device. It is GRANTED while the client can use it, and OPENS counts how often the client opened it.
export type Device = {id: Int, path: Str, kind: Kind, fd: Int, opens: Int, granted: Bool}

type Family = {kind: Kind, prefix: Str, major: Int}

let families: List[Family] = [
  Family(kind: .Screen, prefix: "/dev/dri/card", major: 226),
  Family(kind: .Input, prefix: "/dev/input/event", major: 13),
]

# Only the kernel's own names count. They lie in directories that only root writes, so no link leads elsewhere.
pure family(path: Str) -> Family? {
  for known in families {
    continue unless path.starts_with(known.prefix)
    let name = path.byte_slice(known.prefix.byte_len())
    if let Ok(number) = name.parse_int() { return known when number >= 0 and f"{number}" == name }
  }
  null
}

## The kind of the device that PATH names, or null if the service does not open it.
export pure kind(path: Str) -> Kind? {
  let known = family(path)
  if known == null { null } else { known.kind }
}

proc become_master(fd: Int, path: Str) {
  if let Err(problem) = linux.ioctl(fd, linux.net_constants().DRM_IOCTL_SET_MASTER, b"", 0) {
    eprint f"{path} is not ours to draw on yet: {problem.message}"
  }
}

## Open the device at PATH for a client.
export proc open(id: Int, path: Str) -> Result[Device, Error] {
  let known = family(path)
  guard known != null else { fail f"{path} is not a screen or an input device" }
  let fd = unix.open_fd(fp"{path}", write: true, nonblock: true, flags: ["nofollow", "noctty"])?
  let stat = unix.fd_stat(fd)?
  if stat.kind != "char" or (stat.rdev / MAJOR_FROM).bit_and(MAJOR_MASK) != known.major {
    unix.close_fd(fd)
    fail f"{path} is another kind of device"
  }
  become_master(fd, path) when known.kind == .Screen
  Ok(Device(id:, path:, kind: known.kind, fd:, opens: 1, granted: true))
}

## Take a device from its client. The client keeps a descriptor that no longer does anything. If that fails, the device stays granted.
export proc revoke(device: Device) -> Result[Device, Error] {
  return Ok(device) unless device.granted
  let request = if device.kind == .Screen { linux.net_constants().DRM_IOCTL_DROP_MASTER } else { linux.net_constants().EVIOCREVOKE }
  match linux.ioctl(device.fd, request, b"", 0) {
    Ok(_) => Ok({...device, granted: false})
    Err(problem) => {
      eprint f"{device.path} could not be taken back: {problem.message}"
      Ok(device)
    }
  }
}

## Give a device back to its client. An input device cannot come back: the client opens it again.
export proc grant(device: Device) -> Result[Device, Error] {
  return Ok(device) when device.granted or device.kind == .Input
  become_master(device.fd, device.path)
  Ok({...device, granted: true})
}

## Take a device back for good.
export proc close(device: Device) {
  let _ = revoke(device)?
  unix.close_fd(device.fd)
}
