#!/bin/xsh
##! In-guest proof of what the Workstation session gives a person: the clipboard between applications, screenshots, the launcher, the status bar and the lock.
##! The host saves what the display shows whenever the guest asks, and compares it with what the guest reports.
##! Keys go through the guest's own input devices. Every check reports its own line, so one run shows all that fail.
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const SCRIPT = "/usr/lib/laputa/qemu-workstation-session.xsh"
const TERMINAL = "/usr/bin/xtty"
const TERMINAL_APP = "xtty"
const LAUNCHER_APP = "tinyland-launcher"
const BAR = "tinyland-bar"
const BAR_HEIGHT = desk.BAR_HEIGHT
const BAR_COMMAND = ["/usr/bin/tinyland-bar", "--font", "/usr/share/fonts/TTF/DejaVuSans.ttf", "--volume", "/dev/snd/controlC0"]
const NOTIFY = "/usr/bin/notify"
const OPENER = "/usr/lib/laputa/browser-bin/xdg-open"
const IDLE_SECONDS = 120
const ENTRIES = p"/usr/share/applications"
# The launcher's rows are 34 pixels high and start 48 below its top edge.
const ROWS_TOP = 48
const ROW_HEIGHT = 34
# Names the process that owns the browser's profile, as HOST-PID.
const BROWSER_LOCK = p"/home/laputa/.config/browser/SingletonLock"
const DESKTOP_LOG = p"/var/log/tinyland/current"
const CONFIG = p"/etc/tinyland/desktop.conf"
const SEAT_FOLLOWS = p"/etc/laputa/seat-follows-consoles"
const LARGE_LINES = 60000
const DOWNLOADS = p"/home/laputa/Downloads"
# Where the browser's list of downloads has the newest one's name and its folder button: right of the middle of the window, and below its top edge.
const DOWNLOAD_NAME = -215
const DOWNLOAD_FOLDER = 268
const DOWNLOAD_ROW = 251

const EV_ABS = 3
const ABS_X = 0
const ABS_Y = 1
const ABS_MAX = 32767
const BTN_LEFT = 272
const KEY_ESC = 1
const KEY_1 = 2
const KEY_3 = 4
const KEY_W = 17
const KEY_E = 18
const KEY_R = 19
const KEY_T = 20
const KEY_O = 24
const KEY_ENTER = 28
const KEY_LEFTCTRL = 29
const KEY_LEFTSHIFT = 42
const KEY_A = 30
const KEY_S = 31
const KEY_D = 32
const KEY_F = 33
const KEY_M = 50
const KEY_J = 36
const KEY_C = 46
const KEY_V = 47
const KEY_B = 48
const KEY_LEFTALT = 56
const KEY_F1 = 59
const KEY_F2 = 60
const KEY_SYSRQ = 99
const KEY_MUTE = 113
const KEY_LEFTMETA = 125
# What typing those keys gives.
const PASSWORD = "aB3"

# The page holds a text to copy and says what was pasted into it: the length and digest of its UTF-8 bytes. Its title changes only once the whole text is there, because the browser shows the start of a long page before it has the rest.
const PAGE_HEAD = """<!doctype html>
<meta charset="utf-8">
<title>laputa-loading</title>
<style>textarea { width: 95vw; height: 85vh; }</style>
<textarea id="text" autofocus>"""
const PAGE_TAIL = """</textarea>
<script>
const area = document.getElementById('text');
const focus = () => area.focus();
addEventListener('focus', focus);
focus();
document.title = 'laputa-clipboard';
let pastes = 0;
area.addEventListener('paste', async event => {
  event.preventDefault();
  const bytes = new TextEncoder().encode(event.clipboardData.getData('text/plain'));
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', bytes));
  pastes += 1;
  document.title = 'laputa-pasted ' + pastes + ' ' + bytes.length + ' ' + Array.from(digest, byte => byte.toString(16).padStart(2, '0')).join('');
});
</script>
"""

# The page downloads a file as soon as it is open.
const DOWNLOAD_PAGE = """<!doctype html>
<meta charset="utf-8">
<title>laputa-download</title>
<a id="note" download="laputa-note.txt">note</a>
<script>
note.href = URL.createObjectURL(new Blob(['laputa-download']));
note.click();
</script>
"""

# A still page in one color. With #count it counts the input it receives in its title.
const STILL_PAGE = """<!doctype html>
<meta charset="utf-8">
<title>laputa-still</title>
<style>html, body { margin: 0; height: 100%; overflow: hidden; background: rgb(51, 204, 102); }</style>
<script>
let received = 0;
for (const kind of location.hash ? ['keydown', 'keyup', 'pointermove', 'pointerdown', 'pointerup', 'wheel'] : []) {
  addEventListener(kind, () => { document.title = 'laputa-still ' + (++received); });
}
</script>
"""

# Decodes two PNG files with the browser, not through a canvas, whose pixels this browser changes a little against fingerprinting: the whole output and the window at X, Y. The title says their sizes, whether the window is the same piece of the output, how much of it has the page's color, and the digest of the output's RGB bytes.
const PICTURE_HEAD = """<!doctype html>
<meta charset="utf-8">
<title>laputa-decoding</title>
<script>
const load = async data => {
  const decoder = new ImageDecoder({data: Uint8Array.fromBase64(data), type: 'image/png'});
  const {image} = await decoder.decode();
  const pixels = new Uint8Array(image.allocationSize({format: 'RGBA'}));
  await image.copyTo(pixels, {format: 'RGBA'});
  return {width: image.codedWidth, height: image.codedHeight, pixels};
};
const compare = async (outputData, windowData, x, y) => {
  const [output, part] = [await load(outputData), await load(windowData)];
  let [same, green] = [true, 0];
  for (let at = 0; at < part.pixels.length; at += 4) {
    const [column, row] = [at / 4 % part.width, Math.floor(at / 4 / part.width)];
    const from = ((y + row) * output.width + x + column) * 4;
    const [red, middle, blue] = part.pixels.subarray(at, at + 3);
    same &&= red === output.pixels[from] && middle === output.pixels[from + 1] && blue === output.pixels[from + 2];
    if (red === 51 && middle === 204 && blue === 102) green += 1;
  }
  const rgb = output.pixels.filter((value, index) => index % 4 !== 3);
  document.title = 'laputa-decoded ' + output.width + ' ' + output.height + ' ' + part.width + ' ' + part.height + ' ' + (same ? 'same' : 'different') + ' ' + Math.round(100 * green / (part.width * part.height));
  const digest = new Uint8Array(await crypto.subtle.digest('SHA-256', rgb));
  document.title += ' ' + Array.from(digest, byte => byte.toString(16).padStart(2, '0')).join('');
};
"""

