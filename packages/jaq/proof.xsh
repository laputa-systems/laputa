##! Artifact proof for the jaq package: target ELF check and a filter over stdin.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "jaq")
  proof.target_elf(rootfs, p"usr/bin/jaq", "jaq")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"jaq ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let jaq = fp"{rootfs}/usr/bin/jaq"
  let version = run.text $jaq "--version"
  proof.ensure(version.trim() == "jaq 3.2.0", "jaq-version", f"unexpected jaq --version: {version.trim()}")
  tempdir tmp at fp"{rootfs}/var/tmp/proof-jaq" {
    let input = fp"{tmp}/input.json"
    input.write("{\"a\": [1, 2, 3]}\n")
    let total = run.text $jaq "-r" ".a | add" $input
    proof.ensure(total.trim() == "6", "jaq-filter", f"unexpected jaq result: {total.trim()}")
  }

  print "jaq ok: version and filter"
}
