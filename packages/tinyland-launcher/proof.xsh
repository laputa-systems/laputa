##! Artifact proof for the tinyland-launcher package: a static executable, its help and the notices of what it links.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "tinyland-launcher")
  proof.target_elf(rootfs, p"usr/bin/tinyland-launcher", "tinyland-launcher")
  let launcher = fp"{rootfs}/usr/bin/tinyland-launcher"
  let image = elf.inspect(launcher)?
  proof.ensure(image.interpreter == "", "launcher-static", f"requests {image.interpreter}")
  proof.ensure(image.needed.is_empty(), "launcher-static", f"needs {image.needed.join(" ")}")

  let notices = fp"{rootfs}/usr/share/licenses/tinyland-launcher/THIRD-PARTY.txt".read_text()?
  for crate in ["skrifa", "zeno", "wayland-client", "kbvm", "laputa-rustix"] {
    proof.ensure(f"\n==== {crate} v" in notices, "launcher-notices", f"THIRD-PARTY.txt does not name {crate}")
  }

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"tinyland-launcher ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let help = run.text $launcher "--help"
  proof.ensure(help.starts_with("Usage: tinyland-launcher"), "launcher-help", f"unexpected help text: {help}")
  print "tinyland-launcher ok: static, help, notices"
}
