##! Isolated package payload construction for the immutable plan executor.
use fingerprint
use local
use payload_archive
use pm.env as pm_env
use recipe
use types
use util

## The directory holding this PM's pm.xsh and pm/ tree.
export proc pm_source_root() [fs, env, error] -> Result[Path, Error] {
  for entry in (e"XSH_MODULE_PATH" ?? "/usr/lib/pm").split(":") {
    let root = fp"{entry}"

    return root when fp"{root}/pm.xsh".exists() and fp"{root}/pm".exists()
  }

  return path.absolute(p".")? when p"pm.xsh".exists() and p"pm".exists()

  p"/usr/lib/pm"
}

pure c_build_module(pm_root: Path) -> Path {
  fp"{pm_root}/vmlib/c_build.xsh"
}

pure seeded_shell_script() -> Str {
  r"""#!/bin/xsh
error ShError = Failed(message: Str)

proc build_shell_run_argv(argv: List[Str]) [process, error] {
  if argv.len() == 0 {
    return
  }

  let status = process.run(process.command_argv(argv[0], argv))?

  if ! status.ok {
    let rendered = argv.join(" ")
    Err(ShError.Failed(message: f"command failed: {rendered}"))?
  }
}

proc build_shell_run_command_list(script: Str) [process, error] {
  for part in script.split("&&") {
    let command = part.trim()
    continue when command == "" or command == ":"
    build_shell_run_argv(process.argv_words(command)?)?
  }
}

proc build_shell_run_xshi(argv: List[Str]) [process, error] {
  let xshi_argv = ["/bin/xshi"].extend(argv)
  let status = process.run(process.command_argv("/bin/xshi", xshi_argv))?

  if ! status.ok {
    Err(ShError.Failed(message: "xshi failed"))?
  }
}

proc main(...argv: List[Str]) [process, error] {
  if argv.len() >= 2 and argv[0] == "-c" {
    build_shell_run_command_list(argv[1])?
  } else {
    build_shell_run_xshi(argv)?
  }
}

main(@args)?
"""
}

proc xsh_runner() -> Result[Path] {
  let host = (e"XSH_HOST" ?? "").trim()

  if host != "" {
    let host_path = fp"{host}"

    return host_path when host_path.exists()
  }

  return p"/bin/xsh" when p"/bin/xsh".exists()

  process.which("xsh")?
}

proc regular_xsh_source(xsh: Path) -> Result[Path] {
  var source = xsh
  var depth = 0

  while depth < 16 {
    let metadata = source.metadata()?

    return source when metadata.kind != "symlink"

    let target = source.readlink()?
    source = if target.starts_with(p"/") { target } else { fp"{source.parent}/{target}" }
    depth += 1
  }

  Err(types.PmError.PackageContract(f"{xsh} has too many symlink levels"))
}

proc direct_xsh_source(xsh: Path, name: Str) -> Result[Path] {
  return regular_xsh_source(xsh) when name == "xsh"

  let sibling = fp"{xsh.parent}/{name}"
  if ! sibling.exists() {
    return Err(types.PmError.PackageContract(f"missing direct XSH release binary {sibling}"))
  }

  regular_xsh_source(sibling)
}

proc seed_xsh_runners(root: Path, xsh: Path) {
  let bin = fp"{root}/usr/bin"
  bin.mkdir(parents: true)

  for name in ["xsh", "xsht"] {
    let source = direct_xsh_source(xsh, name)?
    let dest = fp"{bin}/{name}"
    dest.remove()
    fs.install(source, dest, 0o755, parents: true, overwrite: true)
  }

  let shell = fp"{bin}/xshi"
  shell.remove()
  shell.symlink(to: p"xsh")
}

