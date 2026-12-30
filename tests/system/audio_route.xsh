##! Which cards the desktop plays to and records from, for the card lists the kernel prints.
use packages.laputa-audio.route

const LAPTOP = """00-00: Loopback PCM : Loopback PCM : playback 8 : capture 8
00-01: Loopback PCM : Loopback PCM : playback 8 : capture 8
01-03: HDMI 0 : HDMI 0 : playback 1
01-07: ALC257 Analog : ALC257 Analog : playback 1
01-08: ALC257 Alt : ALC257 Alt : capture 1
"""
const HEADSET = "02-00: USB Audio : USB Audio : playback 1 : capture 1\n"
const WEBCAM = "03-00: USB Audio : USB Audio : capture 1\n"

pure chosen(device: route.SoundDevice?) -> Str {
  return "none" when device == null
  f"{device.card},{device.device}"
}

pure routes(pcm: Str, usb_cards: List[Int]) -> Str {
  let devices = route.sound_devices(pcm, usb_cards)
  f"{chosen(route.playback_device(devices, 0))} {chosen(route.capture_device(devices, 0))}"
}

test test_sound_goes_to_the_newest_usb_card_and_returns_to_the_built_in_one [error] {
  assert routes(LAPTOP, []) == "1,7 1,8"
  assert routes(f"{LAPTOP}{HEADSET}", [2]) == "2,0 2,0"
  assert routes(f"{LAPTOP}{HEADSET}{WEBCAM}", [2, 3]) == "2,0 3,0"
}

test test_a_card_that_mixes_several_programs_itself_is_used [error] {
  let mixing = "00-00: Loopback PCM : Loopback PCM : playback 8 : capture 8\n01-00: Mixing Card : Mixing Card : playback 32 : capture 2\n"
  assert routes(mixing, []) == "1,0 1,0"
}

test test_hdmi_plays_only_when_nothing_else_does_and_the_loopback_never [error] {
  assert routes("00-00: Loopback PCM : Loopback PCM : playback 8 : capture 8\n01-03: HDMI 0 : HDMI 0 : playback 1\n", []) == "1,3 none"
  assert routes("00-00: Loopback PCM : Loopback PCM : playback 1 : capture 1\n", []) == "none none"
}

test test_capture_uses_a_format_rate_and_channel_count_the_microphone_has [error] {
  let microphone = route.SoundDevice(card: 2, device: 0, name: "USB Audio", usb: true, playback: false, capture: true)
  let narrow = route.capture_config(microphone, "FORMAT:  S24_3LE\nCHANNELS: 1\nRATE: [8000 44100]\n")
  for part in ["pcm \"hw:2,0\"", "format S24_3LE", "rate 44100", "channels 1"] {
    assert part in narrow, narrow
  }
  let usual = route.capture_config(microphone, "FORMAT:  S16_LE S32_LE\nCHANNELS: [1 2]\nRATE: [16000 96000]\n")
  for part in ["format S16_LE", "rate 48000", "channels 2"] {
    assert part in usual, usual
  }
}

test test_only_programs_that_play_to_the_loopback_card_are_copied [error] {
  let idle = "  inactive\n"
  let playing = "  valid: 1\n  running: 1\n  pause: 0\n  Playback\n    size_bytes:\t30720\n"
  let copied = playing.replace("valid: 1", with: "valid: 3")
  let recorded = playing.replace("valid: 1", with: "valid: 2")
  let blocks = [playing, idle, recorded, copied, idle, idle, idle, copied]
  let text = [f"Cable 0 substream {index}:\n{blocks[index]}" for index in range(blocks.len())].join("")
  assert route.playing_channels(text) == [0, 3, 7]
}

test test_the_service_and_the_shared_mix_use_the_same_channel [fs, error] {
  assert f"hw:Loopback,0,{route.mix_channel}" in p"packages/laputa-audio/asound.conf".read_text()?
}

test test_a_program_is_copied_in_the_format_the_loopback_card_reports [error] {
  let report = "numid=61,iface=PCM,name='PCM Slave Format',device=1\n  ; type=INTEGER,access=r--v----,values=1,min=0,max=52,step=1\n  : values=14\n"
  assert route.control_value(report) == 14
  assert route.control_value("amixer: Cannot find the given element from control hw:0\n") == null
  assert [route.format_name(number) ?? "" for number in [2, 6, 10, 14, 32]] == ["S16_LE", "S24_LE", "S32_LE", "FLOAT_LE", "S24_3LE"]
  assert route.format_name(20) == null
}
