##! The kernel's sound devices: a card's controls and its PCM streams, by the structures that
##! include/uapi/sound/asound.h has on 64-bit little-endian machines.

## The interface of the controls that set levels.
export const MIXER = 2
## The interface of the controls that belong to a PCM device.
export const PCM_INTERFACE = 3

## The kind of a control that is on or off.
export const SWITCH = 1
## The kind of a control that is a number.
export const NUMBER = 2
## The kind of a control that is one of several named values.
export const CHOICE = 3

const ENOENT = 2

const ACCESS_READ = 1
const ACCESS_WRITE = 2
const ACCESS_VOLATILE = 4
const ACCESS_TLV_READ = 16
const ACCESS_TLV_READ_WRITE = 48
const ACCESS_INACTIVE = 256

const ID_BYTES = 64
const INFO_BYTES = 272
const VALUE_BYTES = 1224
const VALUES_AT = 72
const EVENT_BYTES = 72
const PARAMETER_BYTES = 608
const NO_LIMIT = 4294967295

# Numbers of removed controls are not used again, so a card can have gaps.
const LARGEST_GAP = 256

const FORMAT_MASK = 36
const REQUESTED_AT = 512
const RW_INTERLEAVED = 3
const FRAME_CHANNELS = 10
const RATE = 11
const PERIOD_FRAMES = 13
const BUFFER_FRAMES = 17

# The sample formats that Laputa plays and records, by the names of alsa-lib's configuration.
const FORMATS = [{name: "S16_LE", bit: 2}, {name: "S24_LE", bit: 6}, {name: "S32_LE", bit: 10}, {name: "S24_3LE", bit: 32}]

const BITS = [1, 2, 4, 8, 16, 32, 64, 128]

## What names a control for good. Its number changes when the card comes back.
export type Id = {iface: Int, device: Int, subdevice: Int, name: Str, index: Int}

## A control of a card.
export type Element = {number: Int, id: Id, kind: Int, access: Int, count: Int, low: Int, high: Int}

## The limits of a hardware parameter.
export type Range = {least: Int, most: Int}

## What the hardware of a stream takes.
export type Hardware = {formats: List[Str], rate: Range, channels: Range}

## How a stream was set up. Sizes are in frames.
export type Setup = {format: Str, channels: Int, period: Int, buffer: Int}

proc request(fd: Int, number: Int, input: Bytes, size: Int) -> Result[Bytes, Error] {
  linux.ioctl(fd, number, input, size)
}

pure padded(data: Bytes, size: Int) -> Result[Bytes, Error] {
  bytes.concat([data, bytes.zero(size - data.len())?])
}

pure name_at(data: Bytes, at: Int, size: Int) -> Result[Str, Error] {
  let field = data[at..at + size]
  field[..field.find(b"\0") ?? size].utf8()
}

pure id_bytes(id: Id, number: Int) -> Result[Bytes, Error] {
  Ok(bytes.concat([
    bytes.pack_le(number, 4)?, bytes.pack_le(id.iface, 4)?, bytes.pack_le(id.device, 4)?, bytes.pack_le(id.subdevice, 4)?,
    padded(bytes.from_text(id.name), 44)?, bytes.pack_le(id.index, 4)?,
  ]))
}

pure id_at(data: Bytes, at: Int) -> Result[Id, Error] {
  Ok(Id(
    iface: bytes.unpack_le(data, 4, at + 4)?, device: bytes.unpack_le(data, 4, at + 8)?, subdevice: bytes.unpack_le(data, 4, at + 12)?,
    name: name_at(data, at + 16, 44)?, index: bytes.unpack_le(data, 4, at + 60)?,
  ))
}

## Open the controls of CARD.
export proc open_card(card: Int) -> Result[Int, Error] {
  unix.open_fd(fp"/dev/snd/controlC{card}", write: true)
}

pure element_of(data: Bytes) -> Result[Element, Error] {
  let kind = bytes.unpack_le(data, 4, 64)?
  let choice = kind == CHOICE
  Ok(Element(
    number: bytes.unpack_le(data, 4, 0)?, id: id_at(data, 0)?, kind:, access: bytes.unpack_le(data, 4, 68)?, count: bytes.unpack_le(data, 4, 72)?,
    low: if choice { 0 } else { bytes.unpack_le(data, 8, 80)? }, high: if choice { bytes.unpack_le(data, 4, 80)? - 1 } else { bytes.unpack_le(data, 8, 88)? },
  ))
}

