##! The mix in the formats that sound cards take, and the values at which their controls are at 0 dB.
use packages.laputa-audio.audio-service as audio_service
use packages.laputa-audio.levels
use packages.laputa-audio.mix
use packages.laputa-audio.route
use packages.laputa-audio.sound
use packages.laputa-audio.speaker

test test_audio_access_is_limited_to_sound_and_its_own_state {
  let policy = audio_service.service.confine
  assert !policy.network
  assert policy.read == ["/usr", "/proc/asound", "/proc/sys/kernel/random"]
  assert policy.write == ["/dev/snd", "/run/laputa-audio", "/var/lib/laputa-audio"]
}

const MIX = b"\x01\x02\x03\x04\x11\x12\x13\x14\x21\x22\x23\x24\x31\x32\x33\x34"

test test_short_card_write_retries_the_exact_suffix { |ctx|
  let fifo = fp"{test.temp_dir(ctx, name: "audio")?}/card"
  fs.mkfifo(fifo, 0o600)
  let reader = unix.open_fd(fifo, nonblock: true)?
  defer unix.close_fd(reader)
  let fd = unix.open_fd(fifo, write: true, nonblock: true)?
  defer unix.close_fd(fd)
  let device = route.SoundDevice(card: 0, device: 0, name: "pipe", usb: false, playback: true, capture: false)
  let setup = sound.Setup(format: "S32_LE", channels: 2, period: 480, buffer: 7680)
  let card = speaker.Speaker(fd:, device:, setup:, latency: 2880, pending: b"")
  let block = bytes.concat([MIX.repeat(65536)?, b"lastword"])
  let first = speaker.play(card, block)?
  let left = first.speaker.pending
  assert !first.restarted and !left.is_empty() and left.len() < block.len()
  assert speaker.play(first.speaker, MIX) is Err(_)
  let full = speaker.play(first.speaker, b"")?
  assert full.speaker.pending == left and !full.restarted
  var current = full.speaker
  var offset = 0
  while offset < block.len() {
    let part = unix.read_fd(reader, 65536)?
    assert !part.is_empty() and part == block.slice(offset, part.len())
    offset += part.len()
    if !current.pending.is_empty() {
      let sent = speaker.play(current, b"")?
      assert !sent.restarted
      current = sent.speaker
    }
  }
  assert current.pending.is_empty()
}

test test_only_the_newest_sound_that_fits_the_latency_is_played_after_a_gap {
  let device = route.SoundDevice(card: 0, device: 0, name: "card", usb: false, playback: true, capture: false)
  let setup = sound.Setup(format: "S16_LE", channels: 2, period: 1, buffer: 8)
  let card = speaker.Speaker(fd: -1, device:, setup:, latency: 3, pending: b"")
  assert speaker.in_time(card, b"aaaabbbbccccdddd") == b"ccccdddd"
  assert speaker.in_time(card, b"ccccdddd") == b"ccccdddd"
  assert speaker.in_time(card, b"") == b""
}

test test_a_control_whose_name_is_not_text_is_reported_like_any_other { |ctx|
  let fifo = fp"{test.temp_dir(ctx, name: "controls")?}/card"
  fs.mkfifo(fifo, 0o600)
  let fd = unix.open_fd(fifo, nonblock: true)?
  defer unix.close_fd(fd)
  let writer = unix.open_fd(fifo, write: true, nonblock: true)?
  defer unix.close_fd(writer)
  let events = collect {
    for name in [b"\xff\xfe", b"Master"] { yield bytes.concat([bytes.zero(24)?, name, bytes.zero(48 - name.len())?]) }
  }
  let _ = unix.write_fd(writer, bytes.concat(events))?
  let changed = sound.changes(fd)?
  assert changed.len() == 2 and changed[1].name == "Master"
}

pure words(values: List[Int]) -> Result[Bytes, Error] {
  Ok(bytes.concat([bytes.pack_signed(value, 4, "little")? for value in values]))
}

