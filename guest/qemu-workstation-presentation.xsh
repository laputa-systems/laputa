#!/bin/xsh
##! Measure how the Workstation presents what a person does, in the session every boot starts.
##! Input is written to the guest's own input devices, so Tinyland reads it as it reads a person's. Each frame is a
##! TINYLAND_PRESENTED line in Tinyland's log, whose time is the page flip's on the boot clock, in whole milliseconds.
##! Every scenario runs twice: single inputs on a still desktop give the time from an input to the first frame after it,
##! and a steady stream of inputs gives the times between frames and the CPU time spent.
##! One LAPUTA_PRESENTATION line for each scenario carries the raw samples; the host does the arithmetic.
use qemu-workstation-proof as desk

const DESKTOP_LOG = p"/var/log/tinyland/current"
const TERMINAL = "/usr/bin/ghostty-custom"
const PAGE_TITLE = "laputa-scroll"
# No frame may be this close before an input, or the frame after it could belong to something earlier.
const QUIET_MS = 40
# QEMU's display runs at 75 Hz, and virtio-gpu ends each page flip on a timer of that period.
const REFRESH_MS = 13.333
const STEADY_MS = 5000

const EV_SYN = 0
const EV_KEY = 1
const EV_REL = 2
const EV_ABS = 3
const REL_X = 0
const REL_WHEEL = 8
const ABS_X = 0
const ABS_Y = 1
const ABS_MAX = 32767
const KEY_1 = 2
const KEY_2 = 3
const KEY_A = 30
const KEY_LEFTMETA = 125
const BTN_LEFT = 272
const BTN_RIGHT = 273

const PAGE = """<!doctype html>
<meta charset="utf-8">
<title>loading</title>
<style>
  body { margin: 1em 2em; font: 15px/1.5 sans-serif; background: white; color: rgb(34, 34, 34); }
  h2 { background: rgb(51, 102, 204); color: white; padding: 0.3em; }
  .box { float: right; width: 8em; height: 5em; margin: 0.5em; background: rgb(204, 51, 102); border-radius: 8px; }
</style>
<script>
for (let i = 0; i < 400; i++) {
  document.write('<h2>Section ' + i + '</h2><div class="box"></div><p>' + 'The quick brown fox jumps over the lazy dog and the page keeps going. '.repeat(8) + '</p>');
}
document.title = 'laputa-scroll';
</script>
"""

type Event = {kind: Int, code: Int, value: Int}

type Devices = {keyboard: Int, mouse: Int, tablet: Int}

type Opened = {terminal: Int, browser: Int}

type Cpu = {compositor_ns: Int, clients_ns: Int}

enum Action { Typing, Scrolling, Moving, Resizing, SwitchingWorkspaces }

# Inputs for one scenario: what they do, the device they are written to, and how far apart they come.
type Scenario = {action: Action, fd: Int, singles: Int, gap_ms: Int, steady_ms: Int}

type Samples = {
  scenario: Str,
  single_inputs_ms: List[Float],
  single_frames_ms: List[Int],
  steady_inputs: Int,
  steady_input_ms: Int,
  steady_ms: Float,
  steady_frames_ms: List[Int],
  refresh_ms: Float,
  quiet_ms: Int,
  compositor_cpu_ms: Float,
  clients_cpu_ms: Float,
}

pure ms_of(ns: Int) -> Float {
  (ns / 1000).float() / 1000.0
}

# A struct input_event, whose time the kernel fills in.
pure packed(events: List[Event]) -> Result[Bytes, Error] {
  let parts: List[Bytes] = collect {
    for event in [@events, {kind: EV_SYN, code: 0, value: 0}] {
      yield bytes.pack_le(0, 8)?
      yield bytes.pack_le(0, 8)?
      yield bytes.pack_le(event.kind, 2)?
      yield bytes.pack_le(event.code, 2)?
      yield bytes.pack_le(if event.value < 0 { event.value + 4294967296 } else { event.value }, 4)?
    }
  }
  bytes.concat(parts)
}

proc send(fd: Int, events: List[Event]) {
  let data = packed(events)?
  guard unix.write_fd(fd, data)? == data.len() else { fail "an input device took part of an event" }
}

proc open_device(name: Str) -> Result[Int, Error] {
  for entry in fs.children(p"/sys/class/input")? {
    let title = fp"{entry.path}/device/name"
    if entry.name.starts_with("event") and title.exists() and title.read_text()?.trim() == name {
      return unix.open_fd(fp"/dev/input/{entry.name}", write: true)
    }
  }

  fail f"the guest has no input device named {name}"
}

proc frame_times(after_ms: Int) -> Result[List[Int], Error] {
  let times: List[Int] = collect {
    for log in [fp"{DESKTOP_LOG}.1", DESKTOP_LOG] {
      continue unless log.exists()
      for line in log.lines()? {
        continue unless "TINYLAND_PRESENTED " in line
        let time = line.split("time_ms=")[1].words()[0] as Int
        yield time when time >= after_ms
      }
    }
  }
  times |> unique-by . |> sort()
}