type Sample = {name: Str, text: Str}

type Pasted = {bytes: Int, sha256: Str}

# What a program has used since it started: how often it slept and woke up, and its time on a processor.
type Use = {wakeups: Int, cpu_us: Int}

type Desk = {session: desk.Session, keyboard: Int, tablet: Int}

pure pasted_of(text: Str) -> Pasted {
  let raw = bytes.from_text(text)
  {bytes: raw.len(), sha256: raw.sha256().hex()}
}

proc samples() -> Result[List[Sample], Error] {
  let line = "0123456789 grün 日本語 🎉 abcdefghijklmnop"
  [
    {name: "short", text: "héllo wörld — 日本語 — שלום — 🎉"},
    {name: "large", text: f"{line}\n".repeat(LARGE_LINES)?.trim()},
  ]
}

proc report(name: Str, ok: Bool, detail: Str) -> Bool {
  desk.say(f"LAPUTA_SESSION_CHECK {name} {if ok { "ok" } else { "FAILED" }} {detail}")
  ok
}

proc focus(here: Desk, window: Int) {
  desk.act(here.session.socket, ["focus", "window", f"{window}"])
  time.sleep(700ms)
}

# The windows open before and after one more has appeared.
proc open_window(here: Desk, command: List[Str]) -> Result[Int, Error] {
  let socket = here.session.socket
  let before = [window.id for window in desk.desktop(socket)?.windows]
  desk.act(socket, ["spawn", @command])
  let now = desk.wait_windows(socket, before.len() + 1, f"{command[0]} did not open", 60)?
  [window.id for window in now.windows if window.id not in before][0]
}

# A browser that has closed its last window still runs for a moment, and would take a request for a window and exit without showing it.
proc settle_browser(here: Desk) {
  let windows = desk.desktop(here.session.socket)?.windows
  if [window for window in windows if window.app_id != TERMINAL_APP].is_empty() {
    if let Ok(owner) = BROWSER_LOCK.readlink() {
      let words = owner.display().split("-")
      let process = fp"/proc/{words[words.len() - 1]}"
      for _ in range(100) {
        break when ! process.exists()?
        time.sleep(200ms)
      }
      guard ! process.exists()? else { fail "the closed browser did not exit" }
    }
  }
}

proc open_browser(here: Desk, address: Str) -> Result[Int, Error] {
  settle_browser(here)
  open_window(here, [desk.BROWSER, "--new-window", address])
}

proc close_window(here: Desk, window: Int) {
  let socket = here.session.socket
  let count = desk.desktop(socket)?.windows.len()
  focus(here, window)
  desk.act(socket, ["close"])
  let _ = desk.wait_windows(socket, count - 1, "a window did not close", 30)?
}

# A terminal that copies TEXT: a short one is shown and selected, and a long one goes out as tmux sends it, because XTTY keeps no history to select.
proc copy_from_terminal(here: Desk, sample: Sample) -> Result[Int, Error] {
  let text = fp"{here.session.runtime}/session-shown.txt"
  let ready = fp"{here.session.runtime}/session-shown.ready"
  text.write(sample.text)
  ready.remove()
  let window = open_window(here, [TERMINAL, "--", "/bin/xsh", SCRIPT, "show"])?
  desk.wait_file(ready, "the terminal did not show the text", 60)
  time.sleep(3s)
  focus(here, window)
  if is_long(sample.text) {
    input.chord(here.keyboard, [KEY_ENTER])
  } else {
    input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTSHIFT, KEY_A])
    time.sleep(1s)
    input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTSHIFT, KEY_C])
  }
  time.sleep(2s)
  window
}

proc copy_from_browser(here: Desk, sample: Sample) -> Result[Int, Error] {
  let window = open_page(here, "source", sample.text)?
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_A])
  time.sleep(1s)
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_C])
  time.sleep(2s)
  window
}

proc open_page(here: Desk, name: Str, text: Str) -> Result[Int, Error] {
  let page = fp"{here.session.runtime}/session-{name}.html"
  page.write(f"{PAGE_HEAD}{text}{PAGE_TAIL}")
  let window = open_browser(here, f"file://{page}")?
  let _ = desk.wait_title(here.session.socket, window, "laputa-clipboard", 60)?
  time.sleep(2s)
  focus(here, window)
  window
}

# What arrives in the browser, or null when nothing does.
proc paste_into_browser(here: Desk, window: Int) -> Result[Pasted?, Error] {
  focus(here, window)
  let before = desk.window_of(desk.desktop(here.session.socket)?, window)?.title
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_V])
  for _ in range(100) {
    let title = desk.window_of(desk.desktop(here.session.socket)?, window)?.title
    if title != before and title.starts_with("laputa-pasted ") {
      let words = title.words()
      return {bytes: words[2] as Int, sha256: words[3]}
    }
    time.sleep(200ms)
  }

  null
}

# What arrives in a terminal, or null when nothing does.
proc paste_into_terminal(here: Desk) -> Result[Pasted?, Error] {
  let ready = fp"{here.session.runtime}/session-read.ready"
  let received = fp"{here.session.runtime}/session-read.txt"
  ready.remove()
  received.remove()
  let window = open_window(here, [TERMINAL, "--", "/bin/xsh", SCRIPT, "read"])?
  desk.wait_file(ready, "the reading terminal did not start", 30)
  focus(here, window)
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTSHIFT, KEY_V])
  desk.wait_file(received, "the reading terminal did not finish", 60)
  time.sleep(300ms)
  close_window(here, window)
  let words = received.read_text()?.words()
  return null when words[0] == "0"
  {bytes: words[0] as Int, sha256: words[1]}
}

