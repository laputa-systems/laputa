##! In-guest proof of the Workstation desktop, driven through Tinyland's control socket in the session every boot starts.
##! With LAPUTA_WORKSTATION_STATE on the kernel command line it proves what the desktop user keeps instead:
##! write-TOKEN leaves a token in the home directory and in the browser profile and changes the volume, check-TOKEN finds all three, and the guest then powers off.
##! It starts the browser through the desktop's own command and names no browser.
const FLAG_STATE = "LAPUTA_WORKSTATION_STATE"
const FLAG_FILES = "LAPUTA_WORKSTATION_FILES"
const FILE_TOKEN = rx"\A[0-9a-f]+\z"
const SCRIPT = "/usr/lib/laputa/qemu-workstation-proof.xsh"
## The command that starts the desktop's browser.
export const BROWSER = "/usr/lib/laputa/browser.xsh"
const BROWSER_AUDIT = "/usr/lib/laputa/browser-audit.xsh"
const PAGE_TITLE = "laputa-page"
const TYPED_ANSWER = "!ATUPAL"
const REJECTED_PROGRAMS = ["systemd", "dbus-daemon", "dbus-broker", "Xorg", "Xwayland", "pulseaudio", "pipewire", "wireplumber"]

const PROGRAM_SOURCE = """use std::io::Read;

fn main() {
    let output = std::env::args().nth(1).expect("an output path");
    let mut line = String::new();
    std::io::stdin().read_line(&mut line).expect("a line");
    let reversed: String = line.trim().chars().rev().collect();
    std::fs::write(output, reversed).expect("the output is writable");
    std::io::stdin().read_to_end(&mut Vec::new()).expect("the terminal stays open");
}
"""

const PAGE = """<!doctype html>
<meta charset="utf-8">
<title>loading</title>
<style>
  html, body { margin: 0; height: 100%; overflow: hidden; background: rgb(51, 204, 102); }
  #yellow { height: 20vh; background: rgb(255, 204, 0); }
  #pink { margin: 5vh 10vw; height: 40vh; background: rgb(204, 51, 102); }
</style>
<div id="yellow"></div>
<div id="pink"></div>
<script>
const token = new URLSearchParams(location.search).get('write');
if (token) localStorage.setItem('laputa', token);
const show = sound => { document.title = 'laputa-page ' + (localStorage.getItem('laputa') || 'none') + ' ' + sound; };
show('silent');
const audio = new AudioContext();
const tone = audio.createOscillator();
const level = audio.createGain();
level.gain.value = 0.3;
tone.connect(level).connect(audio.destination);
tone.onended = () => show('played');
tone.start();
tone.stop(audio.currentTime + 1);
</script>
"""

## A window as Tinyland reports it.
export type Window = {
  app_id: Str,
  id: Int,
  title: Str,
  workspace: Int,
  focused: Bool,
  visible: Bool,
  floating: Bool,
  x: Int,
  y: Int,
  width: Int,
  height: Int,
}

## A workspace as Tinyland reports it.
export type Workspace = {number: Int, layout: Str}

## The size of the desktop's one output.
export type Output = {width: Int, height: Int}

## The desktop as Tinyland reports it.
export type Desktop = {workspace: Int, focused: Int?, output: Output, workspaces: List[Workspace], windows: List[Window]}

type Reply = {ok: Bool}

enum StateStep { NoState, WriteState(Str), CheckState(Str) }

## Where the desktop user's session keeps its files and its control socket.
export type Session = {home: Path, runtime: Path, socket: Path}

type Pair = {terminal: Window, browser: Window}

## Write one line to the console the host reads.
export proc say(text: Str) {
  p"/dev/console".write(f"{text}\n")
}

proc state_step() -> Result[StateStep, Error] {
  for word in p"/proc/cmdline".read_text()?.words() {
    return WriteState(word.split("-", 1)[1]) when word.starts_with(f"{FLAG_STATE}=write-")
    return CheckState(word.split("-", 1)[1]) when word.starts_with(f"{FLAG_STATE}=check-")
    guard ! word.starts_with(f"{FLAG_STATE}=") else { fail f"unknown request {word}" }
  }

  NoState
}

