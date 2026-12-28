#!/bin/xsh
##! Connects the desktop's shared mix to the sound card in use, follows cards as they come and go, and saves their levels.
use levels
use route
use sound
use speaker as speakers

const RUN = p"/run/laputa-audio"
const PRIORITY = 20

const EAGAIN = 11
const EPIPE = 32

# Times are in milliseconds.
const CARD_CHECK = 500
const WAIT = 500ms
const SAVE_AFTER = 10000
# The end of a sound is still on its way when its program closes.
const LINGER = 250
const MEASURE = 1000

type Watched = {card: Int, fd: Int}

# The mix's clock against the card's: the delays seen since SINCE.
type Clock = {since: Int, sum: Int, count: Int, shift: Int}

type State = {
  loopback: Int,
  # The loopback card's controls and the end of the cable that the mix comes out of.
  controls: Int,
  mix: Int,
  listing: Str,
  cards: List[Watched],
  recording: route.SoundDevice?,
  target: route.SoundDevice?,
  speaker: speakers.Speaker?,
  # Whether a program plays, and when to stop after the last one did.
  playing: Bool,
  ends: Int?,
  # Why the card could not be opened, so that it is said once and not at every attempt.
  complaint: Str,
  clock: Clock,
  changed: Int?,
}

proc milliseconds() -> Result[Int, Error] {
  Ok(time.monotonic()? / 1000000)
}

proc devices(listing: Str) -> Result[List[route.SoundDevice], Error] {
  let usb = collect {
    for card in g"/proc/asound/card[0-9]*" {
      yield card.name.replace("card", with: "").parse_int()? when fp"{card}/usbid".exists()
    }
  }
  Ok(route.sound_devices(listing, usb))
}

pure loopback_control(name: Str) -> sound.Id {
  sound.Id(iface: sound.PCM_INTERFACE, device: 1, subdevice: 0, name:, index: 0)
}

proc loopback_element(state: State, name: Str) -> Result[sound.Element, Error] {
  let found = sound.element(state.controls, loopback_control(name))?
  guard found != null else { fail f"the loopback card has no control {name}" }
  Ok(found)
}

proc write_capture(device: route.SoundDevice?) {
  var config = route.no_capture_config
  if device != null {
    let fd = sound.open_stream(device.card, device.device, playback: false)?
    defer unix.close_fd(fd)
    config = route.capture_config(device, sound.hardware(fd)?)
  }
  (RUN / "capture.conf").write_atomic(config)
}

# Follow the cards in LISTING: watch and set the new ones, and choose where to play and to record.
proc settle(before: State, listing: Str) -> Result[State, Error] {
  let present = devices(listing)?
  let numbers = [device.card for device in present]
  var cards: List[Watched] = []
  for watched in before.cards {
    if watched.card in numbers { cards += [watched] } else { unix.close_fd(watched.fd) }
  }
  for card in numbers {
    continue when card == before.loopback or card in [watched.card for watched in cards]
    # A card can go again at any moment, and then the list changes again.
    if let Err(problem) = levels.restore(card) { eprint f"card {card} keeps its levels: {problem.message}" }
    match watch(card) {
      Ok(watched) => { cards += [watched] }
      Err(problem) => { eprint f"card {card} is not watched: {problem.message}" }
    }
  }
  let recording = route.capture_device(present, before.loopback)
  if recording != before.recording {
    if let Err(problem) = write_capture(recording) {
      eprint f"nothing can record: {problem.message}"
      write_capture(null)
    }
  }
  let target = route.playback_device(present, before.loopback)
  var after = {...before, listing: listing, cards: cards, recording: recording, target: target}
  if target != before.target {
    after = silent(after)?
    if target == null { (RUN / "playing").remove() } else { (RUN / "playing").write_atomic(f"hw:{target.card},{target.device} {target.name}\n") }
  }
  Ok(after)
}

proc watch(card: Int) -> Result[Watched, Error] {
  let fd = sound.open_card(card)?
  if let Err(problem) = sound.subscribe(fd) {
    unix.close_fd(fd)
    return Err(problem)
  }
  Ok(Watched(card:, fd:))
}

# Close the card, so that it can sleep.
proc silent(before: State) -> Result[State, Error] {
  if let open = before.speaker { unix.close_fd(open.fd) }
  Ok({...before, speaker: null})
}

proc still() -> Result[Clock, Error] {
  Ok(Clock(since: milliseconds()?, sum: 0, count: 0, shift: 0))
}

# Start the mix, or start it again after nobody read it in time.
proc start_mix(state: State) {
  sound.prepare(state.mix)
  sound.start(state.mix)
}

proc read_mix(state: State) -> Result[Bytes, Error] {
  match unix.read_fd(state.mix, speakers.PERIOD * 16 * speakers.FRAME_BYTES) {
    Ok(data) => Ok(data)
    Err(problem) => {
      if problem.errno == EPIPE { start_mix(state) } else if problem.errno != EAGAIN { return Err(problem) }
      Ok(b"")
    }
  }
}

# The mix ran while the card was opened, so what it already holds replaces silence.
proc open_speaker(before: State) -> Result[State, Error] {
  let target = before.target
  guard target != null else { return Ok(before) }
  match speakers.open(target) {
    Ok(open) => {
      let waiting = read_mix(before)?
      speakers.prime(open, waiting.len() / speakers.FRAME_BYTES)
      let primed = if waiting.is_empty() { open } else { speakers.play(open, waiting)?.speaker }
      Ok({...before, speaker: primed, clock: still()?, complaint: ""})
    }
    Err(problem) => {
      let complaint = f"{target.name} does not play: {problem.message}"
      eprint $complaint when complaint != before.complaint
      Ok({...before, complaint: complaint})
    }
  }
}