pure shown(got: Pasted?, wanted: Pasted) -> Str {
  let arrived = got ?? {bytes: 0, sha256: "nothing"}
  f"wanted={wanted.bytes}/{wanted.sha256[0..12]} got={arrived.bytes}/{if arrived.bytes == 0 { "nothing" } else { arrived.sha256[0..12] }}"
}

proc clipboard(here: Desk) -> Result[Bool, Error] {
  var ok = true
  for sample in samples()? {
    let wanted = pasted_of(sample.text)
    let target = open_page(here, "target", "")?
    let source = copy_from_terminal(here, sample)?
    let into_browser = paste_into_browser(here, target)?
    ok = report(f"clipboard-terminal-to-browser-{sample.name}", into_browser == wanted, shown(into_browser, wanted)) and ok
    close_window(here, source)
    time.sleep(1s)
    let after_close = paste_into_browser(here, target)?
    ok = report(f"clipboard-terminal-closed-{sample.name}", after_close == wanted, shown(after_close, wanted)) and ok
    close_window(here, target)

    let page = copy_from_browser(here, sample)?
    let into_terminal = paste_into_terminal(here)?
    ok = report(f"clipboard-browser-to-terminal-{sample.name}", into_terminal == wanted, shown(into_terminal, wanted)) and ok
    close_window(here, page)
    time.sleep(1s)
    let page_closed = paste_into_terminal(here)?
    ok = report(f"clipboard-browser-closed-{sample.name}", page_closed == wanted, shown(page_closed, wanted)) and ok
  }

  ok
}

# The shells that run in DIRECTORY.
proc shells_in(directory: Path) -> Result[Int, Error] {
  [entry for entry in process.list()? if entry.command.starts_with("xshi") and (fp"/proc/{entry.pid}/cwd".readlink() ?? p"/") == directory].len()
}

# A click on a finished download opens it in a tab, and its folder button opens a terminal there. The bar says where a file is that the browser can't show.
proc open_downloaded(here: Desk, window: Int) -> Result[Bool, Error] {
  let socket = here.session.socket
  desk.act(socket, ["layout", "monocle"])
  focus(here, window)
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_J])
  let place = desk.wait_title(socket, window, "Download history", 60)?
  let middle = place.x + place.width / 2
  # The page has its title long before it shows the list, and a click on either the empty page or the opened note does nothing.
  var shown = false
  for _ in range(12) {
    click(here, middle + DOWNLOAD_NAME, place.y + DOWNLOAD_ROW)
    shown = desk.wait_title(socket, window, "laputa-note.txt", 5) is Ok(_)
    break when shown
  }
  var ok = report("download-opens-in-a-tab", shown, "after a click on its name")
  time.sleep(1s)
  if ok { input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_W]) }
  let _ = desk.wait_title(socket, window, "Download history", 60)?
  time.sleep(1s)
  let before = desk.desktop(socket)?.windows
  click(here, middle + DOWNLOAD_FOLDER, place.y + DOWNLOAD_ROW)
  let opened = started(here, [entry.id for entry in before])?
  time.sleep(2s)
  let shells = shells_in(DOWNLOADS)?
  ok = report("download-folder-opens-a-terminal", opened.len() == 1 and opened[0].app_id == TERMINAL_APP and shells == 1, f"{opened.len()} windows, {shells} shells in {DOWNLOADS}") and ok
  for terminal in opened { close_window(here, terminal.id) }
  focus(here, window)
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_W])
  let other = fp"{DOWNLOADS}/laputa-note.zip"
  other.write("")
  desk.act(socket, ["spawn", OPENER, other.display()])
  let text = f"Not opened, it is in {DOWNLOADS}: laputa-note.zip"
  let said = desk.wait_notification(socket, text)?
  other.remove()
  ok = report("download-of-another-kind-says-where", said == text, said) and ok
  desk.act(socket, ["layout", "tile"])
  ok
}

# The browser has no file chooser. A download goes to the user's folder without one, and what asks for a chooser leaves the browser running.
proc downloads(here: Desk) -> Result[Bool, Error] {
  let page = fp"{here.session.runtime}/session-download.html"
  let saved = fp"{DOWNLOADS}/laputa-note.txt"
  page.write(DOWNLOAD_PAGE)
  saved.remove()
  let window = open_browser(here, f"file://{page}")?
  let _ = desk.wait_title(here.session.socket, window, "laputa-download", 60)?
  for _ in range(100) {
    break when saved.exists()?
    time.sleep(200ms)
  }
  var ok = report("download-saved", (saved.read_text() ?? "") == "laputa-download", f"{saved}")
  time.sleep(2s)
  ok = open_downloaded(here, window)? and ok
  focus(here, window)
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_S])
  time.sleep(5s)
  let stays = window in [entry.id for entry in desk.desktop(here.session.socket)?.windows]
  if stays { close_window(here, window) }
  report("save-page-keeps-browser", stays, "after Ctrl+S") and ok
}

# Ask the host to save what the display shows, and give it the time to do so.
proc capture(name: Str) {
  time.sleep(1s)
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {name}")
  time.sleep(4s)
}

proc pictures(home: Path) -> Result[List[Path], Error] {
  [entry.path for entry in fs.children(home)? if entry.name.starts_with("screenshot-") and entry.name.ends_with(".png")]
}

# The picture a screenshot binding adds to the home directory.
proc take_picture(here: Desk, chord: List[Int]) -> Result[Path, Error] {
  let before = pictures(here.session.home)?
  input.chord(here.keyboard, chord)
  for _ in range(50) {
    let added = [picture for picture in pictures(here.session.home)? if picture not in before]
    return added[0] when added.len() == 1
    time.sleep(100ms)
  }

  fail "no picture appeared in the home directory"
}

