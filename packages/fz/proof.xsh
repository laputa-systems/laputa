##! Artifact proof for the fz package: target ELF check, version and a match over stdin.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "fz")
  proof.target_elf(rootfs, p"usr/bin/fz", "fz")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"fz ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let fz = fp"{rootfs}/usr/bin/fz"
  let version = run.text $fz "--version"
  proof.ensure(version.starts_with("fz 0.1.0 "), "fz-version", f"unexpected fz --version: {version.trim()}")
  tempdir tmp at fp"{rootfs}/var/tmp/proof-fz" {
    let choices = fp"{tmp}/choices"
    choices.write("alpha\nbeta\ngamma\n")
    let matches = run.text $fz "--show-matches=bt" < $choices
    proof.ensure(matches == "beta\n", "fz-match", f"unexpected matches: {matches}")
  }

  print "fz ok: version and a match over stdin"
}
