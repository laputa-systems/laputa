##! Input written to the guest's own input devices, so that Tinyland reads it as it reads a person's.
const EV_SYN = 0
const EV_KEY = 1

## One input event as the kernel's input_event has it, without its time.
export type Event = {kind: Int, code: Int, value: Int}

# A struct input_event, whose time the kernel fills in.
pure packed(events: List[Event]) -> Result[Bytes, Error] {
  let parts: List[Bytes] = collect {
    for event in [@events, {kind: EV_SYN, code: 0, value: 0}] {
      yield bytes.pack_le(0, 8)?
      yield bytes.pack_le(0, 8)?
      yield bytes.pack_le(event.kind, 2)?
      yield bytes.pack_le(event.code, 2)?
      yield bytes.pack_le(if event.value < 0 { event.value + 4294967296 } else { event.value }, 4)?
    }
  }
  bytes.concat(parts)
}

## Write EVENTS to a device as one report.
export proc send(fd: Int, events: List[Event]) {
  let data = packed(events)?
  guard unix.write_fd(fd, data)? == data.len() else { fail "an input device took part of an event" }
}

## Open the input device the kernel calls NAME.
export proc open_device(name: Str) -> Result[Int, Error] {
  for entry in fs.children(p"/sys/class/input")? {
    let title = fp"{entry.path}/device/name"
    if entry.name.starts_with("event") and title.exists() and title.read_text()?.trim() == name {
      return unix.open_fd(fp"/dev/input/{entry.name}", write: true)
    }
  }

  fail f"the guest has no input device named {name}"
}

## A key or button going down or up.
export pure tap(code: Int, down: Bool) -> Event {
  {kind: EV_KEY, code, value: if down { 1 } else { 0 }}
}

## Press the keys CODES in order, then let them go in reverse.
export proc chord(fd: Int, codes: List[Int]) {
  for code in codes { send(fd, [tap(code, true)]) }
  for index in range(1, codes.len() + 1) { send(fd, [tap(codes[codes.len() - index], false)]) }
}
