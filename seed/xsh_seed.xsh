##! The local XSH seed: static musl `xsh` and `xsht`, `xshi` as a link to `xsh`, and the core applet tarball. Acquired from the published XSH release XSH_COMMIT pins by default; built from the XSH_ROOT checkout only in source mode.

## One supported seed architecture and the names each tool uses for it.
export type SeedArch = {arch: Str, triple: Str, docker_platform: Str, release_suffix: Str}

## One environment variable passed to the seed build container.
export type SeedEnvVar = {name: Str, value: Str}

## Errors raised when the seed inputs, build, or outputs violate their contract.
export error SeedError = Usage : Usage | Missing : NotFound | Failed : ProcessFailure

const xsh_seed_manifest_format = "laputa-xsh-seed-3"
const xsh_seed_features = "xsh/net xsh/ssh xsh/tools"
const xsh_seed_test_tool_features = "xsht/native-tests"
# Mirrors XSH's dev/targets.xsh distribution features for the published release binaries.
const xsh_seed_release_features = "xsh/net xsh/ssh xsh/tools xsh/allocator-bun"
const xsh_seed_release_test_features = "xsht/native-tests,xsht/allocator-bun"
type SeedManifest = {format: Str, arch: Str, triple: Str, features: Str, xsh_locked: Str, files: Map[Str]}

pure seed_features() -> Str {
  f"{xsh_seed_features} {xsh_seed_test_tool_features}"
}
const xsh_seed_musl_rustflags = "-C target-feature=+crt-static -C link-arg=--defsym=__isoc23_sscanf=sscanf -C link-arg=--defsym=__isoc23_strtol=strtol"

# The programs a seed build compiles.
const xsh_seed_programs = ["xsh", "xsht"]

## The runners a seed directory holds beside its manifest: the programs, and `xshi`, a link to `xsh`, which is the interactive shell under that name. `core` is the tarball's extracted tree.
export const xsh_seed_binaries = ["xsh", "xshi", "xsht"]

## The XSH image whose toolchain and musl CRT objects every Linux XSH build links against.
## Each Dockerfile.test pins its own nightly and builds run offline, so the tag
## names the Dockerfile's digest; the Makefile's XSH_TEST_IMAGE derives the same tag.
export proc xsh_seed_build_image(xsh_root: Path) [fs, error] -> Result[Str, Error] {
  let digest = hash.sha256(fp"{xsh_root}/Dockerfile.test")?.hex()
  f"xsh-test:{digest[..16]}"
}

const FULL_COMMIT_ID = rx"^[0-9a-f]{40}$"
const LOCK_ASSIGNMENT = rx"^([A-Z_][A-Z0-9_]*)=([A-Za-z0-9_./:@+%=,-]*)$"
const GIT_REVISION = rx"^[A-Za-z0-9][A-Za-z0-9._/-]*$"

## One assignment from `infra/asterinas/inputs.lock`. The file is read as plain NAME=value lines, and the last assignment of a name wins.
## Anything a shell would interpret (export, quotes, substitutions, inline comments, spaces) is an error, not a guess.
export proc locked_input(root: Path, name: Str) [fs, error] -> Result[Str, Error] {
  var found = ""
  var seen = false
  var number = 0

  for line in fp"{root}/infra/asterinas/inputs.lock".lines()? {
    number += 1
    continue when line == "" or line.starts_with("#")
    let assignment = LOCK_ASSIGNMENT.captures(line)
    guard assignment.len() == 3 else { fail f"infra/asterinas/inputs.lock line {number} is not a plain NAME=value assignment: {line}" }

    if assignment[1] == name {
      found = assignment[2]
      seen = true
    }
  }

  guard seen else { fail f"infra/asterinas/inputs.lock has no {name}" }
  found
}

## The XSH commit `infra/asterinas/inputs.lock` pins, which the Developer drill runs unless it is given another revision.
export proc locked_xsh_commit(root: Path) [fs, error] -> Result[Str, Error] {
  let commit = locked_input(root, "XSH_COMMIT")?
  assert FULL_COMMIT_ID.matches(commit), f"XSH_COMMIT is not a full commit id: {commit}"
  commit
}

