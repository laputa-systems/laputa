##! Give addresses to the Workstation's `xdg-open` in a small root at ROOT, where the browser is a program that writes down how it was started and then stays. Prints what came of each start.
const OPEN = "/usr/bin/xdg-open"
const BROWSER = "/usr/lib/laputa/browser.xsh"
const NOTE = p"/run/browser.json"

type Ran = {said: Str, code: Int}

type Browser = {argv: List[Str], pid: Int, session: Int, group: Int, directory: Str, files: List[Str]}

type Refused = {argv: List[Str], code: Int, said: Str}

# Run `xdg-open`. It must end by itself while the browser stays, and let go of its output, which is a pipe here as Ghostty's is.
proc open(argv: List[Str]) -> Result[Ran, Error] {
  finish(process.command_argv(p"/usr/bin/xsh", ["xsh", OPEN, @argv], cwd: p"/drive", stdin: b"", timeout: 20s))
}

proc finish(command: Command) -> Result[Ran, Error] {
  let ran = process.capture(command)?
  Ran(f"{ran.stdout as Str}{ran.stderr as Str}", ran.status.shell_code()?)
}

proc browser() -> Result[Browser, Error] {
  for _ in range(200) {
    return json.read(NOTE)?.require() when NOTE.exists()
    time.sleep(50ms)
  }
  fail "no browser started"
}

proc close(running: Browser) {
  process.kill(running.pid, signal: "KILL")
  NOTE.remove()
}

cli main(root: Path) [fs, process, time, io, error] {
  let checkout = fs.cwd()?
  for name in ["usr/bin", "usr/lib/laputa", "run", "proc", "dev", "drive"] { fp"{root}/{name}".mkdir() }
  linux.mount(b"/proc", fp"{root}/proc", options: ["bind", "rec"])
  linux.mount(b"/dev", fp"{root}/dev", options: ["bind", "rec"])
  fp"{root}/bin".symlink(to: p"usr/bin")
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  fp"{checkout}/profiles/qemu-workstation{OPEN}".copy(to: fp"{root}{OPEN}")
  fp"{root}{BROWSER}".write(r"""#!/bin/xsh
proc main(...argv: List[Str]) [fs, process, time, error] {
  # The fields after the program's name, which ends with the last parenthesis: state, parent, group, session.
  let status = p"/proc/self/stat".read_text()?.split(") ")[-1].split(" ")
  let pid = p"/proc/self".readlink()?.name.parse_int()?
  let files = [fp"/proc/self/fd/{fd}".readlink()?.display() for fd in [0, 1, 2]]
  let note = {argv, pid, session: status[3].parse_int()?, group: status[2].parse_int()?, directory: fs.cwd()?.display(), files}
  p"/run/half".write(json.encode(note)?)
  p"/run/half".rename(to: p"/run/browser.json")
  time.sleep(60s)
}
""", mode: 0o755)
  # A terminal leads a session, opens the address as Ghostty does, and is then closed with everything in its group.
  fp"{root}/terminal".write(r"""proc main(address: Str) [fs, process, time, error] {
  let _ = process.run(process.command_argv(p"/usr/bin/xdg-open", ["xdg-open", address]))?
  p"/run/opened".write("")
  time.sleep(60s)
}
""")
  fp"{root}/drive/note.txt".write("")
  linux.chroot(root)
  cd (p"/") {
    var refused: List[Refused] = []
    let long = f"https://example.org/{["a" for _ in range(8192)].join("")}"
    for argv in [
      [],
      [""],
      ["https://example.org", "https://example.org"],
      ["--version"],
      ["--load-extension=/tmp/x"],
      ["-https://example.org"],
      ["file:///etc/passwd"],
      ["/etc/hostname"],
      ["/drive"],
      ["/drive/note.txt"],
      ["file:///drive/note.txt"],
      ["example.org"],
      ["javascript:alert(1)"],
      ["data:text/html,x"],
      ["chrome://settings"],
      ["mailto:a@example.org"],
      ["view-source:https://example.org"],
      [" https://example.org"],
      ["https://"],
      ["https:example.org"],
      ["httpss://example.org"],
      ["https://example.org/a b"],
      ["https://example.org\n"],
      ["https://example.org/\u{1b}[31m"],
      ["https://example.org/\u{7f}"],
      [long],
      # Fewer characters than the limit, and more bytes.
      [f"https://example.org/{["\u{e4}" for _ in range(4096)].join("")}"],
      # Control characters, white space, and marks for the direction of text, first and last of each range.
      @[[f"https://example.org/{mark}x"] for mark in ["\u{80}", "\u{85}", "\u{9f}", "\u{a0}", "\u{1680}", "\u{2000}", "\u{200a}", "\u{2028}", "\u{2029}", "\u{202f}", "\u{205f}", "\u{3000}", "\u{61c}", "\u{200e}", "\u{200f}", "\u{202a}", "\u{202e}", "\u{2066}", "\u{2069}", "\u{1f}", "\t", "\r", "\u{b}"]],
    ] {
      let ran = open(argv)?
      refused = [@refused, Refused(argv:, ...ran)]
    }
    let garbled = finish(process.command_argv(p"/usr/bin/xsh", [p"xsh", fp"{OPEN}", b"https://example.org/\xff" as Path]))?
    # Far longer than a browser took to write its note below.
    time.sleep(1s)
    guard ! NOTE.exists() else { fail f"a refused address started a browser: {NOTE.read_text()?}" }
    var opened: List[Browser] = []
    for address in ["https://example.org", "http://127.0.0.1:8000/?a=1&b=%20#c", "HTTPS://Example.org/Path", "https://a/$(x)`y`;'\"\\*", "https://ex\u{e4}mple.org", "https://de.wikipedia.org/wiki/Z\u{fc}rich", long.byte_slice(0, 8192)] {
      let ran = open([address])?
      guard ran.code == 0 and ran.said == "" else { fail f"{address} ended with {ran.code}: {ran.said}" }
      let running = browser()?
      opened = [@opened, running]
      close(running)
    }
    let terminal = spawn process.command_argv(p"/usr/bin/xsh", ["xsh", "/terminal", "--", "https://example.org"], new_session: true)?
    let running = browser()?
    while ! p"/run/opened".exists() { time.sleep(50ms) }
    process.kill_group(terminal.pid, signal: "KILL")
    let _ = wait terminal
    time.sleep(200ms)
    let survived = fp"/proc/{running.pid}/cwd".readlink() is Ok(_)
    close(running)
    fp"{BROWSER}".remove()
    let missing = open(["https://example.org"])?
    print (json.encode({refused, opened, survived, garbled, missing})?)
  }
}
