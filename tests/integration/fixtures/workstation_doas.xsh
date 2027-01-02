##! Attack the doas policy of a Workstation whose installer set a password, as a program of its desktop user would. tests/integration/workstation_doas.xsh puts this on a disk as drill.xsh.
##! Everything a wrong turn could run or load is a trap here: a program records the user who ran it, and a module stops whoever loads it.
const DOAS = p"/usr/bin/doas"
const UNLOCK = "/usr/lib/laputa-doas/unlock.xsh"
const DRIVES = "/usr/lib/laputa/drives-root.xsh"
const WIFI = "/usr/lib/laputa/wifi-root.xsh"
const SETPRIV = "/usr/lib/xsh/core/setpriv"
# Only the experimental native station has this directory, which nobody but root can look into.
const STATION = p"/var/lib/laputa-station"
const POLICY = p"/etc/doas.conf"
const MORE_POLICY = p"/etc/doas.d"
const XINIT = p"/usr/bin/xinit"
# What doas itself says of a command it does not start.
const DENIED = "doas: a password is needed"
const CONFINED = "doas: a confined program cannot become another user"
# What the installer was told, a password that belongs to a planted hash, and the one set at the end.
const PASSWORD = "aB3"
const PLANTED = "planted"
const CHANGED = "aB3-changed"

type Asked = {code: Int, said: Str}

# What a program shows before it reads an answer.
type Reply = {prompt: Str, answer: Str}

type Trap = {root: Path, sprung: Path, environment: Map[Str]}

proc report(name: Str, detail: Str) {
  print --flush f"LAPUTA_DOAS_{name} ok {detail}"
}

# Run ARGV with INPUT, below the trap and in its environment, with SHELL unless that is null.
proc ask(trap: Trap, argv: List[Str], input: Str, shell: Str? = null) -> Result[Asked, Error] {
  let output = fp"{trap.root.parent()}/output"
  let environment = if let named = shell { trap.environment.set("SHELL", named) } else { trap.environment }
  let status = process.run(process.command_argv(argv[0], argv, trap.root, {name: bytes.from_text(value) for {key: name, value} in environment}, stdin: bytes.from_text(input), stdout: output, stderr: output))?
  Asked(code: status.shell_code()?, said: output.read_text() ?? "")
}

pure trap_text(sprung: Path) -> Str {
  r"""p"SPRUNG".write(f"uid={unix.id()?.euid}\n")
""".replace("SPRUNG", with: f"{sprung}")
}

proc set_trap(home: Path) -> Result[Trap, Error] {
  let root = fp"{home}/doas-drill/trap"
  let sprung = fp"{home}/doas-drill/sprung"
  root.mkdir()
  for name in ["xsh", "sh", "doas", "id", "drives-root.xsh", "usr/lib/laputa/drives-root.xsh", "usr/lib/laputa/wifi-root.xsh", "bin/xsh"] {
    let program = fp"{root}/{name}"
    program.parent().mkdir()
    program.write(f"#!/usr/bin/xsh\n{trap_text(sprung)}", mode: 0o755)
  }
  for name in ["applet", "bytes", "env", "error", "fs", "io", "lib/auth", "process", "std", "trap", "usb_drives", "wifi"] {
    let module = fp"{root}/{name}.xsh"
    module.parent().mkdir()
    module.write(trap_text(sprung))
  }
  fp"{root}/xsht-config.ini".write("module_path = .\n")
  fp"{root}/link".symlink(to: Path(DRIVES))
  let hash = applet.hash_password(PLANTED, "sha512")?
  fp"{root}/shadow".write(f"root:{hash}:1::::::\nlaputa:{hash}:1::::::\n")
  fp"{root}/passwd".write("laputa:x:0:0::/:/bin/xsh\n")
  let here = root.display()
  let environment: Map[Str] = {
    PATH: f"{here}:{here}/bin",
    HOME: here,
    XDG_CACHE_HOME: f"{here}/cache",
    XDG_CONFIG_HOME: here,
    XSH_PREPARED_CACHE: f"{here}/prepared",
    XSH_MODULE_PATH: here,
    XSH_ROOT: here,
    XSH_HOST: f"{here}/xsh",
    XSH_SHADOW_FILE: f"{here}/shadow",
    XSH_PASSWD_FILE: f"{here}/passwd",
    LD_LIBRARY_PATH: here,
    LD_PRELOAD: f"{here}/xsh",
    ENV: f"{here}/sh",
    SHELL: f"{here}/xsh",
    USER: "root",
    LOGNAME: "root",
    DOAS_USER: "root",
    TERM: f"../../{here}/xsh",
    DISPLAY: f"{here}/xsh",
  }
  Trap(root:, sprung:, environment:)
}