## Seeds the explicitly selected XSH/PM substrate into an executor-local mutable work root.
## Completed package roots remain immutable; this function never targets a generation root.
export proc seed_executor_substrate(root: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let xsh = xsh_runner()?
  seed_xsh_runners(root, xsh)

  if p"/usr/lib/xsh".exists() {
    let _ = fs.copy_tree(p"/usr/lib/xsh", fp"{root}/usr/lib/xsh", parents: true, overwrite: true)?
  }

  let pm_root = pm_source_root()?
  fs.install(fp"{pm_root}/pm.xsh", fp"{root}/usr/lib/pm/pm.xsh", 0o644, parents: true, overwrite: true)
  fp"{root}/usr/lib/pm/pm".remove()
  let _ = fs.copy_tree(fp"{pm_root}/pm", fp"{root}/usr/lib/pm/pm", parents: true, overwrite: true)?
  fs.install(c_build_module(pm_root), fp"{root}/usr/lib/pm/vmlib/c_build.xsh", 0o644, parents: true, overwrite: true)

  for sh in [fp"{root}/usr/bin/sh", fp"{root}/bin/sh"] {
    sh.parent.mkdir()
    sh.remove()
    sh.write(seeded_shell_script(), mode: 0o755)
  }

  for tmp in [fp"{root}/tmp", fp"{root}/var/tmp"] {
    tmp.mkdir()
    tmp.chmod(0o1777)
  }

  fp"{root}/proc".mkdir()

  for name in ["cpuinfo", "meminfo"] {
    let source = fp"/proc/{name}"
    let dest = fp"{root}/proc/{name}"

    match source.metadata() {
      Ok(metadata) if metadata.kind == "file" => source.copy(to: dest, overwrite: true)
      else => {
        if ! dest.exists() {
          dest.write("")
        }
      }
    }
  }

  fp"{root}/etc".mkdir()

  for name in ["resolv.conf", "hosts", "nsswitch.conf"] {
    let source = fp"/etc/{name}"
    let dest = fp"{root}/etc/{name}"

    match source.metadata() {
      Ok(metadata) if metadata.kind == "file" => source.copy(to: dest, overwrite: true)
      Ok(metadata) if metadata.kind == "symlink" => dest.write(source.read_text()?)
      else => {}
    }
  }
}

## Records the XSH runners, PM tree, C build module, and core applets that `seed_executor_substrate`
## installs, as artifact provenance; `xshi` is a link to `xsh` and has its digest. Builds compute this once per execution.
export proc executor_provenance() [fs, process, env, error] -> Result[types.ExecutorProvenance, Error] {
  let xsh = xsh_runner()?
  let core = p"/usr/lib/xsh"
  let pm_root = pm_source_root()?
  let xsh_sha256 = hash.sha256(direct_xsh_source(xsh, "xsh")?)?.hex()
  {
    format: "laputa-executor-provenance-2",
    xsh_sha256,
    xshi_sha256: xsh_sha256,
    xsht_sha256: hash.sha256(direct_xsh_source(xsh, "xsht")?)?.hex(),
    pm_sha256: fingerprint.pm_tree(pm_root)?,
    c_build_sha256: hash.sha256(c_build_module(pm_root))?.hex(),
    core_sha256: if core.exists() { fingerprint.core_tree(core)? } else { null },
  }
}

proc xsht_runner() -> Result[Path] {
  let xsh = xsh_runner()?
  let sibling = fp"{xsh.parent}/xsht"

  return sibling when sibling.exists()

  return p"/bin/xsht" when p"/bin/xsht".exists()

  process.which("xsht")?
}

## Short cause from a failed build's stderr: prefer the XSH error line when one is present, otherwise the last non-empty line.
export proc build_error_cause(text: Str) -> Str {
  let lines = [line.trim() for line in text.split("\n") if line.trim() != ""]
  var index = lines.len() - 1

  while index >= 0 {
    let line = lines[index]
    return line when line.starts_with("err:") or line.starts_with("err[")
    index -= 1
  }

  if lines.len() == 0 { return "" }
  lines[lines.len() - 1]
}

type StderrProgress = {offset: UInt, partial: Bytes}

proc drain_stderr_file(file: FsFile, offset: UInt, partial: Bytes) [fs, error] -> Result[StderrProgress, Error] {
  let size = file.size()?
  let end = size as UInt

  if end <= offset {
    return {offset, partial}
  }

  let chunk = file.read_at(offset, end - offset)?
  let pending = bytes.concat([partial, chunk])
  let lines = pending.split(b"\n")

  for index in range(0, lines.len() - 1) {
    let line = lines[index].decode_lossy()
    eprint --flush $line
  }

  let next_partial = if pending.ends_with(b"\n") { b"" } else { lines[lines.len() - 1] }
  {offset: offset + (chunk.len() as UInt), partial: next_partial}
}