## The revision of a Git ref or commit the Developer drill may put on the guest kernel command line.
export pure developer_revision(revision: Str) -> Result[Str, Error] {
  guard GIT_REVISION.matches(revision) and !(".." in revision) and !revision.ends_with("/") and !revision.ends_with(".lock") else {
    return Err(SeedError.Usage(f"not a Git ref or commit id: {revision}"))
  }

  revision
}

## Remove a dangling symbolic link where the seed's Cargo target directory belongs; any other state is left alone.
export proc xsh_seed_clear_dangling_target(target: Path) [fs, error] -> Result[Unit, Error] {
  target.unlink() when (target.is_symlink() ?? false) and !target.exists()
}

## Resolve a seed architecture name.
export pure xsh_seed_arch(arch: Str) -> Result[SeedArch, Error] {
  match arch {
    "aarch64" => {arch: "aarch64", triple: "aarch64-unknown-linux-musl", docker_platform: "linux/arm64", release_suffix: "aarch64-linux-musl"}
    "x86_64" => {arch: "x86_64", triple: "x86_64-unknown-linux-musl", docker_platform: "linux/amd64", release_suffix: "x86_64-linux-musl"}
    else => Err(SeedError.Usage(f"unsupported seed architecture {arch}; expected aarch64 or x86_64"))
  }
}

## The derived seed output directory for one architecture.
export pure xsh_seed_dir(laputa_root: Path, arch: Str) -> Path {
  fp"{laputa_root}/.out/seed/{arch}"
}

## The seed manifest recording product digests and the XSH revision that built them.
export pure xsh_seed_manifest_path(laputa_root: Path, arch: Str) -> Path {
  fp"{xsh_seed_dir(laputa_root, arch)}/manifest.json"
}

## Where a seed build keeps Cargo's output between runs.
export pure xsh_seed_cargo_target(laputa_root: Path) -> Path {
  fp"{laputa_root}/.out/xsh-target"
}

## The Cargo home whose registry and Git checkouts `fetch` fills.
export pure xsh_seed_cargo_home(laputa_root: Path) -> Path {
  fp"{laputa_root}/.cache/cargo"
}

pure xsh_seed_cargo_registry(laputa_root: Path) -> Path {
  fp"{xsh_seed_cargo_home(laputa_root)}/registry"
}

pure xsh_seed_cargo_git(laputa_root: Path) -> Path {
  fp"{xsh_seed_cargo_home(laputa_root)}/git"
}

pure xsh_seed_registry_stamp(laputa_root: Path) -> Path {
  fp"{xsh_seed_cargo_home(laputa_root)}/Cargo.lock.sha256"
}

proc xsh_seed_registry_key(xsh_root: Path) -> Result[Str] {
  let lock = hash.sha256(fp"{xsh_root}/Cargo.lock")?.hex()
  let config = hash.sha256(fp"{xsh_root}/.cargo/config.toml")?.hex()
  f"{lock}:{config}"
}

## The same static musl flags for a clang driver that links with the packaged LLD.
## LLD 23.1.5 does not extract the libc.a member a --defsym names, so -u pulls each one first.
export pure xsh_seed_clang_rustflags() -> Str {
  let aliases = xsh_seed_musl_rustflags.replace("link-arg=--defsym", with: "link-arg=-Wl,--defsym")
  f"-C link-arg=-Wl,-u,sscanf -C link-arg=-Wl,-u,strtol {aliases}"
}

## The Rust flags XSH's Linux test path sets for a static musl target.
## These mirror XSH's `dev/targets.xsh::docker_test_env`; the `__isoc23_*`
## aliases match the CRT objects in the `xsh-test` image.
export pure xsh_seed_rustflags_env(value: SeedArch) -> Result[SeedEnvVar, Error] {
  let flags = xsh_seed_musl_rustflags

  match value.triple {
    "x86_64-unknown-linux-musl" => {name: "CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS", value: flags}
    "aarch64-unknown-linux-musl" => {name: "CARGO_TARGET_AARCH64_UNKNOWN_LINUX_MUSL_RUSTFLAGS", value: flags}
    else => Err(SeedError.Usage(f"no musl link flags for {value.triple}"))
  }
}