## The control that ID names, or null if the card has none.
export proc element(fd: Int, id: Id) -> Result[Element?, Error] {
  match request(fd, linux.net_constants().SNDRV_CTL_IOCTL_ELEM_INFO, id_bytes(id, 0)?, INFO_BYTES) {
    Ok(data) => Ok(element_of(data)?)
    Err(problem) => if problem.errno == ENOENT { Ok(null) } else { Err(problem) }
  }
}

## Every control of a card.
export proc elements(fd: Int) -> Result[List[Element], Error] {
  let info = linux.net_constants().SNDRV_CTL_IOCTL_ELEM_INFO
  var found: List[Element] = []
  var number = 1
  var gap = 0
  while gap < LARGEST_GAP {
    match request(fd, info, bytes.pack_le(number, 4)?, INFO_BYTES) {
      Ok(data) => {
        found += [element_of(data)?]
        gap = 0
      }
      Err(problem) => {
        return Err(problem) when problem.errno != ENOENT
        gap += 1
      }
    }
    number += 1
  }
  Ok(found)
}

## Whether a level can be saved and set again.
export pure lasting(element: Element) -> Bool {
  let wanted = ACCESS_READ + ACCESS_WRITE
  element.kind in [SWITCH, NUMBER, CHOICE] and element.access.bit_and(wanted) == wanted and element.access.bit_and(ACCESS_VOLATILE + ACCESS_INACTIVE) == 0
}

pure value_width(kind: Int) -> Int {
  if kind == CHOICE { 4 } else { 8 }
}

## The values of a control, one for each channel.
export proc read_values(fd: Int, element: Element) -> Result[List[Int], Error] {
  let data = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_ELEM_READ, id_bytes(element.id, 0)?, VALUE_BYTES)?
  let width = value_width(element.kind)
  Ok([bytes.unpack_le(data, width, VALUES_AT + index * width)? for index in range(element.count)])
}

## Set the values of a control.
export proc write_values(fd: Int, element: Element, values: List[Int]) {
  let width = value_width(element.kind)
  let packed = [bytes.pack_signed(value, width, "little")? for value in values]
  let _ = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_ELEM_WRITE, bytes.concat([id_bytes(element.id, 0)?, bytes.zero(VALUES_AT - ID_BYTES)?, @packed]), 0)?
}

## Add a control with two values to a card: a switch, or a number from 0 to HIGH that has a decibel scale. The kernel lets only this process
## write it until FD is closed.
export proc add_element(fd: Int, id: Id, kind: Int, high: Int) {
  let access = ACCESS_READ + ACCESS_WRITE + (if kind == NUMBER { ACCESS_TLV_READ_WRITE } else { 0 })
  let limits = bytes.concat([bytes.pack_le(0, 8)?, bytes.pack_le(high, 8)?, bytes.pack_le(1, 8)?])
  let info = bytes.concat([id_bytes(id, 0)?, bytes.pack_le(kind, 4)?, bytes.pack_le(access, 4)?, bytes.pack_le(2, 4)?, bytes.pack_le(1, 4)?, limits])
  let _ = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_ELEM_ADD, info, 0)?
}

## Say which decibels a control has: LEAST at its lowest value and STEP more with each one, both in hundredths.
export proc write_scale(fd: Int, element: Element, least: Int, step: Int) {
  let scale = bytes.concat([bytes.pack_le(1, 4)?, bytes.pack_le(8, 4)?, bytes.pack_signed(least, 4, "little")?, bytes.pack_le(step, 4)?])
  let header = bytes.concat([bytes.pack_le(element.number, 4)?, bytes.pack_le(scale.len(), 4)?])
  let _ = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_TLV_WRITE, bytes.concat([header, scale]), 0)?
}

## The decibel data of a control, or null if it has none.
export proc scale(fd: Int, element: Element) -> Result[Bytes?, Error] {
  return Ok(null) when element.access.bit_and(ACCESS_TLV_READ) == 0
  let room = 1024
  let header = bytes.concat([bytes.pack_le(element.number, 4)?, bytes.pack_le(room, 4)?])
  Ok(request(fd, linux.net_constants().SNDRV_CTL_IOCTL_TLV_READ, header, 8 + room)?[8..])
}

pure between(value: Int, low: Int, high: Int) -> Int {
  if value < low { low } else if value > high { high } else { value }
}

