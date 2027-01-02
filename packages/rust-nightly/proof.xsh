##! Verify the installed nightly and its unwind path for compilation errors.
use pm.proof
use pm.target as pm_target
use pm.util as pm_util

type DiagnosticCode = {code: Str}
type Diagnostic = {code: DiagnosticCode?}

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
    let compiler = fp"{rootfs}/usr/lib/rust-nightly/bin/rustc"
    rustc = run.text $dynlinker $compiler "--version"
    let cargo = run.text $dynlinker fp"{rootfs}/usr/lib/rust-nightly/bin/cargo" "--version"
    proof.ensure(cargo.starts_with("cargo "), "proof-rust-nightly", f"unexpected cargo version: {cargo.trim()}")
    tempdir tmp at fp"{rootfs}/var/tmp/proof-rust-nightly" {
      let source = fp"{tmp}/probe.rs"
      let output = fp"{tmp}/probe.rmeta"
      source.write("fn main() {}\n")
      run $dynlinker $compiler "--emit=metadata" "-o" $output $source
      source.write("fn main() { let n: u32 = false; }\n")
      let rejected = run.capture --text $dynlinker $compiler "--error-format=json" "--emit=metadata" "-o" $output $source
      let status = rejected.status.shell_code()?
      proof.ensure(status == 1, "proof-rust-nightly", f"expected rustc to exit 1 after a diagnostic, got {status}")
      let diagnostics = [json.decode(line)?.require(Diagnostic)? for line in rejected.stderr.lines()]
      let codes = collect {
        for item in diagnostics {
          if let code = item.code { yield code.code }
        }
      }
      proof.ensure("E0308" in codes, "proof-rust-nightly", "missing type mismatch diagnostic")
    }
  }

  let ver = proof.package_version(rootfs, "rust-nightly")?

  if ! rustc.starts_with(f"rustc {ver}-nightly ") {
    return Err(proof.ProofError.Failed(kind: "proof-rust-nightly", message: f"unexpected rustc version: {rustc.trim()}"))
  }

  print "rust-nightly ok: "${rustc.trim()}
}
