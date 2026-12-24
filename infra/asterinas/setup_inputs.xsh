##! Host helpers shared by the Asterinas setup, fetch, preflight, published-inputs and stage scripts: the lock/host helpers, Cargo input digest, kernel checkout and Firecracker install.
use cancellable

const FULL_COMMIT = rx"^[0-9a-f]{40}$"
const SHA256 = rx"^[0-9a-f]{64}$"

## One Firecracker download installed into `output_dir/bin/firecracker`.
export type FirecrackerInstall = {
  mode: Str,
  output_dir: Path,
  version: Str,
  binary_sha256: Str,
  scratch_parent: Path,
  directories: List[Path],
  tools: List[Str],
  scratch: Path?,
}

## Remove trailing newline bytes from text.
export pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }

  text[0..end]
}

## Run a host command through `cancellable.run_container`, exiting with its status on failure.
export proc must(
  argv: List[Str],
  clear_environment = false,
  environment: Map[Str, Bytes]? = null,
) [process, time, error, io] {
  let status = cancellable.run_container(
    "",
    argv,
    clear_environment:,
    environment:,
  )?
  exit status unless status == 0
}

## Run a host command, forwarding its stderr and exiting with its status on failure, returning trimmed stdout.
export proc capture_text(argv: List[Str]) [process, error, io] -> Str {
  let out = run.capture --text @argv
  if out.stderr != "" {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }

  if ! out.status.ok {
    exit out.status.shell_code()?
  }

  strip_newlines(out.stdout)
}

## Read a file as text without trailing newlines, or return an empty string when it cannot be read.
export proc read_or_empty(path: Path) [fs] -> Result[Str, Error] {
  if let Ok(data) = path.read_bytes() { strip_newlines(data.decode_lossy()) } else { "" }
}

## Whether the file contains `needle`, or false when it cannot be read.
export proc file_contains(path: Path, needle: Str) [fs] -> Result[Bool, Error] {
  if let Ok(data) = path.read_bytes() { needle in data.decode_lossy() } else { false }
}

## Replace `path` through a temporary sibling.
export proc write_temp(path: Path, text: Str) [fs, error] {
  let temporary = fp"{path}.tmp"
  temporary.write(text)
  temporary.rename(to: path, overwrite: true)
}

## The permission bits with the owner write bit set, as `chmod u+w` leaves them.
export pure owner_writable(mode: Int) -> Int {
  if mode / 0o200 % 2 == 1 { mode } else { mode + 0o200 }
}

## Add the owner write bit to `path`.
export proc make_writable(path: Path) [fs, error] {
  let mode = path.metadata()?.mode % 0o10000
  path.chmod(owner_writable(mode))
}

## The process environment with XSH_BIN_DIR and XSH_HOST removed.
export proc inherited_environment() [env, error] -> Result[Map[Str, Bytes], Error] {
  var cleaned = {
    [name.decode_lossy()]: value
    for {name, value} in env.entries()?
    if name != b"XSH_BIN_DIR" and name != b"XSH_HOST"
  }
  Ok(cleaned)
}

## Split text at newlines, dropping the delimiter that ends the text.
export pure split_lines(text: Str) -> List[Str] {
  let lines: List[Str] = collect {
    if text != "" {
      let parts = text.split("\n")
      let count = if text.ends_with("\n") { parts.len() - 1 } else { parts.len() }
      for index in range(count) {
        yield parts[index]
      }
    }
  }
  lines
}

## Read lines like `mapfile -t`: split at newlines and drop the delimiter that ends the file.
export proc mapfile_lines(path: Path) [fs, error] -> Result[List[Str], Error] {
  let text = path.read_text()?
  Ok(split_lines(text))
}

## The lowercase hexadecimal SHA-256 digest of a file, read with bounded streaming.
export proc file_sha256(path: Path) [fs, error] -> Result[Str, Error] {
  Ok(hash.digest_file(path, "sha256")?.hex())
}

## The Linux/x86_64 host error a script prints, or null when the host is supported.
export pure host_error(sysname: Str, machine: Str, prefix: Str) -> Str? {
  if sysname != "Linux" {
    f"{prefix} requires a Linux host"
  } else if machine != "x86_64" {
    f"{prefix} requires x86_64, found {machine}"
  } else {
    null
  }
}

proc refuse(message: Str) [error, io] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit 1
}

proc command_code(status: Status) [error] -> Int {
  status.shell_code()?
}

proc git_quiet(argv: List[Str]) [process, error, io] -> Str {
  let out = run.capture --text git @argv
  if out.stderr != "" {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }

  guard out.status.ok else { exit command_code(out.status) }
  strip_newlines(out.stdout)
}

proc git_run(argv: List[Str]) [process, time, error, io] -> Int {
  cancellable.run_container("", ["git", @argv])?
}

