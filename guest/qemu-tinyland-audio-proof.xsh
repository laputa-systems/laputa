#!/bin/xsh
##! In-guest proof of the desktop's sound, driven together with tests/integration/audio_guest.xsh: the guest announces each step
##! on the console, and the host presses the volume keys, plugs the USB sound card and measures what QEMU recorded.
##! With LAPUTA_AUDIO_KEPT=PERCENT on the kernel command line it proves that a reboot kept the level instead.
const PLAYING = p"/run/laputa-audio/playing"
const CAPTURE = p"/run/laputa-audio/capture.conf"
const SAVED = p"/var/lib/laputa-audio/levels.json"
const TONES = p"/var/tmp/laputa-audio"
const MICROPHONE_BYTES = 192000

type Master = {percent: Int, on: Bool}

type Players = {handles: List[ProcessHandle], pids: List[Int]}

proc say(text: Str) {
  p"/dev/console".write(f"{text}\n")
}

proc step(name: Str) {
  p"/dev/kmsg".write(f"LAPUTA_AUDIO_STEP {name}\n")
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
  let words = (run.text /usr/bin/volume).words()
  Ok(Master(percent: words[0].replace("%", with: "").parse_int()?, on: words[1] == "on"))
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
proc as_user(program: Str, arguments: List[Str], output: Path = p"/dev/console") -> Result[ProcessHandle, Error] {
  let account = user.lookup("laputa")?
  let script = TONES / f"{time.monotonic()?}.xsh"
  script.write(f"#!/bin/xsh\nunix.exec(process.command_argv(p\"/usr/bin/{program}\", {json.encode([program, @arguments])?}))\n")
  script.chmod(0o755)
  spawn process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "-s", "/usr/bin/xsh", script],
    env: {PATH: "/usr/bin:/bin", HOME: "/tmp", XDG_RUNTIME_DIR: f"/run/user/{account.uid}", WAYLAND_DISPLAY: "wayland-0"},
    stdout: output,
    stderr: output,
  )
}

proc processes(name: Str) -> Result[List[Int], Error] {
  Ok([entry.pid for entry in process.list()? if entry.status != "Z" and entry.command == name])
}

proc player_pids() -> Result[List[Int], Error] {
  Ok([@processes("aplay")?, @processes("player")?])
}

proc start_players() -> Result[Players, Error] {
  # Play opens the sound card itself, and aplay joins the mix that programs share.
  let player = as_user("player", ["--no-config", "--no-video", "--really-quiet", f"{TONES}/high.wav"], output: TONES / "player.log")?
  time.sleep(2s)
  let handles = [player, as_user("aplay", ["-q", f"{TONES}/low.wav"], output: TONES / "aplay.log")?]
  time.sleep(2s)
  let pids = player_pids()?
  guard pids.len() == 2 else { fail f"{pids.len()} of 2 players run" }
  Ok(Players(handles:, pids:))
}

proc stolen_ticks() -> Result[Int, Error] {
  Ok(p"/proc/stat".read_text()?.lines()[0].words()[8] as Int)
}

proc require_no_gap(phase: Str) {
  let dry = dry_runs()?
  guard dry == 0 else { fail f"a card ran out of sound {dry} times: {phase}, stolen_ticks={stolen_ticks()?}" }
  guard "underrun!!!" not in (TONES / "aplay.log").read_text()? else { fail f"aplay reported an underrun: {phase}, stolen_ticks={stolen_ticks()?}" }
}

