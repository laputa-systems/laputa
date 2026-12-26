##! The desktop's volume, and the levels that every sound card keeps over a restart.
use sound

## The card that holds the mix and the volume.
export const LOOPBACK = "Loopback"

const SAVED = p"/var/lib/laputa-audio/levels.json"
const VOLUME_NAME = "Master Playback Volume"
const SWITCH_NAME = "Master Playback Switch"

# alsa-lib has this scale built in and applies it in every program (/etc/asound.conf): 256 steps of 0.2 dB. Another one would make it add the
# control anew.
const HIGHEST = 255
const LEAST = -5100
const STEP = 20

# A quarter of the loudness that a card can have, to be safe with headphones.
const FIRST = 153

# The controls that a new card needs open to be heard. What feeds a microphone back into the speakers is not among them.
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
    let volume = shared_element(fd, VOLUME_NAME)?
    sound.write_scale(fd, volume, LEAST, STEP)
    sound.write_values(fd, volume, [FIRST, FIRST])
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
  Ok(Volume(percent: (values[0] * 100 + HIGHEST / 2) / HIGHEST, on: 1 in switches))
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
  var levels: List[Level] = []
  for element in sound.elements(fd)? {
    continue when !sound.lasting(element) or !kept(element.id, name == LOOPBACK)
    # A control that cannot be read now has nothing to save.
    if let Ok(values) = sound.read_values(fd, element) {
      levels += [Level(iface: element.id.iface, device: element.id.device, subdevice: element.id.subdevice, name: element.id.name, index: element.id.index, kind: element.kind, values:)]
    }
  }
  Ok(Card(id: name, levels:))
}

proc saved() -> Result[List[Card], Error] {
  return Ok([]) when !SAVED.exists()?
  json.read(SAVED)?.require(List[Card])
}

## Save the levels of every card there is. Those of cards that were seen before stay as they are.
export proc save() {
  let present = [read_card(card.name.replace("card", with: "").parse_int()?)? for card in g"/proc/asound/card[0-9]*"]
  let names = [card.id for card in present]
  let all = [@[card for card in saved() ?? [] if card.id not in names], @present]
  SAVED.parent().mkdir()
  SAVED.write_atomic(f"{json.encode(all)?}\n")
}

pure opened(element: sound.Element) -> Bool {
  let name = element.id.name
  return name in ["Capture Switch", "Capture Volume", "Mic Capture Switch", "Mic Capture Volume", "Headset Capture Switch", "Headset Capture Volume"] when " Capture " in name or name.starts_with("Capture ")
  for part in HEARD { return true when name in [f"{part} Playback Switch", f"{part} Playback Volume"] }
  false
}

# A card without saved levels plays and records at 0 dB, so that the volume of the desktop is the only one that matters.
proc open_levels(fd: Int, elements: List[sound.Element]) {
  for element in elements {
    continue when !sound.lasting(element) or !opened(element)
    let value = if element.kind == sound.NUMBER {
      let scale = sound.scale(fd, element) ?? null
      if scale == null { element.high } else { sound.zero_decibels(scale, element.low, element.high)? }
    } else {
      1
    }
    if let Err(problem) = sound.write_values(fd, element, [value for _ in range(element.count)]) { eprint f"{element.id.name} cannot be set: {problem.message}" }
  }
}

## Give a card its saved levels, or make it audible if it has none.
export proc restore(card: Int) {
  let name = fp"/proc/asound/card{card}/id".read_text()?.trim()
  let fd = sound.open_card(card)?
  defer unix.close_fd(fd)
  let elements = sound.elements(fd)?
  let before = [known for known in saved() ?? { |problem| eprint f"the saved levels cannot be read: {problem.message}"; [] } if known.id == name]
  if before.is_empty() {
    open_levels(fd, elements) when name != LOOPBACK
    return
  }
  for level in before[0].levels {
    let id = sound.Id(iface: level.iface, device: level.device, subdevice: level.subdevice, name: level.name, index: level.index)
    for element in elements {
      continue when element.id != id or element.kind != level.kind or element.count != level.values.len() or !sound.lasting(element)
      if let Err(problem) = sound.write_values(fd, element, level.values) { eprint f"{name}: {level.name} cannot be set: {problem.message}" }
    }
  }
}