test test_a_card_gets_the_highest_bits_of_each_sample [error] {
  assert speaker.converted(MIX, "S32_LE", 2)? == MIX
  assert speaker.converted(MIX, "S16_LE", 2)? == b"\x03\x04\x13\x14\x23\x24\x33\x34"
  assert speaker.converted(MIX, "S24_3LE", 2)? == b"\x02\x03\x04\x12\x13\x14\x22\x23\x24\x32\x33\x34"
  let padded = speaker.converted(MIX, "S24_LE", 2)?
  assert [padded[at..at + 3] for at in [0, 4, 8, 12]] == [b"\x02\x03\x04", b"\x12\x13\x14", b"\x22\x23\x24", b"\x32\x33\x34"]
  assert padded.len() == MIX.len()
}

test test_one_channel_plays_both_and_other_channels_are_silent [error] {
  let opposite = bytes.concat([bytes.pack_signed(65536 * 1000, 4, "little")?, bytes.pack_signed(65536 * -400, 4, "little")?])
  assert bytes.unpack_signed(speaker.converted(opposite, "S16_LE", 1)?, 0, 2, "little")? == 300
  assert bytes.unpack_signed(speaker.converted(opposite, "S32_LE", 1)?, 0, 4, "little")? == 65536 * 300
  assert speaker.converted(MIX, "S16_LE", 4)? == b"\x03\x04\x13\x14\0\0\0\0\x23\x24\x33\x34\0\0\0\0"
}

test test_the_mix_runs_slower_when_a_card_falls_behind {
  assert speaker.rate_shift(2880, 2880) == 100000
  assert speaker.rate_shift(3080, 2880) == 100100
  assert speaker.rate_shift(2680, 2880) == 99900
  assert speaker.rate_shift(9000, 2880) == 100500
}

test test_zero_decibels_in_every_kind_of_scale [error] {
  assert sound.zero_decibels(words([1, 8, -7400, 100])?, 0, 74)? == 74
  assert sound.zero_decibels(words([1, 8, -5100, 65536 + 150])?, 0, 63)? == 34
  assert sound.zero_decibels(words([1, 8, 300, 100])?, 0, 10)? == 0
  assert sound.zero_decibels(words([4, 8, -12799, 800])?, 0, 256)? == 240
  assert sound.zero_decibels(words([5, 8, -6000, 0])?, 0, 100)? == 100
  assert sound.zero_decibels(words([2, 8, -9999999, 600])?, 0, 1000)? == 501
  assert sound.zero_decibels(words([0, 16, 1, 8, -2000, 100])?, 0, 30)? == 20
  let ranges = words([3, 48, 0, 9, 1, 8, -3000, 200, 10, 30, 1, 8, -1000, 100])?
  assert sound.zero_decibels(ranges, 0, 30)? == 20
}

test test_the_shared_volume_is_the_scale_its_control_shows [error] {
  assert levels.factor(255, true) == 1.0
  assert levels.factor(155, true) == 0.1
  assert levels.factor(0, true) == 0.0
  assert levels.factor(255, false) == 0.0
}

test test_a_program_joins_the_mix_after_one_period_of_silence_and_stays_gapless [error] {
  let period = speaker.PERIOD * speaker.FRAME_BYTES
  let sound = words([value for value in range(1, period)])?
  var held = mix.cushion()?
  var played = b""
  for block in range(3) {
    let share = mix.share(bytes.concat([held, sound[block * period..(block + 1) * period]]), period, true)?
    played = bytes.concat([played, share.block])
    held = share.held
  }
  assert played == bytes.concat([mix.cushion()?, sound[..period * 2]])
  let end = mix.share(held, period + 8, false)?
  assert end.block == bytes.concat([sound[period * 2..period * 3], bytes.zero(8)?]) and end.held.is_empty()
}

test test_a_program_that_falls_behind_waits_and_one_that_runs_ahead_is_cut [error] {
  let period = speaker.PERIOD * speaker.FRAME_BYTES
  let late = mix.share(MIX, period, true)?
  assert late.block == bytes.zero(period)? and late.held == MIX
  let ahead = mix.share(b"\x01".repeat(period * 12)?, period, true)?
  assert ahead.block.len() == period and ahead.held.len() == period
}
