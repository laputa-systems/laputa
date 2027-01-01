##! Native Linux Docker command construction for Laputa profile builds.
use seed.images
use seed.world
use seed.xsh_seed
use pm.distribution
use pm.signed_head
use pm.util as pm_util
use system.profile as system_profile
use system.types

## The explicitly selected package source for profile planning and execution.
export enum PackageSource { Offline, Legacy(Str), Static(StaticSource) }
## The only host paths a static package source contributes to the container.
export type StaticSource = {config: Path, state: Path}
type PackageConfig = {origins: List[distribution.Origin], roots: List[signed_head.PublicKey]}

## The fixed host paths mounted into the profile build container.
## `laputa_root` is the monorepo checkout: PM, recipes, profiles, and system modules.
## `seed` is the verified local XSH seed; `artifact_root` is the PM artifact store under `.out/`.
## `arch` is the PM target architecture, built natively on `platform`, the host's Docker platform;
## the seed, store, and image all match it.
export type DockerConfig = {
  docker: Path,
  arch: Str,
  platform: Str,
  laputa_root: Path,
  seed: Path,
  output_root: Path,
  artifact_root: Path,
  image: Str,
  source: PackageSource,
  owner: world.WorldOwner,
}

pure bind_safe(value: Path) -> Bool {
  let text = value.display()
  text.starts_with("/") and "," not in text and "\"" not in text and "\n" not in text and "\r" not in text
}

pure overlaps(left: Path, right: Path) -> Bool {
  let a = left.display()
  let b = right.display()
  a == b or a.starts_with(b + "/") or b.starts_with(a + "/")
}

proc source_error(message: Str) -> Error { types.LaputaError.Docker(message) }

proc resolved_destination(value: Path) -> Result[Path, Error] {
  var cursor = path.absolute(value)?
  let components = cursor.display().split("/")
  guard bind_safe(cursor) and "." not in components and ".." not in components else {
    return Err(source_error("unsafe Docker mount path"))
  }
  var missing: List[Str] = []
  while !cursor.exists(follow_symlinks: false)? {
    missing = [cursor.name(), @missing]
    let parent = cursor.parent()
    guard parent != cursor else { return Err(source_error("cannot resolve Docker mount path")) }
    cursor = parent
  }
  var resolved = cursor.resolve()?
  for name in missing { resolved = resolved / name }
  resolved
}

proc validate_mount_paths(checkout: Path, output: Path, artifacts: Path, source: PackageSource) {
  if let Static(value) = source {
    guard bind_safe(path.absolute(checkout)?) else { return Err(source_error("unsafe Docker checkout path")) }
    for mount in [output, artifacts, world.world_kbuild_cache(checkout)] {
      let target = resolved_destination(mount)?
      guard !overlaps(value.state, target) and !overlaps(value.config, target) else {
        return Err(source_error("static package paths must not overlap writable build mounts"))
      }
    }
  }
}

