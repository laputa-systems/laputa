##! Check the installed browser independently of the desktop session.
use pm.proof
use qualification.manganese.PKGBUILD as recipe

proc main(root = p"/rootfs") [fs, process, error] {
  proof.package_metadata(root, "manganese")
  let browser = fp"{root}/usr/bin/manganese"
  let expected = recipe.upstream_sources[0].checksums[0].sha256
  proof.ensure(hash.sha256(browser)?.hex() == expected, "manganese-content", "installed browser differs from the qualified executable")
  let info = elf.inspect(browser)?
  proof.ensure(info.type == "shared" and info.interpreter == "" and info.needed.is_empty(), "manganese-link", "expected a static position-independent executable")
  let version = run.text $browser "--version"
  proof.ensure(version.trim() == "Manganese 0.1.0 (git 7734be989db2)", "manganese-version", f"unexpected browser {version.trim()}")
  print version.trim()
}