## The environment of every seed compilation, whatever runs it.
export pure xsh_seed_cargo_environment(value: SeedArch) -> Result[List[SeedEnvVar], Error] {
  [
    {name: "CARGO_TARGET_DIR", value: "/target"},
    {name: "CARGO_NET_OFFLINE", value: "true"},
    {name: "CARGO_PROFILE_RELEASE_LTO", value: "false"},
    {name: "CARGO_PROFILE_RELEASE_INCREMENTAL", value: "true"},
    xsh_seed_rustflags_env(value)?,
  ]
}

pure xsh_seed_cargo_command(value: SeedArch, jobs: Int) -> List[Str] {
  ["cargo", "build", "--locked", "--offline", "--release", "-j", f"{jobs}", "--target", value.triple]
}

## Build the shipped `xsh`, without the cached crates touching the network.
export pure xsh_seed_products_command(value: SeedArch, jobs: Int) -> List[Str] {
  [
    @xsh_seed_cargo_command(value, jobs),
    "-p",
    "xsh",
    "--no-default-features",
    "--features",
    xsh_seed_features,
    "--bin",
    "xsh",
  ]
}

## Build the distribution test tool, without the cached crates touching the network.
export pure xsh_seed_test_tool_command(value: SeedArch, jobs: Int) -> List[Str] {
  [
    @xsh_seed_cargo_command(value, jobs),
    "-p",
    "xsht",
    "--no-default-features",
    "--features",
    xsh_seed_test_tool_features,
    "--bin",
    "xsht",
  ]
}

pure xsh_seed_docker_cargo_argv(
  docker: Path,
  image: Str,
  laputa_root: Path,
  xsh_root: Path,
  value: SeedArch,
  command: List[Str],
) -> Result[List[Str], Error] {
  let environment = collect {
    for variable in xsh_seed_cargo_environment(value)? {
      yield @["--env", f"{variable.name}={variable.value}"]
    }
  }
  [
    docker.display(),
    "run",
    "--rm",
    "--platform",
    value.docker_platform,
    "--network",
    "none",
    "--mount",
    f"type=bind,src={xsh_root},dst=/work,readonly",
    "--mount",
    f"type=bind,src={xsh_seed_cargo_target(laputa_root)},dst=/target",
    "--mount",
    f"type=bind,src={xsh_seed_cargo_registry(laputa_root)},dst=/root/.cargo/registry",
    "--mount",
    f"type=bind,src={xsh_seed_cargo_git(laputa_root)},dst=/root/.cargo/git",
    "--workdir",
    "/work",
    @environment,
    image,
    @command,
  ]
}

## Construct the offline release build of the shipped XSH products inside `xsh-test`.
export pure xsh_seed_cargo_build_argv(
  docker: Path,
  image: Str,
  laputa_root: Path,
  xsh_root: Path,
  value: SeedArch,
  jobs: Int,
) -> Result[List[Str], Error] {
  xsh_seed_docker_cargo_argv(docker, image, laputa_root, xsh_root, value, xsh_seed_products_command(value, jobs))
}

## Construct the offline build of the distribution test tool inside `xsh-test`.
export pure xsh_seed_cargo_test_tool_argv(
  docker: Path,
  image: Str,
  laputa_root: Path,
  xsh_root: Path,
  value: SeedArch,
  jobs: Int,
) -> Result[List[Str], Error] {
  xsh_seed_docker_cargo_argv(docker, image, laputa_root, xsh_root, value, xsh_seed_test_tool_command(value, jobs))
}

## Construct the networked crate fetch that fills `.cache/cargo` for every target.
export pure xsh_seed_cargo_fetch_argv(docker: Path, image: Str, laputa_root: Path, xsh_root: Path, value: SeedArch) -> List[Str] {
  [
    docker.display(),
    "run",
    "--rm",
    "--platform",
    value.docker_platform,
    "--mount",
    f"type=bind,src={xsh_root},dst=/work,readonly",
    "--mount",
    f"type=bind,src={xsh_seed_cargo_registry(laputa_root)},dst=/root/.cargo/registry",
    "--mount",
    f"type=bind,src={xsh_seed_cargo_git(laputa_root)},dst=/root/.cargo/git",
    "--workdir",
    "/work",
    image,
    "cargo",
    "fetch",
    "--locked",
  ]
}