# The bar's clock must not change between two pictures that are compared.
proc wait_early_minute() {
  while time.now() / 1000 % 60 > 35 { time.sleep(1s) }
}

proc open_still_page(here: Desk, fragment: Str) -> Result[Int, Error] {
  let page = fp"{here.session.runtime}/session-still.html"
  page.write(STILL_PAGE)
  let window = open_browser(here, f"file://{page}{fragment}")?
  let _ = desk.wait_title(here.session.socket, window, "laputa-still", 60)?
  time.sleep(3s)
  focus(here, window)
  window
}

proc screenshots(here: Desk) -> Result[Bool, Error] {
  let account = user.lookup("laputa")?
  let still = open_still_page(here, "")?
  let window = desk.window_of(desk.desktop(here.session.socket)?, still)?
  wait_early_minute()
  capture("picture")
  let whole = take_picture(here, [KEY_SYSRQ])?
  let saved = f"Saved {whole.name}"
  let said = desk.wait_notification(here.session.socket, saved)?
  var ok = report("screenshot-notified", said == saved, said)
  let part = take_picture(here, [KEY_LEFTSHIFT, KEY_SYSRQ])?
  for picture in [whole, part] {
    let about = picture.metadata()?
    ok = report("screenshot-owner", about.uid == account.uid and about.mode.bit_and(0o777) == 0o600, f"{picture} uid={about.uid} bytes={about.size}") and ok
  }

  let page = fp"{here.session.runtime}/session-picture.html"
  page.write(f"{PICTURE_HEAD}compare('{whole.read_bytes()?.base64()}', '{part.read_bytes()?.base64()}', {window.x}, {window.y});\n</script>\n")
  let decoder = open_browser(here, f"file://{page}")?
  let _ = desk.wait_title(here.session.socket, decoder, "laputa-decoded ", 60)?
  time.sleep(2s)
  let words = desk.window_of(desk.desktop(here.session.socket)?, decoder)?.title.words()
  let output = desk.desktop(here.session.socket)?.output
  let sizes = [words[1], words[2], words[3], words[4]]
  ok = report("screenshot-sizes", sizes == [f"{output.width}", f"{output.height}", f"{window.width}", f"{window.height}"], sizes.join(" ")) and ok
  ok = report("screenshot-window", words[5] == "same" and words[6] as Int >= 85, f"window-in-output={words[5]} page-color={words[6]}%") and ok
  desk.say(f"LAPUTA_SESSION_PICTURE picture {words[7]}")
  whole.remove()
  part.remove()
  close_window(here, decoder)
  close_window(here, still)
  ok
}

proc is_locked(socket: Path) -> Result[Bool, Error] {
  json.get(desk.request(socket, {request: "state"})?, ["state", "locked"])?.require(Bool)?
}

proc becomes(socket: Path, locked: Bool, seconds: Int) -> Result[Bool, Error] {
  for _ in range(seconds * 20) {
    return true when is_locked(socket)? == locked
    time.sleep(50ms)
  }

  false
}

proc type_password(here: Desk) {
  input.chord(here.keyboard, [KEY_A])
  input.chord(here.keyboard, [KEY_LEFTSHIFT, KEY_B])
  input.chord(here.keyboard, [KEY_3])
}

proc point(here: Desk, x: Int, y: Int) {
  input.send(here.tablet, [{kind: EV_ABS, code: ABS_X, value: x * ABS_MAX / 100}, {kind: EV_ABS, code: ABS_Y, value: y * ABS_MAX / 100}])
  time.sleep(50ms)
}

# Click at X, Y in pixels of the output.
proc click(here: Desk, x: Int, y: Int) {
  let output = desk.desktop(here.session.socket)?.output
  input.send(here.tablet, [{kind: EV_ABS, code: ABS_X, value: x * ABS_MAX / output.width}, {kind: EV_ABS, code: ABS_Y, value: y * ABS_MAX / output.height}])
  time.sleep(100ms)
  input.send(here.tablet, [input.tap(BTN_LEFT, true)])
  input.send(here.tablet, [input.tap(BTN_LEFT, false)])
}

proc open_launcher(here: Desk) -> Result[desk.Window, Error] {
  let socket = here.session.socket
  let count = desk.desktop(socket)?.windows.len()
  input.chord(here.keyboard, [KEY_LEFTSHIFT, KEY_ENTER])
  let now = desk.wait_windows(socket, count + 1, "the launcher did not open", 10)?
  let found = [window for window in now.windows if window.app_id == LAUNCHER_APP]
  guard found.len() == 1 else { fail f"the launcher has {found.len()} windows" }
  time.sleep(500ms)
  desk.window_of(desk.desktop(socket)?, found[0].id)?
}

# The windows other than BEFORE once the launcher is gone and one has appeared, or none after a minute.
proc started(here: Desk, before: List[Int]) -> Result[List[desk.Window], Error] {
  for _ in range(300) {
    let windows = desk.desktop(here.session.socket)?.windows
    let added = [window for window in windows if window.id not in before]
    return added when ! added.is_empty() and [window for window in added if window.app_id == LAUNCHER_APP].is_empty()
    time.sleep(200ms)
  }

  []
}