# Keep the mix as fast as the card, so that nothing has to be resampled.
proc steer(state: State, open: speakers.Speaker, now: Int) -> Result[Clock, Error] {
  let clock = {...state.clock, sum: state.clock.sum + sound.delay(open.fd)?, count: state.clock.count + 1}
  return Ok(clock) when now - clock.since < MEASURE
  let shift = speakers.rate_shift(clock.sum / clock.count, open.latency)
  sound.write_values(state.controls, loopback_element(state, "PCM Rate Shift 100000")?, [shift]) when shift != clock.shift
  Ok(Clock(since: now, sum: 0, count: 0, shift:))
}

proc move_mix(before: State, now: Int) -> Result[State, Error] {
  let open = before.speaker
  let data = if open != null and !open.pending.is_empty() { b"" } else { read_mix(before)? }
  return Ok(before) when open == null or (data.is_empty() and open.pending.is_empty())
  match speakers.play(open, data) {
    Ok(sent) => {
      eprint f"{open.device.name} ran out of sound" when sent.restarted
      Ok({...before, speaker: sent.speaker, clock: if sent.restarted { still()? } else { steer(before, open, now)? }})
    }
    Err(problem) => {
      eprint f"{open.device.name} stopped: {problem.message}"
      silent(before)
    }
  }
}

proc follow_programs(before: State, now: Int) -> Result[State, Error] {
  let playing = sound.read_values(before.controls, loopback_element(before, "PCM Slave Active")?)?[0] == 1
  return Ok(before) when playing == before.playing
  return Ok({...before, playing: false, ends: now + LINGER}) when !playing
  start_mix(before) when before.ends == null
  let after = {...before, playing: true, ends: null}
  if after.speaker == null { open_speaker(after) } else { Ok(after) }
}

proc stop(before: State) -> Result[State, Error] {
  sound.drop(before.mix)
  silent({...before, ends: null})
}

# What happened to the controls of a card. One that is gone is no longer watched; the list of cards says the rest.
proc controls_changed(before: State, fd: Int, now: Int) -> Result[State, Error] {
  match sound.changes(fd) {
    Ok(ids) => {
      let on_loopback = fd == before.controls
      let levels_changed = true in [levels.kept(id, on_loopback) for id in ids]
      let after: State = {...before, changed: if levels_changed and before.changed == null { now } else { before.changed }}
      if on_loopback and "PCM Slave Active" in [id.name for id in ids] { follow_programs(after, now) } else { Ok(after) }
    }
    Err(problem) => {
      return Err(problem) when fd == before.controls
      unix.close_fd(fd)
      Ok({...before, cards: [watched for watched in before.cards if watched.fd != fd]})
    }
  }
}

proc save_levels(before: State) -> Result[State, Error] {
  if let Err(problem) = levels.save() { eprint f"the levels are not saved: {problem.message}" }
  Ok({...before, changed: null})
}

proc begin() -> Result[State, Error] {
  let loopback = levels.card_number(levels.LOOPBACK)?
  # The volume in the kernel outlives this service, and is newer than the saved one.
  levels.restore(loopback) when levels.make_volume(loopback)?
  let controls = sound.open_card(loopback)?
  sound.subscribe(controls)
  sound.prefer(controls, 0)
  let mix = sound.open_stream(loopback, 1, playback: false)?
  let _ = sound.set_up(mix, [speakers.FORMAT], speakers.CHANNELS, speakers.RATE, speakers.PERIOD, speakers.PERIOD * 16)?
  let empty = State(
    loopback:, controls:, mix:, listing: "", cards: [], recording: null, target: null, speaker: null, playing: false, ends: null, complaint: "", clock: still()?, changed: null,
  )
  settle(empty, p"/proc/asound/pcm".read_text()?)
}

proc main() [fs, net, process, env, time, io, error] {
  RUN.mkdir()
  (RUN / "ready").remove()
  write_capture(null)
  if let Err(problem) = process.set_scheduler(0, "rr", PRIORITY) { eprint f"the sound has no real-time priority: {problem.message}" }
  var state = begin()?
  state = follow_programs(state, milliseconds()?)?
  (RUN / "ready").write("")
  var checked = milliseconds()?
  while true {
    var watched = [{fd: state.controls, events: ["readable"]}]
    for card in state.cards { watched += [{fd: card.fd, events: ["readable"]}] }
    let card = state.speaker
    let audio_fd = if card != null and !card.pending.is_empty() { card.fd } else { state.mix }
    if state.playing or state.ends != null {
      watched += [{fd: audio_fd, events: if audio_fd == state.mix { ["readable"] } else { ["writable"] }}]
    }
    let ready = unix.poll_fds(watched, WAIT)?
    let now = milliseconds()?
    for entry in ready {
      state = if entry.fd == audio_fd { move_mix(state, now)? } else { controls_changed(state, entry.fd, now)? }
    }
    if let ends = state.ends { if now >= ends { state = stop(state)? } }
    if let changed = state.changed { if now - changed >= SAVE_AFTER { state = save_levels(state)? } }
    continue when now - checked < CARD_CHECK
    checked = now
    let listing = p"/proc/asound/pcm".read_text()?
    if listing != state.listing { state = settle(state, listing)? }
    if state.playing and state.speaker == null { state = open_speaker(state)? }
  }
}

main()
