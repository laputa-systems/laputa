#!/usr/bin/xsh
##! The terminal drill inside a Workstation guest, as root: tests/integration/workstation_terminal.xsh starts it.
##! Keys go through the guest's own keyboard. What a person does runs as the desktop user.
use drill-guest as guest
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const DRILL = p"/usr/lib/laputa-drill"
const SCRIPT = "/usr/lib/laputa-drill/drill.xsh"
const HOME = p"/home/laputa"
const SETTINGS = p"/home/laputa/.config/ghostty"
const TERMINAL = "ghostty-custom"
const COMMITS = 60
const KEY_ENTER = 28
const KEY_LEFTMETA = 125
const KEYS: Map[Int] = {
  a: 30, b: 48, c: 46, d: 32, e: 18, f: 33, g: 34, h: 35, i: 23, j: 36, k: 37, l: 38, m: 50,
  n: 49, o: 24, p: 25, q: 16, r: 19, s: 31, t: 20, u: 22, v: 47, w: 17, x: 45, y: 21, z: 44, " ": 57,
}

const PAGE = """<!doctype html>
<title>loading</title>
<body style="background: rgb(51, 204, 102)">
<script>
// (module (memory 1) (func (export "f") (result i32) i32.const 2147483640 i32.load)), whose load the renderer catches as a fault of the processor.
const code = new Uint8Array([0,97,115,109,1,0,0,0,1,5,1,96,0,1,127,3,2,1,0,5,3,1,0,1,7,5,1,1,102,0,0,10,13,1,11,0,65,248,255,255,255,7,40,2,0,11]);
WebAssembly.instantiate(code).then(
  made => { try { made.instance.exports.f(); document.title = 'no trap'; } catch (problem) { document.title = 'trapped ' + problem.name; } },
  problem => { document.title = 'broken ' + problem.message; });
</script>
"""

type Running = {pid: Int, parent: Int, name: Str, argv: List[Str]}

proc running() -> Result[List[Running], Error] {
  collect {
    for entry in process.list()? {
      continue when entry.status == "Z"
      let words = (fp"/proc/{entry.pid}/cmdline".read_bytes() ?? b"").decode_lossy().split("\0")
      yield Running(pid: entry.pid, parent: entry.parent_pid, name: entry.command, argv: words[..words.len() - 1]) when words.len() > 1
    }
  }
}

proc shells() -> Result[List[Str], Error] {
  [f"{one.pid} {one.argv.join(" ")}" for one in running()? if one.argv[0].split("/")[-1..][0] in ["sh", "-sh", "epsh"]]
}

proc children(pid: Int) -> Result[List[Running], Error] {
  [one for one in running()? if one.parent == pid]
}

proc type_line(keyboard: Int, text: Str) {
  for letter in text {
    input.chord(keyboard, [KEYS.get(letter)?])
    time.sleep(30ms)
  }
  input.chord(keyboard, [KEY_ENTER])
}

proc pager() -> Result[Running?, Error] {
  for one in running()? {
    return one when one.argv.len() > 1 and one.argv[1] == "/usr/bin/less"
  }
  null
}

proc wait_pager(present: Bool) -> Result[Running?, Error] {
  for _ in range(100) {
    let now = pager()?
    return now when (now != null) == present
    time.sleep(100ms)
  }
  fail f"the pager is {if present { "not there" } else { "still there" }}"
}

proc private_kib(pid: Int) -> Result[Str, Error] {
  [line for line in fp"/proc/{pid}/smaps_rollup".read_lines()? if line.starts_with("Pss:") or line.starts_with("Private_")].join(" ").words().join(" ")
}

# Type COMMAND, whose program STARTER must start the pager on the terminal, look at it, page and leave.
proc paged(session: desk.Session, keyboard: Int, name: Str, command: Str, starter: Str) {
  type_line(keyboard, command)
  guard let shown = wait_pager(true)? else { fail "no pager" }
  time.sleep(1s)
  let parent = [one for one in running()? if one.pid == shown.parent]
  guest.expect(f"{name}-pager", ! parent.is_empty() and parent[0].name == starter, f"started by {[one.name for one in parent].join(" ")}: {shown.argv.join(" ")}; {private_kib(shown.pid)?}")
  guest.expect(f"{name}-no-shell", shells()?.is_empty(), shells()?.join(", "))
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {name}")
  time.sleep(2s)
  input.chord(keyboard, [57])
  time.sleep(500ms)
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {name}-second")
  time.sleep(2s)
  input.chord(keyboard, [KEYS.get("q")?])
  let _ = wait_pager(false)?
  time.sleep(500ms)
  desk.say(f"LAPUTA_PROOF_SCREENSHOT {name}-left")
  time.sleep(2s)
  guest.expect(f"{name}-left", desk.desktop(session.socket)?.windows.len() == 2, "the terminal is still open")
}

proc terminals() -> Result[List[Running], Error] {
  [one for one in running()? if one.name == TERMINAL]
}

proc open_terminal(session: desk.Session, keyboard: Int) -> Result[Running, Error] {
  let before = [one.pid for one in terminals()?]
  let count = desk.desktop(session.socket)?.windows.len()
  let started = time.monotonic()?
  input.chord(keyboard, [KEY_LEFTMETA, KEY_ENTER])
  let _ = desk.wait_windows(session.socket, count + 1, "no terminal opened", 30)?
  desk.say(f"LAPUTA_DRILL_CHECK terminal-window ok: {(time.monotonic()? - started) / 1000000} ms after the keys")
  time.sleep(2s)
  [one for one in terminals()? if one.pid not in before][0]
}

proc close_window(session: desk.Session, left: Int) {
  desk.act(session.socket, ["close"])
  let _ = desk.wait_windows(session.socket, left, "a window did not close", 30)?
}

