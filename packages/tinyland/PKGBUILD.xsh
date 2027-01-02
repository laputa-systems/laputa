##! The Tinyland compositor. It shares the installed generation's Crabc instead of musl.
use packages.upstream_pins
use pm.rust as pm_rust

## Package recipe export.
export const name = "tinyland"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "0.1.0"

## Package recipe export.
export const rel = "27"

## Runtime broker and C runtime.
export const deps = ["crabc-runtime", "laputa-seat"]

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

## Package recipe export.
export proc build(dest: Path) [fs, process, env, error] {
  let release = pm_rust.build_sharing_crabc(["tinyland"], [
    "--config", "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"",
    "--config", "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"",
    "--config", "source.laputa-registry.replace-with=\"vendored-sources\"",
    "--config", "git-kbvm/.cargo-source.toml", "--config", "git-img/.cargo-source.toml",
    "--package", "tinyland", "--bin", "tinyland", "--features", "crabc-idle",
  ])?

  fs.install(release / "tinyland", fp"{dest}/usr/bin/tinyland", 0o755, parents: true, overwrite: true)
  fs.install(p"tinyland/data/desktop.conf", fp"{dest}/usr/share/tinyland/desktop.conf", 0o644, parents: true, overwrite: true)
}