## The SHA-256 digest of the three Cargo inputs that define the fetched dependency set, independent of the checkout location.
export proc cargo_input_digest(source_dir: Path) [fs, process, env, error] -> Result[Str, Error] {
  guard (source_dir.kind()? ?? "") == "dir" else {
    fail "usage: cargo-input-digest.xsh ASTERINAS_SOURCE_DIR"
  }
  let lock = hash.digest_file(source_dir / "Cargo.lock", "sha256")?.hex()
  let osdk_lock = hash.digest_file(source_dir / "osdk/Cargo.lock", "sha256")?.hex()
  let config = hash.digest_file(source_dir / ".cargo/config.toml", "sha256")?.hex()
  let listing = f"{lock}  Cargo.lock\n{osdk_lock}  osdk/Cargo.lock\n{config}  .cargo/config.toml\n"
  Ok(hash.sha256(bytes.from_text(listing)).hex())
}

## Check out the Asterinas gitlink with plain git commands, without requiring `git submodule`.
export proc checkout_kernel(repo_root: Path) [fs, process, env, time, error, io] {
  let source_dir = fp"{repo_root}/asterinas"
  let stage = git_quiet(["-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"])
  let pins: List[Str] = collect {
    for line in stage.split("\n") {
      let words = line.words()
      yield words[1] when words.len() >= 4 and words[-1] == "asterinas"
    }
  }
  let pin = pins.join("\n")
  if ! FULL_COMMIT.matches(pin) {
    refuse("asterinas-checkout: asterinas is not a gitlink of this repository")
  }

  let config_out = run.capture --text git config --file f"{repo_root}/.gitmodules" --get submodule.asterinas.url
  if config_out.stderr != "" {
    io.write_stderr(config_out.stderr)
    io.flush_stderr()
  }

  if ! config_out.status.ok {
    refuse("asterinas-checkout: asterinas has no url in .gitmodules")
  }

  let url = config_out.stdout.trim()

  var cloned = false
  if ! fp"{source_dir}/.git".exists() {
    var empty = true
    if source_dir.exists() {
      for entry in fs.children(source_dir)? {
        guard entry.kind == "" else {
          empty = false
          break
        }
      }
    }

    if ! empty {
      refuse(f"asterinas-checkout: {source_dir} is not a git checkout and is not empty")
    }

    let git_dir = git_quiet(["-C", f"{repo_root}", "rev-parse", "--absolute-git-dir"])
    let module_dir = fp"{git_dir}/modules/asterinas"
    if module_dir.exists() {
      refuse(f"asterinas-checkout: {module_dir} exists without a checkout; remove it to clone again")
    }

    module_dir.parent().mkdir()
    let status = git_run(["clone", "--no-checkout", "--separate-git-dir", f"{module_dir}", url, f"{source_dir}"])
    exit status unless status == 0
    cloned = true
  }

  let head_out = run.capture --text git -C $source_dir rev-parse HEAD
  let head = if head_out.status.ok { head_out.stdout.trim() } else { "" }
  if cloned or head != pin {
    let has_pin = git_run(["-C", f"{source_dir}", "cat-file", "-e", f"{pin}^{{commit}}"])
    if has_pin != 0 {
      let fetched = git_run(["-C", f"{source_dir}", "fetch", "origin", pin])
      exit fetched unless fetched == 0
    }

    let checked = git_run(["-C", f"{source_dir}", "checkout", "--detach", pin])
    exit checked unless checked == 0
  }
}