proc launcher(here: Desk) -> Result[Bool, Error] {
  let socket = here.session.socket
  let before = [window.id for window in desk.desktop(socket)?.windows]
  let names = [entry.name for entry in fs.children(ENTRIES)? |> sort-by .name]
  var ok = report("launcher-entries", names == desk.LAUNCHER_ENTRIES, names.join(" "))

  let window = open_launcher(here)?
  let output = desk.desktop(socket)?.output
  let centred = window.x == (output.width - window.width) / 2 and window.y == BAR_HEIGHT + (output.height - BAR_HEIGHT - window.height) / 2
  ok = report("launcher-window", window.floating and window.focused and centred, f"{window.width}x{window.height} at {window.x},{window.y}") and ok
  capture("launcher")
  input.chord(here.keyboard, [KEY_ESC])
  let _ = desk.wait_windows(socket, before.len(), "Escape did not close the launcher", 10)?
  ok = report("launcher-escape", true, "closed") and ok

  let _ = open_launcher(here)?
  click(here, 20, BAR_HEIGHT + 20)
  let left = desk.wait_windows(socket, before.len(), "the launcher stayed after another window took the focus", 10)?
  ok = report("launcher-focus-lost", [window for window in left.windows if window.focused].len() == 1, "closed by a click on another window") and ok

  for word in [{name: "terminal", keys: [KEY_T, KEY_E, KEY_R]}, {name: "browser", keys: [KEY_B, KEY_R, KEY_O]}] {
    settle_browser(here)
    let _ = open_launcher(here)?
    for key in word.keys { input.chord(here.keyboard, [key]) }
    input.chord(here.keyboard, [KEY_ENTER])
    let opened = started(here, before)?
    let is_terminal = opened.len() == 1 and opened[0].app_id == TERMINAL_APP
    ok = report(f"launcher-starts-{word.name}", opened.len() == 1 and is_terminal == (word.name == "terminal"), f"typed and Enter: {[window.app_id for window in opened].join(" ")}") and ok
    time.sleep(2s)
    for window in opened { close_window(here, window.id) }
  }

  let again = open_launcher(here)?
  click(here, again.x + 60, again.y + ROWS_TOP + 4 * ROW_HEIGHT + ROW_HEIGHT / 2)
  let clicked = started(here, before)?
  ok = report("launcher-click", clicked.len() == 1 and clicked[0].app_id == TERMINAL_APP, f"on the fifth row: {[window.app_id for window in clicked].join(" ")}") and ok
  time.sleep(2s)
  for window in clicked { close_window(here, window.id) }
  ok
}

proc bar_process() -> Result[Int?, Error] {
  let found = [entry.pid for entry in process.list()? if entry.command == BAR and entry.status != "Z"]
  guard found.len() < 2 else { fail f"{found.len()} bars are running" }
  if found.is_empty() { null } else { found[0] }
}

proc use_of(process_id: Int) -> Result[Use, Error] {
  var used: Use = {wakeups: 0, cpu_us: 0}
  for task in fs.children(fp"/proc/{process_id}/task")? {
    for line in fp"{task.path}/status".lines()? {
      if line.starts_with("voluntary_ctxt_switches:") { used.wakeups += line.words()[1] as Int }
    }
    let running = fp"{task.path}/schedstat".read_text()?.words()[0] as Int
    used.cpu_us += running / 1000
  }
  used
}

proc memory_of(process_id: Int) -> Result[Str, Error] {
  let lines = fp"/proc/{process_id}/smaps_rollup".read_lines()?
  let parts = [f"{line.words()[0].lower()}{line.words()[1]}" for line in lines if line.starts_with("Rss:") or line.starts_with("Pss:") or line.starts_with("Private_Dirty:")]
  parts.join(" ")
}

# What each program does in IDLE_SECONDS on an empty workspace that nothing touches.
proc idle(name: Str, programs: List[Int]) -> Result[List[Use], Error] {
  time.sleep(3s)
  let before = [use_of(program)? for program in programs]
  time.sleep(time.millis(IDLE_SECONDS * 1000))
  let used: List[Use] = collect {
    for index in range(programs.len()) {
      let now = use_of(programs[index])?
      yield {wakeups: now.wakeups - before[index].wakeups, cpu_us: now.cpu_us - before[index].cpu_us}
    }
  }
  for index in range(programs.len()) {
    let command = fp"/proc/{programs[index]}/comm".read_text()?.trim()
    desk.say(f"LAPUTA_SESSION_IDLE {name} {command} seconds={IDLE_SECONDS} wakeups={used[index].wakeups} cpu_us={used[index].cpu_us} {memory_of(programs[index])?}")
  }
  used
}

proc ip(...words: List[Str]) -> Result[Str, Error] {
  let program = process.which("ip") ?? p"/sbin/ip"
  run.text $program @words
}

proc is_online() -> Result[Bool, Error] {
  "\ndefault " in f"\n{ip("route")?}"
}

# QEMU's user network. The system configures it by DHCP, but may be slow to do so or, after the link was down, not do it again.
proc go_online() {
  let _ = ip("link", "set", "dev", "eth0", "up")?
  for _ in range(20) {
    return when is_online()?
    time.sleep(1s)
  }
  if "10.0.2.15" not in ip("addr", "show", "dev", "eth0")? { let _ = ip("addr", "add", "10.0.2.15/24", "dev", "eth0")? }
  let _ = ip("route", "add", "default", "via", "10.0.2.2", "dev", "eth0")?
}

proc shared_switch() -> Result[Str, Error] {
  let text = (run.text /usr/bin/volume).trim()
  if text.ends_with(" on") { "on" } else if text.ends_with(" muted") { "off" } else { fail f"the volume has no switch: {text}" }
}

# A program of the session notifies. A second notification right after another is refused, and the first stays.
proc notifications(here: Desk) -> Result[Bool, Error] {
  let socket = here.session.socket
  let text = "The build is done"
  desk.act(socket, ["spawn", NOTIFY, text])
  let said = desk.wait_notification(socket, text)?
  var ok = report("notify", said == text, said)
  let empty = env ({TINYLAND_CONTROL: f"{socket}"}) { run.capture --text $NOTIFY "" }?
  ok = report("notify-tells", empty.status.shell_code()? == 1 and empty.stderr.starts_with("notify: "), empty.stderr.trim()) and ok

  # A slow machine needs more than a second to start a program, so this one sends both.
  time.sleep(1s)
  let _ = desk.request(socket, {request: "notify", text})?
  let refused = match desk.request(socket, {request: "notify", text: "Too soon"}) {
    Ok(_) => "it was taken"
    Err(problem) => problem.message
  }
  ok = report("notify-refused", "less than a second old" in refused and desk.notification(socket)? == text, refused) and ok
  capture("bar-notified")
  let after = desk.wait_notification(socket, "")?
  report("notify-ends", after == "", after) and ok
}