## An operation on the desktop user's file across generation switches.
export enum WorkstationFileStep: Str {
  Create = "create", Initial = "initial", Edit = "edit", Edited = "edited", Delete = "delete", Absent = "absent",
}

## Invalid inputs to the Workstation file proof.
export error WorkstationFileError = InvalidStep(word: Str) | InvalidToken

## Parse a file operation from the proof's kernel command line.
export pure workstation_file_step_parse(word: Str) -> Result[WorkstationFileStep, WorkstationFileError] {
  guard let step = word.require(WorkstationFileStep) else { return Err(WorkstationFileError.InvalidStep(word)) }
  Ok(step)
}

## Verify and advance the desktop user's cycle file in HOME.
export proc workstation_file_step(home: Path, step: WorkstationFileStep, token: Str) [fs, error] -> Result[Unit, Error] {
  guard token.byte_len() <= 64 and FILE_TOKEN.matches(token) else { return Err(WorkstationFileError.InvalidToken()) }
  let file = fp"{home}/workstation-cycle-{token}.txt"
  let initial = f"{token}-initial"
  let edited = f"{token}-edited"
  match step {
    Create => {
      guard ! file.exists()? else { fail "the cycle file already exists" }
      file.write(initial)
      guard file.read_text()? == initial else { fail "the cycle file was not created" }
    }
    Initial => { guard file.read_text()? == initial else { fail "the initial cycle file changed" } }
    Edit => {
      guard file.read_text()? == initial else { fail "the initial cycle file changed before editing" }
      file.write(edited)
      guard file.read_text()? == edited else { fail "the cycle file was not edited" }
    }
    Edited => { guard file.read_text()? == edited else { fail "the edited cycle file changed" } }
    Delete => {
      guard file.read_text()? == edited else { fail "the edited cycle file changed before deletion" }
      file.remove()
      guard ! file.exists()? else { fail "the cycle file was not deleted" }
    }
    Absent => { guard ! file.exists()? else { fail "the deleted cycle file returned" } }
  }
  Ok()
}

proc prove_cycle_files(home: Path) {
  for word in p"/proc/cmdline".read_text()?.words() {
    continue unless word.starts_with(f"{FLAG_FILES}=")
    let parts = word.split("=", 1)[1].split("-", 1)
    guard parts.len() == 2 and parts[1] != "" else { fail "invalid cycle file request" }
    workstation_file_step(home, workstation_file_step_parse(parts[0])?, parts[1])?
    fs.sync()
    say(f"LAPUTA_WORKSTATION_FILES_OK {parts[0]} {parts[1]}")
  }
}

## The desktop user's session.
export proc session() -> Result[Session, Error] {
  let account = user.lookup("laputa")?
  let runtime = fp"/run/user/{account.uid}"
  {home: account.home, runtime, socket: fp"{runtime}/tinyland-wayland-0.sock"}
}

## The text the bar shows in place of the title, or "" when it shows none.
export proc notification(socket: Path) -> Result[Str, Error] {
  json.get(request(socket, {request: "state"})?, ["state", "notification"])?.require(Str?)? ?? ""
}

## Wait until the bar shows TEXT, or no notification when it is "", and return what it shows then.
export proc wait_notification(socket: Path, text: Str) -> Result[Str, Error] {
  for _ in range(100) {
    break when notification(socket)? == text
    time.sleep(100ms)
  }
  notification(socket)?
}

## One request on its own connection. The answer is one line.
export proc request(socket: Path, body: Record) -> Result[Any, Error] {
  let fd = unix.connect_stream(socket, timeout: 5s)?
  defer unix.close_fd(fd)
  let line = bytes.from_text(f"{json.encode(body)?}\n")
  guard unix.write_fd(fd, line)? == line.len() else { fail "the control socket took part of a request" }
  var answer = b""
  while ! answer.ends_with(b"\n") {
    guard ! unix.poll_fd(fd, ["readable"], timeout_ms: 5000)?.is_empty() else { fail "the control socket did not answer" }
    let part = unix.read_fd(fd, 65536)?
    guard ! part.is_empty() else { fail "the control socket closed without an answer" }
    answer = bytes.concat([answer, part])
  }

  let text = answer as Str
  let value = json.decode(text)?
  guard value.require(Reply)?.ok else { fail f"Tinyland refused {json.encode(body)?}: {text.trim()}" }
  value
}