## Run a seed command and report its exit status to the owning boundary.
export proc xsh_seed_command_ok(docker: Path, argv: List[Str], cwd: Path) [fs, process, error] -> Result[Bool, Error] {
  let status = process.run(process.command_argv(docker, argv, cwd))?
  status.ok
}

proc xsh_seed_run(docker: Path, argv: List[Str], cwd: Path, what: Str) {
  return Err(SeedError.Failed(f"{what} failed")) unless xsh_seed_command_ok(docker, argv, cwd)
}

## Report whether a local Docker image exists.
export proc xsh_seed_image_exists(docker: Path, image: Str, cwd: Path) [fs, process, error] -> Result[Bool, Error] {
  let handle = fs.tempdir()?
  let quiet = fp"{handle.host_path()?}/inspect"
  let status = process.run(
    process.command_argv(docker, [docker, "image", "inspect", image], cwd, stdout: quiet, stderr: quiet),
  )?
  status.ok
}

## Require XSH_ROOT to be an XSH checkout.
export proc xsh_seed_require_checkout(xsh_root: Path) [fs, error] -> Result[Unit, Error] {
  for required in [fp"{xsh_root}/Cargo.lock", fp"{xsh_root}/.cargo/config.toml", fp"{xsh_root}/Dockerfile.test", fp"{xsh_root}/core"] {
    guard required.exists() else {
      return Err(SeedError.Missing(f"XSH_ROOT is not an XSH checkout: {required} is missing"))
    }
  }
}

## Build the `xsh-test` image with BuildKit, whose Dockerfile.test reads the TARGETARCH it sets; the Makefile's host-xsh runs the same command.
export pure xsh_seed_image_build_argv(docker: Path, image: Str, xsh_root: Path, value: SeedArch) -> List[Str] {
  [
    docker.display(),
    "buildx",
    "build",
    "--load",
    "--platform",
    value.docker_platform,
    "--tag",
    image,
    "--file",
    fp"{xsh_root}/Dockerfile.test".display(),
    xsh_root.display(),
  ]
}

## Fetch the seed's networked inputs: the `xsh-test` image and the crate registry for XSH_ROOT's Cargo.lock.
export proc xsh_seed_fetch(docker: Path, laputa_root: Path, xsh_root: Path, value: SeedArch) [fs, process, error] -> Result[Unit, Error] {
  xsh_seed_require_checkout(xsh_root)
  let image = xsh_seed_build_image(xsh_root)?

  if ! xsh_seed_image_exists(docker, image, laputa_root) {
    xsh_seed_run(
      docker,
      xsh_seed_image_build_argv(docker, image, xsh_root, value),
      laputa_root,
      f"building {image} from {xsh_root}/Dockerfile.test",
    )
  }

  xsh_seed_cargo_registry(laputa_root).mkdir()
  xsh_seed_cargo_git(laputa_root).mkdir()
  xsh_seed_run(
    docker,
    xsh_seed_cargo_fetch_argv(docker, image, laputa_root, xsh_root, value),
    laputa_root,
    "fetching XSH crates",
  )
  xsh_seed_record_registry(laputa_root, xsh_root)
}

## Record that the Cargo home holds every crate XSH_ROOT's lock and registry configuration name.
export proc xsh_seed_record_registry(laputa_root: Path, xsh_root: Path) [fs, error] -> Result[Unit, Error] {
  xsh_seed_registry_stamp(laputa_root).write_atomic(xsh_seed_registry_key(xsh_root)?)
}

## Require a Cargo home that `fetch` filled for XSH_ROOT's lock and registry configuration.
export proc xsh_seed_require_registry(laputa_root: Path, xsh_root: Path) [fs, error] -> Result[Unit, Error] {
  let stamp = xsh_seed_registry_stamp(laputa_root)
  let lock = xsh_seed_registry_key(xsh_root)?

  if ! stamp.exists() or stamp.read_text()?.trim() != lock {
    return Err(SeedError.Missing(f"the cached crate registry does not match {xsh_root}'s Cargo lock and configuration; run `make fetch`"))
  }
}

