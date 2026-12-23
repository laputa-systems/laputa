##! Artifact proof for the gh package: target ELF check, release and embedded third-party notices.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "gh")
  proof.target_elf(rootfs, p"usr/bin/gh", "gh")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"gh ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let gh = fp"{rootfs}/usr/bin/gh"
  tempdir tmp at fp"{rootfs}/var/tmp/proof-gh" {
    env ({HOME: tmp}) {
      let version = run.text $gh "--version"
      proof.ensure(version.starts_with("gh version release-000c2fdf51d520b5a23769c4f5b114fc4c7b4e00\n"), "gh-version", f"unexpected gh --version: {version.trim()}")
      let notices = run.text $gh "licenses"
      proof.ensure("GitHub CLI third-party dependencies" in notices, "gh-licenses", "gh licenses prints no third-party notices")
    }
  }

  print "gh ok: release and embedded third-party notices"
}
