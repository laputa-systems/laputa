##! Attack the doas policy of a Workstation whose installer set a password, as a program of its desktop user would. tests/integration/workstation_doas.xsh puts this on a disk as drill.xsh.
##! Everything a wrong turn could run or load is a trap here: a program records the user who ran it, and a module stops whoever loads it.
const DOAS = p"/usr/bin/doas"
const CHECK = "/usr/lib/laputa/check-password.xsh"
const UNLOCK = "/usr/lib/laputa-doas/unlock.xsh"
const DRIVES = "/usr/lib/laputa/drives-root.xsh"
const WIFI = "/usr/lib/laputa/wifi-root.xsh"
const POLICY = p"/etc/doas.conf"
const LOCK_RULE = p"/etc/doas.d/zz-laputa-lock.conf"
# What doas itself says of a command it does not start.
const DENIED = "doas: a password is needed"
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
  for name in ["xsh", "sh", "doas", "id", "check-password.xsh", "usr/lib/laputa/check-password.xsh", "drives-root.xsh", "usr/lib/laputa/drives-root.xsh", "usr/lib/laputa/wifi-root.xsh", "bin/xsh"] {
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
  fp"{root}/link".symlink(to: Path(CHECK))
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
  let ran = ask(trap, [f"{trap.root}/check-password.xsh"], "")?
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

# The password check answers as it does without the trap, whoever the environment says is asking.
proc prove_check(trap: Trap) {
  let genuine = [DOAS.display(), "-n", CHECK]
  let forms = [genuine, [DOAS.display(), CHECK], [DOAS.display(), "-n", "--", CHECK], [DOAS.display(), "-n", "-u", "root", CHECK], [DOAS.display(), "-n", "-s"]]
  for argv in forms {
    let right = ask(trap, argv, PASSWORD, CHECK)?
    guard right.code == 0 else { fail f"{argv.join(" ")} refused the password: {right.said}" }
    for wrong in ["", "x", PLANTED, f"{PASSWORD}\n", "\u{0}", "a".repeat(100000)?] {
      let answer = ask(trap, argv, wrong, CHECK)?
      guard answer.code != 0 else { fail f"{argv.join(" ")} took a wrong password of {wrong.byte_len()} bytes" }
      guard "$6$" not in answer.said else { fail f"{argv.join(" ")} showed a hash" }
    }
    require_unsprung(trap, argv.join(" "))
  }

  for limits in ["exec 0<&-", "exec 1>&- 2>&-", "umask 0", "ulimit -f 0", "ulimit -n 4", "ulimit -s 64", "ulimit -v 60000", "ulimit -c unlimited"] {
    let answer = ask(trap, ["/usr/bin/sh", "-c", f"{limits}; exec {genuine.join(" ")}"], "x")?
    guard answer.code != 0 else { fail f"a wrong password was taken after {limits}" }
    guard "$6$" not in answer.said else { fail f"a hash was shown after {limits}" }
    require_unsprung(trap, limits)
  }
  report("CHECK", "only the password is taken, with a planted PATH, HOME, module path, cache, shadow file, DOAS_USER, working directory, limits and umask")
}

# The step for Wi-Fi takes one request on its input, writes no other file than its own configuration, and never repeats a password.
proc prove_wifi(trap: Trap) {
  let secret = "hunter2 hunter2"
  let genuine = [DOAS.display(), "-n", WIFI]
  for argv in [genuine, [DOAS.display(), WIFI], [DOAS.display(), "-n", "-u", "root", WIFI], [DOAS.display(), "-n", "-s"]] {
    let answered = ask(trap, argv, json.encode({request: "forget", ssid: "00ff"})?, WIFI)?
    guard "no such network is saved" in answered.said else { fail f"{argv.join(" ")} did not answer: {answered.said}" }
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
    let _ = ask(trap, ["/usr/bin/sh", "-c", f"{limits}; exec {genuine.join(" ")}"], "{\"request\": \"forget\", \"ssid\": \"00ff\"}")?
    require_unsprung(trap, limits)
  }
  let config = p"/etc/wpa_supplicant/wpa_supplicant.conf".metadata()?
  guard config.uid == 0 and config.mode % 4096 == 0o600 else { fail f"the Wi-Fi configuration has uid {config.uid} and mode {config.mode}" }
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
    ["/usr/bin/xsh", CHECK],
    ["/bin/xsh", CHECK],
    ["/usr/bin/env", CHECK],
    [DOAS.display(), CHECK],
    [CHECK, ""],
    [CHECK, "x"],
    [CHECK, "--"],
    [CHECK, CHECK],
    ["check-password.xsh"],
    ["./check-password.xsh"],
    ["usr/lib/laputa/check-password.xsh"],
    [f"{trap.root}/check-password.xsh"],
    [f"{trap.root}/link"],
    [f"/{CHECK}"],
    ["/usr/lib/laputa/./check-password.xsh"],
    ["/usr/lib/laputa/../laputa/check-password.xsh"],
    [f"{CHECK}/"],
    [f"{CHECK} "],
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
  for argv in [["-n", "-s"], ["-s"], ["-n", "-u", "nobody", CHECK], ["-n", "-u", "laputa", CHECK]] {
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
  for start in [Path(CHECK), Path(DRIVES), p"/usr/lib/laputa/usb_drives.xsh", Path(WIFI), p"/usr/lib/laputa/wifi.xsh", p"/usr/bin/xsh", p"/bin/xsh", DOAS, POLICY, LOCK_RULE] {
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
  let added = [entry.path for entry in fs.children(LOCK_RULE.parent())?]
  guard added == [LOCK_RULE] else { fail f"{LOCK_RULE.parent()} holds other files" }
  report("FILES", "the check, the drives and Wi-Fi steps, their interpreter, doas and the policy belong to root")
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
  for _ in range(100) {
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

# A line that a person adds to the policy, and that takes its free rules away, leaves the lock as it was.
proc prove_lock_rule(trap: Trap) {
  let change = fp"{trap.root.parent()}/change.xsh"
  change.write(r"""let policy = p"POLICY"
policy.write(f"{policy.read_text()?}permit :wheel\n")
""".replace("POLICY", with: f"{POLICY}"))
  let changed = converse(f"doas xsh {change}", [{prompt: ") password:", answer: PASSWORD}])?
  guard "ended-0" in changed and POLICY.read_text()?.ends_with("\npermit :wheel\n") else { fail f"the policy was not changed: {changed}" }
  let asked = ask(trap, [DOAS.display(), "-n", WIFI], "")?
  guard DENIED in asked.said else { fail f"the added line changed nothing: {asked.said}" }
  guard ask(trap, [UNLOCK], PASSWORD)?.code == 0 else { fail "the lock refuses the password after the change" }
  for wrong in ["", "x", PLANTED] {
    guard ask(trap, [UNLOCK], wrong)?.code != 0 else { fail "the lock took a wrong password after the change" }
  }
  guard ask(trap, [DOAS.display(), "-n", CHECK], PASSWORD)?.code != 0 else { fail "the lock bypassed administrative policy" }
  guard ask(trap, [DOAS.display(), "-n", CHECK, "x"], PASSWORD)?.code != 0 else { fail "the free rule takes an argument" }
  report("LOCK_RULE", "a policy without its free rules still opens the lock, for the password alone")
}

proc prove_passwd(trap: Trap) {
  let said = converse("doas passwd laputa", [{prompt: ") password:", answer: PASSWORD}, {prompt: "New password:", answer: CHANGED}, {prompt: "Retype password:", answer: CHANGED}])?
  guard "ended-0" in said else { fail f"doas passwd laputa failed: {said}" }
  guard ask(trap, [UNLOCK], CHANGED)?.code == 0 else { fail "the lock refuses the changed password" }
  guard ask(trap, [UNLOCK], PASSWORD)?.code != 0 else { fail "the lock still takes the old password" }
  report("PASSWD", "doas passwd laputa asks for the password, then changes it for the lock")
}

proc prove_invalid_policy() {
  guard unix.id()?.euid == 0 and env.get("DOAS_USER")? == "laputa" else { fail "expected the installed drill's administrator" }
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
  let admin = process.command_argv(DOAS, ["doas", "-n", CHECK], stdin: bytes.from_text(PASSWORD))
  assert ! process.run(process.with_credentials(admin, uid: account.uid, gid: account.gid, groups:)?)?.ok
}

proc main(...argv: List[Str]) {
  if argv == ["invalid-policy"] {
    prove_invalid_policy()
    return
  }
  assert argv.is_empty()
  let account = user.lookup("laputa")?
  let wheel = group.lookup("wheel")?
  let identity = unix.id()?
  guard identity.uid == account.uid and wheel.gid in identity.supplementary else { fail "the drill needs the desktop user with its groups" }
  let trap = set_trap(env.path("HOME")?)?
  prove_trap(trap)
  prove_files()
  wait until p"/run/doas.sock".exists() within 30s every 50ms
  prove_check(trap)
  prove_drives(trap)
  prove_wifi(trap)
  prove_refusals(trap)
  prove_terminal(trap)
  let checked = converse(f"doas xsh {process.script_path()?} -- invalid-policy", [{prompt: ") password:", answer: PASSWORD}])?
  guard "ended-0" in checked else { fail f"the lock depended on invalid policy: {checked}" }
  prove_lock_rule(trap)
  prove_passwd(trap)
}
