##! Desktop sound drill: boot the built qemu-tinyland-audio image twice on one disk, press its volume keys, plug and pull a USB
##! sound card while two programs play, and measure both cards' recordings.
##!   xsh tests/integration/audio_guest.xsh
use system.build
use system.build_store
use system.installer_disk
use system.profile
use system.qemu
use system.types
use vmlib.vm

const FAILURES = ["LAPUTA_AUDIO_FAILED", "Kernel panic", "Uncaught panic"]
const TONES = [440, 1000]
const WAV_HEADER = 44
const FRAME_BYTES = 4
const WAV_RATE = 44100
const WINDOW = 8820
const KEPT_PERCENT = 90
# QEMU stops playing while it waits for a write to a busy disk, so its recordings go to memory where there is some to write to.
const SHARED_MEMORY = p"/dev/shm"
# QEMU's only microphone sits on a card that also plays; numbered after the recorded card, it is not the one to play to.
const MICROPHONE_CARD = "snd_hda_intel.index=5"

type Drill = {config: vm.QemuConfig, intent: types.SystemProfile, outputs: build.ProfileOutputs, recordings: Path}

type Boot = {guest: vm.Guest, outputs: build.ProfileOutputs, started: Int, deadline: Int}

type Span = {wav: Path, start: Int, stop: Int}

pure usb_wav(outputs: build.ProfileOutputs) -> Path {
  fp"{outputs.root}/audio-usb.wav"
}

