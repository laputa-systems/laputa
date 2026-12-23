##! Profile-output paths and the typed package-plan Docker adapter.
use system.build_store
use system.docker
use system.image
use system.native
use system.types

## What runs the package plan and the image composition: the package-tools container, or the installed system's own tools.
export enum ProfileRunner { InDocker(docker.DockerConfig), Installed(native.NativeConfig) }

## The durable host output paths owned by one system profile.
export type ProfileOutputs = {
  root: Path,
  builds: Path,
  current: Path,
  build_plan: Path,
  generation_plan: Path,
  generation: Path,
  disk: Path,
  kernel: Path,
  efi_stub: Path,
  build_log: Path,
  console_log: Path,
  qemu_log: Path,
  qmp_socket: Path,
  screenshot: Path,
}

# A Unix socket path must fit sockaddr_un's 108 bytes, and a checkout's
# target/ can sit deeper than that (a git worktree, say). The QMP socket lives
# in /tmp, named by the output root so two checkouts never share one.
## The QMP control socket for the profile whose outputs live in `root`.
export pure qmp_socket_path(root: Path) -> Path {
  fp"/tmp/laputa-qmp-{root.bytes().sha256().hex()[..16]}.sock"
}

## Derive every profile output path from one profile-owned root directory.
export pure outputs(root: Path) -> ProfileOutputs {
  {
    root,
    builds: fp"{root}/builds",
    current: fp"{root}/current",
    build_plan: fp"{root}/build-plan.json",
    generation_plan: fp"{root}/generation-plan.json",
    generation: fp"{root}/current/generation.json",
    disk: fp"{root}/current/disk.img",
    kernel: fp"{root}/current/vmlinuz",
    efi_stub: fp"{root}/current/stubx64.efi",
    build_log: fp"{root}/build.log",
    console_log: fp"{root}/console.log",
    qemu_log: fp"{root}/qemu.log",
    qmp_socket: qmp_socket_path(root),
    screenshot: fp"{root}/screenshot.ppm",
  }
}

## Remove only generated outputs, preserving the immutable artifact-store volume.
export proc clean(output_root: Path) [fs, error] -> Result[Unit, Error] {
  output_root.remove()
}

pure runner_output_root(runner: ProfileRunner) -> Path {
  match runner {
    InDocker(value) => value.output_root
    Installed(value) => value.output_root
  }
}

proc run_plan(runner: ProfileRunner, profile: types.SystemProfile) {
  match runner {
    InDocker(value) => docker.docker_plan(value, profile)
    Installed(value) => native.native_run(value, docker.docker_pm_plan_argv(profile, value.arch))
  }
}

proc run_generation_plan(runner: ProfileRunner, profile: types.SystemProfile) {
  match runner {
    InDocker(value) => docker.docker_generation_plan(value, profile)
    Installed(value) => native.native_run(value, docker.docker_generation_plan_argv(profile))
  }
}

proc run_build(runner: ProfileRunner, profile: types.SystemProfile, jobs: Int, log: Path) {
  match runner {
    InDocker(value) => docker.docker_profile_build(value, profile, jobs, log)
    Installed(value) => {
      atomically replace log as temporary {
        native.native_run(value, docker.docker_profile_build_argv(profile, jobs), temporary)
      }
    }
  }
}

## Generate the profile's exact BuildPlan and its runtime-only GenerationPlan through RUNNER.
export proc plan_system_profile(
  runner: ProfileRunner,
  profile: types.SystemProfile,
) [fs, process, error] -> Result[ProfileOutputs, Error] {
  let result = outputs(runner_output_root(runner))
  run_plan(runner, profile)

  if ! result.build_plan.exists() {
    return Err(types.LaputaError.Docker(f"PM plan command did not write {result.build_plan}"))
  }

  run_generation_plan(runner, profile)

  if ! result.generation_plan.exists() {
    return Err(types.LaputaError.Docker(f"PM generation plan command did not write {result.generation_plan}"))
  }

  result
}

## Execute the already-explicit package plan, compose its immutable generation, and atomically publish disk outputs.
export proc build_profile(
  runner: ProfileRunner,
  profile: types.SystemProfile,
  jobs: Int,
  keep: Int = 1,
) [fs, process, error] -> Result[ProfileOutputs, Error] {
  let result = plan_system_profile(runner, profile)?
  run_build(runner, profile, jobs, result.build_log)

  if ! result.current.exists() or ! result.current.is_symlink() {
    return Err(types.LaputaError.Docker(f"profile build did not atomically select {result.current}"))
  }

  for path_value in [result.generation, result.disk, result.kernel] {
    if ! path_value.exists() or path_value.metadata()?.size <= 0 {
      return Err(types.LaputaError.Docker(f"profile build did not publish {path_value}"))
    }
  }

  image.verify_disk(result.disk)
  let _ = build_store.prune_builds(result.root, keep)?
  result
}