proc status_bar(here: Desk) -> Result[Bool, Error] {
  let socket = here.session.socket
  let now = desk.desktop(socket)?
  let tile = now.windows[0].id
  let free_top = desk.window_of(now, tile)?.y
  var ok = report("bar-place", free_top == BAR_HEIGHT and [window for window in now.windows if window.app_id == BAR].is_empty(), f"the tile starts at {free_top} and the bar is not among the {now.windows.len()} windows")

  go_online()?
  capture("bar")
  ok = notifications(here)? and ok
  let sound = shared_switch()?
  input.chord(here.keyboard, [KEY_MUTE])
  capture("bar-muted")
  let muted = shared_switch()?
  input.chord(here.keyboard, [KEY_MUTE])
  time.sleep(1s)
  ok = report("bar-sound", sound == "on" and muted == "off" and shared_switch()? == "on", f"the mute key turns the sound from {sound} to {muted} and back") and ok
  let _ = ip("link", "set", "dev", "eth0", "down")?
  capture("bar-offline")
  go_online()?
  capture("bar-online")

  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_3])
  capture("bar-workspace")
  let compositor = desk.compositor()?
  guard let running = bar_process()? else { fail "the bar does not run" }
  let used = idle("with-bar", [compositor, running])?
  ok = report("bar-idle", used[1].wakeups <= IDLE_SECONDS / 5, f"{used[1].wakeups} wakeups in {IDLE_SECONDS} s") and ok
  capture("bar-later")

  process.kill(running, signal: "KILL")
  time.sleep(1s)
  let alone = desk.window_of(desk.desktop(socket)?, tile)?.y
  ok = report("bar-killed", alone == free_top - BAR_HEIGHT and desk.compositor()? == compositor and bar_process()? == null, f"the tile starts at {alone}") and ok
  capture("bar-gone")
  let _ = idle("without-bar", [compositor])?
  desk.act(socket, ["spawn", @BAR_COMMAND])
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_1])
  time.sleep(2s)
  let again = desk.window_of(desk.desktop(socket)?, tile)?.y
  ok = report("bar-started-again", again == free_top, f"the tile starts at {again}") and ok

  let still = open_still_page(here, "")?
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_M])
  capture("bar-fullscreen")
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_M])
  close_window(here, still)
  ok
}

proc set_password(name: Str, password: Str) {
  let shadow = p"/etc/shadow"
  let lines: List[Str] = collect {
    for line in shadow.read_text()?.lines() {
      let fields = line.split(":")
      yield if fields[0] == name { [name, applet.hash_password(password, "sha512")?, @fields[2..]].join(":") } else { line }
    }
  }
  shadow.write(f"{lines.join("\n")}\n")
}

proc refuses(socket: Path, action: List[Str], reason: Str) -> Bool {
  match desk.request(socket, {request: "run", action}) {
    Ok(_) => false
    Err(problem) => reason in problem.message
  }
}

proc lock(here: Desk) -> Result[Bool, Error] {
  let socket = here.session.socket
  let lock_chord = [KEY_LEFTMETA, KEY_LEFTSHIFT, KEY_ESC]
  let still = open_still_page(here, "#count")?
  var ok = report("lock-without-password", refuses(socket, ["lock"], "set a password first") and ! is_locked(socket)?, "refused for an account that never had a password")

  set_password("laputa", PASSWORD)
  let _ = open_launcher(here)?
  input.chord(here.keyboard, lock_chord)
  ok = report("lock-binding", becomes(socket, true, 5)?, "super+shift+esc") and ok
  time.sleep(1s)
  ok = report("lock-closes-launcher", [window for window in desk.desktop(socket)?.windows if window.app_id == LAUNCHER_APP].is_empty(), "it was open") and ok
  type_password(here)
  input.chord(here.keyboard, [KEY_ENTER])
  ok = report("lock-binding-unlocks", becomes(socket, false, 10)?, "with the password") and ok
  point(here, 40, 40)
  time.sleep(500ms)
  let locked = desk.request(socket, {request: "run", action: ["lock"]})
  ok = report("lock-action", locked is Ok(_) and is_locked(socket)?, "over the control socket") and ok
  time.sleep(1s)
  let before = desk.desktop(socket)?
  let kept = pictures(here.session.home)?
  capture("locked")
  type_password(here)
  capture("locked-typing")
  input.chord(here.keyboard, [KEY_ESC])
  for x in [10, 30, 50, 70] { point(here, x, 60) }
  input.send(here.tablet, [input.tap(BTN_LEFT, true)])
  input.send(here.tablet, [input.tap(BTN_LEFT, false)])
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_3])
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_ENTER])
  input.chord(here.keyboard, [KEY_LEFTSHIFT, KEY_ENTER])
  input.chord(here.keyboard, [KEY_SYSRQ])
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_V])
  time.sleep(8s)
  let after = desk.desktop(socket)?
  let titles = [desk.window_of(now, still)?.title for now in [before, after]]
  ok = report("lock-input", titles[0] == titles[1], titles.join(" -> ")) and ok
  ok = report("lock-bindings", is_locked(socket)? and after.workspace == before.workspace and after.windows.len() == before.windows.len() and pictures(here.session.home)? == kept, "workspace, terminal, launcher, screenshot") and ok
  let actions = [["exit"], ["spawn", "/bin/true"], ["screenshot", "output"], ["screenshot", "window"], ["close"], ["workspace", "3"], ["focus", "next"]]
  let accepted = [action.join(" ") for action in actions if ! refuses(socket, action, "the session is locked")]
  ok = report("lock-control", accepted.is_empty() and is_locked(socket)?, f"accepted: [{accepted.join(", ")}]") and ok

  let intruder = spawn process.command_argv(
    p"/usr/bin/su",
    ["su", "-p", "laputa", "-s", "/usr/bin/xsh", SCRIPT, "intrude"],
    env: {HOME: here.session.home, XDG_RUNTIME_DIR: here.session.runtime, WAYLAND_DISPLAY: "wayland-0", PATH: "/usr/local/bin:/usr/bin:/bin"},
  )?
  let opened = desk.wait_windows(socket, before.windows.len() + 1, "the new window did not map", 30)?
  let newcomer = [window.id for window in opened.windows if window.id != still][0]
  capture("locked-new-window")

  type_password(here)
  input.chord(here.keyboard, [KEY_A])
  input.chord(here.keyboard, [KEY_ENTER])
  time.sleep(3s)
  ok = report("lock-wrong-password", is_locked(socket)?, "one character too many") and ok
  capture("locked-refused")

  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTALT, KEY_F2])
  time.sleep(1s)
  ok = report("lock-vt-keys", is_locked(socket)?, "this seat follows no virtual console") and ok
  capture("locked-vt-keys")

  type_password(here)
  let entered = time.monotonic()?
  input.chord(here.keyboard, [KEY_ENTER])
  let opened_again = becomes(socket, false, 10)?
  ok = report("lock-right-password", opened_again, f"after {(time.monotonic()? - entered) / 1000000} ms") and ok
  let settled = desk.desktop(socket)?
  ok = report("lock-new-window-after", settled.focused == newcomer and desk.window_of(settled, newcomer)?.visible, "shown and focused once unlocked") and ok
  close_window(here, newcomer)
  let _ = process.wait_timeout([intruder], 10s)?
  focus(here, still)
  let quiet = desk.window_of(desk.desktop(socket)?, still)?.title
  input.chord(here.keyboard, [KEY_A])
  time.sleep(1s)
  let heard = desk.window_of(desk.desktop(socket)?, still)?.title
  ok = report("lock-input-after", heard != quiet, f"{quiet} -> {heard}") and ok
  close_window(here, still)
  ok
}