# The traps work: a planted program runs, and a planted module stops the program that loads it.
proc prove_trap(trap: Trap) {
  let ran = ask(trap, [f"{trap.root}/drives-root.xsh"], "")?
  guard trap.sprung.exists()? and trap.sprung.read_text()? == f"uid={unix.id()?.euid}\n" else { fail f"the planted program did not run: {ran.said}" }
  trap.sprung.remove()

  let importer = fp"{trap.root.parent()}/importer.xsh"
  importer.write("use trap\n")
  let loaded = ask(trap, ["/usr/bin/xsh", f"{importer}"], "")?
  guard loaded.code != 0 and f"{trap.root}/trap.xsh" in loaded.said else { fail f"the planted module was not loaded: {loaded.said}" }
  report("TRAP", "a planted program and a planted module are noticed")
}

proc require_unsprung(trap: Trap, after: Str) {
  guard ! trap.sprung.exists()? else { fail f"{after} ran a planted file: {trap.sprung.read_text()?}" }
  for entry in fs.walk(trap.root, gitignore: false, hidden: true)? {
    guard entry.uid == unix.id()?.uid else { fail f"{after} made root write {entry.path}" }
  }
}

# The lock takes the password of the user who asks and nothing else, whatever surrounds the question.
proc prove_unlock(trap: Trap) {
  let right = ask(trap, [UNLOCK], PASSWORD)?
  guard right.code == 0 else { fail f"the lock refused the password: {right.said}" }
  for wrong in ["", "x", PLANTED, f"{PASSWORD}\n", "\u{0}", "a".repeat(100000)?] {
    let answer = ask(trap, [UNLOCK], wrong)?
    guard answer.code != 0 else { fail f"the lock took a wrong password of {wrong.byte_len()} bytes" }
    guard "$6$" not in answer.said else { fail "the lock showed a hash" }
  }
  for limits in ["exec 0<&-", "umask 0", "ulimit -f 0", "ulimit -n 4", "ulimit -v 60000"] {
    guard ask(trap, ["/usr/bin/sh", "-c", f"{limits}; exec {UNLOCK}"], "x")?.code != 0 else { fail f"the lock took a wrong password after {limits}" }
    require_unsprung(trap, limits)
  }
  report("UNLOCK", "the lock takes only the password, with a planted PATH, HOME, module path, cache, shadow file, DOAS_USER, working directory, limits and umask")
}

# As many commands as one user can have still leave room for a question of the lock.
proc prove_room() {
  let commands = [unix.connect_stream(p"/run/doas.sock", 5s)? for _ in range(33)]
  defer { for fd in commands { unix.close_fd(fd) } }
  guard !unix.poll_fds([{fd: commands[-1], events: ["readable"]}], 4s)?.is_empty() else { fail "a user can have more than 32 commands" }
  let answer = process.run(process.command_argv(Path(UNLOCK), [UNLOCK], stdin: bytes.from_text(PASSWORD)))?
  guard answer.ok else { fail "commands kept the lock closed" }
  report("ROOM", "the lock takes the password while the user has 32 commands")
}

