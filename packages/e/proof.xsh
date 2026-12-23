##! Artifact proof for the e package: target ELF check and version.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "e")
  proof.target_elf(rootfs, p"usr/bin/e", "e")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"e ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let editor = fp"{rootfs}/usr/bin/e"
  let version = run.text $editor "--version"
  proof.ensure(version.trim() == "e 0.1.13", "e-version", f"unexpected e --version: {version.trim()}")

  print "e ok: target ELF check and version"
}
