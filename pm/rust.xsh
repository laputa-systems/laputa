##! Rust package build mechanics.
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