proc prove_shells(session: desk.Session, keyboard: Int) {
  let first = terminals()?
  guest.expect("first-terminal", first.len() == 1 and [one.argv[0] for one in children(first[0].pid)?] == ["/bin/xshi"], f"{[one.argv.join(" ") for one in first].join(", ")} runs {[one.argv.join(" ") for one in children(first[0].pid)?].join(", ")}")
  guest.expect("first-no-shell", shells()?.is_empty(), shells()?.join(", "))
  let environment = fp"/proc/{first[0].pid}/environ".read_bytes()?.decode_lossy().split("\0")
  guest.expect("pager-named", "PAGER=less" in environment, "for gh and other programs that ask the environment")

  let chosen = guest.as_user([SCRIPT, "choose"])?
  guest.expect("settings", chosen.code == 0, chosen.said)
  let mine = open_terminal(session, keyboard)?
  guest.expect("own-command", [one for one in children(mine.pid)? if "chosen" in one.argv].len() == 1, "a command in the user's settings replaces the shell")
  close_window(session, 1)

  # A command that doesn't exist, and then a shell that doesn't exist, still leave a terminal.
  let broken = guest.as_user([SCRIPT, "break"])?
  guest.expect("broken-settings", broken.code == 0, broken.said)
  let known = [one.pid for one in terminals()?]
  let entry = [line for line in p"/usr/share/applications/plain-terminal.desktop".read_lines()? if line.starts_with("Exec=")][0][5..]
  desk.act(session.socket, ["spawn", @entry.words()])
  let _ = desk.wait_windows(session.socket, 2, "the plain terminal did not open", 30)?
  time.sleep(2s)
  let plain = [one for one in terminals()? if one.pid not in known][0]
  let running_plain = [one.argv.join(" ") for one in children(plain.pid)?]
  guest.expect("plain-terminal", running_plain == ["/bin/xshi --no-config"], running_plain.join(", "))
  close_window(session, 1)
  SETTINGS.remove()

  let accounts = p"/etc/passwd"
  let before = accounts.read_text()?
  accounts.write(before.replace(":/home/laputa:/bin/xshi", with: ":/home/laputa:/usr/bin/zsh"))
  let instead = open_terminal(session, keyboard)?
  accounts.write(before)
  let shells_instead = [one.argv.join(" ") for one in children(instead.pid)?]
  guest.expect("other-shell", shells_instead == ["/bin/xshi"], shells_instead.join(", "))
  desk.say("LAPUTA_PROOF_SCREENSHOT other-shell")
  time.sleep(2s)
  close_window(session, 1)
}

proc prove_pager(session: desk.Session, keyboard: Int) {
  fp"{DRILL}/mandoc".copy(to: p"/usr/bin/man")
  p"/usr/bin/man".chmod(0o755)
  let pages = p"/usr/share/man/man1"
  pages.mkdir()
  fp"{DRILL}/mandoc.1".copy(to: fp"{pages}/mandoc.1")
  fp"{pages}/mandoc.1".chmod(0o644)
  let prepared = guest.as_user([SCRIPT, "commits"])?
  guest.expect("commits", prepared.code == 0, prepared.said)

  let _ = open_terminal(session, keyboard)?
  paged(session, keyboard, "man", "man mandoc", "man")
  paged(session, keyboard, "git-log", "git log", "git")
  close_window(session, 1)
}

proc prove_browser(session: desk.Session) {
  let page = fp"{session.runtime}/trap.html"
  page.write(PAGE, mode: 0o644)
  desk.act(session.socket, ["spawn", desk.BROWSER, f"file://{page}"])
  let window = [one for one in desk.wait_windows(session.socket, 2, "no browser opened", 120)?.windows if "ghostty" not in one.app_id][0]
  let titled = desk.wait_title(session.socket, window.id, "trapped RuntimeError", 60)?
  guest.expect("wasm-trap", titled.title.starts_with("trapped RuntimeError"), titled.title)
  let audit = guest.as_user(["/usr/lib/laputa/browser-audit.xsh", "processes"])?
  guest.expect("sandbox", audit.code == 0, audit.said)
  guest.expect("browser-no-shell", shells()?.is_empty(), shells()?.join(", "))
  desk.say("LAPUTA_PROOF_SCREENSHOT browser")
  time.sleep(3s)

  close_window(session, 1)
}

proc drill() -> Result[Unit, Error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 90)
  let _ = desk.wait_windows(session.socket, 1, "the session did not start with one terminal", 60)?
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  defer unix.close_fd(keyboard)
  time.sleep(3s)
  if guest.is_locked(session) { guest.unlock(session, keyboard) }
  prove_shells(session, keyboard)
  prove_pager(session, keyboard)
  prove_browser(session)
}

proc make_commits() {
  run git "init" "-q" $HOME
  for index in range(COMMITS) {
    run git "-C" $HOME "-c" "user.name=drill" "-c" "user.email=drill@localhost" commit "-q" "--allow-empty" "-m" f"commit number {index}"
  }
}

proc choose() {
  SETTINGS.mkdir()
  fp"{SETTINGS}/config".write(f"command = direct:/usr/bin/xsh {SCRIPT} chosen\n")
}

proc break_settings() {
  SETTINGS.mkdir()
  fp"{SETTINGS}/config".write("command = direct:/usr/bin/zsh\n")
}

proc main(...argv: List[Str]) [fs, process, env, net, time, io, error] {
  match argv {
    ["commits"] => make_commits()
    ["choose"] => choose()
    ["break"] => break_settings()
    ["chosen"] => time.sleep(1h)
    else => guest.finish(drill())
  }
}
