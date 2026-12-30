#!/bin/xsh
##! In-guest proof of the desktop's sound, driven together with tests/integration/audio_guest.xsh: the guest announces each step
##! on the console, and the host presses the volume keys, plugs the USB sound card and measures what QEMU recorded.
##! With LAPUTA_AUDIO_KEPT=PERCENT on the kernel command line it proves that a reboot kept the level instead.
const PLAYING = p"/run/laputa-audio/playing"
const CAPTURE = p"/run/laputa-audio/capture.conf"
const TONES = p"/var/tmp/laputa-audio"
const MICROPHONE_BYTES = 192000

type Master = {percent: Int, on: Bool}

type Players = {handles: List[ProcessHandle], pids: List[Int]}

proc say(text: Str) {
  p"/dev/console".write(f"{text}\n")
}

proc step(name: Str) {
  say(f"LAPUTA_AUDIO_STEP {name}")
}

proc wait_unit(name: Str) {
  let status = fp"/run/xinit/{name}.json"
  for _ in range(600) {
    if let Ok(value) = json.read(status) {
      return when json.get(value, ["ready"], false).require(Bool) ?? false
    }
    time.sleep(100ms)
  }
  fail f"service {name} is not ready"
}

proc master() -> Result[Master, Error] {
  let text = run.text /usr/bin/amixer "sget" "Master"
  for line in text.lines() {
    if line.trim().starts_with("Front Left:") {
      let words = line.replace("[", with: " ").replace("]", with: " ").replace("%", with: " ").words()
      return Ok(Master(percent: words[4].parse_int()?, on: "on" in words))
    }
  }
  fail f"no Master level: {text}"
}

proc wait_master(low: Int, high: Int, on: Bool) {
  var seen: Master? = null
  for _ in range(200) {
    let now = master()?
    if now != seen {
      say(f"LAPUTA_AUDIO_LEVEL percent={now.percent} on={now.on} at_ms={time.monotonic()? / 1000000}")
      seen = now
    }
    if now.percent >= low and now.percent <= high and now.on == on {
      return
    }
    time.sleep(100ms)
  }
  let last = master()?
  fail f"the volume keys left Master at {last.percent}% on={last.on}, expected {low} to {high}% on={on}"
}

# su takes no arguments that start with a dash, so the program and its arguments travel in a script.
proc as_user(program: Str, arguments: List[Str]) -> Result[ProcessHandle, Error] {
  let account = user.lookup("laputa")?
  let script = TONES / f"{time.monotonic()?}.xsh"
  script.write(f"#!/bin/xsh\nunix.exec(process.command_argv(p\"/usr/bin/{program}\", {json.encode([program, @arguments])?}))\n")
  script.chmod(0o755)
  spawn process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "-s", "/usr/bin/xsh", script],
    env: {PATH: "/usr/bin:/bin", HOME: "/tmp", XDG_RUNTIME_DIR: f"/run/user/{account.uid}", WAYLAND_DISPLAY: "wayland-0"},
    stdout: p"/dev/console",
    stderr: p"/dev/console",
  )
}

proc processes(name: Str) -> Result[List[Int], Error] {
  Ok([entry.pid for entry in process.list()? if entry.status != "Z" and entry.command == name])
}

proc player_pids() -> Result[List[Int], Error] {
  Ok([@processes("aplay")?, @processes("player")?])
}

proc start_players() -> Result[Players, Error] {
  # Play opens the sound card itself, so the audio service is the first to open the mix, which aplay must still join.
  let player = as_user("player", ["--no-config", "--no-video", "--really-quiet", f"{TONES}/high.wav"])?
  time.sleep(2s)
  let handles = [player, as_user("aplay", ["-q", f"{TONES}/low.wav"])?]
  time.sleep(2s)
  let pids = player_pids()?
  guard pids.len() == 2 else { fail f"{pids.len()} of 2 players run" }
  Ok(Players(handles:, pids:))
}

proc require_players(players: Players, phase: Str) {
  guard player_pids()? == players.pids else { fail f"a player stopped: {phase}" }
  say(f"LAPUTA_AUDIO_PLAYERS_ALIVE {phase}")
}