## Run one desktop action.
export proc act(socket: Path, action: List[Str]) {
  let _ = request(socket, {request: "run", action})?
}

## The desktop's present state.
export proc desktop(socket: Path) -> Result[Desktop, Error] {
  json.get(request(socket, {request: "state"})?, ["state"])?.require()?
}

## Wait until the desktop has COUNT windows, or fail with WHAT.
export proc wait_windows(socket: Path, count: Int, what: Str, seconds: Int) -> Result[Desktop, Error] {
  for _ in range(seconds * 5) {
    let now = desktop(socket)?
    return now when now.windows.len() == count
    time.sleep(200ms)
  }

  fail f"{what}: {json.encode(desktop(socket)?.windows)?}"
}

## Wait until FILE exists, or fail with WHAT.
export proc wait_file(file: Path, what: Str, seconds: Int) {
  for _ in range(seconds * 5) {
    return when file.exists()
    time.sleep(200ms)
  }

  fail f"{what}: no {file}"
}

## The window numbered ID.
export pure window_of(now: Desktop, id: Int) -> Result[Window, Error] {
  let found = [window for window in now.windows if window.id == id]
  guard found.len() == 1 else { fail f"window {id} is gone" }
  found[0]
}

pure layout_of(now: Desktop) -> Str {
  now.workspaces[now.workspace - 1].layout
}

pure right_of(window: Window) -> Int {
  window.x + window.width
}

## Rows reserved by the Workstation's top bar.
export const BAR_HEIGHT = 28

## The complete Workstation launcher inventory in filename order.
export const LAUNCHER_ENTRIES = [
  "browser.desktop", "eject-drive.desktop", "files.desktop", "mount-drive.desktop",
  "plain-terminal.desktop", "poweroff.desktop", "reboot.desktop", "terminal.desktop", "wifi.desktop",
]

pure fills_height(output: Output, window: Window) -> Bool {
  window.y == BAR_HEIGHT and window.height > 0 and window.y + window.height == output.height
}

## The shared desktop gives the browser 55 percent and the terminal the remaining width.
export pure workstation_tiles(output: Output, browser: Window, terminal: Window) -> Bool {
  browser.visible and terminal.visible and !browser.floating and !terminal.floating and
    fills_height(output, browser) and fills_height(output, terminal) and
    browser.x == 0 and browser.width == output.width * 55 / 100 and
    browser.width > terminal.width and terminal.width > 0 and
    right_of(browser) == terminal.x and right_of(terminal) == output.width
}

## Monocle keeps the focused browser at the full output width and hides the terminal.
export pure workstation_monocle(output: Output, browser: Window, terminal: Window) -> Bool {
  browser.focused and browser.visible and !browser.floating and !terminal.visible and
    fills_height(output, browser) and browser.x == 0 and browser.width == output.width
}

## Wait until the title of window ID starts with WANTED.
export proc wait_title(socket: Path, id: Int, wanted: Str, seconds: Int) -> Result[Window, Error] {
  for _ in range(seconds * 5) {
    let window = window_of(desktop(socket)?, id)?
    return window when window.title.starts_with(wanted)
    time.sleep(200ms)
  }

  fail f"the page never showed '{wanted}': the title is '{window_of(desktop(socket)?, id)?.title}'"
}

proc user_pids() -> Result[List[Int], Error] {
  let uid = unix.id()?.uid
  [entry.pid for entry in process.list()? if entry.uid == uid and entry.status != "Z"]
}

# The program the desktop user compiles, and what it answers.
pure program_of(home: Path) -> Path {
  fp"{home}/workstation/reverse"
}

