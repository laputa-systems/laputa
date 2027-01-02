##! Explicit command parsing for the Laputa QEMU profiles.
use system.build
use system.docker
use system.native
use system.profile
use system.qemu
use system.types
use system.workstation_proof
use vmlib.vm

## The closed public Laputa command surface; all execution choices are explicit command data.
export enum LaputaCommand {
    LaputaPlan,
    LaputaBuild,
    LaputaTest,
    LaputaBoot,
    LaputaClean,
}

## The parsed command and its profile-owned execution parameters.
export type CliArgs = {command: LaputaCommand, profile_name: Str, jobs: Int, keep: Int, native: Bool}

## Render a parsed command at the user-facing boundary.
export pure command_text(command: LaputaCommand) -> Str {
  match command {
    LaputaPlan => "plan"
    LaputaBuild => "build"
    LaputaTest => "test"
    LaputaBoot => "boot"
    LaputaClean => "clean"
  }
}

## Render concise help for the final public Laputa command surface.
export pure usage() -> Str {
  """usage: laputa <plan|build|test|boot|clean> <profile>
       laputa <build|test|boot> <profile> [--jobs N] [--keep N]
       laputa <plan|build> <profile> --native

Build and test one reference system natively for this host:
aarch64 under HVF on macOS, aarch64 or x86_64 under KVM on Linux.
Profiles: qemu-tinyland-ghostty (canonical kiosk on virgl),
qemu-tinyland-terminal (Tinyland and Ghostty on virtio 2D),
qemu-xtty (experimental Tinyland and XTTY on virtio 2D),
qemu-tinyland-2d (qemu-xtty plus the launcher, without Mesa or LLVM),
qemu-maintained-xtty (maintained Tinyland and XTTY desktop with OxiSH),
qemu-tinyland-browser (canonical kiosk plus Chromium),
qemu-tinyland-audio (desktop sound),
qemu-tinyland-venus (experimental Play on Venus),
qemu-serial (minimal headless serial-login system),
qemu-maintained (long-lived services), qemu-self-hosting (disposable guest for
the replay fixtures), qemu-developer (clone, build and test XSH with installed tools),
qemu-workstation (Tinyland desktop with a terminal, a browser and the
developer tools), qemu-workstation-station (experimental Workstation with
the native Wi-Fi station).

--native runs the plan and the composition with the tools of the Laputa system
it is started on, as an unprivileged user and without Docker or a network.
"""
}

## Decode command arguments without filesystem-dependent interpretation.
export proc parse(argv: List[Str]) [error] -> Result[CliArgs, Error] {
  if argv.is_empty() or argv[0] == "--help" or argv[0] == "-h" {
    return Err(types.LaputaError.Usage(usage()))
  }

  if argv[0] != "plan" and argv[0] != "build" and argv[0] != "test" and argv[0] != "boot" and argv[0] != "clean" {
    return Err(
      types.LaputaError.Usage(f"""unknown laputa command {argv[0]}

{usage()}"""),
    )
  }

  var command: LaputaCommand = LaputaPlan
  if argv[0] == "build" {
    command = LaputaBuild
  } else if argv[0] == "test" {
    command = LaputaTest
  } else if argv[0] == "boot" {
    command = LaputaBoot
  } else if argv[0] == "clean" {
    command = LaputaClean
  }

  let command_name = command_text(command)

  if argv.len() < 2 {
    return Err(
      types.LaputaError.Usage(f"""laputa {command_name} requires a profile name

{usage()}"""),
    )
  }

  let profile_name = argv[1]
  var jobs = 1
  var keep = 1
  var in_place = false
  var index = 2

  while index < argv.len() {
    let token = argv[index]

    if token == "--native" and command_name in ["plan", "build"] {
      in_place = true
      index += 1
      continue
    }

    if token == "--jobs" or token == "-j" {
      if (command_name != "build" and command_name != "test" and command_name != "boot") or index + 1 >= argv.len() {
        return Err(types.LaputaError.Usage(f"invalid {token} for laputa {command_name}"))
      }

      jobs = argv[index + 1] as Int
      return Err(types.LaputaError.Usage("--jobs must be positive")) when jobs <= 0

      index += 2
      continue
    }

    if token == "--keep" {
      if (command_name != "build" and command_name != "test" and command_name != "boot") or index + 1 >= argv.len() {
        return Err(types.LaputaError.Usage(f"invalid {token} for laputa {command_name}"))
      }

      keep = argv[index + 1] as Int
      return Err(types.LaputaError.Usage("--keep must be at least 1")) when keep <= 0

      index += 2
      continue
    }

    return Err(
      types.LaputaError.Usage(f"""unexpected argument {token}

{usage()}"""),
    )
  }

  {command, profile_name, jobs, keep, native: in_place}
}

proc profile_runner(parsed: CliArgs, root: Path, arch: Str) -> Result[build.ProfileRunner, Error] {
  return Ok(build.Installed(native.native_config(root, parsed.profile_name, arch)?)) when parsed.native
  Ok(build.InDocker(docker.build_config(root, parsed.profile_name, arch)?))
}

## Run the profile command through typed profile validation and Docker configuration.
export proc dispatch(argv: List[Str]) [fs, process, net, env, time, error] {
  let parsed = parse(argv)?
  let root = fs.cwd()?
  let value = profile.load_system_profile(parsed.profile_name, fp"{root}/profiles")?
  let target = vm.host_target()?

  match parsed.command {
    LaputaClean => {
      build.clean(fp"{root}/target/laputa/{value.name}")
      print f"laputa clean {value.name}: ok"
    }
    LaputaPlan => {
      let outputs = build.plan_system_profile(profile_runner(parsed, root, target.arch)?, value)?
      print f"laputa plan {value.name} {profile.digest(value)?} {outputs.build_plan}"
    }
    LaputaTest => {
      let outputs = build.build_profile(profile_runner(parsed, root, target.arch)?, value, parsed.jobs, parsed.keep)?
      qemu.run_test(vm.qemu_config(target)?, value, outputs, workstation_proof.proof_disk(value, root, outputs.root)?)
    }
    LaputaBoot => {
      let outputs = build.build_profile(profile_runner(parsed, root, target.arch)?, value, parsed.jobs, parsed.keep)?
      qemu.boot(vm.qemu_config(target)?, value, outputs)
    }
    LaputaBuild => {
      let _ = build.build_profile(profile_runner(parsed, root, target.arch)?, value, parsed.jobs, parsed.keep)?
      print f"laputa build {value.name}: ok"
    }
  }
}
