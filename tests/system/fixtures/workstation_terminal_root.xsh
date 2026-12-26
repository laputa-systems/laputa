##! Start the Workstation's terminal in a small root at ROOT, where Ghostty is a program that shows its arguments, with several shells in /etc/passwd. Prints what each start gave Ghostty.
const TERMINAL = "/usr/lib/laputa/terminal.xsh"

type Ran = {said: Str, code: Int}

type Started = {shell: Str, plain: Bool, argv: List[Str]}

proc start(argv: List[Str]) -> Result[Ran, Error] {
  let output = p"/output"
  let status = process.run(process.command_argv(p"/usr/bin/xsh", ["/usr/bin/xsh", TERMINAL, @argv], stdin: b"", stdout: output, stderr: output))?
  Ran(output.read_text()?, status.shell_code()?)
}

cli main(root: Path) [fs, process, io, error] {
  let checkout = fs.cwd()?
  for name in ["etc", "usr/bin", "usr/lib/laputa", "home/laputa"] { fp"{root}/{name}".mkdir() }
  fp"{root}/bin".symlink(to: p"usr/bin")
  p"/proc/self/exe".readlink()?.copy(to: fp"{root}/usr/bin/xsh")
  fp"{root}/usr/bin/xshi".symlink(to: p"xsh")
  fp"{checkout}/profiles/qemu-workstation{TERMINAL}".copy(to: fp"{root}{TERMINAL}")
  fp"{root}/usr/bin/ghostty-custom".write("""#!/usr/bin/xsh
proc main(...argv: List[Str]) { print (json.encode(["ghostty-custom", @argv])?) }
""", mode: 0o755)
  fp"{root}/usr/bin/not-a-program".write("", mode: 0o644)
  linux.chroot(root)
  var started: List[Started] = []
  cd (p"/") {
    for shell in ["/bin/xshi", "/usr/bin/xsh", "/usr/bin/zsh", "/usr/bin/not-a-program", "/home/laputa", "", "/home/laputa:/bin/xshi"] {
      p"/etc/passwd".write(f"laputa:x:1000:1000:Laputa User:/home/laputa:{shell}\n")
      for plain in [false, true] {
        let ran = start([@if plain { ["--plain"] } else { [] }, "--title=x"])?
        guard ran.code == 0 else { fail f"the terminal with the shell '{shell}' ended with {ran.code}: {ran.said}" }
        started = [@started, Started(shell:, plain:, argv: json.decode(ran.said)?.require(List[Str])?)]
      }
    }
    # The shell that the terminal then runs says why it is not the user's.
    p"/etc/passwd".write("laputa:x:1000:1000:Laputa User:/home/laputa:/usr/bin/zsh\n")
    let instead = start(["--instead-of-shell"])?
    # Without a terminal the shell itself then refuses to start.
    guard "'/usr/bin/zsh', is not a program here, so this is /bin/xshi.\nxshi: interactive startup" in instead.said else { fail f"the other shell ended with {instead.code}: {instead.said}" }
  }
  print (json.encode(started)?)
}
