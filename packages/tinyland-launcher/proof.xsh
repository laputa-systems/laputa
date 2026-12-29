##! Artifact proof for the tinyland-launcher package: static executables, their help and the notices of what they link.
use packages.upstream_pins
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "tinyland-launcher")
  let names = ["tinyland-bar", "tinyland-launcher", "view", "see"]
  for name in names {
    proof.target_elf(rootfs, fp"usr/bin/{name}", name)
    let image = elf.inspect(fp"{rootfs}/usr/bin/{name}")?
    proof.ensure(image.interpreter == "", "launcher-static", f"{name} requests {image.interpreter}")
    proof.ensure(image.needed.is_empty(), "launcher-static", f"{name} needs {image.needed.join(" ")}")
  }

  let notices = fp"{rootfs}/usr/share/licenses/tinyland-launcher/THIRD-PARTY.txt".read_text()?
  for crate in ["alsa-io", "img", "dav1d-sys", "img-libwebp-sys", "webpkit", "skrifa", "zeno", "wayland-client", "kbvm", "laputa-rustix"] {
    proof.ensure(f"\n==== {crate} v" in notices, "launcher-notices", f"THIRD-PARTY.txt does not name {crate}")
  }

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"tinyland-launcher ok: cross-built {pm_util.target_arch()?}"
    return
  }

  for name in names {
    let program = fp"{rootfs}/usr/bin/{name}"
    let help = run.text $program "--help"
    proof.ensure(help.starts_with(f"Usage: {name}"), "launcher-help", f"unexpected help text: {help}")
  }
  for name in ["view", "see"] {
    let program = fp"{rootfs}/usr/bin/{name}"
    let version = run.text $program "--version"
    proof.ensure(upstream_pins.tinyland_revision in version, "launcher-version", f"unexpected version: {version.trim()}")
  }
  print "tinyland-launcher ok: static, help, notices"
}