## Validate the explicit static source and its dedicated persistent state directory.
export proc static_source(checkout: Path, state_home: Path, config: Path, state: Path) [fs, process, error] -> Result[PackageSource, Error] {
  guard bind_safe(config) and bind_safe(state) and bind_safe(state_home) else {
    return Err(source_error("static package paths must be absolute and safe for a Docker bind"))
  }
  guard config.metadata()?.kind == "file" else { return Err(source_error("static package config must be a regular file")) }
  let config_path = config.resolve()?
  guard bind_safe(config_path) else { return Err(source_error("unsafe static package config path")) }
  let config_dir = fs.open_root(config_path.parent())?
  let config_name: RelPath = fp"{config_path.name()}".require()?
  let snapshot = config_dir.read_regular(config_name, max_bytes: 65536)?
  let uid = unix.id()?.uid
  let config_parent = config_path.parent().metadata()?
  guard snapshot.uid in [uid, 0] and snapshot.mode.bit_and(0o022) == 0
    and config_parent.uid in [uid, 0] and config_parent.mode.bit_and(0o022) == 0 else {
    return Err(source_error("static package config and its parent must not be writable by other users"))
  }
  let parsed = json.decode(snapshot.data as Str)?.require_exact(PackageConfig)?
  guard !parsed.origins.is_empty() and !parsed.roots.is_empty() else {
    return Err(source_error("static package config requires origins and public roots"))
  }
  for root in parsed.roots {
    let key = root.key.base64_decode()
    guard root.algorithm == "ed25519" and key is Ok(_) and key?.len() == 32 else {
      return Err(source_error("static package config requires Ed25519 public roots"))
    }
  }
  for origin in parsed.origins {
    for address in [origin.heads, origin.objects] {
      let url = net.parse_url(address)?
      guard (url.scheme == "https" or (url.scheme == "http" and pm_util.is_local_repo_url(address)))
        and url.host != null and url.username == "" and url.password == "" and url.query == null and url.fragment == null and address.ends_with("/") else {
        return Err(source_error("static package origins require credential-free HTTPS or loopback HTTP prefixes"))
      }
    }
  }
  let base = state_home / "laputa/package-state"
  guard base.metadata()?.kind == "dir" and state.metadata()?.kind == "dir" else {
    return Err(source_error("static package state must be an existing dedicated directory"))
  }
  let base_path = base.resolve()?
  let state_path = state.resolve()?
  let checkout_path = checkout.resolve()?
  let base_info = base.metadata()?
  let state_info = state.metadata()?
  guard state_path.parent() == base_path and rx"^[A-Za-z0-9][A-Za-z0-9._-]*$".matches(state_path.name())
    and base_info.uid == uid and state_info.uid == uid and base_info.mode.bit_and(0o077) == 0 and state_info.mode.bit_and(0o077) == 0
    and bind_safe(state_path) and !overlaps(state_path, checkout_path) and !overlaps(state_path, config_path)
    and !overlaps(config_path, checkout_path / "target") and !overlaps(config_path, checkout_path / ".out/artifacts")
    and !overlaps(config_path, checkout_path / ".out/cache/linux-kbuild") else {
    return Err(source_error("static package state must be a private dedicated child of the persistent package-state directory outside the checkout"))
  }
  Ok(.Static({config: config_path, state: state_path}))
}

## Select offline, explicitly configured legacy, or explicitly configured static packages.
export proc package_source(checkout: Path) [fs, process, env, error] -> Result[PackageSource, Error] {
  let config = env.get_or("XSH_PM_PACKAGE_CONFIG")?
  let configured = config != "" or env.get("XSH_PM_PACKAGE_CONFIG") is Ok(_)
  let legacy = env.get_or("LAPUTA_REPO_URL")?.trim()
  if !configured { return Ok(if legacy == "" { .Offline } else { .Legacy(legacy) }) }
  let state = env.get_or("XSH_PM_REPO_STATE_DIR")?
  guard config.trim() != "" and state.trim() != "" else {
    return Err(source_error("static packages require XSH_PM_PACKAGE_CONFIG and XSH_PM_REPO_STATE_DIR"))
  }
  guard legacy == "" and env.get_or("XSH_PM_REPO")?.trim() == "" and env.get_or("XSH_PM_REPO_KEY_FILE")?.trim() == "" else {
    return Err(source_error("static packages cannot be combined with legacy repository settings"))
  }
  let home = env.get_or("HOME")?
  guard home.starts_with("/") or env.get_or("XDG_STATE_HOME")?.starts_with("/") else {
    return Err(source_error("static packages require an absolute persistent state home"))
  }
  let state_home = env.get_or("XDG_STATE_HOME", fallback: f"{home}/.local/state")?
  static_source(checkout, fp"{state_home}", fp"{config}", fp"{state}")?
}

proc validate_source(value: DockerConfig) {
  if let Legacy(url) = value.source {
    guard url.trim() != "" else { return Err(source_error("legacy package repository URL must not be empty")) }
  }
  if let Static(source) = value.source {
    let state_home = source.state.parent().parent().parent()
    guard static_source(value.laputa_root, state_home, source.config, source.state)? == value.source else {
      return Err(source_error("static package source changed before Docker execution"))
    }
    validate_mount_paths(value.laputa_root, value.output_root, value.artifact_root, value.source)?
  }
}

