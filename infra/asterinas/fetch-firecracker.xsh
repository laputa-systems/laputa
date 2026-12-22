##! Fetch the pinned Firecracker binary for the opt-in direct-kernel proof. Usage: xsh infra/asterinas/fetch-firecracker.xsh
use cancellable
use seed.xsh_seed

const VERSION_PIN = rx"^v[0-9].*\.[0-9].*\.[0-9].*$"

proc reject(message: Str) [io, error] {
  io.write_stderr(f"firecracker-fetch: {message}\n")
  io.flush_stderr()
  exit 1
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

proc capture_text(argv: List[Str]) [process, io, error] -> Str {
  let out = run.capture --text @argv
  if out.stderr != "" {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }
  if !out.status.ok {
    exit out.status.shell_code()?
  }
  strip_newlines(out.stdout)
}

proc must(argv: List[Str]) [process, io, time, error] {
  let status = cancellable.run_container("", argv)?
  exit status unless status == 0
}

proc read_or_empty(path: Path) [fs] -> Result[Str, Error] {
  if let Ok(text) = path.read_text() { strip_newlines(text) } else { "" }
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

proc sha256_word(path: Str) [process, io, error] -> Str {
  let line = capture_text(["sha256sum", path])
  let fields = line.words()
  if fields.is_empty() { "" } else { fields[0] }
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

  let system = capture_text(["uname", "-s"])
  if system != "Linux" {
    reject("Firecracker requires a Linux host")
  }
  let machine = capture_text(["uname", "-m"])
  if machine != "x86_64" {
    reject(f"Firecracker requires an x86_64 host, found {machine}")
  }

  let output_dir = fp"{repo_root}/.out/asterinas-firecracker"
  let binary = fp"{output_dir}/bin/firecracker"
  let sha_file = fp"{output_dir}/firecracker.sha256"
  let version_file = fp"{output_dir}/firecracker.version"
  if (fs.access(binary, execute: true) ?? false) and (sha_file.kind(follow_symlinks: true)? ?? "") == "file" {
    let hash_out = run.capture --text sha256sum $binary
    let hash_fields = hash_out.stdout.words()
    let installed_hash = if hash_out.status.ok and !hash_fields.is_empty() { hash_fields[0] } else { "" }
    let recorded_hash = read_or_empty(sha_file)?
    let recorded_version = read_or_empty(version_file)?
    if installed_hash == binary_sha256 and recorded_hash == binary_sha256 and recorded_version == version {
      print f"Firecracker {version} is already installed at {binary}."
      exit 0
    }
  }

  for tool in ["curl", "tar", "sha256sum", "awk", "mktemp"] {
    if let Err(_) = process.which(tool) {
      reject(f"required host command is missing: {tool}")
    }
  }

  must(["mkdir", "-p", f"{repo_root}/.work/tmp", f"{output_dir}/bin"])
  let scratch = fp"{capture_text(["mktemp", "-d", f"{repo_root}/.work/tmp/firecracker-fetch.XXXXXX"])}"
  defer { scratch.remove() }

  let archive_name = f"firecracker-{version}-x86_64.tgz"
  let release_base = f"https://github.com/firecracker-microvm/firecracker/releases/download/{version}"
  let archive = fp"{scratch}/{archive_name}"
  must(["curl", "--retry", "3", "--fail", "--location", "--silent", "--show-error", f"{release_base}/{archive_name}", "--output", f"{archive}"])
  let member = f"release-{version}-x86_64/firecracker-{version}-x86_64"
  must(["tar", "-xzf", f"{archive}", "-C", f"{scratch}", member])
  let install_tmp = fp"{binary}.tmp.{process.current_pid()?}"
  must(["cp", f"{scratch}/{member}", f"{install_tmp}"])
  must(["chmod", "755", f"{install_tmp}"])
  let actual_hash = sha256_word(f"{install_tmp}")
  if actual_hash != binary_sha256 {
    install_tmp.remove()
    reject(f"binary checksum mismatch for {version}: expected {binary_sha256}, found {actual_hash}")
  }
  let version_out = run.capture --text $install_tmp --version
  if version_out.stderr != "" {
    io.write_stderr(version_out.stderr)
    io.flush_stderr()
  }
  if !(version in version_out.stdout) {
    install_tmp.remove()
    reject(f"downloaded binary does not report {version}")
  }
  install_tmp.rename(to: binary, overwrite: true)
  let version_tmp = fp"{output_dir}/firecracker.version.tmp"
  version_tmp.write(f"{version}\n")
  version_tmp.rename(to: version_file, overwrite: true)
  let sha_tmp = fp"{output_dir}/firecracker.sha256.tmp"
  sha_tmp.write(f"{actual_hash}\n")
  sha_tmp.rename(to: sha_file, overwrite: true)
  print f"Installed Firecracker {version} at {binary}."
}

main()
