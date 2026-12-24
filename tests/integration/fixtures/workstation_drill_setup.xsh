##! Prepare a Workstation root file system for a drill, before its init starts. The drill's disk is mounted at /run.
use desktop_account

const DRILL = p"/usr/lib/laputa-drill"

DRILL.mkdir()
for entry in fs.children(p"/run")? {
  entry.path.copy(to: fp"{DRILL}/{entry.name}") when entry.kind == "file"
}
for name in ["qemu-workstation-input.xsh", "qemu-workstation-proof.xsh"] {
  fp"/usr/lib/laputa/{name}".copy(to: fp"{DRILL}/{name}")
}
fp"{DRILL}/start.xsh".write(f"""let output = p"/run/laputa-drill.log"
let status = process.run(process.command_argv(p"/usr/bin/xsh", ["xsh", "{DRILL}/drill.xsh"], env: {{PATH: "/usr/bin:/bin", XSH_MODULE_PATH: "/usr/lib/xsh/core"}}, stdout: output, stderr: output))?
p"/dev/console".write("BUG: the drill ended early: " + output.read_text()?) unless status.ok
""")
for place in [DRILL, @[entry.path for entry in fs.children(DRILL)?]] { place.chmod(0o755) }
desktop_account.set_password(p"/", applet.hash_password("aB3", "sha512")?)
let table = p"/etc/inittab"
table.write(f"{table.read_text()?}::once:/usr/bin/xsh {DRILL}/start.xsh\n")
linux.umount(p"/run", lazy: true)