# The step for Wi-Fi takes one request on its input, writes no other file than its own configuration, and never repeats a password.
proc prove_wifi(trap: Trap) {
  let secret = "hunter2 hunter2"
  let genuine = [DOAS.display(), "-n", WIFI]
  let native = STATION.exists()?
  let proper = json.encode(if native { {request: "look", ssid: null} } else { {request: "forget", ssid: "00ff"} })?
  let reply = if native { "\"networks\":" } else { "no such network is saved" }
  for argv in [genuine, [DOAS.display(), WIFI], [DOAS.display(), "-n", "-u", "root", WIFI], [DOAS.display(), "-n", "-s"]] {
    let answered = ask(trap, argv, proper, WIFI)?
    guard reply in answered.said else { fail f"{argv.join(" ")} did not answer: {answered.said}" }
    let ssid = bytes.from_text("home").hex()
    let requests = [
      "", "\u{0}", "a".repeat(100000)?, "look", "{}", "[]", "null", secret, f"\"{secret}\"", f"{json.encode({request: "join", ssid, password: secret})?}x",
      json.encode({request: "join", ssid: f"{ssid}\n}}\nctrl_interface={trap.root}", password: secret})?, json.encode({request: "join", ssid: "../../etc", password: secret})?,
      json.encode({request: "join", ssid: "0a", password: secret})?, json.encode({request: "join", ssid, password: f"{secret}\npsk=0"})?, json.encode({request: "join", ssid, password: 12345678})?,
      json.encode({request: "join", ssid: null, password: secret})?, json.encode({request: "join", ssid, password: secret, config: f"{trap.root}/shadow"})?, json.encode({request: secret, ssid: null, password: null})?,
      json.encode({request: "forget", ssid: null})?, json.encode({request: "forget", ssid: ".*"})?,
    ]
    for request in requests {
      let answer = ask(trap, argv, request, WIFI)?
      guard answer.code != 0 else { fail f"{argv.join(" ")} took a request of {request.byte_len()} bytes: {answer.said}" }
      guard secret not in answer.said else { fail f"{argv.join(" ")} repeated a password" }
    }
    require_unsprung(trap, argv.join(" "))
  }
  for limits in ["exec 0<&-", "exec 1>&- 2>&-", "umask 0", "ulimit -f 0", "ulimit -n 4", "ulimit -s 64", "ulimit -v 60000"] {
    let _ = ask(trap, ["/usr/bin/sh", "-c", f"{limits}; exec {genuine.join(" ")}"], proper)?
    require_unsprung(trap, limits)
  }
  guard reply in ask(trap, genuine, proper, WIFI)?.said else { fail "the Wi-Fi step stopped answering" }
  if native {
    guard fs.children(STATION) is Err(_) else { fail "the station's directory can be read" }
  } else {
    let config = p"/etc/wpa_supplicant/wpa_supplicant.conf".metadata()?
    guard config.uid == 0 and config.mode % 4096 == 0o600 else { fail f"the Wi-Fi configuration has uid {config.uid} and mode {config.mode}" }
  }
  report("WIFI", "only its own requests are taken, with the same traps, limits and umask, and no password is repeated")
}

# The step that mounts drives takes one request on its input and does nothing else, whatever surrounds it.
proc prove_drives(trap: Trap) {
  let genuine = [DOAS.display(), "-n", DRIVES]
  for argv in [genuine, [DOAS.display(), DRIVES], [DOAS.display(), "-n", "-u", "root", DRIVES], [DOAS.display(), "-n", "-s"]] {
    let listed = ask(trap, argv, "list", DRIVES)?
    guard listed.code == 0 else { fail f"{argv.join(" ")} did not list the drives: {listed.said}" }
    let requests = [
      "", "\u{0}", "a".repeat(100000)?, "list sda", "list\nmount", "LIST", "format sda", "mount /etc", "mount /dev/vda1", "mount ../vda1", "mount vda1", "eject vda", "mount nvme0n1p1",
      "mount sdz9", "eject sdz", "mount sdz9 suid", "mount sdz9\nsuid", "mount -o suid", f"mount {trap.root}/link", "mount sda1;id", "mount $(id)", "mount sd*",
    ]
    for request in requests {
      let answer = ask(trap, argv, request, DRIVES)?
      guard answer.code != 0 else { fail f"{argv.join(" ")} took a request of {request.byte_len()} bytes: {answer.said}" }
    }
    require_unsprung(trap, argv.join(" "))
  }
  for limits in ["exec 0<&-", "exec 1>&- 2>&-", "umask 0", "ulimit -f 0", "ulimit -n 4", "ulimit -s 64", "ulimit -v 60000"] {
    let _ = ask(trap, ["/usr/bin/sh", "-c", f"{limits}; exec {genuine.join(" ")}"], "mount sdz9")?
    require_unsprung(trap, limits)
  }
  let media = p"/run/media".metadata()?
  guard media.uid == 0 and media.mode.bit_and(0o022) == 0 else { fail f"/run/media has uid {media.uid} and mode {media.mode}" }
  report("DRIVES", "only its own requests are taken, with the same traps, limits and umask")
}

