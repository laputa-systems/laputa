##! Proof that the nightly toolchain installs and reports its version.
use pm.proof
use pm.target as pm_target
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "rust-nightly")
  proof.target_elf(rootfs, p"usr/lib/rust-nightly/bin/cargo", "rust-nightly")
  proof.target_elf(rootfs, p"usr/lib/rust-nightly/bin/rustc", "rust-nightly")
  let target_arch = pm_util.target_arch()?
  let rust_triple = pm_target.rust_triple(pm_target.recipe_target()?)?

  if ! fp"{rootfs}/usr/lib/rust-nightly/lib/rustlib/{rust_triple}/lib".exists() {
    return Err(proof.ProofError.Failed(kind: "proof-rust-nightly", message: f"missing rust std for {rust_triple}"))
  }

  if pm_util.build_arch()? != target_arch {
    print "rust-nightly ok: cross-built "${target_arch}
    return
  }

  let dynlinker = fp"{rootfs}/usr/lib/ld-musl-{target_arch}.so.1"
  var rustc = ""
  env ({LD_LIBRARY_PATH: fp"{rootfs}/usr/lib".display()}) {
    rustc = run.text $dynlinker fp"{rootfs}/usr/lib/rust-nightly/bin/rustc" "--version"
  }

  let ver = proof.package_version(rootfs, "rust-nightly")?

  if ! rustc.starts_with(f"rustc {ver}-nightly ") {
    return Err(proof.ProofError.Failed(kind: "proof-rust-nightly", message: f"unexpected rustc version: {rustc.trim()}"))
  }

  print "rust-nightly ok: "${rustc.trim()}
}