## Runs COMMAND with stderr saved to STDERR_PATH, streaming complete stderr lines to this process as they arrive.
export proc run_streaming_stderr(command: Command, stderr_path: Path) [fs, process, error] -> Result[Status, Error] {
  stderr_path.parent().mkdir()
  stderr_path.write("")
  with file = fs.open_file(stderr_path, writable: false)? {
    let handle = spawn command?
    var offset: UInt = 0
    var partial = b""

    loop {
      let next = drain_stderr_file(file, offset, partial)?
      offset = next.offset
      partial = next.partial

      if let finished = process.wait_timeout([handle], 100ms)? {
        let final = drain_stderr_file(file, offset, partial)?
        offset = final.offset
        partial = final.partial

        let trailing = partial.decode_lossy()

        if trailing != "" {
          eprint --flush $trailing
        }

        return finished.status
      }
    }

    fail "streamed command did not finish"
  }
}

## Builds one prepared recipe into a deterministic payload tarball in executor-owned work.
export proc build_prepared_package(pkg_dir: Path, src: Path, dest: Path, tarball: Path) [fs, process, env, error] -> Result[Unit, Error] {
  let packages = local.load_package_dirs([pkg_dir])?
  let pkg = packages[0]

  if pkg.kind == .Meta {
    dest.remove()
    dest.mkdir()
    tarball.parent.mkdir()
    tarball.write(local.metapackage_payload_marker())
    return
  }

  let makeflags = e"MAKEFLAGS" ?? f"-s -j{cpu.count()}"
  let build_root = e"XSH_PM_BUILD_ROOT" ?? e"LAPUTA_ROOT" ?? "/"

  env ({
    DESTDIR: dest,
    LAPUTA_ROOT: e"LAPUTA_ROOT" ?? "/",
    XSH_PM_PREFIX: pm_env.prefix,
    XSH_PM_SYSCONFDIR: pm_env.sysconfdir,
    XSH_PM_LOCALSTATEDIR: pm_env.localstatedir,
    XSH_PM_LIBDIR: pm_env.libdir,
    XSH_PM_LIBDIR_NAME: pm_env.libdir_name,
    XSH_PM_BINDIR: pm_env.bindir,
    XSH_PM_INCLUDEDIR: pm_env.includedir,
    XSH_PM_MANDIR: pm_env.mandir,
    XSH_PM_NAME: pkg.name,
    XSH_PM_VERSION: pkg.ver,
    XSH_PM_RELEASE: pkg.rel,
    XSH_PM_SOURCE_DIR: src.display(),
    XSH_PM_RECIPE_DIR: pkg_dir.display(),
    XSH_PM_QUIET: "1",
    MAKEFLAGS: makeflags,
    SHELL: fp"{build_root}/usr/bin/xshi",
  }) {
    let runner = fp"{pkg_dir}/run-package-build.xsh"
    let runner_text = """use pm.recipe

proc main(pkg_dir: Path, src: Path, dest: Path) [fs, process, env, error] {
  let pkg = recipe.load_package(pkg_dir)?
  recipe.call_prepare(pkg, src)?
  dest.remove(missing_ok: true)?
  dest.mkdir()?
  recipe.call_build(pkg, src, dest)?
}

main(@args)?
"""

    runner.write(runner_text)
    let trace_path = fp"{pkg_dir.parent}/run-package-build.trace"
    let stderr_path = fp"{pkg_dir.parent}/run-package-build.stderr"
    let xsht = xsht_runner()?
    let command = process.command_argv(
      xsht,
      [
        xsht,
        "trace",
        "--trace-file",
        trace_path,
        runner,
        "--",
        pkg_dir,
        src,
        dest,
      ],
      stderr: stderr_path,
      stderr_append: true,
    )
    let status = run_streaming_stderr(command, stderr_path)?

    let stderr_text = if stderr_path.exists() {
      stderr_path.read_bytes()?.decode_lossy()
    } else {
      ""
    }

    if ! status.ok {
      let outcome = if status.exited() {
        f"package build for {pkg.name} exited with status {status.exit_code()?}"
      } else {
        f"package build for {pkg.name} was signaled"
      }
      let detail = build_error_cause(stderr_text)
      let message = if detail == "" { outcome } else { f"{outcome}: {detail}" }
      return Err(types.PmError.ExtensionFailed(message))
    }
  }

  let manifest = fs.walk(dest)
    |> where .kind == "file" or .kind == "symlink"
    |> map .path.strip_prefix(dest)?
    |> sort-by .display()

  local.validate_and_strip_package(pkg, dest, manifest)
  let etcsums = local.collect_etcsums(dest, manifest)?
  local.write_package_db(dest, pkg, manifest, etcsums)
  let archive_paths = local.collect_archive_paths(dest, pkg.filetree)?
  tarball.parent.mkdir()
  payload_archive.create(tarball, dest, archive_paths)
}
