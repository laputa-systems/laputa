##! Fetch the pinned Firecracker binary for the opt-in direct-kernel proof. Usage: xsh infra/asterinas/fetch-firecracker.xsh
use cancellable
use seed.xsh_seed
use setup_inputs

const VERSION_PIN = rx"^v[0-9].*\.[0-9].*\.[0-9].*$"

proc reject(message: Str) [io, error] {
  io.write_stderr(f"firecracker-fetch: {message}\n")
  io.flush_stderr()
  exit 1
}

proc lock_value(repo_root: Path, name: Str) [fs, io, error] -> Str {
  match xsh_seed.locked_input(repo_root, name) {
    Ok(value) => value
    Err(_) => {
      reject("inputs.lock must pin FIRECRACKER_VERSION and FIRECRACKER_BINARY_SHA256")
      ""
    }
  }
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let lock_path = fp"{repo_root}/infra/asterinas/inputs.lock"
  if (lock_path.kind(follow_symlinks: true)? ?? "") != "file" {
    reject(f"pinned input lock is missing: {lock_path}")
  }
  let version = lock_value(repo_root, "FIRECRACKER_VERSION")
  let binary_sha256 = lock_value(repo_root, "FIRECRACKER_BINARY_SHA256")
  if version == "" or binary_sha256 == "" {
    reject("inputs.lock must pin FIRECRACKER_VERSION and FIRECRACKER_BINARY_SHA256")
  }
  if !VERSION_PIN.matches(version) {
    reject(f"invalid Firecracker version pin: {version}")
  }

  let identity = system.uname()?
  if let message = setup_inputs.host_error(identity.sysname, identity.machine, "Firecracker") {
    reject(message)
  }

  let output_dir = fp"{repo_root}/.out/asterinas-firecracker"
  let binary = output_dir / "bin/firecracker"
  let work_tmp = repo_root / ".work/tmp"
  let config = setup_inputs.FirecrackerInstall(
    mode: "fetch",
    output_dir: output_dir,
    version: version,
    binary_sha256: binary_sha256,
    scratch_parent: work_tmp,
    directories: [work_tmp, output_dir / "bin"],
    tools: ["curl", "tar"],
    scratch: null,
  )
  match setup_inputs.install_firecracker(config) {
    Ok(installed) => {
      if installed {
        print f"Installed Firecracker {version} at {binary}."
      } else {
        print f"Firecracker {version} is already installed at {binary}."
      }
    }
    Err(problem) => reject(problem.message)
  }
}

main()