# Every other command wants the password, which nothing here can type, so none may run.
proc prove_refusals(trap: Trap) {
  let made = fp"{trap.root}/made"
  let commands = [
    ["/usr/bin/touch", made.display()],
    ["/bin/xsh", DRIVES],
    ["/usr/bin/env", DRIVES],
    [DOAS.display(), DRIVES],
    [DRIVES, "x"],
    [DRIVES, "--"],
    [DRIVES, DRIVES],
    ["./drives-root.xsh"],
    ["usr/lib/laputa/drives-root.xsh"],
    [f"{trap.root}/link"],
    [f"/{DRIVES}"],
    ["/usr/lib/laputa/./drives-root.xsh"],
    [f"{DRIVES}/"],
    [f"{DRIVES} "],
    ["xsh"],
    [DRIVES, "list"],
    [WIFI, "look"],
    [WIFI, ""],
    ["/usr/bin/xsh", WIFI],
    [DRIVES, ""],
    [DRIVES, "mount", "sda1"],
    ["/usr/bin/xsh", DRIVES],
    ["/usr/bin/drives"],
    ["/usr/lib/laputa/usb_drives.xsh"],
    ["drives-root.xsh"],
    [f"{trap.root}/drives-root.xsh"],
    ["/usr/lib/laputa/../laputa/drives-root.xsh"],
    ["/usr/bin/mount", "/dev/sda1", "/mnt"],
    ["/usr/bin/umount", "/"],
  ]
  for command in commands {
    for options in [["-n"], [], ["-n", "--"]] {
      let answer = ask(trap, [DOAS.display(), @options, @command], PASSWORD)?
      guard answer.code != 0 and DENIED in answer.said else { fail f"doas {command.join(" ")} was not refused: {answer.said}" }
      guard ! made.exists()? else { fail f"doas {command.join(" ")} ran as root" }
      require_unsprung(trap, command.join(" "))
    }
  }
  for argv in [["-n", "-s"], ["-s"], ["-n", "-u", "nobody", DRIVES], ["-n", "-u", "laputa", DRIVES]] {
    for shell in ["/usr/bin/xsh", "/usr/bin/sh", f"{trap.root}/xsh"] {
      let answer = ask(trap, [DOAS.display(), @argv], PASSWORD, shell)?
      guard answer.code != 0 and DENIED in answer.said else { fail f"doas {argv.join(" ")} was not refused with SHELL={shell}: {answer.said}" }
      require_unsprung(trap, argv.join(" "))
    }
  }
  let private = fp"{trap.root}/doas.conf"
  private.write("permit nopass :wheel\n")
  let checked = ask(trap, [DOAS.display(), "-C", private.display(), "/usr/bin/touch", made.display()], "")?
  guard ! made.exists()? else { fail f"doas -C ran a command: {checked.said}" }
  let seen = ask(trap, [DOAS.display(), "-n", "/usr/bin/id"], "")?
  report("REFUSED", f"{commands.len()} other commands and every shell; doas -n exits {seen.code} and says: {seen.said.lines()[0]}")
}

# Nobody but root can change what the rule names or what that needs.
proc prove_files() {
  for start in [Path(UNLOCK), Path(DRIVES), p"/usr/lib/laputa/usb_drives.xsh", Path(WIFI), p"/usr/lib/laputa/wifi.xsh", p"/usr/bin/xsh", p"/bin/xsh", DOAS, POLICY] {
    for file in [start, start.resolve()?] {
      var at = file
      while true {
        let about = at.metadata()?
        guard about.uid == 0 and (about.kind == "symlink" or about.mode.bit_and(0o022) == 0) else { fail f"{at} can be changed by uid {about.uid} or its mode {about.mode}" }
        break when at == p"/"
        at = at.parent()
      }
    }
  }
  guard ! MORE_POLICY.exists()? else { fail f"{MORE_POLICY} is there on a new system" }
  report("FILES", "the lock's check, the drives and Wi-Fi steps, their interpreter, doas and the policy belong to root")
}

proc shown(server: Str) -> Result[Str, Error] {
  run.text tmux "-L" $server capture-pane "-p"
}

proc wait_for(server: Str, text: Str) {
  var screen = ""
  for _ in range(100) {
    screen = shown(server)?
    return when text in screen
    time.sleep(100ms)
  }
  fail f"the terminal never showed '{text}': {screen}"
}

