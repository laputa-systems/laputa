##! The kernel's virtual consoles, for a seat that follows them.

# How a console switches: by itself, or by asking its owner with USR1 and telling them with USR2.
const ITSELF = 0
const ASKS = 1
const USR1 = 10
const USR2 = 12

const KEYS_UNICODE = 3
const KEYS_OFF = 4
const TEXT = 0
const GRAPHICS = 1

const MAY_LEAVE = 1
const ARRIVED = 2

type Modes = {switching: Bytes, keys: Int, picture: Int}

## Whether the seat follows the kernel's virtual consoles.
export proc follows() -> Result[Bool, Error] {
  p"/etc/laputa/seat-follows-consoles".exists()
}

proc open(number: Int) -> Result[Int, Error] {
  unix.open_fd(fp"/dev/tty{number}", write: true, flags: ["noctty"])
}

pure number(value: Int) -> Result[Bytes, Error] {
  bytes.pack_le(value, 4)
}

pure switching(mode: Int, leave: Int, arrive: Int) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_le(mode, 1)?, bytes.zero(1)?, bytes.pack_le(leave, 2)?, bytes.pack_le(arrive, 2)?, bytes.zero(2)?]))
}

proc modes(fd: Int) -> Result[Modes, Error] {
  let names = linux.net_constants()
  Ok(Modes(
    switching: linux.ioctl(fd, names.VT_GETMODE, b"", 8)?,
    keys: bytes.unpack_le(linux.ioctl(fd, names.KDGKBMODE, b"", 4)?, 4, 0)?,
    picture: bytes.unpack_le(linux.ioctl(fd, names.KDGETMODE, b"", 4)?, 4, 0)?,
  ))
}

# Set every mode, also after one of them failed. Returns the first failure.
proc apply(fd: Int, wanted: Modes) {
  let names = linux.net_constants()
  let done = [
    linux.ioctl(fd, names.VT_SETMODE, wanted.switching, 0),
    linux.ioctl(fd, names.KDSKBMODE, number(wanted.keys)?, 0),
    linux.ioctl(fd, names.KDSETMODE, number(wanted.picture)?, 0),
  ]
  for result in done { let _ = result? }
}

## The number of the console that is shown.
export proc shown() -> Result[Int, Error] {
  let fd = open(0)?
  defer unix.close_fd(fd)
  bytes.unpack_le(linux.ioctl(fd, linux.net_constants().VT_GETSTATE, b"", 6)?, 2, 0)
}

## Give the console to a compositor: the kernel neither draws on it nor reads its keys, and asks before it switches away.
export proc take(console: Int) {
  let fd = open(console)?
  defer unix.close_fd(fd)
  let before = modes(fd)?
  if let Err(problem) = apply(fd, Modes(switching: switching(ASKS, USR1, USR2)?, keys: KEYS_OFF, picture: GRAPHICS)) {
    if let Err(second) = apply(fd, before) { eprint --flush f"console {console} stays half taken: {second.message}" }
    return Err(problem)
  }
}

## Give the console back to the kernel.
export proc give_back(console: Int) {
  let fd = open(console)?
  defer unix.close_fd(fd)
  apply(fd, Modes(switching: switching(ITSELF, 0, 0)?, keys: KEYS_UNICODE, picture: TEXT))
}

## Ask the kernel to show another console. It asks back first.
export proc show(from: Int, to: Int) {
  let fd = open(from)?
  defer unix.close_fd(fd)
  let _ = linux.ioctl(fd, linux.net_constants().VT_SETMODE, switching(ASKS, USR1, USR2)?, 0)?
  let _ = linux.ioctl(fd, linux.net_constants().VT_ACTIVATE, number(to)?, 0)?
}

proc answer(console: Int, word: Int) {
  let fd = open(console)?
  defer unix.close_fd(fd)
  let _ = linux.ioctl(fd, linux.net_constants().VT_RELDISP, number(word)?, 0)?
}

## Tell the kernel that it may switch away from the console.
export proc let_go(console: Int) {
  answer(console, MAY_LEAVE)
}

## Tell the kernel that the switch to the console was noticed.
export proc arrived(console: Int) {
  answer(console, ARRIVED)
}
