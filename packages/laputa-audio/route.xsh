##! Chooses the sound cards the desktop plays to and records from.
use sound

## One PCM device of one card, as /proc/asound lists it.
export type SoundDevice = {card: Int, device: Int, name: Str, usb: Bool, playback: Bool, capture: Bool}

# The kernel prints how many programs a card plays or records for at once after the direction, as in `playback 4`.
pure offers(fields: List[Str], direction: Str) -> Bool {
  ! [field for field in fields[3..] if field.starts_with(f"{direction} ")].is_empty()
}

## The PCM devices in the text of /proc/asound/pcm. The cards in USB_CARDS are USB devices.
export pure sound_devices(pcm: Str, usb_cards: List[Int]) -> List[SoundDevice] {
  collect {
    for line in pcm.lines() {
      let fields = [field.trim() for field in line.split(":")]
      if fields.len() >= 3 {
        let ids = fields[0].split("-")
        if ids.len() == 2 {
          let card = ids[0].parse_int() ?? -1
          let device = ids[1].parse_int() ?? -1
          yield SoundDevice(
            card:,
            device:,
            name: fields[1],
            usb: card in usb_cards,
            playback: offers(fields, "playback"),
            capture: offers(fields, "capture"),
          ) when card >= 0 and device >= 0
        }
      }
    }
  }
}

pure preferred(devices: List[SoundDevice]) -> SoundDevice? {
  let usb = [device for device in devices if device.usb]
  if ! usb.is_empty() {
    let newest = usb[-1].card
    return [device for device in usb if device.card == newest][0]
  }
  let analog = [device for device in devices if ! ("HDMI" in device.name)]
  return analog[0] when ! analog.is_empty()
  return devices[0] when ! devices.is_empty()
  null
}

## The device to play to: the USB card added last, else the first built-in one, and HDMI only when nothing else plays.
export pure playback_device(devices: List[SoundDevice], loopback: Int) -> SoundDevice? {
  preferred([device for device in devices if device.playback and device.card != loopback])
}

## The device to record from, chosen like the one to play to.
export pure capture_device(devices: List[SoundDevice], loopback: Int) -> SoundDevice? {
  preferred([device for device in devices if device.capture and device.card != loopback])
}

pure nearest(limits: sound.Range, wanted: Int) -> Int {
  if wanted < limits.least { limits.least } else if wanted > limits.most { limits.most } else { wanted }
}

## The configuration without a microphone. ALSA reads it to play too, so it must exist; only recording fails, with `No such device`.
export const no_capture_config = """pcm.laputa_capture {
	type hw
	card "none"
}
"""

## The ALSA configuration that shares DEVICE's input among programs, in a format that its HARDWARE takes.
export pure capture_config(device: SoundDevice, hardware: sound.Hardware) -> Str {
  let usable = [name for name in ["S16_LE", "S32_LE", "S24_LE", "S24_3LE"] if name in hardware.formats]
  let format = if usable.is_empty() { "S16_LE" } else { usable[0] }
  let ipc_key = 1279348992 + device.card * 64 + device.device
  f"""pcm.laputa_capture {{
	type dsnoop
	ipc_key {ipc_key}
	slave {{
		pcm "hw:{device.card},{device.device}"
		format {format}
		rate {nearest(hardware.rate, 48000)}
		channels {nearest(hardware.channels, 2)}
	}}
}}
"""
}