proc xsh_seed_require_fetched(docker: Path, laputa_root: Path, xsh_root: Path) -> Result[Str] {
  let image = xsh_seed_build_image(xsh_root)?
  guard xsh_seed_image_exists(docker, image, laputa_root) else {
    return Err(SeedError.Missing(f"Docker image {image} is missing; run `make fetch`"))
  }

  xsh_seed_require_registry(laputa_root, xsh_root)
  image
}

## XSH release packaging installs commands without `.xsh` and keeps library
## modules as `lib/*.xsh` so `use lib.*` resolves beside the commands. This
## mirrors XSH's `dev/release.xsh::core_install_path`.
export pure xsh_seed_core_install_path(relative_source: Path) -> Path {
  return fp"core/{relative_source}" when relative_source.display().starts_with("lib/")

  let relative = relative_source.display()
  let command = if relative.ends_with(".xsh") {
    relative.byte_slice(0, length: relative.byte_len() - 4)
  } else {
    relative
  }
  fp"core/{command}"
}

proc xsh_seed_core_sources(xsh_root: Path) -> Result[List[Path]] {
  let core = fp"{xsh_root}/core"
  let sources = collect {
    for entry in fs.walk(core, hidden: true)? {
      if entry.kind == "file" and entry.path.ext() == "xsh" {
        let relative = entry.path.relative_to(core)

        yield relative unless relative.display().starts_with("tests/")
      }
    }
  }

  sources |> sort
}

proc xsh_seed_core_digest(xsh_root: Path, sources: List[Path]) [fs, error] -> Result[Str] {
  let lines = [f"{relative}\t{hash.sha256(fp"{xsh_root}/core/{relative}")?.hex()}" for relative in sources]
  bytes.from_text(lines.join("\n") + "\n").sha256().hex()
}

proc xsh_seed_write_core(xsh_root: Path, sources: List[Path], archive_path: Path) {
  tempdir stage {
    let entries = collect {
      for relative in sources {
        let installed = xsh_seed_core_install_path(relative)
        let mode = if relative.display().starts_with("lib/") { 0o644 } else { 0o755 }
        fs.install(fp"{xsh_root}/core/{relative}", fp"{stage}/{installed}", mode, parents: true, overwrite: true)
        yield installed
      }
    }

    atomically replace archive_path as temporary {
      archive.create(temporary, stage, entries, .Tar, compression: .Xz, collision: .Replace)
    }
  }
}

proc xsh_seed_is_shell_link(shell: Path) -> Result[Bool] {
  (shell.is_symlink() ?? false) and shell.readlink()? == p"xsh"
}

## Install a built binary as an executable, unless the same bytes are already there.
export proc xsh_seed_publish_binary(source: Path, dest: Path) [fs, error] {
  guard source.exists() else {
    return Err(SeedError.Missing(f"cargo did not produce {source}"))
  }

  return when dest.exists() and hash.sha256(dest)?.hex() == hash.sha256(source)?.hex()

  let temporary = fp"{dest}.tmp"
  fs.install(source, temporary, 0o755, parents: true, overwrite: true)
  temporary.rename(to: dest, overwrite: true)
}

proc xsh_seed_git_text(xsh_root: Path, argv: List[Str]) -> Result[Str] {
  let output = run.text git -C $xsh_root @argv
  output.trim()
}

proc xsh_seed_previous_core_digest(manifest: Path) -> Result[Str] {
  return "" unless manifest.exists()

  let value = json.read(manifest)?.require(Record)?
  let digest: Str = value.get("core_sources_sha256")?.require()?
  digest
}

