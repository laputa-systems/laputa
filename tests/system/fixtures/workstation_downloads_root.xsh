##! Give files and folders to the `xdg-open` that only the Workstation's browser has, in a small root at ROOT. The browser, the terminal and `notify` are programs there that write down how they were started. Prints what each start came to.
const OPENERS = "/usr/lib/laputa/browser-bin"
const HOME = "/home/laputa/Downloads"
const NOTE = p"/run/note.json"
type Note = {program: Str, argv: List[Str], directory: Str, path: Str, opener: Str, leads: Bool}

type Opened = {asked: Str, code: Int, said: Str, note: Note?}

# Every program ends after its note, so there is one note for each start.
proc open(argv: List[Str]) -> Result[Opened, Error] {
  let ran = process.capture(process.command_argv(fp"{OPENERS}/xdg-open", ["xdg-open", @argv], cwd: p"/drive", env: {PATH: f"{OPENERS}:/usr/bin:/bin"}, stdin: b"", timeout: 20s))?
  let code = ran.status.shell_code()?
  var note: Note? = null
  for _ in range(100) {
    if NOTE.exists() {
      note = json.read(NOTE)?.require(Note)?
      NOTE.remove()
      break
    }
    break when code != 0
    time.sleep(50ms)
  }
  Opened(asked: argv.join(" "), code:, said: f"{ran.stdout as Str}{ran.stderr as Str}", note:)
}

cli main(root: Path) [fs, process, time, io, error] {
  let checkout = fs.cwd()?
  for name in ["usr/bin", f"usr/lib/laputa/browser-bin", "etc", "run", "proc", "dev", "drive", "home/laputa/Downloads"] { fp"{root}/{name}".mkdir() }
  linux.mount(b"/proc", fp"{root}/proc", options: ["bind", "rec"])
  fp"{root}/dev/null".write("")
  linux.mount(b"/dev/null", fp"{root}/dev/null", options: ["bind"])
  fp"{root}/dev/dri".mkdir()
  for number in [128, 129] {
    fp"{root}/dev/dri/renderD{number}".write("")
    let device = fp"{root}/sys/class/drm/renderD{number}/device/virtio{number}"
    device.mkdir()
    (device / "features").write(if number == 129 { "1" } else { "0" })
  }
  fp"{root}/bin".symlink(to: p"usr/bin")
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  for name in ["usr/bin/xdg-open", "usr/lib/laputa/browser-bin/xdg-open", "usr/lib/laputa/browser.xsh"] {
    fp"{checkout}/profiles/qemu-workstation/{name}".resolve()?.copy(to: fp"{root}/{name}")
  }
  fp"{root}/etc/passwd".write("laputa:x:1000:1000::/home/laputa:/bin/xshi\n")
  # The browser's own start is the real one, down to the program that it starts.
  for program in ["usr/bin/chromium", "usr/bin/notify", "usr/lib/laputa/terminal.xsh"] {
    fp"{root}/{program}".write(r"""#!/bin/xsh
proc main(...argv: List[Str]) [fs, process, env, error] {
  # The fields after the program's name, which ends with the last parenthesis: state, parent, group, session.
  let status = p"/proc/self/stat".read_text()?.split(") ")[-1].split(" ")
  let pid = p"/proc/self".readlink()?.name.parse_int()?
  let opener = process.which("xdg-open")?.display()
  p"/run/half".write(json.encode({program: "PROGRAM", argv, directory: fs.cwd()?.display(), path: env.get("PATH")?, opener, leads: status[3].parse_int()? == pid})?)
  p"/run/half".rename(to: p"/run/note.json")
}
""".replace("PROGRAM", with: program), mode: 0o755)
  }
  linux.chroot(root)
  cd (p"/") {
    let odd = " a'b\"c$(touch ran)`touch ran`;%41#?&\\\n-e"
    let long = ["\u{e4}" for _ in range(125)].join("")
    let program = "#!/bin/xsh\np\"/run/ran\".write(\"\")\n"
    for name in ["a.pdf", "a.png", "a.jpg", "a.jpeg", "a.gif", "a.webp", "a.avif", "a.bmp", "a.txt", "a.log", "a.md", "A.PDF", "-a.txt", f"{odd}.txt", "a.html.txt", "a.zip", "a.html", "a.svg", "a.xhtml", "a.txt.sh", "a.txt\n", "txt", "a", "a.desktop", "\u{202e}txt.exe", f"{long}.zip"] {
      fp"{HOME}/{name}".write(program, mode: 0o755)
    }
    fp"{HOME}/shown.zip".symlink(to: p"a.pdf")
    fp"{HOME}/hidden.pdf".symlink(to: p"a.html")
    fp"{HOME}/device.txt".symlink(to: p"/dev/null")
    fp"{HOME}/gone.txt".symlink(to: p"nothing")
    fs.mkfifo(fp"{HOME}/pipe.txt", 0o600)
    for name in ["folder.txt", "-folder", odd] { fp"{HOME}/{name}".mkdir() }
    fp"{HOME}/away".symlink(to: p"/drive")
    let shown = [open([f"{HOME}/{name}"])? for name in ["a.pdf", "a.png", "a.jpg", "a.jpeg", "a.gif", "a.webp", "a.avif", "a.bmp", "a.txt", "a.log", "a.md", "A.PDF", "-a.txt", f"{odd}.txt", "a.html.txt", "shown.zip"]]
    let told = [open([f"{HOME}/{name}"])? for name in ["a.zip", "a.html", "a.svg", "a.xhtml", "a.txt.sh", "a.txt\n", "txt", "a", "a.desktop", "hidden.pdf", "device.txt", "pipe.txt", "\u{202e}txt.exe", f"{long}.zip", "gone.txt", "never.pdf"]]
    let folders = [open([f"{HOME}/{name}"])? for name in ["", "folder.txt", "-folder", odd, "away"]]
    let passed_on = [open(argv)? for argv in [[], ["mailto:a@example.org"], ["a.txt"], ["file:///etc/passwd"], ["https://example.org/"], [f"{HOME}/a.txt", f"{HOME}/a.txt"]]]
    # A name that is not UTF-8 never reaches the script.
    let garbled = process.capture(process.command_argv(p"/usr/bin/xsh", [p"xsh", fp"{OPENERS}/xdg-open", b"/home/laputa/Downloads/\xff.txt" as Path], timeout: 20s))?.status.shell_code()?
    # What a file here writes when anything runs it, and what the names write when a shell reads them.
    let ran = [place for place in ["/run", "/", "/drive", HOME, f"{HOME}/{odd}"] if fp"{place}/ran".exists()?]
    print (json.encode({odd, long, shown, told, folders, passed_on, garbled, ran})?)
  }
}
