##! Artifact proof for the fastermod package: target ELF check, version and an applied rename.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "fastermod")
  proof.target_elf(rootfs, p"usr/bin/fastermod", "fastermod")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"fastermod ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let fastermod = fp"{rootfs}/usr/bin/fastermod"
  let version = run.text $fastermod "--version"
  proof.ensure(version.trim() == "fastermod 0.0.1", "fastermod-version", f"unexpected fastermod --version: {version.trim()}")
  tempdir tmp at fp"{rootfs}/var/tmp/proof-fastermod" {
    let source = fp"{tmp}/lib.rs"
    source.write("fn total(first: u32) -> u32 { first + 1 }\n")
    env ({HOME: tmp}) { run $fastermod "--rename" "--apply" "first" "start" $tmp }
    let renamed = source.read_text()?
    proof.ensure(renamed == "fn total(start: u32) -> u32 { start + 1 }\n", "fastermod-rename", f"unexpected rename: {renamed}")
  }

  print "fastermod ok: version and an applied rename"
}
