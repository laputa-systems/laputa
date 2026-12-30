#!/bin/xsh
##! Connects the desktop's shared mix to the sound card in use, and follows cards as they come and go.
use route

const loopback_id = "Loopback"
const run_dir = p"/run/laputa-audio"
# How much each alsaloop holds (docs/AUDIO.md, "Cost").
const latency_us = 60000
const pump_period_frames = 480
const pump_priority = 20
const card_check = 200ms
const pump_restart_delay = 100ms

type Pump = {process: ProcessHandle, device: route.SoundDevice}

proc card_number(id: Str) -> Result[Int, Error] {
  for card in g"/proc/asound/card[0-9]*" {
    return card.name.replace("card", with: "").parse_int() when fp"{card}/id".read_text()?.trim() == id
  }
  fail f"the kernel has no {id} sound card"
}

proc devices() -> Result[List[route.SoundDevice], Error] {
  let usb = collect {
    for card in g"/proc/asound/card[0-9]*" {
      yield card.name.replace("card", with: "").parse_int()? when fp"{card}/usbid".exists()
    }
  }
  Ok(route.sound_devices(p"/proc/asound/pcm".read_text()?, usb))
}

# A card seen for the first time has no saved levels; alsactl then sets its defaults and exits with a status that says so.
proc restore_levels(card: Int) {
  let _ = run.status alsactl "restore" $card
  let _ = run.status alsactl "--pid-file=/run/laputa-audio/levels.pid" "kill" "rescan"
}

proc write_capture(device: route.SoundDevice?) {
  let config = run_dir / "capture.conf"
  if device == null {
    config.write_atomic(route.no_capture_config)
    return
  }
  let dump = run.capture --text --timeout=5s arecord "-q" "-D" f"hw:{device.card},{device.device}" "-d" "1" "--dump-hw-params" /dev/null
  config.write_atomic(route.capture_config(device, f"{dump.stdout}{dump.stderr}"))
}

# The kernel lets only the process that added a control write it, until that process closes the card. A short-lived one adds
# Master here, so that alsaloop does not keep the volume keys from it.
proc add_volume(device: route.SoundDevice) {
  let _ = run.capture --text --timeout=5s aplay "-q" "-D" f"laputa_speaker:{device.card},{device.device}" "--dump-hw-params" /dev/null
}

proc raise_priority(alsaloop: ProcessHandle) {
  if let Err(problem) = process.set_scheduler(alsaloop.pid, "rr", pump_priority) {
    eprint f"alsaloop runs without real-time priority: {problem.message}"
  }
}

proc start_pump(device: route.SoundDevice) -> Result[Pump, Error] {
  add_volume(device)
  let process_handle = spawn process.command_argv(
    p"/usr/bin/alsaloop",
    [
      "alsaloop",
      "-C", f"hw:{loopback_id},1,{route.mix_channel}",
      "-P", f"laputa_speaker:{device.card},{device.device}",
      "-f", "S32_LE",
      "-r", "48000",
      "-c", "2",
      "-t", f"{latency_us}",
      "-E", f"{pump_period_frames}",
      "-B", f"{pump_period_frames * 16}",
    ],
    same_group: true,
  )?
  raise_priority(process_handle)
  (run_dir / "playing").write_atomic(f"hw:{device.card},{device.device} {device.name}\n")
  Ok(Pump(process: process_handle, device:))
}

proc pump_exited(pump: Pump, timeout: Duration) -> Result[Bool, Error] {
  Ok(process.wait_timeout([pump.process], timeout)? != null)
}

proc stop_pump(pump: Pump) {
  pump.process.cancel(signal: "KILL")
}

# A program that cannot be copied has no process.
type Direct = {channel: Int, process: ProcessHandle?}

# What the program on the other end of CHANNEL chose, as the loopback card reports it.
proc chosen(channel: Int, setting: Str) -> Result[Int, Error] {
  let control = f"iface=PCM,device=1,subdevice={channel},name=PCM Slave {setting}"
  let reply = run.capture --text --timeout=5s amixer "-c" $loopback_id "cget" $control
  guard let value = route.control_value(reply.stdout) else { fail f"amixer did not report {control}: {reply.stderr.trim()}" }
  Ok(value)
}