# The terminal's own program: a marker for the host's screenshot, then the compiler and the compiled program, which waits for the typed line.
proc terminal(kept: Bool) {
  let current = session()?
  let program = program_of(current.home)
  let work = program.parent
  # Keep solid cells above and below the text so XTTY's CRT effect leaves a measurable interior.
  let band = "\x1b[48;2;255;0;255m                                        \x1b[0m"
  for _ in range(2) { print $band }
  print "\x1b[48;2;255;0;255m     LAPUTA_WORKSTATION_TERMINAL_VISUAL  \x1b[0m"
  for _ in range(2) { print $band }
  io.flush_stdout()
  if ! kept {
    work.mkdir()
    program.remove()
    let source = fp"{work}/reverse.rs"
    source.write(PROGRAM_SOURCE)
    env ({TMPDIR: work}) { run rustc "-o" $program $source }
  }

  let check = fp"{current.runtime}/workstation-check.txt"
  let status = process.run(process.command_argv(program, ["reverse", check], stdin: b"workstation\n"))?
  guard status.ok and check.read_text()? == "noitatskrow" else { fail "the compiled program gave the wrong answer" }
  fp"{current.runtime}/workstation-compiled".write(f"uid={unix.id()?.uid} bytes={program.metadata()?.size} kept={kept}")
  unix.exec(process.command_argv(program, ["reverse", fp"{current.runtime}/workstation-typed.txt"]))
}

proc open_terminal(current: Session, mode: Str) -> Result[Window, Error] {
  let compiled = fp"{current.runtime}/workstation-compiled"
  compiled.remove()
  act(current.socket, ["spawn", "/usr/bin/xtty", "--", "/bin/xsh", SCRIPT, mode])
  let window = wait_windows(current.socket, 1, "the terminal did not open", 30)?.windows[0]
  wait_file(compiled, "the terminal did not run the compiled program", 60)
  say(f"LAPUTA_WORKSTATION_PROGRAM {compiled.read_text()?}")
  window
}

pure net_log_of(current: Session) -> Path {
  fp"{current.runtime}/workstation-net-log.json"
}

proc open_browser(current: Session, terminal_id: Int, query: Str) -> Result[Window, Error] {
  let page = fp"{current.runtime}/workstation-page.html"
  page.write(PAGE)
  act(current.socket, ["spawn", BROWSER, f"--log-net-log={net_log_of(current)}", "--autoplay-policy=no-user-gesture-required", f"file://{page}{query}"])
  let opened = wait_windows(current.socket, 2, "the browser did not open", 60)?
  let window = [window for window in opened.windows if window.id != terminal_id][0]
  wait_title(current.socket, window.id, PAGE_TITLE, 60)?
}

proc close_browser(current: Session, browser: Int, terminal_id: Int, before: List[Int]) {
  act(current.socket, ["focus", "window", f"{browser}"])
  act(current.socket, ["close"])
  let left = wait_windows(current.socket, 1, "the browser window did not close", 30)?
  let _ = window_of(left, terminal_id)?
  for _ in range(100) {
    break when user_pids()?.len() <= before.len()
    time.sleep(200ms)
  }

  guard user_pids()?.len() <= before.len() else { fail "browser processes remain after its window closed" }
  run /usr/bin/xsh $BROWSER_AUDIT "requests" net_log_of(current)
}

# The terminal every session starts with. Closing the only window must leave an empty desktop, not end it.
proc close_first_terminal(socket: Path) {
  let first = wait_windows(socket, 1, "the session did not start with one terminal", 60)?
  guard first.windows[0].focused and first.windows[0].visible else { fail "the first terminal is not focused and visible" }
  act(socket, ["close"])
  let empty = wait_windows(socket, 0, "the first terminal did not close", 30)?
  guard empty.focused == null else { fail "an empty desktop has a focused window" }
  say("LAPUTA_WORKSTATION_EMPTY_DESKTOP ok")
}

proc prove_layouts(socket: Path, opened: Pair) {
  let tiled = desktop(socket)?
  let terminal_tile = window_of(tiled, opened.terminal.id)?
  let browser_tile = window_of(tiled, opened.browser.id)?
  guard layout_of(tiled) == "tile" and workstation_tiles(tiled.output, browser_tile, terminal_tile) else {
    fail f"the browser and terminal do not fill the output at the configured split: {json.encode(tiled.windows)?}"
  }
  say(f"LAPUTA_WORKSTATION_TILE browser={browser_tile.x}+{browser_tile.width} terminal={terminal_tile.x}+{terminal_tile.width}")
  say("LAPUTA_PROOF_SCREENSHOT desktop-windows")
  time.sleep(6s)

  act(socket, ["focus", "window", f"{opened.browser.id}"])
  act(socket, ["layout", "monocle"])
  let single = desktop(socket)?
  let whole = window_of(single, opened.browser.id)?
  guard layout_of(single) == "monocle" and single.output == tiled.output and
      workstation_monocle(tiled.output, whole, window_of(single, opened.terminal.id)?) else {
    fail f"monocle does not show the focused window alone: {json.encode(single.windows)?}"
  }
  act(socket, ["layout", "tile"])
  let again = desktop(socket)?
  guard layout_of(again) == layout_of(tiled) and again.output == tiled.output and
      workstation_tiles(tiled.output, window_of(again, opened.browser.id)?, window_of(again, opened.terminal.id)?) else {
    fail "tile did not come back"
  }
  say(f"LAPUTA_WORKSTATION_MONOCLE width={whole.width} of={single.output.width}")
}

