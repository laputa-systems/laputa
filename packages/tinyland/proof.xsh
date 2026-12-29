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
  let dynlinker = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"

  env ({LD_LIBRARY_PATH: fp"{root}/usr/lib"}) {
    let version = run.text $dynlinker $tinyland "--help"
    proof.ensure(version.trim().starts_with("usage: tinyland"), "proof-tinyland", f"unexpected help text: {version.trim()}")
  }

  print "tinyland ok"
}