## Require XSH_ROOT to be a checkout that contains the pinned XSH commit, and make its Cargo target directory.
export proc xsh_seed_prepare(laputa_root: Path, xsh_root: Path) [fs, process, error] -> Result[Unit, Error] {
  xsh_seed_require_checkout(xsh_root)
  let locked = locked_xsh_commit(laputa_root)?
  let head = xsh_seed_git_text(xsh_root, ["rev-parse", "HEAD"])?
  let status = process.run(process.command_argv(p"git", ["git", "-C", xsh_root, "merge-base", "--is-ancestor", locked, head], laputa_root))?
  if ! status.ok {
    return Err(SeedError.Failed(f"XSH checkout commit {head} does not contain locked XSH commit {locked}; update XSH_ROOT to a descendant of {locked}"))
  }
  let target = xsh_seed_cargo_target(laputa_root)
  xsh_seed_clear_dangling_target(target)
  target.mkdir()
}

## Build the seed for one architecture from XSH_ROOT and record its manifest.
export proc xsh_seed_build(
  docker: Path,
  laputa_root: Path,
  xsh_root: Path,
  value: SeedArch,
  jobs: Int,
) [fs, process, error] {
  guard jobs >= 1 else {
    return Err(SeedError.Usage("seed build jobs must be positive"))
  }

  xsh_seed_prepare(laputa_root, xsh_root)
  let image = xsh_seed_require_fetched(docker, laputa_root, xsh_root)?
  xsh_seed_run(
    docker,
    xsh_seed_cargo_build_argv(docker, image, laputa_root, xsh_root, value, jobs)?,
    laputa_root,
    f"building the {value.arch} XSH seed",
  )
  xsh_seed_run(
    docker,
    xsh_seed_cargo_test_tool_argv(docker, image, laputa_root, xsh_root, value, jobs)?,
    laputa_root,
    f"building the {value.arch} XSH distribution test tool",
  )
  xsh_seed_publish(laputa_root, xsh_root, value)
}

## Publish the products Cargo left in the target directory, with XSH_ROOT's core applets and the manifest that records both.
export proc xsh_seed_publish(laputa_root: Path, xsh_root: Path, value: SeedArch) [fs, process, error] -> Result[Unit, Error] {
  let out = xsh_seed_dir(laputa_root, value.arch)
  let manifest = xsh_seed_manifest_path(laputa_root, value.arch)
  out.mkdir()

  for product in xsh_seed_programs {
    xsh_seed_publish_binary(
      fp"{xsh_seed_cargo_target(laputa_root)}/{value.triple}/release/{product}",
      fp"{out}/{product}",
    )
  }

  let shell = fp"{out}/xshi"
  if ! xsh_seed_is_shell_link(shell)? {
    shell.remove()
    shell.symlink(to: p"xsh")
  }

  let core_archive = fp"{out}/core.tar.xz"
  let sources = xsh_seed_core_sources(xsh_root)?
  let core_digest = xsh_seed_core_digest(xsh_root, sources)?

  let core_tree = fp"{out}/core"

  if ! core_archive.exists() or xsh_seed_previous_core_digest(manifest)? != core_digest {
    xsh_seed_write_core(xsh_root, sources, core_archive)
    core_tree.remove()
  }

  if ! core_tree.exists() {
    archive.extract(core_archive, out, .Tar, compression: .Xz, collision: .Replace)
  }

  var files: Map[Str] = {product: hash.sha256(fp"{out}/{product}")?.hex() for product in xsh_seed_programs}
  files["core.tar.xz"] = hash.sha256(core_archive)?.hex()

  let dirty = xsh_seed_git_text(xsh_root, ["status", "--porcelain"])? != ""
  let record = {
    format: xsh_seed_manifest_format,
    arch: value.arch,
    triple: value.triple,
    cargo_profile: "release, lto=false, incremental",
    features: seed_features(),
    xsh_commit: xsh_seed_git_text(xsh_root, ["rev-parse", "HEAD"])?,
    xsh_dirty: dirty,
    xsh_locked: locked_xsh_commit(laputa_root)?,
    core_sources_sha256: core_digest,
    files,
  }
  let text = json.encode(record, pretty: true)? + "\n"

  if ! manifest.exists() or manifest.read_text()? != text {
    manifest.write_atomic(text)
  }
}

## The published release asset names for one seed architecture: the target runners and the arch-independent core tarball.
export pure xsh_seed_release_asset_names(value: SeedArch, tag: Str) -> List[Str] {
  [f"xsh-{tag}-{value.release_suffix}", f"xsht-{tag}-{value.release_suffix}", f"core-{tag}.tar.xz"]
}