proc env_value(name: Str, fallback: Str) -> Str {
  let value = (env.get(name) ?? "").trim()
  return fallback when value == ""

  value
}

## The bind-mounted PM artifact store for one architecture. A bind mount keeps
## every artifact under `.out/`, which `make clean` owns; artifacts are large
## sequential files, where bind-mount I/O matches a named volume.
export pure artifact_store_root(laputa_root: Path, arch: Str) -> Path {
  fp"{laputa_root}/.out/artifacts/{arch}"
}

## Resolve the allowed Docker configuration surface for building `profile_name` natively for `arch`.
export proc build_config(
  laputa_root: Path,
  profile_name: Str,
  arch: Str,
) [fs, process, env, error] -> Result[DockerConfig, Error] {
  let source = package_source(laputa_root)?
  let docker = fp"{env_value("DOCKER", "docker")}"
  let output_root = fp"{laputa_root}/target/laputa/{profile_name}"
  let artifact_root = artifact_store_root(laputa_root, arch)
  validate_mount_paths(laputa_root, output_root, artifact_root, source)?

  if ! docker.exists() {
    let _ = process.which(docker)?
  }

  let seed_arch = xsh_seed.xsh_seed_arch(arch)?
  let seed = xsh_seed.xsh_seed_require(laputa_root, arch)?
  artifact_root.mkdir()
  world.world_kbuild_cache(laputa_root).mkdir()

  let image = images.ensure_package_tools(docker, laputa_root, seed_arch)?
  DockerConfig(
    docker:,
    arch:,
    platform: seed_arch.docker_platform,
    laputa_root:,
    seed:,
    output_root:,
    artifact_root:,
    image:,
    source:,
    owner: {uid: unix.id()?.uid, gid: unix.id()?.gid},
  )
}

## Where every build runner puts the checkout.
export const container_checkout = p"/src/laputa"

## The environment every build runner gives an inner command.
export pure container_environment() -> Map[Str] {
  {
    XSH_MODULE_PATH: "/src/laputa",
    PATH: "/bin:/usr/lib/xsh/core:/usr/bin",
    XSH_PM_BOOTSTRAP_LLVM_ROOT: "/usr/lib/llvm23",
  }
}

pure container_environment_argv() -> List[Str] {
  collect {
    for {key: name, value: text} in container_environment() {
      yield @["--env", f"{name}={text}"]
    }
  }
}

## Construct an exact native-platform Docker invocation for an inner PM command.
export pure docker_command_argv(value: DockerConfig, inner_argv: List[Str]) -> List[Str] {
  var argv = [
    value.docker.display(),
    "run",
    "--rm",
    "--platform",
    value.platform,
    "--mount",
    f"type=bind,src={value.laputa_root},dst=/src/laputa,readonly",
    @xsh_seed.xsh_seed_mount_argv(value.seed),
    "--mount",
    f"type=bind,src={value.output_root},dst=/output",
    "--mount",
    f"type=bind,src={value.artifact_root},dst=/artifacts",
    @world.world_kbuild_cache_mount_argv(value.laputa_root),
    "--workdir",
    "/src/laputa",
    @container_environment_argv(),
  ]

  match value.source {
    Offline => { argv += ["--network", "none"] }
    Legacy(url) => { argv += ["--env", f"XSH_PM_REPO={url}"] }
    Static(source) => {
      argv += ["--mount", f"type=bind,src={source.config},dst=/run/laputa/package-config.json,readonly",
        "--mount", f"type=bind,src={source.state},dst=/var/lib/laputa/package-state",
        "--env", "XSH_PM_PACKAGE_CONFIG=/run/laputa/package-config.json",
        "--env", "XSH_PM_REPO_STATE_DIR=/var/lib/laputa/package-state"]
    }
  }

  argv.push(value.image).extend(world.world_owned_argv(value.owner, inner_argv))
}

