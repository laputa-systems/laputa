##! Build the local XSH seed with the installed Developer system's own Rust and LLVM, without Docker.
use seed.xsh_seed
use system.native

const rust_bin = "/usr/lib/rust-nightly/bin"

# XSH's static-musl aliases, as xsh_seed_rustflags_env sets them for the image's rust-lld, for the clang driver that links
# here. The packaged LLD 23.1.5 does not extract the libc.a member a --defsym names, so -u pulls sscanf and strtol first.
const native_rustflags = "-C target-feature=+crt-static -C link-arg=-Wl,-u,sscanf -C link-arg=-Wl,-u,strtol -C link-arg=-Wl,--defsym=__isoc23_sscanf=sscanf -C link-arg=-Wl,--defsym=__isoc23_strtol=strtol"

## Fill the checkout's Cargo home with the crates XSH_ROOT's lock names. This is the only step of a native seed that uses the network.
export proc native_seed_fetch(laputa_root: Path, xsh_root: Path) [fs, process, error] -> Result[Unit, Error] {
  xsh_seed.xsh_seed_require_checkout(xsh_root)
  let home = xsh_seed.xsh_seed_cargo_home(laputa_root)
  home.mkdir()
  let cargo = fp"{rust_bin}/cargo"
  let status = process.run(process.command_argv(cargo, ["cargo", "fetch", "--locked"], xsh_root, {CARGO_HOME: f"{home}", PATH: f"{rust_bin}:/usr/bin"}))?
  return Err(xsh_seed.SeedError.Failed("fetching XSH crates failed")) unless status.ok
  xsh_seed.xsh_seed_record_registry(laputa_root, xsh_root)
}

## The view of one seed compilation: XSH_ROOT read-only at /work, and Cargo's home and target directory.
export pure native_seed_command(laputa_root: Path, xsh_root: Path, value: xsh_seed.SeedArch, argv: List[Str]) -> Result[native.NativeCommand, Error] {
  let flags = xsh_seed.xsh_seed_rustflags_env(value)?.name
  var environment: Map[Str] = {variable.name: variable.value for variable in xsh_seed.xsh_seed_cargo_environment(value)?}
  environment[flags] = native_rustflags
  environment["CARGO_HOME"] = "/cargo"
  environment["CC"] = "/usr/bin/clang"
  environment["PATH"] = f"{rust_bin}:/usr/bin"
  native.NativeCommand(
    checkout: xsh_root,
    cwd: p"/work",
    mounts: [
      {source: f"{xsh_seed.xsh_seed_cargo_home(laputa_root)}", target: "cargo"},
      {source: f"{xsh_seed.xsh_seed_cargo_target(laputa_root)}", target: "target"},
    ],
    argv: [f"{rust_bin}/cargo", @argv[1..]],
    environment:,
  )
}

## Build and publish the seed of XSH_ROOT from the crates `native_seed_fetch` left, in views that have no network.
export proc native_seed_build(laputa_root: Path, xsh_root: Path, value: xsh_seed.SeedArch, jobs: Int) [fs, process, error] -> Result[Unit, Error] {
  guard jobs >= 1 else { return Err(xsh_seed.SeedError.Usage("seed build jobs must be positive")) }
  xsh_seed.xsh_seed_prepare(laputa_root, xsh_root)
  xsh_seed.xsh_seed_require_registry(laputa_root, xsh_root)
  let xsh = applet.current_exe()?
  for argv in [xsh_seed.xsh_seed_products_command(value, jobs, false), xsh_seed.xsh_seed_test_tool_command(value, jobs)] {
    let command = native_seed_command(laputa_root, xsh_root, value, argv)?
    let status = native.native_enter(xsh, laputa_root, p"/", fp"{laputa_root}/.out/native-seed", command)?
    return Err(xsh_seed.SeedError.Failed(f"the {value.arch} XSH seed did not build: {argv.join(" ")}")) unless status.ok
  }
  xsh_seed.xsh_seed_publish(laputa_root, xsh_root, value, false)
}