proc start_direct(channel: Int) -> Result[ProcessHandle?, Error] {
  let number = chosen(channel, "Format")?
  guard let format = route.format_name(number) else {
    eprint f"a program on channel {channel} plays sample format {number}, which is not copied into the mix"
    return Ok(null)
  }
  let process_handle = spawn process.command_argv(
    p"/usr/bin/alsaloop",
    [
      "alsaloop",
      "-C", f"hw:{loopback_id},1,{channel}",
      "-P", "default",
      "-f", format,
      "-r", f"{chosen(channel, "Rate")?}",
      "-c", f"{chosen(channel, "Channels")?}",
      "-t", f"{latency_us}",
    ],
    same_group: true,
  )?
  raise_priority(process_handle)
  Ok(process_handle)
}

# One program that cannot be copied must not end the sound of the others.
proc copier(channel: Int) -> ProcessHandle? {
  let started = start_direct(channel)
  if let Err(problem) = started {
    eprint f"a program on channel {channel} is not copied into the mix: {problem.message}"
  }
  started ?? null
}

# Programs such as Play open the first playback device without alsa-lib, so their sound is copied into the mix here. This
# runs only while they play, because an open mix keeps the real card running.
proc follow_direct(now: List[Direct]) -> Result[List[Direct], Error] {
  let playing = [channel for channel in route.playing_channels(fp"/proc/asound/{loopback_id}/cable#0".read_text()?) if channel < route.mix_channel]
  var kept: List[Direct] = []
  for direct in now {
    let wanted = direct.channel in playing
    if let copier = direct.process {
      continue when process.wait_timeout([copier], 0ms)? != null
      copier.cancel(signal: "KILL") when ! wanted
    }
    kept += [direct] when wanted
  }
  let known = [direct.channel for direct in kept]
  Ok([@kept, @[Direct(channel:, process: copier(channel)) for channel in playing if channel not in known]])
}

type Routing = {cards: List[Int], recording: route.SoundDevice?, pump: Pump?}

proc settle(now: Routing, loopback: Int) -> Result[Routing, Error] {
  let present = devices()?
  var cards: List[Int] = []
  for device in present {
    if device.card not in cards {
      restore_levels(device.card) when device.card not in now.cards
      cards += [device.card]
    }
  }

  let recording = route.capture_device(present, loopback)
  write_capture(recording) when recording != now.recording

  let speaker = route.playback_device(present, loopback)
  if let running = now.pump {
    return Ok(Routing(cards:, recording:, pump: running)) when speaker == running.device
    stop_pump(running)
  }
  if speaker == null {
    (run_dir / "playing").remove()
    return Ok(Routing(cards:, recording:, pump: null))
  }
  let pump = start_pump(speaker)?
  Ok(Routing(cards:, recording:, pump:))
}

proc main() [fs, process, env, time, error] {
  run_dir.mkdir()
  let restarted = (run_dir / "ready").exists()?
  (run_dir / "ready").remove()
  p"/run/lock".mkdir()
  write_capture(null)
  let loopback = card_number(loopback_id)?
  # The volume in the kernel outlives this service, and is newer than the saved one.
  let settled = if restarted { [loopback] } else { [] }
  var listing = p"/proc/asound/pcm".read_text()?
  var routing = settle(Routing(cards: settled, recording: null, pump: null), loopback)?
  (run_dir / "ready").write("")
  var direct: List[Direct] = []
  while true {
    var exited = false
    if let running = routing.pump {
      exited = pump_exited(running, card_check)?
    } else {
      time.sleep(card_check)
    }
    direct = follow_direct(direct)?
    let current = p"/proc/asound/pcm".read_text()?
    if exited or current != listing {
      if exited {
        time.sleep(pump_restart_delay)
        routing = Routing(cards: routing.cards, recording: routing.recording, pump: null)
      }
      listing = current
      routing = settle(routing, loopback)?
    }
  }
}

main()