proc now_ms() -> Result[Int, Error] {
  time.boottime()? / 1000000
}

proc cpu_spent(pid: Int, uid: Int) -> Result[Cpu, Error] {
  var compositor_ns = 0
  var clients_ns = 0
  for entry in process.list()? {
    continue unless entry.uid == uid
    let threads = fp"/proc/{entry.pid}/task"
    continue unless threads.exists()
    for thread in fs.children(threads)? {
      let spent = (fp"{thread.path}/schedstat".read_text() ?? "0").words()[0] as Int
      if entry.pid == pid { compositor_ns += spent } else { clients_ns += spent }
    }
  }
  {compositor_ns, clients_ns}
}

# A browser that has just started works in the background for a while. Measure only once nothing runs and nothing is drawn.
proc settle(compositor: Int, uid: Int) {
  for _ in range(60) {
    let since = now_ms()?
    let before = cpu_spent(compositor, uid)?
    time.sleep(2s)
    let spent = cpu_spent(compositor, uid)?.clients_ns - before.clients_ns
    return when spent < 60000000 and frame_times(since)?.is_empty()
  }

  fail "the desktop did not come to rest"
}

pure tap(code: Int, down: Bool) -> Event {
  {kind: EV_KEY, code, value: if down { 1 } else { 0 }}
}

pure label(action: Action) -> Str {
  match action {
    Typing => "typing"
    Scrolling => "scrolling"
    Moving => "moving"
    Resizing => "resizing"
    SwitchingWorkspaces => "workspaces"
  }
}

# The N-th input of each scenario. The first write is the input; the rest let go of what it pressed.
pure input_of(action: Action, index: Int, steady: Bool) -> List[List[Event]] {
  let period = if steady { 200 } else { 10 }
  let forward = index % period < period / 2
  match action {
    Typing => {
      let key = KEY_A + index % 9
      [[tap(key, true)], [tap(key, false)]]
    }
    Scrolling => [[{kind: EV_REL, code: REL_WHEEL, value: if forward { -1 } else { 1 }}]]
    Moving | Resizing => [[{kind: EV_REL, code: REL_X, value: if steady { if forward { 2 } else { -2 } } else if forward { 12 } else { -12 }}]]
    SwitchingWorkspaces => {
      let key = if index % 2 == 0 { KEY_2 } else { KEY_1 }
      [[tap(key, true)], [tap(key, false)]]
    }
  }
}

proc pause_until(deadline: Int) {
  let left = deadline - time.boottime()?
  time.sleep(time.millis(left / 1000000)) when left > 1000000
}

proc measure(scenario: Scenario, compositor: Int, uid: Int) {
  let started = now_ms()?
  var inputs = []
  for index in range(scenario.singles) {
    let due = time.boottime()? + scenario.gap_ms * 1000000
    let writes = input_of(scenario.action, index, false)
    inputs += [ms_of(time.boottime()?)]
    for events in writes { send(scenario.fd, events) }
    pause_until(due)
  }
  let single_frames = frame_times(started - QUIET_MS)?
  time.sleep(1s)

  let before = cpu_spent(compositor, uid)?
  let opened = time.boottime()?
  let count = STEADY_MS / scenario.steady_ms
  for index in range(count) {
    for events in input_of(scenario.action, index, true) { send(scenario.fd, events) }
    pause_until(opened + (index + 1) * scenario.steady_ms * 1000000)
  }
  let closed = time.boottime()?
  let after = cpu_spent(compositor, uid)?
  time.sleep(200ms)
  let samples = Samples(
    scenario: label(scenario.action),
    single_inputs_ms: inputs,
    single_frames_ms: single_frames,
    steady_inputs: count,
    steady_input_ms: scenario.steady_ms,
    steady_ms: ms_of(closed - opened),
    steady_frames_ms: [time for time in frame_times(opened / 1000000)? if time <= closed / 1000000],
    refresh_ms: REFRESH_MS,
    quiet_ms: QUIET_MS,
    compositor_cpu_ms: ms_of(after.compositor_ns - before.compositor_ns),
    clients_cpu_ms: ms_of(after.clients_ns - before.clients_ns),
  )
  desk.say(f"LAPUTA_PRESENTATION {json.encode(samples)?}")
  time.sleep(1s)
}

# Put the pointer on a point of the output.
proc point_at(devices: Devices, output: desk.Output, x: Int, y: Int) {
  send(devices.tablet, [{kind: EV_ABS, code: ABS_X, value: x * ABS_MAX / output.width}, {kind: EV_ABS, code: ABS_Y, value: y * ABS_MAX / output.height}])
  time.sleep(300ms)
}

