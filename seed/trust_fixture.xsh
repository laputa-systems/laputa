#!/bin/xsh
##! The HTTPS fixture server of the trust tests, behind `make host-trust-fixture`, `fetch-trust-fixture`, `trust-fixture-test`, `ci-host-tools` and `ci-pins`.
##! On Linux it builds offline in the `xsh-test` image; macOS uses the local cargo.

use seed.xsh_seed

const workspace = p"tests/pm/fixtures/trust-server"
const package = "trust-fixture-server"
const channel = rx"""(?m)^channel *= *"(.*)"$"""

type Fixture = {root: Path, xsh_root: Path, arch: xsh_seed.SeedArch, image: Str, jobs: Int}

pure target_dir(fixture: Fixture) -> Path { fixture.root / ".out/fixture-target" }

pure installed(fixture: Fixture) -> Path { fixture.root / ".out/host" / fixture.arch.arch / package }

pure stamp(fixture: Fixture) -> Path { fp"{installed(fixture)}.inputs" }

proc toolchain(file: Path) -> Result[Str] {
  let found = channel.captures(file.read_text()?)
  guard found.len() == 2 else { fail f"{file} names no toolchain channel" }
  found[1]
}

pure container(fixture: Fixture) -> List[Str] {
  let cargo_home = xsh_seed.xsh_seed_cargo_home(fixture.root)
  [
    "docker",
    "run",
    "--rm",
    "--pull",
    "never",
    "--platform",
    fixture.arch.docker_platform,
    "--mount",
    f"type=bind,src={cargo_home}/registry,dst=/root/.cargo/registry",
    "--mount",
    f"type=bind,src={cargo_home}/git,dst=/root/.cargo/git",
    "--mount",
    f"type=bind,src={fixture.root / workspace},dst=/work,readonly",
    "--workdir",
    "/work",
  ]
}

pure fetch_argv(fixture: Fixture) -> List[Str] {
  [@container(fixture), "--env", "CARGO_NET_GIT_FETCH_WITH_CLI=false", fixture.image, "cargo", "fetch", "--locked"]
}

# The pinned channel goes through RUSTUP_TOOLCHAIN because offline rustup would otherwise try to sync
# the toolchain file's component list.
pure offline_argv(fixture: Fixture, toolchain: Str, command: List[Str]) -> Result[List[Str], Error] {
  let environment = collect {
    for variable in xsh_seed.xsh_seed_cargo_environment(fixture.arch)? { yield @["--env", f"{variable.name}={variable.value}"] }
  }
  [
    @container(fixture),
    "--network",
    "none",
    "--mount",
    f"type=bind,src={target_dir(fixture)},dst=/target",
    @environment,
    "--env",
    f"RUSTUP_TOOLCHAIN={toolchain}",
    fixture.image,
    "cargo",
    @command,
    "--locked",
    "--offline",
    "-j",
    f"{fixture.jobs}",
    "--target",
    fixture.arch.triple,
  ]
}

pure build_argv(fixture: Fixture, toolchain: Str) -> Result[List[Str], Error] {
  offline_argv(fixture, toolchain, ["build", "--release", "-p", package])
}

proc execute(argv: List[Str], cwd: Path) [fs, process, error] {
  fail f"{argv[0]} failed" unless process.run(process.command_argv(process.which(argv[0])?, argv, cwd))?.ok
}

# The image ships the toolchain XSH_ROOT pins, and an offline build cannot install another.
proc pinned_toolchain(fixture: Fixture) -> Result[Str] {
  let pinned = toolchain(fixture.root / workspace / "rust-toolchain.toml")?
  guard pinned == toolchain(fixture.xsh_root / "rust-toolchain.toml")? else {
    fail f"fixture toolchain {pinned} does not match XSH_ROOT"
  }
  pinned
}

proc require_image(fixture: Fixture) [fs, process, error] {
  return when xsh_seed.xsh_seed_image_exists(process.which("docker")?, fixture.image, fixture.root)?
  fail f"image {fixture.image} is missing; run make xsh-test-pull"
}

proc fetch(fixture: Fixture) [fs, process, error] {
  for name in ["registry", "git"] { (xsh_seed.xsh_seed_cargo_home(fixture.root) / name).mkdir() }
  execute(fetch_argv(fixture), fixture.root)
}

proc offline(fixture: Fixture, argv: List[Str]) [fs, process, error] {
  require_image(fixture)
  target_dir(fixture).mkdir()
  (xsh_seed.xsh_seed_cargo_home(fixture.root) / "git").mkdir()
  execute(argv, fixture.root)
}

proc build(fixture: Fixture) [fs, process, error] {
  let pinned = pinned_toolchain(fixture)?
  offline(fixture, build_argv(fixture, pinned)?)
  xsh_seed.xsh_seed_publish_binary(target_dir(fixture) / fixture.arch.triple / "release" / package, installed(fixture))
}

# What decides the binary: its tracked files and the commands that build it, which name the image by
# the digest of its Dockerfile and not by where the checkout is.
proc key(fixture: Fixture) [fs, process, error] -> Result[Str] {
  let fixed = {...fixture, root: p"/laputa"}
  let commands = [@fetch_argv(fixed), @build_argv(fixed, pinned_toolchain(fixture)?)?].join("\n")
  let tracked = run.text git -C $fixture.root ls-files -s -- $workspace
  bytes.from_text(f"{commands}\n{tracked}").sha256().hex()
}

proc ensure(fixture: Fixture) [fs, process, error] {
  let wanted = key(fixture)?
  if installed(fixture).exists() and (stamp(fixture).read_text() ?? "") == wanted {
    print f"trust fixture current for {wanted}"
    return
  }

  execute(["make", "--no-print-directory", "xsh-test-pull", f"XSH_ROOT={fixture.xsh_root}"], fixture.root)
  if stamp(fixture).exists() { stamp(fixture).remove() }
  fetch(fixture)
  build(fixture)
  stamp(fixture).write(wanted)
}

# macOS runs cargo itself, from the workspace whose toolchain file it follows.
proc local(root: Path, command: Str, jobs: Int) [fs, process, error] {
  guard command in ["build", "test"] else { fail f"no local command {command}; expected build or test" }
  execute(["cargo", command, "--locked", "-j", f"{jobs}", "-p", package], root / workspace)
}

cli main(xsh_root: Path, arch: Str, command: Str, jobs: Int = 4, host_cargo: Bool = false) [fs, process, error] {
  let root = fs.cwd()?
  if host_cargo {
    local(root, command, jobs)
    return
  }

  let fixture = Fixture(
    root:,
    xsh_root:,
    arch: xsh_seed.xsh_seed_arch(arch)?,
    image: xsh_seed.xsh_seed_build_image(xsh_root)?,
    jobs:,
  )
  match command {
    "fetch" => fetch(fixture)
    "build" => build(fixture)
    "test" => offline(fixture, offline_argv(fixture, pinned_toolchain(fixture)?, ["test"])?)
    "ensure" => ensure(fixture)
    "ci-key" => print f"trust_fixture=trust-fixture-v2-{arch}-{key(fixture)?}"
    else => fail f"unknown command {command}; expected fetch, build, test, ensure or ci-key"
  }
}
