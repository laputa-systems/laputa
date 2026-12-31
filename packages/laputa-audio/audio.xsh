#!/bin/xsh
##! Connects the desktop's shared mix to the sound card in use, follows cards as they come and go, and saves their levels.
use levels
use mix as mixing
use route
use sound
use speaker as speakers

const RUN = p"/run/laputa-audio"
const PRIORITY = 20

const EAGAIN = 11
const EPIPE = 32

const CARD_CHECK = 500
const WAIT = 500ms
const SAVE_AFTER = 10000
const LINGER = 250
const MEASURE = 1000

# The kernel hands out channels from 0 up, so a program that opens the card itself does not take the one that asound.conf mixes on.
const MIX_CHANNEL = 7
const PLAYING = "PCM Slave Active"
const SHIFT = "PCM Rate Shift 100000"

type Watched = {card: Int, fd: Int}

type Direct = {channel: Int, fd: Int, playing: Bool, held: Bytes}

type Clock = {since: Int, sum: Int, count: Int, shift: Int}

type State = {
  loopback: Int,
  controls: Int,
  mix: Int,
  mixing: Bool,
  direct: List[Direct],
  gain: Float,
  listing: Str,
  cards: List[Watched],
  recording: route.SoundDevice?,
  target: route.SoundDevice?,
  speaker: speakers.Speaker?,
  playing: Bool,
  ends: Int?,
  complaint: Str,
  clock: Clock,
  changed: Int?,
  saving: ProcessHandle?,
}

proc milliseconds() -> Result[Int, Error] {
  Ok(time.monotonic()? / 1000000)
}

proc devices(listing: Str) -> Result[List[route.SoundDevice], Error] {
  let usb = collect {
    for card in g"/proc/asound/card[0-9]*" {
      yield card.name.replace("card", with: "") as Int when fp"{card}/usbid".exists()
    }
  }
  Ok(route.sound_devices(listing, usb))
}

proc channel_element(controls: Int, channel: Int, name: Str) -> Result[sound.Element, Error] {
  let found = sound.element(controls, sound.Id(iface: sound.PCM_INTERFACE, device: 1, subdevice: channel, name:, index: 0))?
  guard found != null else { fail f"channel {channel} of the loopback card has no control {name}" }
  Ok(found)
}

proc plays(controls: Int, channel: Int) -> Result[Bool, Error] {
  Ok(sound.read_values(controls, channel_element(controls, channel, PLAYING)?)?[0] == 1)
}

# Every channel runs at the speed of the mix, so that what a program sends matches what the mix takes.
proc set_shift(controls: Int, shift: Int) {
  for channel in range(MIX_CHANNEL + 1) { sound.write_values(controls, channel_element(controls, channel, SHIFT)?, [shift]) }
}