proc boot(drill: Drill, label: Str, words: Str) [fs, process, time, error] -> Result[Boot, Error] {
  let root = fp"{drill.outputs.root}/{label}"
  root.remove()
  root.mkdir()
  let recordings = fp"{drill.recordings}/{label}"
  recordings.mkdir()
  let outputs = {...build.outputs(root), root: recordings, disk: drill.outputs.disk, kernel: drill.outputs.kernel}
  outputs.qmp_socket.remove()
  let argv = qemu.append_kernel_words(
    [
      @qemu.qemu_command_argv(drill.config, drill.intent, outputs, types.Test, storage: qemu.Qcow2Overlay),
      "-audiodev", "none,id=mic0",
      "-device", "intel-hda",
      "-device", "hda-micro,audiodev=mic0",
      "-audiodev", f"wav,id=usb0,timer-period=2000,path={vm.qemu_option_value(usb_wav(outputs).display())}",
      "-device", "qemu-xhci,id=xhci",
    ],
    f"LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1 {MICROPHONE_CARD} {words}",
  )
  let guest = vm.start(drill.config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  let started = time.monotonic()?
  Ok(Boot(guest:, outputs:, started:, deadline: started + 300000000000))
}

proc await_line(running: Boot, line: Str) {
  if let Err(problem) = vm.watch(running.guest, line, FAILURES, running.started, running.deadline) {
    let lines = vm.qemu_log_text(running.outputs.console_log, running.outputs.qemu_log)?.lines()
    let from = if lines.len() > 80 { lines.len() - 80 } else { 0 }
    print (lines[from..].join("\n"))
    fail f"no {line}: {problem.message}; inspect {running.outputs.console_log}"
  }
}

proc await_step(running: Boot, name: Str) {
  await_line(running, f"LAPUTA_AUDIO_STEP {name}\r\n")
}

proc press(running: Boot, key: Str, times: Int) {
  let steps: List[vm.QmpStep] = collect {
    for _ in range(times) {
      yield @[vm.key_step([key], true)?, .QmpDelay(50), vm.key_step([key], false)?, .QmpDelay(150)]
    }
  }
  vm.qmp_run(running.outputs.qmp_socket, steps, 20000)
}

proc usb_card(running: Boot, command: Str, arguments: Record) {
  vm.qmp_run(running.outputs.qmp_socket, [.QmpExecute(command, json.encode(arguments)?, vm.QmpMutation)], 20000)
}

proc recorded_frames(wav: Path) -> Result[Int, Error] {
  return Ok(0) unless wav.exists()?
  let size = wav.metadata()?.size
  Ok(if size > WAV_HEADER { (size - WAV_HEADER) / FRAME_BYTES } else { 0 })
}

# The amplitude of a HZ tone in the left channel of WINDOW frames from FRAME, by the Goertzel algorithm.
pure tone_level(data: Bytes, frame: Int, hz: Int) -> Float {
  let turn = 2.0 * 3.141592653589793 * hz.float() / WAV_RATE.float()
  let factor = 2.0 * turn.cos()
  var older = 0.0
  var old = 0.0
  for index in range(WINDOW) {
    let at = WAV_HEADER + (frame + index) * FRAME_BYTES
    let raw = (data.byte_at(at) ?? 0) + (data.byte_at(at + 1) ?? 0) * 256
    let sample = if raw >= 32768 { raw - 65536 } else { raw }
    let now = sample.float() + factor * old - older
    older = old
    old = now
  }
  2.0 * (old * old + older * older - factor * old * older).sqrt() / WINDOW.float()
}

# The lowest level of each tone in SPAN, over windows of a fifth of a second.
proc lowest_levels(span: Span, floor: Float) -> Result[List[Float], Error] {
  let data = span.wav.read_bytes()?
  guard span.stop - span.start >= WINDOW * 3 else { fail f"{span.wav} holds {span.stop - span.start} frames of a step" }
  fail f"short recording in {span.wav}" if data.len() < WAV_HEADER + span.stop * FRAME_BYTES
  let count = (span.stop - span.start) / WINDOW
  Ok(collect {
    for hz in TONES {
      var lowest = tone_level(data, span.start, hz)
      var worst = span.start
      for index in range(1, count) {
        let frame = span.start + index * WINDOW
        let level = tone_level(data, frame, hz)
        if level < lowest {
          lowest = level
          worst = frame
        }
      }
      if lowest < floor {
        var quiet = 0
        var longest = 0
        for i in range(WINDOW) {
          let at = WAV_HEADER + (worst + i) * FRAME_BYTES
          quiet = if data.byte_at(at) == 0 and data.byte_at(at + 1) == 0 { quiet + 1 } else { 0 }
          if quiet > longest { longest = quiet }
        }
        print f"audio {span.wav.name}: {hz}Hz minimum at frames [{worst}, {worst + WINDOW}), longest left-channel zero run {longest} frames"
      }
      yield lowest
    }
  })
}

proc peak(span: Span) -> Result[Int, Error] {
  let data = span.wav.read_bytes()?
  var highest = 0
  for frame in range(span.stop - span.start) {
    let at = WAV_HEADER + (span.start + frame) * FRAME_BYTES
    let raw = (data.byte_at(at) ?? 0) + (data.byte_at(at + 1) ?? 0) * 256
    let sample = if raw >= 32768 { 65536 - raw } else { raw }
    if sample > highest { highest = sample }
  }
  Ok(highest)
}

pure shown(levels: List[Float]) -> Str {
  [f"{TONES[index]}Hz={levels[index].round() ?? -1}" for index in range(TONES.len())].join(" ")
}

proc require_mixed(name: Str, span: Span, floor: Float) -> Result[List[Float], Error] {
  let levels = lowest_levels(span, floor)?
  print f"audio {name}: lowest {shown(levels)} over {(span.stop - span.start) * 1000 / WAV_RATE} ms of {span.wav.name}"
  for level in levels {
    guard level >= floor else { fail f"{name}: a program is missing from the mix ({shown(levels)})" }
  }
  Ok(levels)
}

proc desktop_boot(drill: Drill) {
  let running = boot(drill, "desktop", "")?
  defer vm.stop(running.guest)
  let speaker = qemu.audio_wav_path(running.outputs)
  let usb = usb_wav(running.outputs)

  await_step(running, "mixed")
  let mixed_from = recorded_frames(speaker)?
  await_step(running, "load-start")
  let load_from = recorded_frames(speaker)?
  await_step(running, "load-end")
  let loaded = Span(wav: speaker, start: load_from, stop: recorded_frames(speaker)?)
  await_step(running, "volume-down")
  let mixed = Span(wav: speaker, start: mixed_from, stop: recorded_frames(speaker)?)
  press(running, "volumedown", 4)
  await_step(running, "quieter")
  time.sleep(1s)
  let quiet_from = recorded_frames(speaker)?
  await_step(running, "volume-up")
  let quiet = Span(wav: speaker, start: quiet_from, stop: recorded_frames(speaker)?)
  press(running, "volumeup", 2)
  await_step(running, "mute")
  press(running, "audiomute", 1)
  await_step(running, "muted")
  time.sleep(1s)
  let muted_from = recorded_frames(speaker)?
  await_step(running, "unmute")
  let muted = Span(wav: speaker, start: muted_from, stop: recorded_frames(speaker)?)
  press(running, "audiomute", 1)

  await_step(running, "usb-add")
  usb_card(running, "device_add", {driver: "usb-audio", id: "headset", bus: "xhci.0", audiodev: "usb0"})
  await_step(running, "usb-playing")
  time.sleep(1s)
  let usb_from = recorded_frames(usb)?
  await_step(running, "usb-remove")
  let headset = Span(wav: usb, start: usb_from, stop: recorded_frames(usb)?)
  usb_card(running, "device_del", {id: "headset"})
  await_step(running, "usb-removed")
  time.sleep(1s)
  let back_from = recorded_frames(speaker)?
  await_step(running, "stop")
  let back = Span(wav: speaker, start: back_from, stop: recorded_frames(speaker)?)
  await_step(running, "stopped")
  let idle_from = recorded_frames(speaker)?
  await_step(running, "done")
  guard recorded_frames(speaker)? == idle_from else { fail "the sound card kept running with nothing to play" }
  await_line(running, "LAPUTA_AUDIO_OK")
  let _ = vm.wait_exit(running.guest, running.deadline)?

  let console = vm.qemu_log_text(running.outputs.console_log, running.outputs.qemu_log)?
  for line in console.lines() {
    print line.trim() when "underrun!!!" in line or (line.starts_with("LAPUTA_AUDIO_") and ! line.starts_with("LAPUTA_AUDIO_STEP"))
  }
  guard "underrun!!!" not in console else { fail "an audio player reported an underrun" }
  let full = require_mixed("two programs", mixed, 1000.0)?
  let _ = require_mixed("during video playback", loaded, 1000.0)?
  let lower = require_mixed("after volume down", quiet, 50.0)?
  for index in range(TONES.len()) {
    guard lower[index] < full[index] * 0.5 else { fail f"the volume keys left {shown(lower)} of {shown(full)}" }
  }
  let silence = peak(muted)?
  print f"audio muted: peak {silence}"
  guard silence <= 1 else { fail "the mute key left sound" }
  let _ = require_mixed("on the USB card", headset, 500.0)?
  let _ = require_mixed("after the USB card was pulled", back, 500.0)?
}

proc rebooted(drill: Drill) {
  let running = boot(drill, "reboot", f"LAPUTA_AUDIO_KEPT={KEPT_PERCENT}")?
  defer vm.stop(running.guest)
  await_line(running, f"LAPUTA_AUDIO_KEPT percent={KEPT_PERCENT} on=true")
  await_line(running, "LAPUTA_AUDIO_OK")
  let _ = vm.wait_exit(running.guest, running.deadline)?
  print f"audio reboot: the level is still {KEPT_PERCENT}%"
}

cli main() [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  # The desktop is drawn in software, and QEMU on macOS has no GL display.
  let intent = {...profile.load_system_profile("qemu-tinyland-audio", fp"{root}/profiles")?, qemu_gpu: types.Virtio2d}
  let config = vm.qemu_config(vm.host_target()?)?
  let built = build.outputs(fp"{root}/target/laputa/qemu-tinyland-audio")
  guard built.kernel.exists()? and built.disk.exists()? else {
    fail "qemu-tinyland-audio image is missing; run laputa build qemu-tinyland-audio first"
  }
  let lease = build_store.lease_path(built.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }

  let work = fp"{built.root}/audio-guest"
  work.remove()
  work.mkdir()
  let disk = work / "disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(built.disk.resolve()?, disk)
  let recordings = if SHARED_MEMORY.is_dir() { fp"{SHARED_MEMORY}/laputa-audio-{random.bytes(8)?.hex()}" } else { work / "recordings" }
  recordings.mkdir()
  defer {
    if recordings.parent() == SHARED_MEMORY {
      for wav in fs.walk(recordings, gitignore: false) {
        wav.path.copy(to: work / wav.path.strip_prefix(recordings)?) when wav.kind == "file"
      }
      recordings.remove()
    }
  }
  let drill = Drill(config:, intent:, outputs: {...build.outputs(work), disk: disk, kernel: built.kernel}, recordings:)
  desktop_boot(drill)
  rebooted(drill)
  print "audio guest: ok"
}