proc wait_route(part: Str) -> Result[Str, Error] {
  for _ in range(200) {
    let device = (PLAYING.read_text() ?? "").trim()
    if device != "" and part in device {
      say(f"LAPUTA_AUDIO_ROUTE {device}")
      return Ok(device)
    }
    time.sleep(100ms)
  }
  fail f"no route to {part}: {PLAYING.read_text() ?? "none"}"
}

# The alsaloop that plays the mix to a card, without those that add programs to the mix.
proc pumps() -> Result[List[Int], Error] {
  Ok([pid for pid in processes("alsaloop")? if "laputa_speaker" in (fp"/proc/{pid}/cmdline".read_text() ?? "")])
}

proc cpu_ticks() -> Result[Int, Error] {
  let pids = pumps()?
  guard pids.len() == 1 else { fail f"{pids.len()} alsaloop processes play the mix" }
  let stat = fp"/proc/{pids[0]}/stat".read_text()?.split(") ")
  let fields = stat[-1].words()
  Ok(fields[11].parse_int()? + fields[12].parse_int()?)
}

proc report_cpu(state: Str) {
  let before = cpu_ticks()?
  time.sleep(5s)
  say(f"LAPUTA_AUDIO_CPU {state} alsaloop_ticks={cpu_ticks()? - before} seconds=5")
}

proc record(target: Path) -> Result[ProcessHandle, Error] {
  as_user("arecord", ["-q", "-f", "S16_LE", "-r", "48000", "-c", "1", "-d", "2", "-t", "raw", target.display()])
}

proc finish_recording(handle: ProcessHandle, file: Path) -> Result[Bytes, Error] {
  let done = process.wait_timeout([handle], 10s)?
  guard done != null else {
    handle.cancel(signal: "KILL")
    fail f"arecord did not finish {file}"
  }
  guard done.status.ok else { fail f"arecord failed for {file}" }
  let data = file.read_bytes()?
  guard data.len() == MICROPHONE_BYTES else { fail f"two seconds of sound are {data.len()} bytes in {file}" }
  Ok(data)
}

# How often the 16-bit samples in DATA rise through zero: the frequency of a tone, for one second of 48 kHz mono.
pure rising_edges(data: Bytes) -> Int {
  var count = 0
  var below = false
  for index in range(data.len() / 2) {
    let high = data.byte_at(index * 2 + 1) ?? 0
    if high >= 128 and high < 252 {
      below = true
    } else if high >= 4 and high < 128 and below {
      below = false
      count += 1
    }
  }
  count
}

proc prove_capture() {
  let first = TONES / "first.raw"
  let second = TONES / "second.raw"
  let recorders = [record(first)?, record(second)?]
  let _ = finish_recording(recorders[0], first)?
  let _ = finish_recording(recorders[1], second)?
  say("LAPUTA_AUDIO_CAPTURE microphone recorders=2 seconds=2")

  # QEMU's microphone is silent, so a cable of the loopback card, used backwards, stands in for one that hears a tone.
  let kept = CAPTURE.read_text()?
  let cable = spawn process.command_argv(p"/usr/bin/aplay", ["aplay", "-q", "-D", "plughw:Loopback,1,1", f"{TONES}/low.wav"], stdout: p"/dev/console", stderr: p"/dev/console")?
  CAPTURE.write("""pcm.laputa_capture {
	type dsnoop
	ipc_key 1279348735
	slave { pcm "hw:Loopback,0,1" format S16_LE rate 48000 channels 2 }
}
""")
  time.sleep(1s)
  let heard = TONES / "heard.raw"
  let edges = rising_edges(finish_recording(record(heard)?, heard)?[96000..192000])
  cable.cancel(signal: "KILL")
  CAPTURE.write(kept)
  guard edges > 430 and edges < 450 else { fail f"a recorded 440 Hz tone has {edges} rising edges in a second" }
  say(f"LAPUTA_AUDIO_CAPTURE tone_hz={edges}")
}