## The .sha256 sidecar asset name for a release artifact: archives drop their .tar.xz suffix first.
export pure xsh_seed_release_sidecar_name(name: Str) -> Str {
  if name.ends_with(".tar.xz") {
    f"{name.byte_slice(0, length: name.byte_len() - 7)}.sha256"
  } else {
    f"{name}.sha256"
  }
}

## The digest a release .sha256 sidecar records for its artifact.
export pure xsh_seed_sidecar_digest(text: Str) -> Str {
  let fields = text.trim().split(" ") |> where . != ""
  fields.get(0) ?? ""
}

proc xsh_seed_download(curl: Path, url: Str, dest: Path) [process, error] {
  let status = run.status $curl "-sS" "--fail" "--location" "--proto" "=https" $url "-o" $dest > /dev/null 2> /dev/null
  guard status.ok else {
    return Err(SeedError.Failed(f"download failed: {url}"))
  }
}

proc xsh_seed_download_verified(curl: Path, base: Str, name: Str, stage: Path) [fs, process, error] -> Result[Path, Error] {
  let dest = fp"{stage}/{name}"
  xsh_seed_download(curl, f"{base}/{name}", dest)
  let sidecar = fp"{stage}/{xsh_seed_release_sidecar_name(name)}"
  xsh_seed_download(curl, f"{base}/{xsh_seed_release_sidecar_name(name)}", sidecar)
  let expected = xsh_seed_sidecar_digest(sidecar.read_text()?)
  let actual = hash.sha256(dest)?.hex()
  guard actual == expected else {
    return Err(SeedError.Failed(f"{name} sha256 {actual}, its release sidecar records {expected}"))
  }
  dest
}

pure xsh_seed_release_manifest_features() -> Str {
  f"{xsh_seed_release_features} {xsh_seed_release_test_features}"
}

## Acquire the seed for one architecture from the published XSH release XSH_COMMIT pins, verifying every artifact against its .sha256 sidecar, and record its manifest.
export proc xsh_seed_release(laputa_root: Path, value: SeedArch) [fs, process, error] -> Result[Unit, Error] {
  let commit = locked_xsh_commit(laputa_root)?
  let tag = f"release-{commit}"
  let base = f"https://github.com/laputa-systems/xsh/releases/download/{tag}"
  let curl = process.which("curl")?
  tempdir stage {
    let names = xsh_seed_release_asset_names(value, tag)
    let xsh_path = xsh_seed_download_verified(curl, base, names[0], stage)?
    let xsht_path = xsh_seed_download_verified(curl, base, names[1], stage)?
    let core_path = xsh_seed_download_verified(curl, base, names[2], stage)?
    let out = xsh_seed_dir(laputa_root, value.arch)
    let manifest = xsh_seed_manifest_path(laputa_root, value.arch)
    out.mkdir()
    xsh_seed_publish_binary(xsh_path, fp"{out}/xsh")
    xsh_seed_publish_binary(xsht_path, fp"{out}/xsht")
    let shell = fp"{out}/xshi"
    if ! xsh_seed_is_shell_link(shell)? {
      shell.remove()
      shell.symlink(to: p"xsh")
    }
    let core_archive = fp"{out}/core.tar.xz"
    fs.install(core_path, core_archive, 0o644, parents: true, overwrite: true)
    fp"{out}/core".remove()
    archive.extract(core_archive, out, .Tar, compression: .Xz, collision: .Replace)
    var files: Map[Str] = {product: hash.sha256(fp"{out}/{product}")?.hex() for product in xsh_seed_programs}
    files["core.tar.xz"] = hash.sha256(core_archive)?.hex()
    let record = {
      format: xsh_seed_manifest_format,
      arch: value.arch,
      triple: value.triple,
      cargo_profile: "published release",
      features: xsh_seed_release_manifest_features(),
      xsh_commit: commit,
      xsh_dirty: false,
      xsh_locked: commit,
      core_sources_sha256: files["core.tar.xz"],
      files,
    }
    let text = json.encode(record, pretty: true)? + "\n"
    if ! manifest.exists() or manifest.read_text()? != text {
      manifest.write_atomic(text)
    }
  }
}

