##! Seed entrypoint behind `make fetch`, `make seed`, and `make seed-smoke`.
#!/bin/xsh
use seed.images
use seed.native_seed
use seed.xsh_seed

pure seed_usage() -> Str {
  """usage: seed.xsh <fetch|check|build|smoke> --arch ARCH --xsh-root PATH [--jobs N] [SUITE...]
       seed.xsh <fetch|check|build> --arch ARCH --xsh-root PATH [--jobs N] --native
       seed.xsh <fetch|check|build> --arch ARCH [--release]

  fetch   networked: the xsh-test image, XSH's crates, and the published build images;
          with --release, only the published build images
  check   offline: name what `fetch` would have to get, and fail when it is anything;
          with --release, require the XSH_COMMIT pin only
  build   offline: the XSH seed under .out/seed/ARCH; require the package-tools image;
          with --release, download the pinned release's verified artifacts instead
  smoke   offline: run the package-tools image with the seed and prove it works;
          SUITE replaces the default PM test subset

--release acquires the seed from the published XSH release XSH_COMMIT pins,
verifying each artifact against its .sha256 sidecar. Without it, fetch and
build compile the XSH_ROOT checkout.

--native fetches XSH's crates or builds the seed with the Rust and LLVM of the
Laputa Developer system it is started on, or checks its crates, without Docker
and its images.
"""
}

type SeedArgs = {command: Str, arch: Str, xsh_root: Str, jobs: Int, suites: List[Str], native: Bool, release: Bool}

proc parse_seed_args(argv: List[Str]) -> Result[SeedArgs] {
  if argv.is_empty() or argv[0] not in ["fetch", "check", "build", "smoke"] {
    return Err(xsh_seed.SeedError.Usage(seed_usage()))
  }

  var parsed: SeedArgs = SeedArgs(command: argv[0], arch: "", xsh_root: "", jobs: 4, suites: [], native: false, release: false)
  var index = 1

  while index < argv.len() {
    guard argv[index].starts_with("--") else {
      parsed = {...parsed, suites: parsed.suites.push(argv[index])}
      index += 1
      continue
    }

    if argv[index] == "--native" {
      parsed = {...parsed, native: true}
      index += 1
      continue
    }

    if argv[index] == "--release" {
      parsed = {...parsed, release: true}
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

  if parsed.arch == "" or (parsed.xsh_root == "" and ! parsed.release) or (parsed.command != "smoke" and ! parsed.suites.is_empty()) or (parsed.native and parsed.command == "smoke") or (parsed.native and parsed.release) {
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

## What the seed build needs and this machine does not have. `docker` is null for a native seed, which uses no image.
proc missing_seed_inputs(docker: Path?, laputa_root: Path, xsh_root: Path, value: xsh_seed.SeedArch) -> Result[List[Str]] {
  xsh_seed.xsh_seed_require_checkout(xsh_root)
  var missing: List[Str] = []

  if let Err(error) = xsh_seed.xsh_seed_require_registry(laputa_root, xsh_root) {
    missing += [f"XSH crates: {error.message}"]
  }

  if let client = docker {
    let tags = [xsh_seed.xsh_seed_build_image(xsh_root)?, images.host_tools_tag(laputa_root, value)?, images.package_tools_image(laputa_root, value)?]

    for tag in tags {
      missing += [f"Docker image {tag}"] unless images.image_exists(client, tag, laputa_root)?
    }
  }

  missing
}

proc main(...argv: List[Str]) [fs, process, env, error] {
  let args = parse_seed_args(argv)?
  let laputa_root = fs.cwd()?

  if ! fp"{laputa_root}/pm.xsh".exists() or ! fp"{laputa_root}/packages".exists() {
    return Err(xsh_seed.SeedError.Usage(f"run seed.xsh from the Laputa checkout root, not {laputa_root}"))
  }

  let value = xsh_seed.xsh_seed_arch(args.arch)?
  var xsh_root = laputa_root
  if args.xsh_root != "" {
    xsh_root = path.absolute(fp"{args.xsh_root}")?
  }

  if args.command == "check" {
    if args.release {
      let pinned = xsh_seed.locked_xsh_commit(laputa_root)
      if let Err(error) = pinned {
        return Err(xsh_seed.SeedError.Missing(f"XSH_COMMIT pin unavailable: {error.message}"))
      }
      print f"seed check: release-{pinned?} is pinned; its artifacts download at build"
      return
    }
    let docker = if args.native { null } else { images.docker_program()? }
    let missing = missing_seed_inputs(docker, laputa_root, xsh_root, value)?

    for input in missing {
      print f"missing {input}"
    }

    if ! missing.is_empty() {
      return Err(xsh_seed.SeedError.Missing(f"{missing.len()} seed input(s) are missing; run `make fetch`"))
    }

    print "seed check: every input is stored"
    return
  }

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
      if args.release {
        images.fetch_host_tools(docker, laputa_root, value)
      } else {
        xsh_seed.xsh_seed_fetch(docker, laputa_root, xsh_root, value)
        images.fetch_host_tools(docker, laputa_root, value)
      }
    }
    "build" => {
      if args.release {
        xsh_seed.xsh_seed_release(laputa_root, value)
        print f"seed {xsh_seed.xsh_seed_dir(laputa_root, value.arch)}"
      } else {
        xsh_seed.xsh_seed_build(docker, laputa_root, xsh_root, value, args.jobs)
        let tag = images.ensure_package_tools(docker, laputa_root, value)?
        print f"seed {xsh_seed.xsh_seed_dir(laputa_root, value.arch)}"
        print f"image {tag}"
      }
    }
    else => {
      let seed = xsh_seed.xsh_seed_require(laputa_root, value.arch)?
      xsh_seed.verify_mounted_core(seed)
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