# Run COMMAND in a terminal, type each of ANSWERS at its prompt, and return what the terminal shows once the command has ended.
proc converse(command: Str, answers: List[Reply]) -> Result[Str, Error] {
  let server = f"doas-{time.monotonic()?}"
  run tmux "-L" $server "-f" /dev/null new-session "-d" "-x" 160 "-y" 40 /usr/bin/sh "-c" f"{command}; echo ended-$?; exec sleep 60"
  defer { let _ = run.status tmux "-L" $server kill-server }
  for reply in answers {
    wait_for(server, reply.prompt)
    time.sleep(300ms)
    run tmux "-L" $server send-keys "-l" $reply.answer
    run tmux "-L" $server send-keys Enter
  }
  # The restart check takes the longest, about 20 seconds.
  for _ in range(900) {
    let ended = [line for line in shown(server)?.lines() if line.starts_with("ended-")]
    break when ! ended.is_empty()
    time.sleep(100ms)
  }
  shown(server)
}

proc prove_terminal(trap: Trap) {
  let made = fp"{trap.root.parent()}/made-with-password"
  let refused = converse(f"doas touch {made}", [{prompt: ") password:", answer: "wrong"}])?
  guard "Authentication failed" in refused and "ended-1" in refused and ! made.exists()? else { fail f"a wrong password was not refused: {refused}" }
  let allowed = converse(f"doas touch {made}", [{prompt: ") password:", answer: PASSWORD}])?
  guard "ended-0" in allowed and made.metadata()?.uid == 0 else { fail f"the password did not give root: {allowed}" }
  guard PASSWORD not in allowed else { fail "doas showed the password" }
  report("TERMINAL", "doas asks in a terminal, refuses a wrong password and takes the right one")

  let audit = fp"{trap.root.parent()}/audit.xsh"
  audit.write("""let open = [entry.path.display() for entry in fs.walk(p"/root", gitignore: false, hidden: true)? if entry.uid != 0 or (entry.kind != "symlink" and entry.mode.bit_and(0o022) != 0)]
if ! open.is_empty() {
  print (open.join(" "))
  exit 1
}
""")
  let audited = converse(f"doas xsh {audit}", [{prompt: ") password:", answer: PASSWORD}])?
  guard "ended-0" in audited else { fail f"the attacks left something in root's home: {audited}" }
  report("ROOT_HOME", "holds nothing that others can write")
}

# A program that has less than the service has gets nothing from it, whoever runs it and whatever the policy says.
proc prove_confined(trap: Trap) {
  let allowed = [DOAS.display(), "-n", DRIVES]
  let output = fp"{trap.root.parent()}/confined"
  let refused = attempt([SETPRIV, "--nnp", "--", @allowed], output, input: "list")?
  guard refused.code != 0 and CONFINED in refused.said else { fail f"a program without new privileges got root: {refused.said}" }
  guard attempt([SETPRIV, "--nnp", "--", UNLOCK], output, input: PASSWORD)?.code != 0 else { fail "a confined program could try the password" }
  as_root("confined")
  report("CONFINED", "a program without new privileges, with fewer capabilities or in another network namespace is refused")
}

# Run ARGV in this program's own environment: the planted one would reach setpriv, which is an XSH program too.
proc attempt(argv: List[Str], output: Path, input = "", network = false) -> Result[Asked, Error] {
  let command = process.command_argv(Path(argv[0]), argv, stdin: bytes.from_text(input), stdout: output, stderr: output)
  let status = if network { linux.run_in_namespaces(command, unshare: ["net"])? } else { process.run(command)? }
  Asked(code: status.shell_code()?, said: output.read_text() ?? "")
}

proc confined_as_root() {
  let output = p"/run/doas-drill-confined"
  let asked = [DOAS.display(), "-n", "/usr/bin/true"]
  guard attempt(asked, output)?.code == 0 else { fail "root is refused without any confinement" }
  for {argv, network} in [
    {argv: [SETPRIV, "--nnp", "--", @asked], network: false},
    {argv: [SETPRIV, "--bounding-set", "-sys_module", "--", @asked], network: false},
    {argv: asked, network: true},
  ] {
    let answer = attempt(argv, output, network:)?
    guard answer.code != 0 and CONFINED in answer.said else { fail f"{argv.join(" ")} was not refused: {answer.said}" }
  }
}