## Construct the sole PM planning command used by a SystemProfile, with only profile-declared direct roots and its separate kernel package.
export pure docker_pm_plan_argv(profile: types.SystemProfile, arch: Str) -> List[Str] {
  var argv = ["/bin/xsh", "/src/laputa/pm.xsh", "--", "repo", "plan", "--repo", "/src/laputa"]

  for package_name in system_profile.runtime_roots(profile, arch) {
    argv += ["--root", package_name]
  }

  argv += ["--root", profile.kernel_package, "--target", f"{arch}-linux-musl", "--output", "/output/build-plan.json"]
  argv
}

## Construct the typed in-container generation-plan projection without executing or composing artifacts.
export pure docker_generation_plan_argv(profile: types.SystemProfile) -> List[Str] {
  [
    "/bin/xsh",
    "/src/laputa/system/container_build.xsh",
    "--",
    "plan",
    profile.name,
    "1",
  ]
}

## Construct the typed in-container artifact execution, generation composition, kernel extraction, ext4, and GPT workflow.
export pure docker_profile_build_argv(profile: types.SystemProfile, jobs: Int) -> List[Str] {
  [
    "/bin/xsh",
    "/src/laputa/system/container_build.xsh",
    "--",
    "build",
    profile.name,
    f"{jobs}",
  ]
}

## Return the structured host command that executes an exact Docker invocation.
export proc command(value: DockerConfig, inner_argv: List[Str]) [fs, process, error] -> Result[Command, Error] {
  validate_source(value)?
  value.output_root.mkdir()
  process.command_argv(value.docker, docker_command_argv(value, inner_argv), value.laputa_root)
}

## Reject an image whose architecture is not the configured native platform's.
export proc require_image_architecture(platform: Str, architecture: Str) [error] -> Result[Unit, Error] {
  guard f"linux/{architecture}" == platform else {
    return Err(types.LaputaError.Docker(f"Docker runner reports {architecture}; native {platform} is required"))
  }
}

## Reject Docker images that are not the native execution substrate.
export proc verify_image_architecture(value: DockerConfig) [process, error] -> Result[Unit, Error] {
  let output = run.text $value.docker image inspect --format "{{.Architecture}}" $value.image
  require_image_architecture(value.platform, output.trim())
}

## Run a profile-owned Docker command only after the runner image proves it is native.
export proc docker_run(value: DockerConfig, inner_argv: List[Str]) [fs, process, error] -> Result[Unit, Error] {
  validate_source(value)?
  verify_image_architecture(value)
  let status = process.run(command(value, inner_argv)?)?

  if ! status.ok {
    return Err(types.LaputaError.Docker(f"Docker command failed for {value.image}"))
  }
}

## Run a profile build while atomically replacing its log only after Docker exits successfully.
export proc docker_run_logged(value: DockerConfig, inner_argv: List[Str], log: Path) [fs, process, error] {
  validate_source(value)?
  verify_image_architecture(value)
  validate_source(value)?
  log.parent.mkdir()
  atomically replace log as temporary {
    let status = process.run(
      process.command_argv(value.docker, docker_command_argv(value, inner_argv), value.laputa_root, stdout: temporary),
    )?

    if ! status.ok {
      return Err(types.LaputaError.Docker(f"Docker command failed for {value.image}"))
    }

    fs.fsync(temporary)
  }
}

## Run the sole profile PM-plan adapter through the checked native runner.
export proc docker_plan(value: DockerConfig, profile: types.SystemProfile) [fs, process, error] -> Result[Unit, Error] {
  docker_run(value, docker_pm_plan_argv(profile, value.arch))
}

## Project one saved BuildPlan to its typed generation plan through the native runner.
export proc docker_generation_plan(value: DockerConfig, profile: types.SystemProfile) [fs, process, error] -> Result[Unit, Error] {
  docker_run(value, docker_generation_plan_argv(profile))
}

## Build one complete profile image through the native runner and keep its build log transactional.
export proc docker_profile_build(
  value: DockerConfig,
  profile: types.SystemProfile,
  jobs: Int,
  log: Path,
) [fs, process, error] -> Result[Unit, Error] {
  guard jobs >= 1 else {
    return Err(types.LaputaError.Usage("laputa build jobs must be positive"))
  }

  docker_run_logged(value, docker_profile_build_argv(profile, jobs), log)
}