## The highest value from LOW to HIGH that is not above 0 dB by the decibel data SCALE.
export pure zero_decibels(scale: Bytes, low: Int, high: Int) -> Result[Int, Error] {
  let kind = bytes.unpack_le(scale, 4, 0)?
  let size = bytes.unpack_le(scale, 4, 4)?
  let data = scale[8..8 + size]
  if kind == 0 { return if size >= 8 { zero_decibels(data, low, high) } else { Ok(high) } }
  if kind == 3 {
    var at = 0
    var best = low
    while at + 16 <= size {
      let first = bytes.unpack_signed(data, at, 4, "little")?
      let last = bytes.unpack_signed(data, at + 4, 4, "little")?
      let inner = data[at + 8..]
      let found = zero_decibels(inner, first, last)?
      if found > first or best == low { best = found }
      at += 16 + bytes.unpack_le(inner, 4, 4)?
    }
    return Ok(between(best, low, high))
  }
  return Ok(high) when kind not in [1, 2, 4, 5] or size < 8
  let least = bytes.unpack_signed(data, 0, 4, "little")?
  if kind == 1 {
    let step = bytes.unpack_le(data, 4, 4)?.bit_and(65535)
    return Ok(if step == 0 { high } else if least > 0 { low } else { between(low - least / step, low, high) })
  }
  let most = bytes.unpack_signed(data, 4, 4, "little")?
  return Ok(high) when most <= 0
  return Ok(low) when least >= 0
  if kind == 2 { return Ok(low + ((high - low).float() * 10.0.pow(-most.float() / 2000.0)).floor()?) }
  Ok(low + (high - low) * -least / (most - least))
}

## Have the kernel report every change of a card's controls on FD.
export proc subscribe(fd: Int) {
  let _ = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_SUBSCRIBE_EVENTS, bytes.pack_le(1, 4)?, 0)?
}

## The controls that changed since the last call. FD must be readable.
export proc changes(fd: Int) -> Result[List[Id], Error] {
  let data = unix.read_fd(fd, EVENT_BYTES * 64)?
  Ok([id_at(data, index * EVENT_BYTES + 8)? for index in range(data.len() / EVENT_BYTES)])
}

pure interval_at(parameter: Int) -> Int {
  260 + (parameter - 8) * 12
}

pure limits(parameters: Bytes, parameter: Int) -> Result[Range, Error] {
  let at = interval_at(parameter)
  let flags = bytes.unpack_le(parameters, 4, at + 8)?
  Ok(Range(least: bytes.unpack_le(parameters, 4, at)? + flags.bit_and(1), most: bytes.unpack_le(parameters, 4, at + 4)? - flags.bit_and(2) / 2))
}

pure narrowed(parameters: Bytes, parameter: Int, wanted: Range) -> Result[Bytes, Error] {
  let now = limits(parameters, parameter)?
  let at = interval_at(parameter)
  let least = if wanted.least > now.least { wanted.least } else { now.least }
  let most = if wanted.most < now.most { wanted.most } else { now.most }
  Ok(bytes.concat([parameters[..at], bytes.pack_le(least, 4)?, bytes.pack_le(most, 4)?, bytes.pack_le(4, 4)?, parameters[at + 12..]]))
}

pure only_bit(parameters: Bytes, at: Int, bit: Int) -> Result[Bytes, Error] {
  let mask = bytes.concat([bytes.zero(bit / 8)?, bytes.pack_le(BITS[bit % 8], 1)?])
  Ok(bytes.concat([parameters[..at], padded(mask, 32)?, parameters[at + 32..]]))
}

pure has_bit(parameters: Bytes, at: Int, bit: Int) -> Bool {
  (parameters.byte_at(at + bit / 8) ?? 0).bit_and(BITS[bit % 8]) != 0
}

proc refined(fd: Int, parameters: Bytes) -> Result[Bytes, Error] {
  let asked = bytes.concat([parameters[..REQUESTED_AT], bytes.pack_le(NO_LIMIT, 4)?, bytes.zero(PARAMETER_BYTES - REQUESTED_AT - 4)?])
  request(fd, linux.net_constants().SNDRV_PCM_IOCTL_HW_REFINE, asked, PARAMETER_BYTES)
}

# Everything that the hardware takes when a program reads and writes whole frames.
proc possible(fd: Int) -> Result[Bytes, Error] {
  let all = bytes.pack_le(NO_LIMIT, 4)?
  let masks = [all for _ in range(24)]
  let intervals = [bytes.concat([bytes.zero(4)?, all, bytes.zero(4)?]) for _ in range(12)]
  let open = bytes.concat([bytes.zero(4)?, @masks, bytes.zero(160)?, @intervals])
  refined(fd, only_bit(padded(open, PARAMETER_BYTES)?, 4, RW_INTERLEAVED)?)
}