proc prove_workspaces(socket: Path, opened: Pair) {
  act(socket, ["focus", "window", f"{opened.terminal.id}"])
  act(socket, ["move-to-workspace", "2"])
  let moved = desktop(socket)?
  let away = window_of(moved, opened.terminal.id)?
  guard moved.workspace == 1 and away.workspace == 2 and ! away.visible and window_of(moved, opened.browser.id)?.visible else {
    fail f"the terminal did not move to workspace 2: {json.encode(moved.windows)?}"
  }
  act(socket, ["workspace", "2"])
  let second = desktop(socket)?
  guard second.workspace == 2 and second.focused == opened.terminal.id and window_of(second, opened.terminal.id)?.visible and ! window_of(second, opened.browser.id)?.visible else {
    fail f"workspace 2 does not show the terminal alone: {json.encode(second.windows)?}"
  }
  act(socket, ["move-to-workspace", "1"])
  act(socket, ["workspace", "1"])
  let back = desktop(socket)?
  guard back.workspace == 1 and window_of(back, opened.terminal.id)?.visible and window_of(back, opened.browser.id)?.visible else { fail "the terminal did not come back to workspace 1" }
  say("LAPUTA_WORKSTATION_WORKSPACES ok")
}

# The host types after the ready marker, and serves screenshots only from then on.
proc prove_typing(current: Session) {
  say("LAPUTA_WORKSTATION_READY")
  let typed = fp"{current.runtime}/workstation-typed.txt"
  wait_file(typed, "the compiled program read no typed line", 60)
  time.sleep(200ms)
  guard typed.read_text()? == TYPED_ANSWER else { fail f"the compiled program answered '{typed.read_text()?}' to the typed line" }
  say(f"LAPUTA_WORKSTATION_TYPED {TYPED_ANSWER}")
}

proc prove_desktop(current: Session) {
  let terminal_window = open_terminal(current, "terminal")?
  prove_typing(current)
  let before = user_pids()?
  let browser = open_browser(current, terminal_window.id, "")?
  let _ = wait_title(current.socket, browser.id, f"{PAGE_TITLE} none played", 30)?
  say("LAPUTA_WORKSTATION_WINDOWS terminal and browser ok")
  run /usr/bin/xsh $BROWSER_AUDIT "processes"
  let opened = {terminal: terminal_window, browser}
  prove_layouts(current.socket, opened)
  prove_workspaces(current.socket, opened)
  close_browser(current, browser.id, terminal_window.id, before)
  say("LAPUTA_WORKSTATION_CLOSE browser=closed terminal=open ok")
}

proc shared_volume() -> Result[Str, Error] {
  wait_file(p"/run/laputa-audio/ready", "the sound routing did not start", 60)
  (run.text /usr/bin/volume).trim()
}

# Changes the volume just before the guest stops, so that the sound service's last save must keep it.
proc change_volume(record: Path) {
  let before = shared_volume()?
  run /usr/bin/volume "35%"
  let after = shared_volume()?
  guard after != before else { fail f"the shared volume was already {before}" }
  record.write(after)
}

