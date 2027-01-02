##! The Workstation's launcher and status bar, static clients built from the pinned Tinyland workspace.
use packages.upstream_pins
use packages.rust-nightly.PKGBUILD as rust_nightly
use pm.rust as pm_rust
use pm.target as pm_target
use pm.types

## Package name.
export const name = "tinyland-launcher"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## The crate's version.
export const ver = "0.1.0"

## Package release revision.
export const rel = "12"

## The executables are static; they link no shared library.
export const deps: List[Str] = []

## The default font used by the clients.
export const runtime_only_deps = ["font-ttf-dejavu-sans"]

## The static libc and CRT objects they link.
export const mkdeps_target = ["musl"]

## Host-side build dependencies.
export const mkdeps_host = ["rust-nightly", "llvm-toolchain", "cmake", "gluon"]

## The compositor and its clients come from one commit.
export let upstream_sources = upstream_pins.tinyland_workspace_sources.push(rust_nightly.upstream_sources[2])

## Installed package file tree.
export const filetree = [
  {path: p"usr/bin/tinyland-bar", kind: "binary"},
  {path: p"usr/bin/tinyland-launcher", kind: "binary"},
  {path: p"usr/bin/view", kind: "binary"},
  {path: p"usr/bin/see", kind: "binary"},
  {path: p"usr/share/licenses/tinyland-launcher/LICENSE", kind: "file"},
  {path: p"usr/share/licenses/tinyland-launcher/THIRD-PARTY.txt", kind: "file"},
]

const offline = [
  "--offline",
  "--locked",
  "--config",
  "source.crates-io.replace-with=\"vendored-sources\"",
  "--config",
  "source.vendored-sources.directory=\"vendor\"",
  "--config",
  "registries.mycrates.index=\"sparse+https://crates.17166969.xyz/current/registry/\"",
  "--config",
  "source.laputa-registry.registry=\"sparse+https://crates.17166969.xyz/current/registry/\"",
  "--config",
  "source.laputa-registry.replace-with=\"vendored-sources\"",
  "--config",
  "git-kbvm/.cargo-source.toml",
  "--config",
  "git-img/.cargo-source.toml",
]

# The name, version and license expression of each crate in CRATES, one per line, followed by the license texts it carries. A crate that carries none has to offer Apache-2.0, whose text is the launcher's own license.
proc notices(crates: List[Str], vendor: Path) [fs, error] -> Result[Str, Error] {
  let sections: List[Str] = collect {
    for entry in crates {
      let parts = entry.split(" | ")
      let words = parts[0].words()
      let title = f"{words[0]} {words[1]}"
      let source = match words[0] {
        "img" => p"git-img/root"
        "webpkit" => p"git-img/root/codecs/webpkit"
        "dav1d-sys" => p"git-img/root/vendor/dav1d"
        "img-libwebp-sys" => p"git-img/root/vendor/libwebp"
        else => fp"{vendor}/{words[0]}-{words[1][1..]}"
      }
      let texts = if source.exists()? {
        [file.path for file in fs.children(source)? |> sort-by .name if file.kind == "file" and (file.name.starts_with("LICENSE") or file.name.starts_with("COPY") or file.name.starts_with("UNLICENSE") or file.name == "PATENTS")]
      } else {
        []
      }

      guard ! texts.is_empty() or "Apache-2.0" in parts[1] else { fail f"{title} carries no license text and offers {parts[1]}" }
      yield f"==== {title}: {parts[1]} ===="
      if texts.is_empty() { yield "Used under Apache-2.0; see LICENSE." }
      for text in texts { yield f"---- {text.name}\n{text.read_text()?.trim()}" }
    }
  }

  f"tinyland-launcher contains these crates.\n\n{sections.join("\n\n")}\n"
}

## Build the launcher and the bar from the workspace with the locked, vendored crates, and gather the licenses of what it links.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let target = pm_target.recipe_target()?
  let triple = pm_target.rust_triple(target)?
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { cc.parent.parent }
  var libdir = fp"{target_root}/usr/lib"

  if ! libdir.exists() {
    libdir = fp"{cc.parent.parent}/lib"
  }

  let target_rustlib = fp"rust-std/rust-std-{triple}/lib/rustlib/{triple}"
  let toolchain = fp"{cc.parent.parent}/lib/rust-nightly"
  let cargo = fp"{toolchain}/bin/cargo"
  let staged_rustlib = fp"{toolchain}/lib/rustlib/{triple}"

  if ! fp"{staged_rustlib}/lib".exists() {
    guard target_rustlib.exists() else {
      return Err(types.PmError.PackageContract(f"tinyland-launcher: no Rust standard library at {target_rustlib}"))
    }

    pm_rust.rust_stage_standard_library(target_rustlib, staged_rustlib)
  }

  let rustflags = f"{pm_rust.static_musl_flags(target, cc, libdir)?} --remap-path-prefix={fs.cwd()?}=/build/tinyland"
  # Host proc macros discard the static CRT and statically link the unwinder.
  let host_rustflags = f"-C target-feature=-crt-static -C linker={cc} -L native={libdir} -C link-arg=-static-libgcc -C link-arg=-Wl,--as-needed"

  p".cargo/config.toml".remove()

  env ({
    PATH: f"{toolchain}/bin:{cc.parent}:{e"PATH" ?? ""}",
    CC: cc.display(),
    HOST_CC: cc.display(),
    CMAKE_GENERATOR: "Ninja",
    # img's CMake install populates Cargo's OUT_DIR before rustc links the codecs.
    DESTDIR: "",
    CARGO_HOME: fp"{fs.cwd()?}/.cargo-home".display(),
    TINYLAND_REVISION: upstream_pins.tinyland_revision,
    CARGO_PROFILE_RELEASE_LTO: "true",
    CARGO_PROFILE_RELEASE_OPT_LEVEL: "s",
    CARGO_PROFILE_RELEASE_CODEGEN_UNITS: "1",
    CARGO_PROFILE_RELEASE_PANIC: "abort",
    CARGO_HOST_LINKER: cc.display(),
    CARGO_HOST_RUSTFLAGS: host_rustflags,
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: rustflags,
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_LINKER: cc.display(),
    CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS: rustflags,
  }) {
    run $cargo "-Zhost-config" "-Ztarget-applies-to-host" build @offline "--release" "--target" $triple "--package" "tinyland-launcher" "--bins"
    let tree = run.text $cargo tree @offline "--package" "tinyland-launcher" "--target" $triple "--edges" "normal,no-proc-macro" "--prefix" "none" "--no-dedupe" "--format" "{p} | {l}"
    let crates = [line for line in tree.trim().lines() |> unique-by . |> sort() if ! line.starts_with("tinyland-launcher ")]
    fp"{dest}/usr/share/licenses/tinyland-launcher".mkdir(parents: true)
    fp"{dest}/usr/share/licenses/tinyland-launcher/THIRD-PARTY.txt".write(notices(crates, p"vendor")?)
  }

  fs.install(p"tinyland/LICENSE", fp"{dest}/usr/share/licenses/tinyland-launcher/LICENSE", 0o644, parents: true, overwrite: true)
  for program in ["tinyland-bar", "tinyland-launcher", "view", "see"] {
    fs.install(fp"target/{triple}/release/{program}", fp"{dest}/usr/bin/{program}", 0o755, parents: true, overwrite: true)
  }
}
