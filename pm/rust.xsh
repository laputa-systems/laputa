##! Rust package build mechanics.
use pm.target as pm_target
use pm.types

## Link static musl programs against the packaged libc and compiler-rt.
export proc static_musl_flags(target: types.Target, cc: Path, libdir: Path) [fs, error] -> Result[Str, Error] {
  let flags = f"-C target-feature=+crt-static -C link-self-contained=no -C linker={cc} -L native={libdir}"
  match target {
    types.X86_64LinuxMusl => flags
    types.Aarch64LinuxMusl => {
      # rustc asks Clang for a non-PIE static link on ARM64. LLVM ships one
      # compiler-rt pair under its PIE names, while Clang requests GCC names.
      let crt = fp"{fs.cwd()?}/target/laputa-crt"
      crt.mkdir(parents: true)
      fp"{crt}/crtbeginT.o".symlink(to: fp"{cc.parent.parent}/lib/crtbeginS.o")
      fp"{crt}/crtend.o".symlink(to: fp"{cc.parent.parent}/lib/crtendS.o")
      f"{flags} -C link-arg=-B{crt}/"
    }
    types.TargetReserved => Err(types.PmError.PackageContract("unsupported static musl target"))
  }
}

## Builds release programs that share the installed generation's Crabc, and returns the directory they are in.
## Buildlib's Crabc linker checks what each of `programs` linked. `cargo` selects the packages, features and programs.
export proc build_sharing_crabc(programs: List[Str], cargo: List[Str]) [fs, process, env, error] -> Result[Path, Error] {
  let cc = process.which("cc")?
  let host = cc.parent.parent
  let toolchain = host / "lib/rust-nightly"
  let target_root_value = (e"LAPUTA_ROOT" ?? e"XSH_PM_ROOT" ?? "").trim()
  let target_root = if target_root_value != "" { fp"{target_root_value}" } else { host.parent }
  let crabc = target_root / "usr/lib/crabc-dev"
  let triple = pm_target.rust_triple(pm_target.recipe_target()?)?
  let release = fp"target/{triple}/release"
  let binaries = [arg for program in programs for arg in ["--binary", f"{release}/{program}"]]
  let options = [
    "--lock", f"{crabc}/sources.lock.json", "--cache", f"{crabc}", "--target", triple, "--linkage", "dynamic",
    "--linker", "ld.lld", "--rust-std", f"{toolchain}/lib/rustlib", @binaries,
  ]
  # A checkout's Cargo config can name a linker and a static musl.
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
    run xsh (host / "lib/buildlib/crabc_cargo.xsh") "--" "--" @options "--" build "--offline" "--locked" "--release" "--config" "source.crates-io.replace-with=\"vendored-sources\"" "--config" \
      "source.vendored-sources.directory=\"vendor\"" @cargo
  }

  release
}

## Stages the Rust standard library while preserving checkout executable modes and symlink targets.
export proc rust_stage_standard_library(source: Path, dest: Path) [fs, error] -> Result[Unit, Error] {
  dest.remove()
  dest.mkdir()

  for entry in fs.walk(source, gitignore: false)? |> sort-by .path {
    continue when entry.path == source
    let relative = entry.path.relative_to(source)
    let out = fp"{dest}/{relative}"

    if entry.kind == "dir" {
      out.mkdir()
    } else if entry.kind == "file" {
      let mode = if entry.path.executable() { 0o755 } else { 0o644 }
      fs.install(entry.path, out, mode, parents: true, overwrite: true)
    } else if entry.kind == "symlink" {
      out.parent.mkdir()
      out.remove()
      out.symlink(to: entry.path.readlink()?)
    }
  }
}
