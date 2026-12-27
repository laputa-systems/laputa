##! The rule that opens the Workstation's lock, whatever /etc/doas.conf says, in a root of its own and a mount namespace.
##!   xsh tests/integration/lock_rule.xsh [-- --doas DOAS]
##! Without DOAS this proves the boot hook that writes the rule, as any user. With a static doas, and as root, it also asks that doas for each policy.
use installer.desktop_account

const HOOK = "profiles/qemu-workstation/usr/lib/init/rc.d/01-workstation-lock.boot"
const CHECK = "/usr/lib/laputa/check-password.xsh"
const RULE = "zz-laputa-lock.conf"
const PASSWORD = "aB3"
# What a login gives the desktop user.
const AS_USER = """proc main(...argv: List[Str]) {
  let account = user.lookup("laputa")?
  unix.set_groups(user.groups(account.name, primary_gid: account.gid)?)
  unix.set_gid(account.gid)
  unix.set_uid(account.uid)
  unix.exec(process.command_argv(Path(argv[0]), argv))
}
"""

type Asked = {code: Int, said: Str}

# A change to the installer's policy: whether the password then opens the lock without the hook, and with it.
type Change = {name: Str, policy: Str?, mode: Int, before: Bool, after: Bool}

# Run ARGV as root or as the desktop user, with INPUT.
proc ask(argv: List[Str], input = "", user = false) -> Result[Asked, Error] {
  let output = p"/tmp/output"
  let words = if user { ["/usr/bin/xsh", "/as-user", "--", @argv] } else { argv }
  let command = process.command_argv(fp"{words[0]}", words, env: {PATH: "/usr/bin"}, env_clear: true, stdin: bytes.from_text(input), stdout: output, stderr: output, timeout: 30s)
  Asked(process.run(command)?.shell_code()?, output.read_text() ?? "")
}

proc boot() -> Result[Asked, Error] {
  ask(["/usr/bin/xsh", "/hook"])
}

proc boot_well() {
  let hook = boot()?
  guard hook.code == 0 else { fail f"the hook failed: {hook.said}" }
}

proc entries(directory: Path) -> Result[List[Str], Error] {
  Ok([entry.name for entry in fs.children(directory)? |> sort-by .name])
}

proc require_rule(after: Str) {
  let file = fp"/etc/doas.d/{RULE}"
  for place in [file, file.parent()] {
    let about = place.metadata()?
    guard about.uid == 0 and about.gid == 0 and about.mode.bit_and(0o7022) == 0 else { fail f"{after}: {place} has uid {about.uid}, gid {about.gid} and mode {about.mode}" }
  }
  let rules = [line for line in file.read_lines()? if ! line.starts_with("#")]
  guard rules == [f"permit nopass laputa as root cmd {CHECK} args"] else { fail f"{after}: the rules are {rules.join("; ")}" }
}

proc prove_hook() {
  let etc = p"/etc"
  let rules = fp"{etc}/doas.d"
  boot_well()
  require_rule("a first boot")
  assert entries(rules)? == [RULE] and ".doas.d.laputa" not in entries(etc)?

  let written = fp"{rules}/{RULE}".metadata()?
  boot_well()
  assert fp"{rules}/{RULE}".metadata()?.modified == written.modified, "a second boot wrote the rule again"

  let file = fp"{rules}/{RULE}"
  file.write("permit nopass :wheel\n")
  boot_well()
  require_rule("a changed rule")
  file.chmod(0o666)
  boot_well()
  require_rule("a rule that others can write")
  file.remove()
  boot_well()
  require_rule("an empty directory")
  fp"{rules}/mine.conf".write("deny nobody\n")
  boot_well()
  assert entries(rules)? == ["mine.conf", RULE] and fp"{rules}/mine.conf".read_text()? == "deny nobody\n"

  # Nothing is written through a link or over a file that is not ours.
  rules.remove()
  let elsewhere = p"/elsewhere"
  elsewhere.mkdir()
  rules.symlink(to: p"/elsewhere")
  let linked = boot()?
  guard linked.code != 0 and "is not a directory" in linked.said and entries(elsewhere)?.is_empty() else { fail f"a linked directory: {linked.said}" }
  rules.remove()
  rules.write("mine\n")
  let plain = boot()?
  guard plain.code != 0 and "is not a directory" in plain.said and rules.read_text()? == "mine\n" else { fail f"a file in place of the directory: {plain.said}" }
  rules.remove()

  # doas refuses everything while the directory is there without a rule, so a full disk must not leave it.
  fp"{etc}/.doas.d.laputa".mkdir()
  fp"{etc}/.doas.d.laputa/half.conf".write("")
  let filler = fp"{etc}/filler"
  filler.write("")
  let fd = unix.open_fd(filler, write: true)?
  while unix.write_fd(fd, bytes.zero(4096)?) is Ok(_) {}
  unix.close_fd(fd)
  let full = boot()?
  guard full.code != 0 and ! rules.exists(follow_symlinks: false) and ".doas.d.laputa" not in entries(etc)? else { fail f"a full disk left {entries(etc)?.join(" ")}: {full.said}" }
  filler.remove()
  boot_well()
  require_rule("a freed disk")
  print "PASS hook: the rule is written once, repaired, never written through a link, and never half there"
}

