##! Plays the desktop's mix, which is 48 kHz stereo in 32-bit samples, on one sound card.
use route
use sound

## The rate of the mix in hertz.
export const RATE = 48000
## The format of the mix.
export const FORMAT = "S32_LE"
## How many channels the mix has.
export const CHANNELS = 2
## How many bytes one frame of the mix has.
export const FRAME_BYTES = 8
## How often the mix is moved on, in frames: every 10 ms.
export const PERIOD = 480
## The speed at which the clock of the mix is the kernel's own.
export const NO_SHIFT = 100000

const LATENCY = 2880

const PREFERRED = ["S32_LE", "S24_LE", "S16_LE", "S24_3LE"]

const EAGAIN = 11
const EPIPE = 32

## A card that plays the mix.
export type Speaker = {fd: Int, device: route.SoundDevice, setup: sound.Setup, latency: Int, pending: Bytes}

## The new card state and whether playback had to restart.
export type Playback = {speaker: Speaker, restarted: Bool}

pure width(format: Str) -> Int {
  if format == "S16_LE" { 2 } else if format == "S24_3LE" { 3 } else { 4 }
}

pure mono(mix: Bytes, format: Str) -> Result[Bytes, Error] {
  let below = bytes.zero(width(format) - 2)?
  let parts = collect {
    for frame in range(mix.len() / FRAME_BYTES) {
      let left = bytes.unpack_signed(mix, frame * FRAME_BYTES + 2, 2, "little")?
      let right = bytes.unpack_signed(mix, frame * FRAME_BYTES + 6, 2, "little")?
      yield bytes.concat([below, bytes.pack_signed((left + right) / 2, 2, "little")?])
    }
  }
  Ok(bytes.concat(parts))
}

## The frames of the MIX in the format and channels of a card. The first two channels play it, and one channel plays both.
export pure converted(mix: Bytes, format: Str, channels: Int) -> Result[Bytes, Error] {
  return mono(mix, format) when channels == 1
  let samples = if format == "S24_LE" { bytes.concat([mix[1..], bytes.zero(1)?]) } else { mix }
  return Ok(samples) when channels == CHANNELS and width(format) == 4
  let skipped = 4 - width(format)
  if channels == CHANNELS { return Ok(bytes.concat([samples[index * 4 + skipped..index * 4 + 4] for index in range(samples.len() / 4)])) }
  let rest = bytes.zero((channels - CHANNELS) * width(format))?
  let parts = collect {
    for frame in range(samples.len() / FRAME_BYTES) {
      let at = frame * FRAME_BYTES
      yield @[samples[at + skipped..at + 4], samples[at + 4 + skipped..at + 8], rest]
    }
  }
  Ok(bytes.concat(parts))
}

pure frame_bytes(speaker: Speaker) -> Int { speaker.setup.channels * width(speaker.setup.format) }

proc silence(speaker: Speaker, frames: Int) {
  let count = if frames < speaker.setup.period { speaker.setup.period } else { frames }
  let _ = unix.write_fd(speaker.fd, bytes.zero(count * frame_bytes(speaker))?)?
}

## Open the card to play. It is silent until it is primed.
export proc open(device: route.SoundDevice) -> Result[Speaker, Error] {
  let fd = sound.open_stream(device.card, device.device, playback: true)?
  match sound.set_up(fd, PREFERRED, CHANNELS, RATE, PERIOD, PERIOD * 16) {
    Ok(setup) => {
      let least = setup.period * 3
      let wanted = if least > LATENCY { least } else { LATENCY }
      Ok(Speaker(fd:, device:, setup:, latency: if wanted > setup.buffer { setup.buffer } else { wanted }, pending: b""))
    }
    Err(problem) => {
      unix.close_fd(fd)
      Err(problem)
    }
  }
}

## Start the card with silence, less WAITING frames of the mix that are already there.
export proc prime(speaker: Speaker, waiting: Int) {
  silence(speaker, speaker.latency - waiting)
}

## The newest part of DATA, in the format of the card, that fits the latency after at least a period of silence. The rest is too late to play.
export pure in_time(speaker: Speaker, data: Bytes) -> Bytes {
  let most = (speaker.latency - speaker.setup.period) * frame_bytes(speaker)
  if data.len() > most { data[data.len() - most..] } else { data }
}

## Submit one mix block or retry the unwritten card-format bytes with an empty mix.
export proc play(speaker: Speaker, mix: Bytes) -> Result[Playback, Error] {
  fail "pending audio must drain first" if !speaker.pending.is_empty() and !mix.is_empty()
  var data = if mix.is_empty() { speaker.pending } else { converted(mix, speaker.setup.format, speaker.setup.channels)? }
  var restarted = false
  loop {
    match unix.write_fd(speaker.fd, data) {
      Ok(written) => {
        fail "no progress writing sound" if written == 0
        return Ok(Playback(speaker: {...speaker, pending: data[written..]}, restarted:))
      }
      Err(problem) => {
        return Ok(Playback(speaker: {...speaker, pending: data}, restarted:)) when problem.errno == EAGAIN
        return Err(problem) when problem.errno != EPIPE or restarted
        sound.prepare(speaker.fd)
        data = in_time(speaker, data)
        prime(speaker, data.len() / frame_bytes(speaker))
        restarted = true
      }
    }
  }
}

## How fast the mix's clock must run, in hundred thousandths of its speed, so that the DELAY of a card stays at its latency. More is slower.
export pure rate_shift(delay: Int, latency: Int) -> Int {
  let shift = (delay - latency) / 2
  NO_SHIFT + (if shift > 500 { 500 } else if shift < -500 { -500 } else { shift })
}
