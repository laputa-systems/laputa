##! The desktop's volume, and the levels that every sound card keeps over a restart.
use sound

## The card that holds the mix and the volume.
export const LOOPBACK = "Loopback"

const SAVED = p"/var/lib/laputa-audio/levels.json"
const VOLUME_NAME = "Master Playback Volume"
const SWITCH_NAME = "Master Playback Switch"

const HIGHEST = 255
const LEAST = -5100
const STEP = 20

const FIRST = 153

const HEARD = ["Master", "PCM", "Speaker", "Headphone", "Headset", "Front", "Surround", "Center", "LFE", "Side", "Line Out", "Bass Speaker", "Desktop Speaker"]

## The desktop's volume.
export type Volume = {percent: Int, on: Bool}

type Level = {iface: Int, device: Int, subdevice: Int, name: Str, index: Int, kind: Int, values: List[Int]}

type Card = {id: Str, levels: List[Level]}

## The number of the card that the kernel calls ID.
export proc card_number(id: Str) -> Result[Int, Error] {
  for card in g"/proc/asound/card[0-9]*" {
    return card.name.replace("card", with: "").parse_int() when fp"{card}/id".read_text()?.trim() == id
  }
  fail f"the kernel has no {id} sound card"
}

pure shared(name: Str) -> sound.Id {
  sound.Id(iface: sound.MIXER, device: 0, subdevice: 0, name:, index: 0)
}

proc shared_element(fd: Int, name: Str) -> Result[sound.Element, Error] {
  let found = sound.element(fd, shared(name))?
  guard found != null else { fail f"the loopback card has no {name}; does the audio service run?" }
  Ok(found)
}

## Make the volume if the kernel does not have it yet, as after a start of the system. Returns whether it was made.
export proc make_volume(loopback: Int) -> Result[Bool, Error] {
  let fd = sound.open_card(loopback)?
  defer unix.close_fd(fd)
  var made = false
  if sound.element(fd, shared(VOLUME_NAME))? == null {
    sound.add_element(fd, shared(VOLUME_NAME), sound.NUMBER, HIGHEST)
    let control = shared_element(fd, VOLUME_NAME)?
    sound.write_scale(fd, control, LEAST, STEP)
    sound.write_values(fd, control, [FIRST, FIRST])
    made = true
  }
  if sound.element(fd, shared(SWITCH_NAME))? == null {
    sound.add_element(fd, shared(SWITCH_NAME), sound.SWITCH, 1)
    sound.write_values(fd, shared_element(fd, SWITCH_NAME)?, [1, 1])
    made = true
  }
  Ok(made)
}

## The volume now. FD is open on the loopback card.
export proc volume(fd: Int) -> Result[Volume, Error] {
  let values = sound.read_values(fd, shared_element(fd, VOLUME_NAME)?)?
  let switches = sound.read_values(fd, shared_element(fd, SWITCH_NAME)?)?
  Ok(Volume((values[0] * 100 + HIGHEST / 2) / HIGHEST, 1 in switches))
}

## What the volume multiplies each sample by, for the VALUE of its control.
export pure factor(value: Int, on: Bool) -> Float {
  if !on or value == 0 { 0.0 } else { 10.0.pow((LEAST + value * STEP).float() / 2000.0) }
}

## What the volume multiplies each sample by now. FD is open on the loopback card.
export proc gain(fd: Int) -> Result[Float, Error] {
  let values = sound.read_values(fd, shared_element(fd, VOLUME_NAME)?)?
  let switches = sound.read_values(fd, shared_element(fd, SWITCH_NAME)?)?
  Ok(factor(values[0], 1 in switches))
}

## Set the volume. A percentage beyond 0 or 100 becomes that.
export proc set_volume(fd: Int, wanted: Volume) {
  let percent = if wanted.percent < 0 { 0 } else if wanted.percent > 100 { 100 } else { wanted.percent }
  let value = (percent * HIGHEST + 50) / 100
  let switch = if wanted.on { 1 } else { 0 }
  sound.write_values(fd, shared_element(fd, VOLUME_NAME)?, [value, value])
  sound.write_values(fd, shared_element(fd, SWITCH_NAME)?, [switch, switch])
}

## Whether a change of the control is worth saving. The loopback card has only the volume; its other controls belong to the audio service.
export pure kept(id: sound.Id, on_loopback: Bool) -> Bool {
  !on_loopback or id.name in [VOLUME_NAME, SWITCH_NAME]
}

proc read_card(card: Int) -> Result[Card, Error] {
  let name = fp"/proc/asound/card{card}/id".read_text()?.trim()
  let fd = sound.open_card(card)?
  defer unix.close_fd(fd)
  let levels: List[Level] = collect {
    for element in sound.elements(fd)? {
      continue when !sound.lasting(element) or !kept(element.id, name == LOOPBACK)
      if let Ok(values) = sound.read_values(fd, element) {
        yield Level(iface: element.id.iface, device: element.id.device, subdevice: element.id.subdevice, name: element.id.name, index: element.id.index, kind: element.kind, values:)
      }
    }
  }
  Ok(Card(id: name, levels:))
}

proc saved() -> Result[List[Card], Error] {
  return Ok([]) when !SAVED.exists()
  json.read(SAVED)?.require()
}

## Save the levels of every card there is. Those of cards that were seen before stay as they are.
export proc save() {
  let present = [read_card(card.name.replace("card", with: "") as Int)? for card in g"/proc/asound/card[0-9]*"]
  let names = [card.id for card in present]
  let all = [@[card for card in saved()? if card.id not in names], @present]
  SAVED.parent().mkdir()
  SAVED.write_atomic(f"{json.encode(all)?}\n")
}

pure opened(element: sound.Element) -> Bool {
  let name = element.id.name
  return name in ["Capture Switch", "Capture Volume", "Mic Capture Switch", "Mic Capture Volume", "Headset Capture Switch", "Headset Capture Volume"] when " Capture " in name or name.starts_with("Capture ")
  for part in HEARD { return true when name in [f"{part} Playback Switch", f"{part} Playback Volume"] }
  false
}

proc open_levels(fd: Int, elements: List[sound.Element]) {
  for element in elements {
    continue when !sound.lasting(element) or !opened(element)
    let value = if element.kind == sound.NUMBER {
      let scale = sound.scale(fd, element) ?? null
      if scale == null { element.high } else { sound.zero_decibels(scale, element.low, element.high)? }
    } else {
      1
    }
    if let Err(problem) = sound.write_values(fd, element, [value for _ in range(element.count)]) { eprint --flush f"{element.id.name} cannot be set: {problem.message}" }
  }
}

## Give a card its saved levels, or make it audible if it has none.
export proc restore(card: Int) {
  let name = fp"/proc/asound/card{card}/id".read_text()?.trim()
  let fd = sound.open_card(card)?
  defer unix.close_fd(fd)
  let elements = sound.elements(fd)?
  let before = [known for known in saved()? if known.id == name]
  if before.is_empty() {
    open_levels(fd, elements) when name != LOOPBACK
    return
  }
  for level in before[0].levels {
    let id = sound.Id(iface: level.iface, device: level.device, subdevice: level.subdevice, name: level.name, index: level.index)
    for element in elements {
      continue when element.id != id or element.kind != level.kind or element.count != level.values.len() or !sound.lasting(element)
      if let Err(problem) = sound.write_values(fd, element, level.values) { eprint --flush f"{name}: {level.name} cannot be set: {problem.message}" }
    }
  }
}