proc restarted(before: Int) -> Result[Int, Error] {
  for _ in range(150) {
    if let Ok(now) = desk.compositor() { return now when now != before }
    time.sleep(200ms)
  }

  fail "the compositor did not come back"
}

proc switch_terminals(here: Desk) -> Result[Bool, Error] {
  let away = fp"{here.session.runtime}/laputa-seat-disabled"
  let back = fp"{here.session.runtime}/laputa-seat-enabled"
  away.remove()
  back.remove()
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTALT, KEY_F2])
  desk.wait_file(away, "the virtual terminal did not switch", 10)
  capture("switched-away")
  input.chord(here.keyboard, [KEY_LEFTCTRL, KEY_LEFTALT, KEY_F1])
  desk.wait_file(back, "the virtual terminal did not switch back", 10)
  capture("locked-switched-back")
  is_locked(here.session.socket)
}

proc show_console(number: Int) {
  let screen = unix.open_fd(p"/dev/tty0", write: true)?
  defer unix.close_fd(screen)
  let _ = linux.ioctl(screen, linux.net_constants().VT_ACTIVATE, bytes.pack_le(number, 4)?, 0)?
}

# A compositor that doesn't answer for longer than the seat service waits gives up the seat late, and gets it back with its console.
proc switch_while_stopped(here: Desk, compositor: Int) -> Result[Bool, Error] {
  let away = fp"{here.session.runtime}/laputa-seat-disabled"
  let back = fp"{here.session.runtime}/laputa-seat-enabled"
  away.remove()
  back.remove()
  process.kill(compositor, signal: "STOP")
  let shown = show_console(2)
  time.sleep(7s)
  process.kill(compositor, signal: "CONT")
  shown?
  desk.wait_file(away, "the compositor did not give up the seat", 10)
  show_console(1)
  desk.wait_file(back, "the compositor did not get the seat back", 10)
  time.sleep(1s)
  is_locked(here.session.socket)
}

# The idle timeout, a seat that follows the virtual consoles, and a compositor that dies while locked. They need another compositor, so they come last.
proc restarts(here: Desk) -> Result[Bool, Error] {
  let socket = here.session.socket
  CONFIG.write(f"{CONFIG.read_text()?}lock-after 20\nbind super+3 workspace 4\n")
  SEAT_FOLLOWS.parent().mkdir()
  SEAT_FOLLOWS.write("")
  let first = desk.compositor()?
  for entry in process.list()? { process.kill(entry.pid, signal: "TERM") when "/usr/lib/laputa-seat/seat.xsh" in entry.argv }
  let second = restarted(first)?
  desk.wait_file(socket, "the desktop did not come back", 30)
  time.sleep(1s)
  var ok = report("idle-starts-unlocked", ! is_locked(socket)?, "after its seat was lost")
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_3])
  time.sleep(500ms)
  let changed = desk.desktop(socket)?.workspace
  input.chord(here.keyboard, [KEY_LEFTMETA, KEY_1])
  time.sleep(500ms)
  ok = report("changes-over-defaults", changed == 4 and desk.desktop(socket)?.workspace == 1, f"super+3 is changed and shows {changed}, super+1 is not") and ok
  let started = time.monotonic()?
  ok = report("idle-locks", becomes(socket, true, 40)?, f"after {(time.monotonic()? - started) / 1000000000} s") and ok
  capture("locked-idle")
  ok = report("lock-vt-switch", switch_terminals(here)?, "there and back") and ok
  ok = report("lock-vt-switch-late", switch_while_stopped(here, second)? and desk.compositor()? == second, "there and back with a compositor that answers late") and ok

  process.kill(second, signal: "KILL")
  let _ = restarted(second)?
  desk.wait_file(socket, "the desktop did not come back", 30)
  time.sleep(4s)
  ok = report("killed-comes-back-locked", is_locked(socket)?, "after SIGKILL") and ok
  capture("locked-restarted")
  type_password(here)
  input.chord(here.keyboard, [KEY_ENTER])
  ok = report("killed-unlocks", becomes(socket, false, 10)?, "with the password") and ok
  ok
}

# A program of the same user that opens a window while the session is locked.
proc intrude() {
  unix.exec(process.command_argv(fp"{TERMINAL}", ["xtty"]))
}

pure is_long(text: Str) -> Bool { text.byte_len() > 1000 }

