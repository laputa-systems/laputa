##! XSH module `tinyland` package proof.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "tinyland")
  let desktop = fp"{root}/usr/share/tinyland/desktop.conf"
  proof.ensure(desktop.exists()?, "proof-tinyland", "shared Tinyland desktop defaults were not packaged")
  let defaults = desktop.read_text()?
  for expected in [
    "tags 5\n",
    "gap 0\n",
    "border 0\n",
    "bind super+k close\n",
    "bind super+m toggle-fullscreen\n",
    "bind super+f toggle-floating\n",
  ] {
    proof.ensure(expected in defaults, "proof-tinyland", f"shared desktop defaults omit {expected.trim()}")
  }
  let tinyland = fp"{root}/usr/bin/tinyland"
  proof.target_elf(root, p"usr/bin/tinyland", "tinyland")
  let readelf = proof.readelf_tool()?
  let dynamic = run.text $readelf "-d" $tinyland
  proof.ensure("[libseat" not in dynamic, "proof-tinyland", "tinyland still links the C seat client")
  proof.ensure("[libxkbcommon.so" not in dynamic, "proof-tinyland", "tinyland still links libxkbcommon; KBVM backend must be C-free")

  let strings = tinyland.read_bytes()?.strings()
  proof.ensure("/bin/sh" not in strings, "proof-tinyland", "tinyland still names /bin/sh")

  let os = system.uname()?
  let loader = f"ld-crabc-{os.machine}.so.1"
  let segments = run.text $readelf "-l" $tinyland
  proof.ensure(f"interpreter: /lib/{loader}]" in segments, "proof-tinyland", "tinyland does not use the shared Crabc")
  let needed = [line for line in dynamic.lines() if "(NEEDED)" in line]
  proof.ensure(needed.len() == 1 and "[libc.so]" in needed[0], "proof-tinyland", f"unexpected libraries: {needed.join(" ")}")
  let help = run.text (root / "usr/lib" / loader) $tinyland "--help"
  proof.ensure(help.trim().starts_with("usage: tinyland"), "proof-tinyland", f"unexpected help text: {help.trim()}")

  print "tinyland ok"
}
