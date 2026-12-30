##! The Tinyland compositor. It shares the installed generation's Crabc instead of musl.
use packages.upstream_pins
use pm.target as pm_target

## Package recipe export.
export const name = "tinyland"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "0.1.0"

## Package recipe export.
export const rel = "24"

## Runtime broker and C runtime.
export const deps = ["crabc-runtime", "seatd-rs"]

## XKB data is a runtime lookup, not a link input.
export const runtime_only_deps = ["xkeyboard-config"]

## The Crabc archives that the link takes.
export const mkdeps_target = ["crabc-dev"]

## Buildlib's Crabc linker uses unstable Cargo settings, so the build takes the nightly toolchain.
export const mkdeps_host = ["buildlib", "llvm-toolchain", "rust-nightly"]

## Pinned independent compositor workspace.
export let upstream_sources = upstream_pins.tinyland_workspace_sources

## Package recipe export.
export const filetree = [
  {path: p"usr/bin/tinyland", kind: "binary"},
  {path: p"usr/share/tinyland/desktop.conf", kind: "file"},
]

## Build with Buildlib's Crabc linker, which checks what the program linked.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let host = cc.parent.parent
  let toolchain = host / "lib/rust-nightly"
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { host.parent }
  let crabc = target_root / "usr/lib/crabc-dev"
  let triple = pm_target.rust_triple(pm_target.recipe_target()?)?
  let binary = fp"target/{triple}/release/tinyland"
  let options = [
    "--lock", f"{crabc}/sources.lock.json", "--cache", f"{crabc}", "--target", triple, "--linkage", "dynamic",
    "--linker", "ld.lld", "--rust-std", f"{toolchain}/lib/rustlib", "--binary", f"{binary}",
  ]
  # The checkout's Cargo config links with mold against a static musl.
  p".cargo/config.toml".remove()

  env ({
    PATH: f"{toolchain}/bin:{cc.parent}:{e"PATH" ?? ""}",
    CARGO_HOME: fp"{fs.cwd()?}/.cargo-home".display(),
    CARGO_HOST_LINKER: cc.display(),
    # rustc loads the proc macros, and the build root has no shared libgcc.
    CARGO_HOST_RUSTFLAGS: "-C target-feature=-crt-static -C link-arg=-static-libgcc",
    # panic=abort keeps unwinding out of the image.
    [f"CARGO_TARGET_{triple.upper().replace("-", with: "_")}_RUSTFLAGS"]: "-C panic=abort",
  }) {
    run xsh (host / "lib/buildlib/crabc_cargo.xsh") "--" "--" @options "--" build "--offline" "--locked" "--config" "source.crates-io.replace-with=\"vendored-sources\"" "--config" \
      "source.vendored-sources.directory=\"vendor\"" "--config" \
      "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" \
      "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"" "--config" \
      "source.laputa-registry.replace-with=\"vendored-sources\"" "--config" "git-kbvm/.cargo-source.toml" "--config" "git-img/.cargo-source.toml" "--release" "--package" "tinyland" "--bin" "tinyland"
  }

  fs.install(binary, fp"{dest}/usr/bin/tinyland", 0o755, parents: true, overwrite: true)
  fs.install(p"tinyland/data/desktop.conf", fp"{dest}/usr/share/tinyland/desktop.conf", 0o644, parents: true, overwrite: true)
}