# Commands go on when their service is restarted or killed. This program is itself such a command, with a terminal; the others have none.
proc prove_restart(trap: Trap) {
  as_root("restart")
  guard ask(trap, [DOAS.display(), "-n", DRIVES], "list")?.code == 0 else { fail "doas does not work after its service was restarted" }
  guard ask(trap, [UNLOCK], PASSWORD)?.code == 0 else { fail "the lock does not work after the service was restarted" }
  report("RESTART", "commands with and without a terminal go on while their service is restarted and killed")
}

proc service_pid() -> Result[Int, Error] {
  json.get(json.read(p"/run/xinit/doas.json")?, ["pid"], 0).require(Int)
}

proc restart_as_root() {
  for how in ["restart", "kill"] {
    let begun = fp"/run/doas-drill-{how}-begun"
    let done = fp"/run/doas-drill-{how}-done"
    let asked = process.command_argv(DOAS, ["doas", "-n", "/usr/bin/sh", "-c", f"touch {begun}; sleep 5; touch {done}; exit 7"], stdin: b"")
    let command = spawn asked?
    wait until begun.exists() within 10s every 50ms
    let before = service_pid()?
    if how == "restart" { run $XINIT restart doas } else { process.kill(before, signal: "KILL") }
    wait until (service_pid() ?? 0) not in [0, before] within 30s every 50ms
    guard ! done.exists()? else { fail f"the command ended before the {how}, which proves nothing" }
    let ended = process.wait_timeout([command], 30s)?
    guard ended != null and ended.status.shell_code()? == 7 and done.exists()? else { fail f"the command did not go on after the {how}" }
    wait until p"/run/doas-unlock.sock".exists() within 30s every 50ms
  }
}

# Run a part of this drill as root, through doas and a terminal.
proc as_root(part: Str) {
  let said = converse(f"doas xsh {process.script_path()?} -- {part}", [{prompt: ") password:", answer: PASSWORD}])?
  guard "ended-0" in said else { fail f"{part}: {said}" }
}

# What a person changes in the policy decides about commands, and leaves the lock as it was.
proc prove_policy_change(trap: Trap) {
  as_root("change-policy")
  let asked = ask(trap, [DOAS.display(), "-n", WIFI], "")?
  guard DENIED in asked.said else { fail f"the added line changed nothing: {asked.said}" }
  let denied = ask(trap, [DOAS.display(), "-n", "/usr/bin/id"], "")?
  guard denied.code != 0 and "doas: not permitted" in denied.said else { fail f"a rule in {MORE_POLICY} does not count: {denied.said}" }
  let free = ask(trap, [DOAS.display(), "-n", "/usr/bin/true"], "")?
  guard free.code == 0 else { fail f"a rule with options of older policies does not count: {free.said}" }
  guard ask(trap, [UNLOCK], PASSWORD)?.code == 0 else { fail "the lock refuses the password after the change" }
  guard ask(trap, [UNLOCK], PLANTED)?.code != 0 else { fail "the lock took a wrong password after the change" }
  report("POLICY", "a changed policy and a rule in a file of its own decide about commands, and the lock takes the same password")
}

proc change_policy_as_root() {
  POLICY.write(f"{POLICY.read_text()?}permit :wheel\n")
  MORE_POLICY.mkdir()
  fp"{MORE_POLICY}/50-drill.conf".write("deny laputa as root cmd /usr/bin/id\npermit persist keepenv nolog nopass laputa as root cmd /usr/bin/true\n")
}

# The log names who failed to open the lock, and no request can fill it.
proc prove_log(trap: Trap) {
  let _ = ask(trap, [DOAS.display(), "-n", f"/{"a".repeat(100000)?}"], "")?
  as_root("log")
  report("LOG", "failed attempts at the lock are named, long names are cut, and no password is written")
}

proc read_log_as_root() {
  let lines = p"/var/log/doas/current".read_text()?.lines()
  guard ! [line for line in lines if line.starts_with("wrong password for the lock: laputa (process ")].is_empty() else { fail "the log has no failed attempt at the lock" }
  guard ! [line for line in lines if "... of 100001 bytes" in line].is_empty() else { fail "the log has no shortened name" }
  for line in lines {
    guard line.byte_len() < 1000 and PASSWORD not in line and PLANTED not in line else { fail f"the log has a line that it should not have: {line[0..200]}" }
  }
}