# The program in the terminal that text is copied from. It copies a long text itself after Enter.
proc show() {
  let runtime = desk.session()?.runtime
  let text = fp"{runtime}/session-shown.txt".read_text()?
  let ready = fp"{runtime}/session-shown.ready"
  if is_long(text) {
    ready.write("waiting")
    let _ = unix.read_fd(0, 1)?
    io.write_stdout(f"\x1b]52;c;{bytes.from_text(text).base64()}\x07")
  } else {
    io.write_stdout(text)
    ready.write("shown")
  }
  io.flush_stdout()
  while true { time.sleep(60s) }
}

# The program in the terminal that text is pasted into. It takes a bracketed paste byte for byte and stops after its end, or after 20 seconds without one.
proc read() {
  let runtime = desk.session()?.runtime
  run /usr/bin/stty "raw" "-echo"
  io.write_stdout("\x1b[?2004h")
  io.flush_stdout()
  fp"{runtime}/session-read.ready".write("ready")
  var parts = []
  var tail = b""
  while ! tail.ends_with(b"\x1b[201~") {
    break when unix.poll_fd(0, ["readable"], timeout_ms: 20000)?.is_empty()
    let part = unix.read_fd(0, 65536)?
    break when part.is_empty()
    parts += [part]
    tail = bytes.concat([tail, part])
    tail = tail[tail.len() - 6..] when tail.len() > 6
  }

  let all = bytes.concat(parts)
  let start = b"\x1b[200~"
  let pasted = if all.starts_with(start) and all.ends_with(b"\x1b[201~") { all[start.len()..all.len() - 6] } else { b"" }
  let done = fp"{runtime}/session-read.part"
  done.write(f"{pasted.len()} {pasted.sha256().hex()}")
  done.rename(to: fp"{runtime}/session-read.txt")?
  while true { time.sleep(60s) }
}

# The two services of a Wi-Fi adapter. Both wait for one without being restarted.
proc wifi_services() -> Result[List[Int], Error] {
  [entry.pid for entry in process.list()? if entry.command == "wpa_supplicant" or "/usr/lib/laputa/when-link.xsh" in (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy().split("\0")] |> sort
}

# This machine has no Wi-Fi adapter.
proc without_wifi(before: List[Int]) -> Result[Bool, Error] {
  let output = p"/run/session-wifi.txt"
  let status = process.run(process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", "/usr/bin/wifi"], env: {HOME: "/home/laputa", PATH: "/usr/bin:/bin"}, stdout: output, stderr: output))?
  let said = output.read_text()?.trim().replace("\n", with: " | ")
  let ok = report("wifi-no-adapter", status.shell_code()? == 1 and "this machine has no Wi-Fi adapter" in said, said)
  let now = wifi_services()?
  report("wifi-services-wait", now.len() == 2 and now == before, f"{before.len()} processes at the start and {now.len()} at the end, the same ones: {now == before}") and ok
}

proc supervise() -> Result[Bool, Error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  let started = desk.compositor()?
  let _ = desk.wait_windows(session.socket, 1, "the session did not start with one terminal", 60)?
  let here = {session, keyboard: input.open_device("QEMU Virtio Keyboard")?, tablet: input.open_device("QEMU Virtio Tablet")?}
  let waiting = wifi_services()?
  let clipboard_ok = clipboard(here)?
  let downloads_ok = downloads(here)?
  let screenshots_ok = screenshots(here)?
  let launcher_ok = launcher(here)?
  let bar_ok = status_bar(here)?
  let lock_ok = lock(here)?
  let wifi_ok = without_wifi(waiting)?
  guard desk.compositor()? == started else { fail "the compositor was restarted" }
  let restarts_ok = restarts(here)?
  clipboard_ok and downloads_ok and screenshots_ok and launcher_ok and bar_ok and lock_ok and wifi_ok and restarts_ok
}

# What the first start of an installed system shows. Its password came from the installer, which was told PASSWORD.
proc installed() -> Result[Bool, Error] {
  let current = desk.session()?
  desk.wait_file(current.socket, "the desktop did not start", 90)
  let here = {session: current, keyboard: input.open_device("QEMU Virtio Keyboard")?, tablet: input.open_device("QEMU Virtio Tablet")?}
  var ok = report("installed-starts-locked", becomes(current.socket, true, 30)?, "before anything was typed")
  time.sleep(3s)
  input.chord(here.keyboard, [KEY_A])
  input.chord(here.keyboard, [KEY_ENTER])
  time.sleep(3s)
  ok = report("installed-stays-locked", is_locked(current.socket)?, "after a wrong password") and ok
  # The broker delays a wrong answer for two seconds. Tinyland ignores Enter for another second after receiving it.
  time.sleep(2s)
  type_password(here)
  input.chord(here.keyboard, [KEY_ENTER])
  ok = report("installed-unlocks", becomes(current.socket, false, 10)?, "with the password") and ok
  let opened = desk.wait_windows(current.socket, 1, "the session did not start with one terminal", 60)?
  report("installed-desktop", opened.windows[0].visible, "one terminal is shown") and ok
}

proc finish(outcome: Result[Bool, Error]) {
  match outcome {
    Ok(true) => desk.say("LAPUTA_SESSION_OK")
    Ok(false) => desk.say("LAPUTA_SESSION_FAILED a check failed")
    Err(problem) => {
      if let Ok(text) = DESKTOP_LOG.read_text() {
        let lines = text.lines()
        desk.say((if lines.len() > 40 { lines[lines.len() - 40..] } else { lines }).join("\n"))
      }
      desk.say(f"LAPUTA_SESSION_FAILED {problem.message}")
    }
  }
}

proc main(...argv: List[Str]) [fs, process, env, net, time, io, error] {
  match argv {
    ["show"] => show()
    ["read"] => read()
    ["intrude"] => intrude()
    ["installed"] => finish(installed())
    [] => finish(supervise())
    else => { fail "usage: qemu-workstation-session [show|read|intrude|installed]" }
  }
}
main(@args)