proc prove_lock(change: Change, expected: Bool, when_asked: Str) {
  let genuine = ["/usr/bin/doas", "-n", CHECK]
  let right = ask(genuine, PASSWORD, user: true)?
  guard right.code == 0 == expected else { fail f"{change.name}, {when_asked}: the password exits {right.code}: {right.said}" }
  for wrong in ["", "x", f"{PASSWORD}\n"] {
    guard ask(genuine, wrong, user: true)?.code != 0 else { fail f"{change.name}, {when_asked}: a wrong password opened the lock" }
  }
  # Nothing else becomes free: no other command, argument or identity, and no shell.
  for argv in [["/usr/bin/xsh", CHECK], [CHECK, ""], [CHECK, "x"], ["-u", "nobody", CHECK], ["-u", "laputa", CHECK], [f"/{CHECK}"], ["-s"], ["/hook"]] {
    let other = ask(["/usr/bin/doas", "-n", @argv], PASSWORD, user: true)?
    guard other.code != 0 else { fail f"{change.name}, {when_asked}: doas {argv.join(" ")} ran: {other.said}" }
  }
}

proc prove_policies() {
  let etc = p"/etc"
  fp"{etc}/tinyland".mkdir()
  fp"{etc}/tinyland/desktop.conf".write("")
  fp"{etc}/shadow".write("root:*:1::::::\nlaputa:*:1::::::\n", mode: 0o600)
  desktop_account.set_password(p"/", applet.hash_password(PASSWORD, "sha512")?)
  let policy = fp"{etc}/doas.conf".read_text()?
  let without = f"{[line for line in policy.lines() if CHECK not in line].join("\n")}\n"
  guard without != policy else { fail "the installer's policy has no rule for the lock" }
  let changes = [
    Change(name: "the installer's policy", policy:, mode: 0o644, before: true, after: true),
    Change(name: "without the rule", policy: without, mode: 0o644, before: false, after: true),
    Change(name: "a later rule for the group", policy: f"{policy}permit :wheel\n", mode: 0o644, before: false, after: true),
    Change(name: "a rule that denies the user", policy: f"{policy}deny laputa\n", mode: 0o644, before: false, after: true),
    Change(name: "an empty file", policy: "", mode: 0o644, before: false, after: true),
    # doas loads nothing at all here, so no rule can help.
    Change(name: "a line that doesn't parse", policy: f"{policy}permt :wheel\n", mode: 0o644, before: false, after: false),
    Change(name: "a file that others can write", policy:, mode: 0o664, before: false, after: false),
    Change(name: "no file", policy: null, mode: 0, before: false, after: false),
  ]
  for change in changes {
    let file = fp"{etc}/doas.conf"
    file.remove()
    if let text = change.policy {
      file.write(text, mode: change.mode)
    }
    fp"{etc}/doas.d".remove()
    prove_lock(change, change.before, "before")
    boot_well()
    prove_lock(change, change.after, "after")
    print f"PASS {change.name}: the password {if change.after { "opens the lock" } else { "is still refused" }}"
  }
}

# Make ROOT a small system of its own and enter it. The mounts end with this process's namespace.
proc enter(checkout: Path, root: Path, doas: Str) {
  for name in ["etc", "usr/bin", "usr/lib/laputa", "tmp", "dev"] { fp"{root}/{name}".mkdir() }
  root.chmod(0o755)
  let etc = fp"{root}/etc"
  linux.mount(b"tmpfs", etc, fstype: "tmpfs", options: ["size=256k", "mode=755"])
  linux.mount(b"/dev", fp"{root}/dev", options: ["bind", "rec"])
  fp"{root}/bin".symlink(to: p"usr/bin")
  for name in ["passwd", "group"] { fp"{checkout}/packages/baselayout/files/rootfs/etc/{name}".copy(to: fp"{etc}/{name}") }
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  fp"{checkout}/{HOOK}".copy(to: fp"{root}/hook")
  fp"{checkout}/profiles/qemu-workstation{CHECK}".copy(to: fp"{root}{CHECK}")
  for program in ["/usr/bin/xsh", "/hook", CHECK] { fp"{root}{program}".chmod(0o755) }
  fp"{root}/as-user".write(AS_USER, mode: 0o644)
  if doas != "" {
    let program = fp"{root}/usr/bin/doas"
    fp"{doas}".copy(to: program)
    fs.set_owner(program, uid: 0, gid: 0)
    program.chmod(0o4755)
  }
  linux.chroot(root)
}

cli main(doas = "", root = "") [fs, process, env, time, io, error] {
  let script = process.script_path()?.resolve()?
  let checkout = script.parent().parent().parent()
  if root != "" {
    enter(checkout, fp"{root}", doas)
    cd (p"/") {
      prove_hook()
      if doas == "" { print "SKIP policies: no --doas" } else { prove_policies() }
    }
    return
  }
  let privileged = unix.id()?.euid == 0
  if doas != "" and ! privileged { fail "--doas needs root, because doas is setuid" }
  let given = if doas == "" { [] } else { ["--doas", path.absolute(fp"{doas}")?.display()] }
  let runtime = p"/proc/self/exe".readlink()?
  tempdir own {
    let status = linux.run_in_namespaces(
      process.command_argv(runtime, [runtime, script, "--", "--root", own, @given], cwd: checkout, env: {XSH_MODULE_PATH: checkout}),
      unshare: if privileged { ["mnt"] } else { ["user", "mnt"] },
      map_root_user: ! privileged,
      propagation: "private",
    )?
    fail "the drill failed inside its namespace" unless status.ok
  }
}
