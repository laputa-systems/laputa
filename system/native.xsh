##! Run a build as an unprivileged user, in a private view of the machine.
##!
##! A profile build's view has the paths of the Docker runner, so both run the same commands: the checkout at /src/laputa,
##! the verified seed as the runners and applets, the store at /artifacts and the outputs at /output. The checkout is
##! read-only; recipe tools come only from each package's composed build root inside /tmp. No view has a network, a home
##! directory or any of the machine's processes.
use pm.policy as pm_policy
use seed.world
use seed.xsh_seed
use system.docker

## The host paths of one native build. `system` is the installed root a seed build takes /usr from.
export type NativeConfig = {
  arch: Str,
  xsh: Path,
  system: Path,
  laputa_root: Path,
  seed: Path,
  output_root: Path,
  artifact_root: Path,
}

## One bind mount of a private view. TARGET is relative to its root, and so is a relative SOURCE.
export type NativeMount = {source: Str, target: Str}

## What `system/native_entry.xsh` sets up and then runs, in a file it reads before it enters the view.
export type NativeRequest = {root: Str, checkout: Str, mounts: List[NativeMount], cwd: Str, argv: List[Str], environment: Map[Str]}

## One command of a view: the CHECKOUT it sees read-only at CWD, and what else is mounted beside the system's /usr.
export type NativeCommand = {checkout: Path, cwd: Path, mounts: List[NativeMount], argv: List[Str], environment: Map[Str]}

## Build `profile_name` from the installed system's tools and the checkout's own seed and artifact store.
export proc native_config(laputa_root: Path, profile_name: Str, arch: Str) [fs, process, error] -> Result[NativeConfig, Error] {
  let artifact_root = docker.artifact_store_root(laputa_root, arch)
  artifact_root.mkdir()
  world.world_kbuild_cache(laputa_root).mkdir()
  NativeConfig(
    arch:,
    xsh: applet.current_exe()?,
    system: p"/",
    laputa_root:,
    seed: xsh_seed.xsh_seed_require(laputa_root, arch)?,
    output_root: fp"{laputa_root}/target/laputa/{profile_name}",
    artifact_root:,
  )
}

## The mounts of a profile build. The seed comes from the view's read-only checkout and covers the installed files of the same name. The installed llvm-toolchain tree, its wrappers and the musl loader are the explicit bootstrap tool source for the few recipe steps and strip that need it.
export pure native_profile_mounts(value: NativeConfig) -> List[NativeMount] {
  let seed = f"{docker.container_checkout.relative_to(p"/")}/{value.seed.relative_to(value.laputa_root)}"
  let llvm_root = fp"{pm_policy.bootstrap_llvm_root}".relative_to(p"/")
  let llvm_target = llvm_root.display()
  let system_root = value.system.display()
  let system_prefix = if system_root == "/" { "" } else { system_root }
  let loader = f"ld-musl-{value.arch}.so.1"
  [
    @[{source: f"{seed}/{product}", target: f"usr/bin/{product}"} for product in xsh_seed.xsh_seed_binaries],
    {source: f"{seed}/core", target: "usr/lib/xsh/core"},
    @[{source: f"{system_prefix}/usr/bin/{name}", target: f"usr/bin/{name}"} for name in pm_policy.bootstrap_llvm_wrappers],
    {source: f"{system_prefix}/{llvm_target}", target: llvm_target},
    {source: f"{system_prefix}/lib/{loader}", target: f"usr/lib/{loader}"},
    {source: f"{value.output_root}", target: "output"},
    {source: f"{value.artifact_root}", target: "artifacts"},
    {source: f"{world.world_kbuild_cache(value.laputa_root)}", target: "var/cache/laputa/linux-kbuild"},
  ]
}

## Run COMMAND in new user, mount, network, process and IPC namespaces, as their root and this user outside them. WORK holds its scratch, and LAPUTA_ROOT the entry script. A recipe build view includes no installed `/usr` unless SYSTEM_USR is true.
export proc native_enter(xsh: Path, laputa_root: Path, system: Path, work: Path, command: NativeCommand, log: Path? = null, system_usr: Bool = true) [fs, process, error] -> Result[Status, Error] {
  work.mkdir()
  let handle = fs.tempdir_in(work)?
  let private = handle.host_path()?
  let scratch = fp"{private}/scratch"
  scratch.mkdir()
  let file = fp"{private}/request.json"
  var mounts: List[NativeMount] = [
    {source: f"{scratch}", target: "tmp"},
    {source: "/proc", target: "proc"},
    {source: "/dev", target: "dev"},
  ]
  if system_usr {
    mounts = [{source: fp"{system}/usr".display(), target: "usr"}, @mounts]
  }
  mounts = mounts.extend(command.mounts)
  json.write(
    file,
    NativeRequest(
      root: f"{private}/root",
      checkout: f"{command.checkout}",
      mounts:,
      cwd: f"{command.cwd}",
      argv: command.argv,
      environment: command.environment,
    ),
  )
  let argv = ["xsh", f"{laputa_root}/system/native_entry.xsh", "--", f"{file}"]
  let environment = {XSH_MODULE_PATH: f"{laputa_root}"}
  let entry = if let output = log {
    process.command_argv(xsh, argv, laputa_root, environment, stdout: output)
  } else {
    process.command_argv(xsh, argv, laputa_root, environment)
  }
  linux.run_in_namespaces(
    entry,
    unshare: ["user", "mnt", "net", "pid", "ipc"],
    map_root_user: true,
    propagation: "private",
    mount_proc: p"/proc",
    fork: true,
  )
}

## Run one command of the profile build in its view. LOG receives stdout and replaces the previous log only on success; a failure prints the captured output to stderr.
export proc native_run(value: NativeConfig, inner_argv: List[Str], log: Path? = null) [fs, process, error] -> Result[Unit, Error] {
  var environment = docker.container_environment()
  environment["LAPUTA_NATIVE_BUILD"] = "1"
  let command = NativeCommand(
    checkout: value.laputa_root,
    cwd: docker.container_checkout,
    mounts: native_profile_mounts(value),
    argv: inner_argv,
    environment:,
  )
  if let output = log {
    output.parent().mkdir()
    atomically replace output as temporary {
      let status = native_enter(value.xsh, value.laputa_root, value.system, value.output_root, command, temporary, system_usr: false)?
      if ! status.ok {
        let captured = temporary.read_bytes()?.decode_lossy()
        eprint --flush $captured
        fail f"native build command failed: {inner_argv.join(" ")}"
      }
      fs.fsync(temporary)
    }
    return
  }
  let status = native_enter(value.xsh, value.laputa_root, value.system, value.output_root, command, null, system_usr: false)?
  guard status.ok else { fail f"native build command failed: {inner_argv.join(" ")}" }
}