# Hold the desktop's pointer modifier and a button on the terminal while SCENARIO runs, then put the window back into the tiles.
proc measure_drag(devices: Devices, socket: Path, terminal: Int, button: Int, scenario: Scenario, compositor: Int, uid: Int) {
  desk.act(socket, ["focus", "window", f"{terminal}"])
  let now = desk.desktop(socket)?
  let window = desk.window_of(now, terminal)?
  point_at(devices, now.output, window.x + window.width / 2, window.y + window.height * 3 / 4)
  send(devices.keyboard, [tap(KEY_LEFTMETA, true)])
  send(devices.mouse, [tap(button, true)])
  time.sleep(1500ms)
  measure(scenario, compositor, uid)
  send(devices.mouse, [tap(button, false)])
  send(devices.keyboard, [tap(KEY_LEFTMETA, false)])
  let moved = desk.window_of(desk.desktop(socket)?, terminal)?
  guard moved.floating else { fail f"{label(scenario.action)} did not take the window out of the tiles" }
  desk.act(socket, ["toggle-floating"])
  time.sleep(1500ms)
}

proc open_windows(session: desk.Session) -> Result[Opened, Error] {
  let socket = session.socket
  let _ = desk.wait_windows(socket, 1, "the session did not start with one terminal", 60)?
  desk.act(socket, ["close"])
  let _ = desk.wait_windows(socket, 0, "the first terminal did not close", 30)?
  # A blinking cursor would draw frames that no input caused.
  desk.act(socket, ["spawn", TERMINAL, "--cursor-style-blink=false", "-e", "/usr/bin/cat"])
  let terminal = desk.wait_windows(socket, 1, "the terminal did not open", 30)?.windows[0].id
  let page = fp"{session.runtime}/workstation-scroll.html"
  page.write(PAGE)
  desk.act(socket, ["spawn", desk.BROWSER, f"file://{page}"])
  let opened = desk.wait_windows(socket, 2, "the browser did not open", 60)?
  let browser = [window.id for window in opened.windows if window.id != terminal][0]
  let _ = desk.wait_title(socket, browser, PAGE_TITLE, 60)?
  {terminal, browser}
}

# Keep the kernel's messages off the console, where one could land inside a sample line. They stay in its log.
proc quiet_kernel() {
  p"/sys/module/printk/parameters/ignore_loglevel".write("N")
  p"/proc/sys/kernel/printk".write("1")
}

proc present() {
  quiet_kernel()
  let session = desk.session()?
  let uid = user.lookup("laputa")?.uid
  desk.wait_file(session.socket, "the desktop did not start", 90)
  let compositor = desk.compositor()?
  let socket = session.socket
  let windows = open_windows(session)?
  let devices = {keyboard: open_device("QEMU Virtio Keyboard")?, mouse: open_device("QEMU Virtio Mouse")?, tablet: open_device("QEMU Virtio Tablet")?}
  settle(compositor, uid)

  let still = now_ms()?
  let resting = cpu_spent(compositor, uid)?
  time.sleep(3s)
  let rested = cpu_spent(compositor, uid)?
  desk.say(f"LAPUTA_PRESENTATION_IDLE frames={frame_times(still)?.len()} compositor_cpu_ms={ms_of(rested.compositor_ns - resting.compositor_ns)} clients_cpu_ms={ms_of(rested.clients_ns - resting.clients_ns)}")

  desk.act(socket, ["focus", "window", f"{windows.terminal}"])
  time.sleep(500ms)
  measure({action: .Typing, fd: devices.keyboard, singles: 60, gap_ms: 150, steady_ms: 32}, compositor, uid)

  desk.act(socket, ["focus", "window", f"{windows.browser}"])
  let now = desk.desktop(socket)?
  let page = desk.window_of(now, windows.browser)?
  point_at(devices, now.output, page.x + page.width / 2, page.y + page.height * 3 / 4)
  measure({action: .Scrolling, fd: devices.mouse, singles: 30, gap_ms: 800, steady_ms: 16}, compositor, uid)

  measure_drag(devices, socket, windows.terminal, BTN_LEFT, {action: .Moving, fd: devices.mouse, singles: 60, gap_ms: 150, steady_ms: 8}, compositor, uid)
  measure_drag(devices, socket, windows.terminal, BTN_RIGHT, {action: .Resizing, fd: devices.mouse, singles: 60, gap_ms: 250, steady_ms: 8}, compositor, uid)

  desk.act(socket, ["focus", "window", f"{windows.terminal}"])
  desk.act(socket, ["move-to-workspace", "2"])
  send(devices.keyboard, [tap(KEY_LEFTMETA, true)])
  time.sleep(1500ms)
  measure({action: .SwitchingWorkspaces, fd: devices.keyboard, singles: 60, gap_ms: 300, steady_ms: 100}, compositor, uid)
  send(devices.keyboard, [tap(KEY_LEFTMETA, false)])
  guard desk.compositor()? == compositor else { fail "the compositor was restarted" }
}

proc main() [fs, process, env, net, time, io, error] {
  match present() {
    Ok(_) => desk.say("LAPUTA_PRESENTATION_OK")
    Err(problem) => {
      if let Ok(text) = DESKTOP_LOG.read_text() {
        let lines = text.lines()
        desk.say((if lines.len() > 40 { lines[lines.len() - 40..] } else { lines }).join("\n"))
      }
      desk.say(f"LAPUTA_PRESENTATION_FAILED {problem.message}")
    }
  }
}
main()
