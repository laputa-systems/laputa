##! End a small machine at ROOT with the Workstation's command NAME. xinit is the first process of a pid namespace of its own, where the kernel takes its last step as the end of that process: SIGINT for a power-off, SIGHUP for a restart.
##! What happened goes to ROOT/log, one line each: what an ordinary user and a wrong argument got, whether a program was told to stop, and what was still running when the filesystems would be unmounted.
const INIT = "/usr/bin/xinit"
const WORKER = """let log = p"/log/worker"
process.set_signal_action("TERM", "default")
log.write("started\\n")
time.sleep(60s)
log.write("not told to stop\\n")
"""
const DOWN = """let left = [entry.command for entry in process.list()? if entry.pid not in [1, process.current_pid()?] and (entry.vsize_bytes ?? 0) > 0]
p"/log/down".write(f"left: {left.join(" ")}\\n")
"""

const ASKER = """for _ in range(200) {
  break when p"/log/worker".exists()?
  time.sleep(50ms)
}
let status = process.run(process.command_argv(p"/usr/bin/NAME", ["NAME"]))?
p"/log/asked".write(f"{status.shell_code()?}\\n")
"""

# What NAME tells an ordinary user, and anyone who gives it an argument.
proc refusals(command: Path, output: Path) -> Result[List[Str], Error] {
  collect {
    for argv in [["now"], []] {
      # A user without a name in this namespace, who could not reach its first process either.
      let status = linux.run_in_namespaces(process.command_argv(p"/proc/self/exe".readlink()?, ["xsh", command.display(), "--", @argv], stdout: output, stderr: output), unshare: ["user"])?
      yield f"{status.shell_code()?} {output.read_text()?.lines()[0]}"
    }
  }
}

cli main(root: Path, name: Str) [fs, process, io, error] {
  # Outside such a namespace the command would reach the machine's own init.
  guard process.current_pid()? == 1 else { fail "this must be the first process of a pid namespace" }
  let checkout = fs.cwd()?
  for directory in ["etc", "usr/bin", "usr/lib/xsh", "proc", "dev", "run", "log", "tmp"] { fp"{root}/{directory}".mkdir() }
  fp"{root}/bin".symlink(to: p"usr/bin")
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  fp"{checkout}/xinit/xinit.xsh".copy(to: fp"{root}{INIT}")
  for command in ["poweroff", "reboot"] { fp"{checkout}/profiles/qemu-workstation/usr/bin/{command}".resolve()?.copy(to: fp"{root}/usr/bin/{command}") }
  for program in [{path: "worker", text: WORKER}, {path: "asker", text: ASKER.replace("NAME", with: name)}, {path: "down", text: DOWN}] { fp"{root}/{program.path}".write(program.text) }
  fp"{root}/etc/inittab".write(f"::once:/usr/bin/xsh /worker\n::once:/usr/bin/xsh /asker\n::shutdown:/usr/bin/xsh /down\n")
  fp"{root}/log/refused".write(f"{refusals(fp"{checkout}/profiles/qemu-workstation/usr/bin/{name}", fp"{root}/log/output")?.join("\n")}\n")
  linux.mount(b"proc", fp"{root}/proc", fstype: "proc")
  linux.mount(b"/dev", fp"{root}/dev", options: ["bind", "rec"])
  linux.chroot(root)
  unix.exec(process.command_argv(p"/usr/bin/xsh", ["xsh", INIT, "--", "/etc/inittab"], cwd: p"/", env: {PATH: "/usr/bin"}, env_clear: true))
}