# The other end of a channel that is set up takes only the format of the mix.
proc open_channel(loopback: Int, controls: Int, channel: Int) -> Result[Int, Error] {
  sound.prefer(controls, channel)
  let fd = sound.open_stream(loopback, 1, playback: false)?
  match sound.set_up(fd, [speakers.FORMAT], speakers.CHANNELS, speakers.RATE, speakers.PERIOD, speakers.PERIOD * 16) {
    Ok(_) => Ok(fd)
    Err(problem) => {
      unix.close_fd(fd)
      Err(problem)
    }
  }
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

proc settle(before: State, listing: Str) -> Result[State, Error] {
  let present = devices(listing)?
  let numbers = [device.card for device in present]
  var cards: List[Watched] = []
  for watched in before.cards {
    if watched.card in numbers { cards += [watched] } else { unix.close_fd(watched.fd) }
  }
  for card in numbers {
    continue when card == before.loopback or card in [watched.card for watched in cards]
    if let Err(problem) = levels.restore(card) { eprint --flush f"card {card} keeps its levels: {problem.message}" }
    match watch(card) {
      Ok(watched) => { cards += [watched] }
      Err(problem) => { eprint --flush f"card {card} is not watched: {problem.message}" }
    }
  }
  let recording = route.capture_device(present, before.loopback)
  if recording != before.recording {
    if let Err(problem) = write_capture(recording) {
      eprint --flush f"nothing can record: {problem.message}"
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

proc silent(before: State) -> Result[State, Error] {
  if let open = before.speaker { unix.close_fd(open.fd) }
  Ok({...before, speaker: null})
}

proc still(shift: Int) -> Result[Clock, Error] {
  Ok(Clock(since: milliseconds()?, sum: 0, count: 0, shift:))
}

proc start_channel(fd: Int) {
  sound.prepare(fd)
  sound.start(fd)
}

proc read_channel(fd: Int) -> Result[Bytes, Error] {
  match unix.read_fd(fd, speakers.PERIOD * 16 * speakers.FRAME_BYTES) {
    Ok(data) => Ok(data)
    Err(problem) => {
      if problem.errno == EPIPE { start_channel(fd) } else if problem.errno != EAGAIN { return Err(problem) }
      Ok(b"")
    }
  }
}

type Block = {state: State, data: Bytes}

# The next block of sound. The channel that programs share sets its size, whether or not one of them plays.
proc read_mix(before: State) -> Result[Block, Error] {
  let shared = read_channel(before.mix)?
  return Ok(Block(before, shared)) when shared.is_empty()
  var blocks = [shared]
  var direct: List[Direct] = []
  for program in before.direct {
    let sent = if program.playing { bytes.concat([program.held, read_channel(program.fd)?]) } else { program.held }
    if sent.is_empty() {
      direct += [program]
      continue
    }
    let share = mixing.share(sent, shared.len(), program.playing)?
    blocks += [share.block]
    direct += [{...program, held: share.held}]
  }
  Ok(Block({...before, direct: direct}, bytes.mix_signed(blocks, before.gain, 4, "little")?))
}

proc open_speaker(before: State) -> Result[State, Error] {
  let target = before.target
  guard target != null else { return Ok(before) }
  match speakers.open(target) {
    Ok(open) => {
      let waiting = read_mix(before)?
      speakers.prime(open, waiting.data.len() / speakers.FRAME_BYTES)
      let primed = if waiting.data.is_empty() { open } else { speakers.play(open, waiting.data)?.speaker }
      Ok({...waiting.state, speaker: primed, clock: still(before.clock.shift)?, complaint: ""})
    }
    Err(problem) => {
      let complaint = f"{target.name} does not play: {problem.message}"
      eprint --flush $complaint when complaint != before.complaint
      Ok({...before, complaint: complaint})
    }
  }
}

proc steer(state: State, open: speakers.Speaker, now: Int) -> Result[Clock, Error] {
  let clock = {...state.clock, sum: state.clock.sum + sound.delay(open.fd)?, count: state.clock.count + 1}
  return Ok(clock) when now - clock.since < MEASURE
  let shift = speakers.rate_shift(clock.sum / clock.count, open.latency)
  set_shift(state.controls, shift) when shift != clock.shift
  Ok(Clock(since: now, sum: 0, count: 0, shift:))
}

proc move_mix(before: State, now: Int) -> Result[State, Error] {
  let open = before.speaker
  let next = if open != null and !open.pending.is_empty() { Block(before, b"") } else { read_mix(before)? }
  return Ok(next.state) when open == null or (next.data.is_empty() and open.pending.is_empty())
  match speakers.play(open, next.data) {
    Ok(sent) => {
      eprint --flush f"{open.device.name} ran out of sound" when sent.restarted
      Ok({...next.state, speaker: sent.speaker, clock: if sent.restarted { still(before.clock.shift)? } else { steer(before, open, now)? }})
    }
    Err(problem) => {
      eprint --flush f"{open.device.name} stopped: {problem.message}"
      silent(next.state)
    }
  }
}

proc follow_program(before: Direct, playing: Bool) -> Result[Direct, Error] {
  return Ok(before) when playing == before.playing
  if playing {
    start_channel(before.fd)
    return Ok({...before, playing: true, held: if before.held.is_empty() { mixing.cushion()? } else { before.held }})
  }
  let last = read_channel(before.fd)?
  sound.drop(before.fd)
  Ok({...before, playing: false, held: bytes.concat([before.held, last])})
}

proc follow_programs(earlier: State, channels: List[Int], now: Int) -> Result[State, Error] {
  let shared = if MIX_CHANNEL in channels { plays(earlier.controls, MIX_CHANNEL)? } else { earlier.mixing }
  let direct = [
    if program.channel in channels { follow_program(program, plays(earlier.controls, program.channel)?)? } else { program }
    for program in earlier.direct
  ]
  let before = {...earlier, mixing: shared, direct: direct}
  let playing = shared or true in [program.playing for program in direct]
  return Ok(before) when playing == before.playing
  return Ok({...before, playing: false, ends: now + LINGER}) when !playing
  start_channel(before.mix) when before.ends == null
  let after = {...before, playing: true, ends: null}
  if after.speaker == null { open_speaker(after) } else { Ok(after) }
}

proc stop(before: State) -> Result[State, Error] {
  sound.drop(before.mix)
  silent({...before, ends: null})
}

proc controls_changed(before: State, fd: Int, now: Int) -> Result[State, Error] {
  match sound.changes(fd) {
    Ok(ids) => {
      let on_loopback = fd == before.controls
      let levels_changed = true in [levels.kept(id, on_loopback) for id in ids]
      let after: State = {...before, changed: if levels_changed and before.changed == null { now } else { before.changed }}
      return Ok(after) when !on_loopback
      let heard = if levels_changed { {...after, gain: levels.gain(fd)?} } else { after }
      follow_programs(heard, [id.subdevice for id in ids if id.name == PLAYING and id.device == 1], now)
    }
    Err(problem) => {
      return Err(problem) when fd == before.controls
      unix.close_fd(fd)
      Ok({...before, cards: [watched for watched in before.cards if watched.fd != fd]})
    }
  }
}

# A slow disk would hold up the sound, so a process of its own saves the levels and reports what goes wrong.
proc save_levels(before: State) -> Result[State, Error] {
  let saving = spawn process.command_argv(p"/usr/bin/volume", ["volume", "save"])?
  Ok({...before, changed: null, saving: saving})
}

proc saved(before: State) -> Result[State, Error] {
  let saving = before.saving
  return Ok(before) when saving == null or process.wait_timeout([saving], 0ms)? == null
  Ok({...before, saving: null})
}

# A program that opened its channel in another format, before this service could set it up, keeps the channel until it ends.
proc open_direct(before: State) -> Result[State, Error] {
  let known = [program.channel for program in before.direct]
  let opened = collect {
    for channel in range(MIX_CHANNEL) {
      continue when channel in known
      if let Ok(fd) = open_channel(before.loopback, before.controls, channel) { yield Direct(channel:, fd:, playing: false, held: b"") }
    }
  }
  return Ok(before) when opened.is_empty()
  follow_programs({...before, direct: [@before.direct, @opened]}, [program.channel for program in opened], milliseconds()?)
}

proc begin() -> Result[State, Error] {
  let loopback = levels.card_number(levels.LOOPBACK)?
  levels.restore(loopback) when levels.make_volume(loopback)
  let controls = sound.open_card(loopback)?
  sound.subscribe(controls)
  set_shift(controls, speakers.NO_SHIFT)
  let mix = open_channel(loopback, controls, MIX_CHANNEL)?
  let empty = State(
    loopback:, controls:, mix:, mixing: false, direct: [], gain: levels.gain(controls)?, listing: "", cards: [], recording: null, target: null, speaker: null,
    playing: false, ends: null, complaint: "", clock: still(speakers.NO_SHIFT)?, changed: null, saving: null,
  )
  let settled = open_direct(settle(empty, p"/proc/asound/pcm".read_text()?)?)?
  for channel in range(MIX_CHANNEL) {
    eprint --flush f"what a program plays on channel {channel} is not heard until it ends" when channel not in [program.channel for program in settled.direct]
  }
  follow_programs(settled, [MIX_CHANNEL], milliseconds()?)
}

proc main() [fs, net, process, env, time, io, error] {
  RUN.mkdir()
  (RUN / "ready").remove()
  write_capture(null)
  if let Err(problem) = process.set_scheduler(0, "rr", PRIORITY, reset_on_fork: true) { eprint --flush f"the sound has no real-time priority: {problem.message}" }
  var state = begin()?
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
    if let changed = state.changed { if now - changed >= SAVE_AFTER and state.saving == null { state = save_levels(state)? } }
    continue when now - checked < CARD_CHECK
    checked = now
    state = saved(state)?
    let listing = p"/proc/asound/pcm".read_text()?
    if listing != state.listing { state = settle(state, listing)? }
    if state.direct.len() < MIX_CHANNEL { state = open_direct(state)? }
    if state.playing and state.speaker == null { state = open_speaker(state)? }
  }
}

main()