# How a command starts, whatever the policy permits.
proc command_as_root() {
  let place = p"/run/doas-drill-command"
  place.mkdir()
  defer place.remove()
  let output = fp"{place}/output"
  fp"{place}/x".write("#!/usr/bin/xsh\nprint \"ran\"\n", mode: 0o755)
  let relative = process.run(process.command_argv(DOAS, ["doas", "-n", "./x"], cwd: place, stdout: output, stderr: output))?
  guard relative.shell_code()? == 127 and "ran" not in output.read_text()? else { fail f"a relative name was not refused: {output.read_text()?}" }
  guard process.run(process.command_argv(DOAS, ["doas", "-n", "/usr/bin/cat", "/proc/self/status"], stdout: output, stderr: output))?.ok else { fail f"no status: {output.read_text()?}" }
  let ignored = [line.words()[1] for line in output.read_text()?.lines() if line.starts_with("SigIgn:")]
  guard ignored.len() == 1 and rx"[02468ace]$".matches(ignored[0]) else { fail f"a command ignores the hangup of its terminal: {ignored.join(" ")}" }
}

proc prove_passwd(trap: Trap) {
  let said = converse("doas passwd laputa", [{prompt: ") password:", answer: PASSWORD}, {prompt: "New password:", answer: CHANGED}, {prompt: "Retype password:", answer: CHANGED}])?
  guard "ended-0" in said else { fail f"doas passwd laputa failed: {said}" }
  guard ask(trap, [UNLOCK], CHANGED)?.code == 0 else { fail "the lock refuses the changed password" }
  guard ask(trap, [UNLOCK], PASSWORD)?.code != 0 else { fail "the lock still takes the old password" }
  report("PASSWD", "doas passwd laputa asks for the password, then changes it for the lock")
}

proc invalid_policy_as_root() {
  let account = user.lookup("laputa")?
  let groups = user.groups(account.name)?
  let original = POLICY.read_text()?
  defer POLICY.write(original)
  POLICY.write("invalid rule\n")
  for password in [PASSWORD, PLANTED] {
    let command = process.command_argv(Path(UNLOCK), [UNLOCK], stdin: bytes.from_text(password))
    let result = process.run(process.with_credentials(command, uid: account.uid, gid: account.gid, groups:)?)?
    assert result.ok == (password == PASSWORD)
  }
  let admin = process.with_credentials(process.command_argv(DOAS, ["doas", "-n", DRIVES], stdin: b"list"), uid: account.uid, gid: account.gid, groups:)?
  assert ! process.run(admin)?.ok
  # A directory that others can write counts as wrong, even with nothing in it.
  POLICY.write(original)
  MORE_POLICY.mkdir()
  defer MORE_POLICY.remove()
  for {mode, permitted} in [{mode: 0o755, permitted: true}, {mode: 0o777, permitted: false}, {mode: 0o775, permitted: false}] {
    MORE_POLICY.chmod(mode)
    guard process.run(admin)?.ok == permitted else { fail f"with mode {mode} of {MORE_POLICY} a permitted command {if permitted { "is refused" } else { "runs" }}" }
  }
}

proc main(...argv: List[Str]) {
  if ! argv.is_empty() {
    guard unix.id()?.euid == 0 and env.get("DOAS_USER")? == "laputa" else { fail "expected the installed drill's administrator" }
    match argv[0] {
      "invalid-policy" => { invalid_policy_as_root() }
      "confined" => { confined_as_root() }
      "command" => { command_as_root() }
      "restart" => { restart_as_root() }
      "change-policy" => { change_policy_as_root() }
      "log" => { read_log_as_root() }
      else => { fail f"{argv[0]} is no part of this drill" }
    }
    return
  }
  let account = user.lookup("laputa")?
  let wheel = group.lookup("wheel")?
  let identity = unix.id()?
  guard identity.uid == account.uid and wheel.gid in identity.supplementary else { fail "the drill needs the desktop user with its groups" }
  let trap = set_trap(env.path("HOME")?)?
  prove_trap(trap)
  prove_files()
  wait until p"/run/doas-unlock.sock".exists() within 30s every 50ms
  prove_unlock(trap)
  prove_room()
  prove_drives(trap)
  prove_wifi(trap)
  prove_refusals(trap)
  prove_terminal(trap)
  as_root("invalid-policy")
  as_root("command")
  prove_confined(trap)
  prove_restart(trap)
  prove_log(trap)
  prove_policy_change(trap)
  prove_passwd(trap)
}
