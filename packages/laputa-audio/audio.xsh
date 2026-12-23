#!/bin/xsh
##! Connects the desktop's shared mix to the sound card in use, and follows cards as they come and go.
use route

const loopback_id = "Loopback"
const run_dir = p"/run/laputa-audio"
const pump_latency_us = 60000
const pump_period_frames = 480
const pump_priority = 20
const card_check = 500ms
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

proc start_pump(device: route.SoundDevice) -> Result[Pump, Error] {
  add_volume(device)
  let process_handle = spawn process.command_argv(
    p"/usr/bin/alsaloop",
    [
      "alsaloop",
      "-C", f"hw:{loopback_id},1,0",
      "-P", f"laputa_speaker:{device.card},{device.device}",
      "-f", "S32_LE",
      "-r", "48000",
      "-c", "2",
      "-t", f"{pump_latency_us}",
      "-E", f"{pump_period_frames}",
      "-B", f"{pump_period_frames * 16}",
    ],
    same_group: true,
  )?
  if let Err(problem) = process.set_scheduler(process_handle.pid, "rr", pump_priority) {
    eprint f"alsaloop runs without real-time priority: {problem.message}"
  }
  (run_dir / "playing").write_atomic(f"hw:{device.card},{device.device} {device.name}\n")
  Ok(Pump(process: process_handle, device:))
}

proc pump_exited(pump: Pump, timeout: Duration) -> Result[Bool, Error] {
  Ok(process.wait_timeout([pump.process], timeout)? != null)
}

proc stop_pump(pump: Pump) {
  pump.process.cancel(signal: "KILL")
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
  while true {
    var exited = false
    if let running = routing.pump {
      exited = pump_exited(running, card_check)?
    } else {
      time.sleep(card_check)
    }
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