proc require_players(players: Players, phase: Str) {
  guard player_pids()? == players.pids else { fail f"a player stopped: {phase}" }
  require_no_gap(phase)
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

proc service_pid() -> Result[Int, Error] {
  json.get(json.read(p"/run/xinit/audio.json")?, ["pid"])?.require(Int)
}

proc cpu_ticks() -> Result[Int, Error] {
  let stat = fp"/proc/{service_pid()?}/stat".read_text()?.split(") ")
  let fields = stat[-1].words()
  Ok(fields[11].parse_int()? + fields[12].parse_int()?)
}

proc report_cost(state: Str) {
  let before = cpu_ticks()?
  time.sleep(5s)
  let memory = [line.words()[1] for line in fp"/proc/{service_pid()?}/smaps_rollup".read_text()?.lines() if line.starts_with("Pss:")]
  say(f"LAPUTA_AUDIO_COST {state} ticks={cpu_ticks()? - before} seconds=5 pss_kib={memory[0]}")
}

proc dry_runs() -> Result[Int, Error] {
  Ok([line for line in p"/var/log/audio/current".read_text()?.lines() if "ran out of sound" in line].len())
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

proc check_filters(pid: Int) {
  let flags = [line.words() for line in fp"/proc/{pid}/status".read_text()?.lines()]
  guard ["NoNewPrivs:", "1"] in flags and ["Seccomp:", "2"] in flags else { fail "audio lacks the privilege or socket filter" }
}

proc prove_restart() {
  let service = service_pid()?
  let expected = master()?
  process.kill(service, signal: "KILL")
  for _ in range(100) {
    time.sleep(100ms)
    let now = service_pid() ?? 0
    continue when now == 0 or now == service or !p"/run/laputa-audio/ready".exists()?
    time.sleep(1s)
    guard service_pid()? == now else { fail "the audio service did not keep running after the restart" }
    check_filters(now)
    let level = master()?
    guard level == expected else { fail f"restarting the audio service left the volume at {level.percent}% on={level.on}" }
    say("LAPUTA_AUDIO_RESTARTED")
    return
  }
  fail "the audio service was not started again"
}

# The service saves by itself some seconds after a change, while it plays.
proc require_saved() {
  for _ in range(150) {
    return when SAVED.exists()?
    time.sleep(100ms)
  }
  fail f"the audio service did not save the levels: {p"/var/log/audio/current".read_text()?.trim()}"
}

proc prove_video_load() {
  step("load-start")
  let fixture = TONES / "video.mkv"
  run /usr/bin/ffmpeg "-hide_banner" "-loglevel" "error" "-filter_complex" "testsrc2=size=320x240:rate=10,format=rgb24" "-frames:v" "100" "-c:v" "png" $fixture
  step("video-generated")
  let output = TONES / "video.log"
  let video = as_user("player", ["--no-config", "--vo=gpu-next", "--gpu-context=waylandvk", "--gpu-sw=yes", "--ao=null", "--hwdec=no", "--keep-open=no", fixture.display()], output: output)?
  let done = process.wait_timeout([video], 90s)?
  if done == null {
    video.cancel(signal: "KILL")
    fail "the video workload did not finish"
  }
  guard done.status.ok else { fail "the video workload failed" }
  let log = output.read_text()?
  for marker in ["libplacebo: GPU 0: Vulkan device", "vo/gpu-next/wayland: Registered output", "VO: [gpu-next]"] {
    guard marker in log else { fail f"video workload did not report {marker}" }
  }
  step("load-end")
  say("LAPUTA_AUDIO_VIDEO_LOAD ok")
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
  run /usr/bin/volume "100%"
  wait_master(100, 100, true)
  report_cost("idle")

  let players = start_players()?
  step("mixed")
  report_cost("playing")
  prove_capture()
  require_saved()
  require_players(players, "after recording")
  prove_video_load()
  require_players(players, "after video playback")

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
  require_no_gap("after the players were stopped")
  step("done")
}

proc prove() {
  for unit in ["audio", "tinyland"] { wait_unit(unit) }
  check_filters(service_pid()?)
  say("LAPUTA_AUDIO_READY")
  let kept = [word.split("=")[1] for word in p"/proc/cmdline".read_text()?.words() if word.starts_with("LAPUTA_AUDIO_KEPT=")]
  if kept.is_empty() { prove_desktop() } else { prove_kept(kept[0].parse_int()?) }
}

proc main() [fs, process, env, time, error] {
  if let Err(problem) = prove() {
    for file in [@g"/run/xinit/*.json", p"/var/log/audio/current", p"/var/log/tinyland/current", TONES / "aplay.log", TONES / "player.log", TONES / "video.log"] {
      say(f"{file}: {file.read_text() ?? ""}")
    }
    say(f"LAPUTA_AUDIO_FAILED {problem.message}")
    fail problem.message
  }
  power_off()
}

main()
