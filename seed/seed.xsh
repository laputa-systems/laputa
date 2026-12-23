##! Seed entrypoint behind `make fetch`, `make seed`, and `make seed-smoke`.
#!/bin/xsh
use seed.images
use seed.native_seed
use seed.xsh_seed

pure seed_usage() -> Str {
  """usage: seed.xsh <fetch|build|smoke> --arch ARCH --xsh-root PATH [--jobs N] [SUITE...]
       seed.xsh <fetch|build> --arch ARCH --xsh-root PATH [--jobs N] --native

  fetch   networked: the xsh-test image, XSH's crates, and the published build images
  build   offline: the XSH seed under .out/seed/ARCH; require the package-tools image
          --asterinas-shell opts into xshi's Laputa Asterinas integration feature
  smoke   offline: run the package-tools image with the seed and prove it works;
          SUITE replaces the default PM test subset

--native fetches XSH's crates or builds the seed with the Rust and LLVM of the
Laputa Developer system it is started on, without Docker and its images.
"""
}

type SeedArgs = {command: Str, arch: Str, xsh_root: Str, jobs: Int, suites: List[Str], asterinas_shell: Bool, native: Bool}

proc parse_seed_args(argv: List[Str]) -> Result[SeedArgs] {
  if argv.is_empty() or argv[0] not in ["fetch", "build", "smoke"] {
    return Err(xsh_seed.SeedError.Usage(seed_usage()))
  }

  var parsed: SeedArgs = SeedArgs(command: argv[0], arch: "", xsh_root: "", jobs: 4, suites: [], asterinas_shell: false, native: false)
  var index = 1

  while index < argv.len() {
    guard argv[index].starts_with("--") else {
      parsed = {...parsed, suites: parsed.suites.push(argv[index])}
      index += 1
      continue
    }

    if argv[index] == "--asterinas-shell" {
      parsed = {...parsed, asterinas_shell: true}
      index += 1
      continue
    }

    if argv[index] == "--native" {
      parsed = {...parsed, native: true}
      index += 1
      continue
    }

    if index + 1 >= argv.len() {
      return Err(xsh_seed.SeedError.Usage(f"{argv[index]} needs a value\n\n{seed_usage()}"))
    }

    let value = argv[index + 1]
    match argv[index] {
      "--arch" => parsed = {...parsed, arch: value}
      "--xsh-root" => parsed = {...parsed, xsh_root: value}
      "--jobs" => parsed = {...parsed, jobs: value as Int}
      else => return Err(xsh_seed.SeedError.Usage(f"unknown option {argv[index]}\n\n{seed_usage()}"))
    }

    index += 2
  }

  if parsed.arch == "" or parsed.xsh_root == "" or (parsed.command != "smoke" and ! parsed.suites.is_empty()) or (parsed.asterinas_shell and parsed.command != "build") or (parsed.native and (parsed.command == "smoke" or parsed.asterinas_shell)) {
    return Err(xsh_seed.SeedError.Usage(seed_usage()))
  }

  parsed
}

## Construct the offline smoke run: package-tools with the seed and the checkout mounted read-only.
pure seed_smoke_argv(
  docker: Path,
  laputa_root: Path,
  seed: Path,
  value: xsh_seed.SeedArch,
  tag: Str,
  suites: List[Str],
) -> List[Str] {
  [
    docker.display(),
    "run",
    "--rm",
    "--platform",
    value.docker_platform,
    "--network",
    "none",
    "--mount",
    f"type=bind,src={laputa_root},dst=/src/laputa,readonly",
    @xsh_seed.xsh_seed_mount_argv(seed),
    "--workdir",
    "/src/laputa",
    "--env",
    "XSH_PM_OFFLINE=1",
    tag,
    "/bin/xsh",
    "/src/laputa/seed/smoke.xsh",
    "--",
    value.arch,
    @suites,
  ]
}

proc main(...argv: List[Str]) [fs, process, env, error] {
  let args = parse_seed_args(argv)?
  let laputa_root = fs.cwd()?

  if ! fp"{laputa_root}/pm.xsh".exists() or ! fp"{laputa_root}/packages".exists() {
    return Err(xsh_seed.SeedError.Usage(f"run seed.xsh from the Laputa checkout root, not {laputa_root}"))
  }

  let value = xsh_seed.xsh_seed_arch(args.arch)?
  let xsh_root = path.absolute(fp"{args.xsh_root}")?

  if args.native {
    if args.command == "fetch" {
      native_seed.native_seed_fetch(laputa_root, xsh_root)
    } else {
      native_seed.native_seed_build(laputa_root, xsh_root, value, args.jobs)
      print f"seed {xsh_seed.xsh_seed_dir(laputa_root, value.arch)}"
    }
    return
  }

  let docker = images.docker_program()?

  match args.command {
    "fetch" => {
      xsh_seed.xsh_seed_fetch(docker, laputa_root, xsh_root, value)
      images.fetch_host_tools(docker, laputa_root, value)
    }
    "build" => {
      xsh_seed.xsh_seed_build(docker, laputa_root, xsh_root, value, args.jobs, args.asterinas_shell)
      let tag = images.ensure_package_tools(docker, laputa_root, value)?
      print f"seed {xsh_seed.xsh_seed_dir(laputa_root, value.arch)}"
      print f"image {tag}"
    }
    else => {
      let seed = xsh_seed.xsh_seed_require(laputa_root, value.arch)?
      let tag = images.ensure_package_tools(docker, laputa_root, value)?
      let status = process.run(
        process.command_argv(docker, seed_smoke_argv(docker, laputa_root, seed, value, tag, args.suites), laputa_root),
      )?

      if ! status.ok {
        return Err(xsh_seed.SeedError.Failed(f"seed smoke test failed in {tag}"))
      }
    }
  }
}