proc prove_restart() {
  let service = json.get(json.read(p"/run/xinit/audio.json")?, ["pid"])?.require(Int)?
  let expected = master()?
  let before = pumps()?
  process.kill(service, signal: "KILL")
  for _ in range(100) {
    let now = pumps()?
    if now.len() == 1 and now != before {
      time.sleep(1s)
      guard pumps()? == now else { fail "alsaloop did not keep running after the restart" }
      let level = master()?
      guard level == expected else { fail f"restarting the audio service left Master at {level.percent}% on={level.on}" }
      say("LAPUTA_AUDIO_RESTARTED alsaloop=1")
      return
    }
    time.sleep(100ms)
  }
  fail f"killing the audio service left {pumps()?.len()} alsaloop processes instead of one new process"
}

proc write_tones() {
  let account = user.lookup("laputa")?
  TONES.mkdir()
  for tone in [{name: "low", hz: 440}, {name: "high", hz: 1000}] {
    run /usr/bin/ffmpeg "-hide_banner" "-loglevel" "error" "-filter_complex" f"sine=frequency={tone.hz}:sample_rate=48000:duration=240" "-ac" "2" "-c:a" "pcm_s16le" fp"{TONES}/{tone.name}.wav"
  }
  fs.set_owner(TONES, uid: account.uid, gid: account.gid, follow_symlinks: false)
}

proc power_off() {
  say("LAPUTA_AUDIO_OK")
  process.kill(1, signal: "USR2")
}

proc prove_kept(expected: Int) {
  let now = master()?
  say(f"LAPUTA_AUDIO_KEPT percent={now.percent} on={now.on}")
  guard now == Master(percent: expected, on: true) else { fail f"the reboot lost the level {expected}%" }
}

proc prove_desktop() {
  write_tones()
  let speaker = wait_route(" ")?
  say(f"LAPUTA_AUDIO_CARDS {p"/proc/asound/pcm".read_text()?.trim().replace("\n", with: " | ")}")
  wait_master(100, 100, true)
  report_cpu("idle")

  let players = start_players()?
  step("mixed")
  report_cpu("playing")
  prove_capture()
  require_players(players, "after recording")

  step("volume-down")
  wait_master(78, 82, true)
  step("quieter")
  time.sleep(3s)
  step("volume-up")
  wait_master(88, 92, true)
  step("mute")
  wait_master(88, 92, false)
  step("muted")
  time.sleep(3s)
  step("unmute")
  wait_master(88, 92, true)
  require_players(players, "after the volume keys")

  prove_restart()
  require_players(players, "after the audio service was killed")

  step("usb-add")
  let _ = wait_route("USB")?
  step("usb-playing")
  # QEMU on macOS delivers USB sound several times slower than it plays.
  time.sleep(7s)
  require_players(players, "on the USB card")
  step("usb-remove")
  let _ = wait_route(speaker)?
  step("usb-removed")
  time.sleep(4s)
  require_players(players, "after the USB card was pulled")
  step("stop")
  for pid in players.pids { process.kill(pid, signal: "TERM") }
  for handle in players.handles { let _ = process.wait_timeout([handle], 5s) }
  time.sleep(1s)
  step("stopped")
  time.sleep(3s)
  step("done")
}

proc prove() {
  for unit in ["audio", "audio-levels", "tinyland"] { wait_unit(unit) }
  say("LAPUTA_AUDIO_READY")
  let kept = [word.split("=")[1] for word in p"/proc/cmdline".read_text()?.words() if word.starts_with("LAPUTA_AUDIO_KEPT=")]
  if kept.is_empty() { prove_desktop() } else { prove_kept(kept[0].parse_int()?) }
}

proc main() [fs, process, env, time, error] {
  if let Err(problem) = prove() {
    for file in [@g"/run/xinit/*.json", p"/var/log/audio/current", p"/var/log/audio-levels/current", p"/var/log/tinyland/current"] {
      say(f"{file}: {file.read_text() ?? ""}")
    }
    say(f"LAPUTA_AUDIO_FAILED {problem.message}")
    fail problem.message
  }
  power_off()
}

main()