# What the desktop user keeps: a file and a compiled program in the home directory, the browser's storage for the page, and the volume.
proc prove_state(current: Session, step: StateStep) {
  let note = fp"{current.home}/workstation-note.txt"
  let wanted = match step {
    WriteState(token) => {
      note.write(token)
      {token, mode: "terminal", query: f"?write={token}"}
    }
    CheckState(token) => {token, mode: "terminal-kept", query: ""}
    NoState => { fail "no state was asked for" }
  }
  guard note.read_text()? == wanted.token else { fail "the home directory does not hold the token" }
  let volume = fp"{current.home}/workstation-volume.txt"
  if let CheckState(_) = step {
    let now = shared_volume()?
    guard volume.read_text()? == now else { fail f"the volume is '{now}', not '{volume.read_text()?}'" }
    say(f"LAPUTA_WORKSTATION_VOLUME kept {now}")
  }
  let terminal_window = open_terminal(current, wanted.mode)?
  let before = user_pids()?
  let browser = open_browser(current, terminal_window.id, wanted.query)?
  let _ = wait_title(current.socket, browser.id, f"{PAGE_TITLE} {wanted.token} ", 10)?
  close_browser(current, browser.id, terminal_window.id, before)
  if let WriteState(_) = step { change_volume(volume) }
  fs.sync()
  say(f"LAPUTA_WORKSTATION_STATE_OK {wanted.mode} {wanted.token}")
}

proc as_desktop_user() {
  let current = session()?
  guard unix.id()?.euid == user.lookup("laputa")?.uid else { fail "the desktop proof is not running as the desktop user" }
  close_first_terminal(current.socket)
  match state_step()? {
    NoState => prove_desktop(current)
    step => {
      prove_state(current, step)
      prove_cycle_files(current.home)
    }
  }
}

## The one running compositor.
export proc compositor() -> Result[Int, Error] {
  let found = [entry.pid for entry in process.list()? if entry.command == "tinyland" and entry.status != "Z"]
  guard found.len() == 1 else { fail f"expected one compositor, found {found.len()}" }
  found[0]
}

proc memory_kib(name: Str) -> Result[Int, Error] {
  for line in p"/proc/meminfo".lines()? {
    let fields = line.words()
    return fields[1] as Int when ! fields.is_empty() and fields[0] == name
  }

  fail f"/proc/meminfo has no {name}"
}

proc report_idle() {
  time.sleep(10s)
  let parts = [
    f"{entry.command}_kib={(entry.rss_bytes ?? 0) / 1024}"
    for entry in process.list()?
    if entry.command in ["tinyland", "tinyland-bar", "xtty"]
  ]
  let total = memory_kib("MemTotal:")?
  let available = memory_kib("MemAvailable:")?
  let root = fs.statvfs(p"/")?
  let used = (root.blocks - root.blocks_free) * root.fragment_size
  say(f"LAPUTA_WORKSTATION_IDLE used_kib={total - available} total_kib={total} {parts.join(" ")} root_used_bytes={used}")
}

proc supervise() -> Result[Bool, Error] {
  let current = session()?
  wait_file(current.socket, "the desktop did not start", 90)
  let started = compositor()?
  let step = state_step()?
  if step == .NoState { report_idle() }
  let status = process.run(process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "/usr/bin/xsh", SCRIPT, "desktop"],
    env: {HOME: current.home, XDG_RUNTIME_DIR: current.runtime},
    stdout: p"/dev/console",
    stderr: p"/dev/console",
  ))?
  guard status.ok else { fail "the desktop proof did not finish" }
  guard compositor()? == started else { fail "the compositor was restarted" }
  let rejected = [entry.command for entry in process.list()? if entry.command in REJECTED_PROGRAMS]
  guard rejected.is_empty() else { fail f"rejected programs are running: {rejected.join(" ")}" }
  say(f"LAPUTA_WORKSTATION_SESSION compositor={started} same ok")
  step == .NoState
}

proc main(...argv: List[Str]) [fs, process, env, net, time, io, error] {
  match argv {
    ["desktop"] => as_desktop_user()
    ["terminal"] => terminal(false)
    ["terminal-kept"] => terminal(true)
    [] => {
      match supervise() {
        Ok(true) => say("LAPUTA_WORKSTATION_OK")
        Ok(false) => {
          say("LAPUTA_WORKSTATION_OK")
          process.kill(1, signal: "TERM")
        }
        Err(problem) => {
          let log = p"/var/log/tinyland/current"
          say(log.read_text()?) when log.exists()
          say(f"LAPUTA_WORKSTATION_FAILED {problem.message}")
        }
      }
    }
    else => { fail "usage: qemu-workstation-proof [desktop|terminal|terminal-kept]" }
  }
}