# The value that the hardware has nearest to WANTED.
proc nearest(fd: Int, parameters: Bytes, parameter: Int, wanted: Int) -> Result[Bytes, Error] {
  let above = refined(fd, narrowed(parameters, parameter, Range(least: wanted, most: NO_LIMIT))?)
  let below = refined(fd, narrowed(parameters, parameter, Range(least: 0, most: wanted))?)
  let higher = if let Ok(found) = above { limits(found, parameter)?.least } else { null }
  let lower = if let Ok(found) = below { limits(found, parameter)?.most } else { null }
  let value = if higher == null { lower } else if lower == null or higher - wanted <= wanted - lower { higher } else { lower }
  guard value != null else { return below }
  refined(fd, narrowed(parameters, parameter, Range(least: value, most: value))?)
}

pure format_names(parameters: Bytes) -> List[Str] {
  [format.name for format in FORMATS if has_bit(parameters, FORMAT_MASK, format.bit)]
}

## Open a PCM device of CARD to play, or to record.
export proc open_stream(card: Int, device: Int, playback: Bool) -> Result[Int, Error] {
  unix.open_fd(fp"/dev/snd/pcmC{card}D{device}{if playback { "p" } else { "c" }}", write: playback)
}

## What the hardware of an open stream takes.
export proc hardware(fd: Int) -> Result[Hardware, Error] {
  let parameters = possible(fd)?
  Ok(Hardware(formats: format_names(parameters), rate: limits(parameters, RATE)?, channels: limits(parameters, FRAME_CHANNELS)?))
}

## Set a stream up at RATE hertz with the first of FORMATS that it has, and as near as it can to CHANNELS and to a PERIOD and BUFFER in frames.
export proc set_up(fd: Int, wanted: List[Str], channels: Int, rate: Int, period: Int, buffer: Int) -> Result[Setup, Error] {
  var parameters = possible(fd)?
  let formats = [format for name in wanted for format in FORMATS if format.name == name and has_bit(parameters, FORMAT_MASK, format.bit)]
  guard !formats.is_empty() else { fail f"it takes none of the formats {wanted.join(", ")}" }
  let speeds = limits(parameters, RATE)?
  guard speeds.least <= rate and rate <= speeds.most else { fail f"it takes {speeds.least} to {speeds.most} Hz, not {rate}" }
  parameters = refined(fd, only_bit(parameters, FORMAT_MASK, formats[0].bit)?)?
  parameters = nearest(fd, parameters, FRAME_CHANNELS, channels)?
  parameters = refined(fd, narrowed(parameters, RATE, Range(least: rate, most: rate))?)?
  parameters = nearest(fd, parameters, PERIOD_FRAMES, period)?
  parameters = nearest(fd, parameters, BUFFER_FRAMES, buffer)?
  let done = request(fd, linux.net_constants().SNDRV_PCM_IOCTL_HW_PARAMS, parameters, PARAMETER_BYTES)?
  prepare(fd)
  Ok(Setup(format: formats[0].name, channels: limits(done, FRAME_CHANNELS)?.least, period: limits(done, PERIOD_FRAMES)?.least, buffer: limits(done, BUFFER_FRAMES)?.least))
}

## Make a stream ready to start, also after it ran dry.
export proc prepare(fd: Int) {
  let _ = request(fd, linux.net_constants().SNDRV_PCM_IOCTL_PREPARE, b"", 0)?
}

## Start a stream that is ready.
export proc start(fd: Int) {
  let _ = request(fd, linux.net_constants().SNDRV_PCM_IOCTL_START, b"", 0)?
}

## Stop a stream at once.
export proc drop(fd: Int) {
  let _ = request(fd, linux.net_constants().SNDRV_PCM_IOCTL_DROP, b"", 0)?
}

## How many frames are between the program and the hardware.
export proc delay(fd: Int) -> Result[Int, Error] {
  bytes.unpack_le(request(fd, linux.net_constants().SNDRV_PCM_IOCTL_DELAY, b"", 8)?, 8, 0)
}

## Take SUBDEVICE when this process opens a stream of the card of FD, as long as FD is open.
export proc prefer(fd: Int, subdevice: Int) {
  let _ = request(fd, linux.net_constants().SNDRV_CTL_IOCTL_PCM_PREFER_SUBDEVICE, bytes.pack_le(subdevice, 4)?, 0)?
}