proc install_firecracker_into(
  config: FirecrackerInstall,
  scratch: Path,
) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let binary = config.output_dir / "bin/firecracker"
  let archive_name = f"firecracker-{config.version}-x86_64.tgz"
  let release_base = f"https://github.com/firecracker-microvm/firecracker/releases/download/{config.version}"
  let archive_path = scratch / archive_name
  must(
    [
      "curl",
      "--retry",
      "3",
      "--fail",
      "--location",
      "--silent",
      "--show-error",
      f"{release_base}/{archive_name}",
      "--output",
      f"{archive_path}",
    ],
  )
  if config.mode == "setup" {
    let checksum_path = scratch / f"{archive_name}.sha256.txt"
    must(
      [
        "curl",
        "--retry",
        "3",
        "--fail",
        "--location",
        "--silent",
        "--show-error",
        f"{release_base}/{archive_name}.sha256.txt",
        "--output",
        f"{checksum_path}",
      ],
    )
    let checksum_text = checksum_path.read_text()?
    let checksum_lines = checksum_text.split("\n")
    let checksum_fields = if checksum_lines.is_empty() { [] } else { checksum_lines[0].words() }
    let expected_archive_hash = if checksum_fields.len() >= 1 { checksum_fields[0] } else { "" }
    var expected_archive_name = if checksum_fields.len() >= 2 { checksum_fields[1] } else { "" }
    if expected_archive_name.starts_with("*") {
      expected_archive_name = expected_archive_name[1..]
    }

    if ! SHA256.matches(expected_archive_hash) or expected_archive_name != archive_name {
      fail f"invalid checksum file for {archive_name}"
    }

    let actual_archive_hash = file_sha256(archive_path)?
    if actual_archive_hash != expected_archive_hash {
      fail f"Firecracker archive checksum mismatch for {config.version}"
    }
  }

  var candidate = p""
  if config.mode == "setup" {
    let extract_dir = scratch / "firecracker"
    extract_dir.mkdir()
    must(["tar", "-xzf", f"{archive_path}", "-C", f"{extract_dir}"])
    let candidate_name = f"firecracker-{config.version}-x86_64"
    let candidates = fs.walk(extract_dir, gitignore: false, hidden: true)?
      |> where .kind == "file"
      |> where .name == candidate_name
      |> map .path
      |> collect()
    if candidates.is_empty() {
      fail "Firecracker archive did not contain the expected x86_64 executable"
    }

    candidate = candidates[0]
  } else {
    let member = f"release-{config.version}-x86_64/firecracker-{config.version}-x86_64"
    must(["tar", "-xzf", f"{archive_path}", "-C", f"{scratch}", member])
    candidate = fp"{scratch}/{member}"
  }

  let install_tmp = fp"{binary}.tmp.{process.current_pid()?}"
  candidate.copy(to: install_tmp, overwrite: true)
  install_tmp.chmod(0o755)
  let binary_hash = file_sha256(install_tmp)?
  if binary_hash != config.binary_sha256 {
    if config.mode == "setup" {
      fail f"Firecracker binary checksum mismatch for {config.version}: expected {config.binary_sha256}, found {binary_hash}"
    }

    install_tmp.remove()
    fail f"binary checksum mismatch for {config.version}: expected {config.binary_sha256}, found {binary_hash}"
  }

  let version_out = run.capture --text $install_tmp --version
  if version_out.stderr != "" {
    io.write_stderr(version_out.stderr)
    io.flush_stderr()
  }

  let reported = config.version in version_out.stdout
  if config.mode == "setup" {
    if ! version_out.status.ok or ! reported {
      fail f"downloaded Firecracker binary does not report {config.version}"
    }
  } else if ! reported {
    install_tmp.remove()
    fail f"downloaded binary does not report {config.version}"
  }

  install_tmp.rename(to: binary, overwrite: true)
  let version_file = config.output_dir / "firecracker.version"
  let sha_file = config.output_dir / "firecracker.sha256"
  let version_tmp = fp"{version_file}.tmp"
  version_tmp.write(f"{config.version}\n")
  version_tmp.rename(to: version_file, overwrite: true)
  let sha_tmp = fp"{sha_file}.tmp"
  sha_tmp.write(f"{binary_hash}\n")
  sha_tmp.rename(to: sha_file, overwrite: true)
  Ok(true)
}

## Install the pinned Firecracker binary when it is not already present, returning whether it was installed.
export proc install_firecracker(config: FirecrackerInstall) [fs, process, env, time, error, io] -> Result[Bool, Error] {
  let binary = config.output_dir / "bin/firecracker"
  let version_file = config.output_dir / "firecracker.version"
  let sha_file = config.output_dir / "firecracker.sha256"
  if (fs.access(binary, execute: true) ?? false) and (sha_file.kind(follow_symlinks: true)? ?? "") == "file" {
    let installed_hash = if let Ok(digest) = hash.digest_file(binary, "sha256") { digest.hex() } else { "" }
    let recorded_hash = read_or_empty(sha_file)?
    let recorded_version = read_or_empty(version_file)?
    if installed_hash == config.binary_sha256
      and recorded_hash == config.binary_sha256
      and recorded_version == config.version {
      if config.mode == "setup" {
        let out = run.capture --text $binary --version
        if out.stderr != "" {
          io.write_stderr(out.stderr)
          io.flush_stderr()
        }

        if ! out.status.ok or ! (config.version in out.stdout) {
          fail f"installed Firecracker does not report {config.version}"
        }
      }

      return Ok(false)
    }
  }

  for tool in config.tools {
    if let Err(_) = process.which(tool) {
      fail f"required host command is missing: {tool}"
    }
  }

  for directory in config.directories {
    directory.mkdir()
  }

  if let configured = config.scratch {
    return install_firecracker_into(config, configured)
  }

  let scratch_handle = fs.tempdir_in(config.scratch_parent)?
  let scratch = scratch_handle.host_path()?
  install_firecracker_into(config, scratch)
}