## Verify a built seed: every product exists and matches the digest its manifest records.
export proc xsh_seed_require(laputa_root: Path, arch: Str) [fs, error] -> Result[Path, Error] {
  let out = xsh_seed_dir(laputa_root, arch)
  let manifest = xsh_seed_manifest_path(laputa_root, arch)

  if ! manifest.exists() {
    return Err(SeedError.Missing(f"the {arch} XSH seed is missing at {out}; run `make seed`"))
  }

  let value = json.read(manifest)?.require(SeedManifest)?
  if value.format != xsh_seed_manifest_format {
    return Err(SeedError.Failed(f"{manifest} has format {value.format}; run `make seed`"))
  }
  let target = xsh_seed_arch(arch)?
  if value.arch != target.arch or value.triple != target.triple or (value.features != seed_features() and value.features != xsh_seed_release_manifest_features()) {
    return Err(SeedError.Failed(f"{manifest} requires {target.triple} built from source or from the published release; run `make seed`"))
  }
  let built_for = value.xsh_locked
  let locked = locked_xsh_commit(laputa_root)?
  if built_for != locked {
    return Err(SeedError.Failed(f"the {arch} XSH seed was built for locked XSH commit {built_for}, and the lock now names {locked}; run `make seed`"))
  }

  for name in xsh_seed_programs.push("core.tar.xz") {
    let expected = value.files.get(name)?
    let file = fp"{out}/{name}"

    if ! file.exists() or hash.sha256(file)?.hex() != expected {
      return Err(SeedError.Failed(f"{file} does not match {manifest}; run `make seed`"))
    }
  }

  if ! xsh_seed_is_shell_link(fp"{out}/xshi")? {
    return Err(SeedError.Failed(f"{out}/xshi is not a link to xsh; run `make seed`"))
  }

  if ! fp"{out}/core".exists() {
    return Err(SeedError.Missing(f"the extracted core tree {out}/core is missing; run `make seed`"))
  }

  out
}

type Applet = {mode: Int, sha256: Str}
enum CoreEntry { Directory(Int), File(Applet) }

proc core_files(directory: Path) -> Result[Map[CoreEntry]] {
  let root = path.absolute(directory)?.normalize()
  guard root.is_dir() and ! root.is_symlink() else {
    return Err(SeedError.Failed(f"invalid seed core directory: {root}"))
  }
  var files: Map[CoreEntry] = {}
  files["."] = .Directory(root.metadata()?.mode % 512)
  for entry in fs.walk(root, hidden: true)? {
    let name = entry.path.strip_prefix(root)?.display()
    if entry.kind == "dir" {
      files[name] = .Directory(entry.path.metadata()?.mode % 512)
    } else if entry.kind == "file" {
      let mode = entry.path.metadata()?.mode % 4096
      files[name] = .File({mode, sha256: hash.sha256(entry.path)?.hex()})
    } else {
      return Err(SeedError.Failed(f"unexpected {entry.kind} in seed core: {entry.path}"))
    }
  }
  files
}

## The smoke container mounts loose applets while the guest package extracts the archive.
export proc verify_mounted_core(seed: Path) [fs, error] -> Result[Unit, Error] {
  tempdir stage {
    archive.extract(fp"{seed}/core.tar.xz", stage, .Tar, compression: .Xz)
    let expected = core_files(fp"{stage}/core")?
    if expected.is_empty() or core_files(fp"{seed}/core")? != expected {
      return Err(SeedError.Failed(f"{seed}/core differs from core.tar.xz"))
    }
  }
}

## Construct the read-only Docker mounts that place a verified seed in a container.
## Binaries and core applets come from one seed directory, so a container
## never pairs one XSH build's interpreter with another build's applets.
export pure xsh_seed_mount_argv(seed: Path) -> List[Str] {
  let argv = collect {
    for product in xsh_seed_binaries {
      yield @["--mount", f"type=bind,src={seed}/{product},dst=/bin/{product},readonly"]
    }
  }

  argv.extend(["--mount", f"type=bind,src={seed}/core,dst=/usr/lib/xsh/core,readonly"])
}
