##! Build the pinned Asterinas PVH kernel and Firecracker smoke guest. Usage: xsh infra/asterinas/setup.xsh -- [setup|fetch|build]
use cancellable
use cpu_budget
use seed.xsh_seed
use setup_inputs

const FULL_COMMIT = rx"^[0-9a-f]{40}$"
const FIRE_IMAGE_VERSION = rx"^[A-Za-z0-9._-]+$"
const IMAGE_DIGEST = rx"^sha256:[0-9a-f]{64}$"
const FIRECRACKER_VERSION_PIN = rx"^v[0-9]+\.[0-9]+\.[0-9]+$"
const SHA256 = rx"^[0-9a-f]{64}$"
const TOOLCHAIN_CHANNEL = rx"""^channel[ \t]*=[ \t]*"(.*)".*"""
const FIRE_ARCH = rx"Machine:[ \t]+Advanced Micro Devices X86-64"
const ELF64_CLASS = rx"Class:[ \t]+ELF64"
const CARD = "{\"boot-source\":{\"kernel_image_path\":$kernel,\"initrd_path\":$initramfs,\"boot_args\":\"console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init\"},\"drives\":[],\"machine-config\":{\"vcpu_count\":2,\"mem_size_mib\":1024}}"
const KERNEL_BUILD_CONFIG = "target=x86_64 boot=vmm-direct feature=pvh_boot profile=dev source_mount=/src/asterinas kache_path_normalize=0"
const INIT_SOURCE = r""".section .rodata
marker:
.ascii "ASTERINAS_PVH_BOOT_OK\n"
.set marker_len, . - marker

.section .text
.global _start
.type _start,@function
_start:
    mov $1, %rax
    mov $1, %rdi
    lea marker(%rip), %rsi
    mov $marker_len, %rdx
    syscall
1:
    pause
    jmp 1b
"""

type Captured = {code: Int, out: Str}

proc reject_early(message: Str) [io, error] {
  io.write_stderr(f"asterinas-setup: {message}\n")
  io.flush_stderr()
  exit 1
}

proc fail_setup(message: Str, output_dir: Path) [fs, process, io, error] {
  io.write_stderr(f"asterinas-setup: {message}\n")
  let console_log = fp"{output_dir}/smoke-console.log"
  if (console_log.kind()? ?? "") == "file" {
    let out = run.capture --text tail -n 60 $console_log
    if out.status.ok and out.stdout != "" {
      io.write_stderr("\n--- Firecracker guest console ---\n")
      io.write_stderr(out.stdout)
      io.flush_stderr()
    }
  }
  let firecracker_log = fp"{output_dir}/smoke-firecracker.log"
  if (firecracker_log.kind()? ?? "") == "file" {
    let out = run.capture --text tail -n 60 $firecracker_log
    if out.status.ok and out.stdout != "" {
      io.write_stderr("\n--- Firecracker diagnostics ---\n")
      io.write_stderr(out.stdout)
      io.flush_stderr()
    }
  }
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

proc read_or_empty(path: Path) [fs] -> Result[Str, Error] {
  if let Ok(data) = path.read_bytes() { strip_newlines(data.decode_lossy()) } else { "" }
}

proc file_contains(path: Path, needle: Str) [fs] -> Result[Bool, Error] {
  if let Ok(data) = path.read_bytes() { needle in data.decode_lossy() } else { false }
}

proc write_temp(path: Path, text: Str) [fs, error] {
  let temporary = fp"{path}.tmp"
  temporary.write(text)
  temporary.rename(to: path, overwrite: true)
}

proc must(argv: List[Str]) [process, io, time, error] {
  let status = cancellable.run_container("", argv)?
  exit status unless status == 0
}

proc docker_argv(args: List[Str], cpus: Str) -> List[Str] {
  ["docker", @cpu_budget.docker_args(args, cpus)]
}

proc must_docker(args: List[Str], cpus: Str) [process, io, time, error] {
  must(docker_argv(args, cpus))
}

proc capture_argv(
  argv: List[Str],
  outfile: Path,
  stderr: Path = p"",
  stdin: Path = p"/dev/null",
) [fs, process, io, time, error] -> Captured {
  let code = cancellable.run_container("", argv, stdout: outfile, stderr:, stdin:)?
  let out = if outfile.exists()? { outfile.read_bytes()?.decode_lossy() } else { "" }
  {code: code, out: out}
}

proc command_text(
  argv: List[Str],
  outfile: Path,
  stderr: Path = p"",
  stdin: Path = p"/dev/null",
) [fs, process, io, time, error] -> Str {
  let captured = capture_argv(argv, outfile, stderr:, stdin:)
  exit captured.code unless captured.code == 0
  strip_newlines(captured.out)
}

proc sha_word(path: Path, outfile: Path) [fs, process, io, time, error] -> Str {
  let line = command_text(["sha256sum", f"{path}"], outfile)
  let fields = line.words()
  if fields.is_empty() { "" } else { fields[0] }
}

proc toolchain_channel(text: Str) -> Str {
  var found = ""
  for line in text.split("\n") {
    let caps = TOOLCHAIN_CHANNEL.captures(line)
    if caps.len() >= 2 {
      found = caps[1]
    }
  }
  found
}

proc lock_value(repo_root: Path, name: Str, output_dir: Path) [fs, io, error] -> Str {
  match xsh_seed.locked_input(repo_root, name) {
    Ok(value) => value,
    Err(problem) => {
      fail_setup(problem.message, output_dir)
      ""
    }
  }
}

proc asterinas_source_hash(source_dir: Path, dev_image_id: Str, scratch: Path, cpus: Str) [fs, process, env, io, time, error] -> Str {
  let files = fp"{scratch}/source-files"
  let listed = cancellable.run_container(
    "",
    ["git", "-C", f"{source_dir}", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
    stdout: files,
  )?
  exit listed unless listed == 0
  let docker_tar = fp"{scratch}/source-tar"
  let args = [
    "run", "--rm", "--interactive", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
    "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
    "--entrypoint", "/usr/bin/tar", dev_image_id,
    "--create", "--file=-", "--directory=/src/asterinas", "--null", "--files-from=-",
    "--sort=name", "--mtime=@1", "--owner=0", "--group=0", "--numeric-owner",
  ]
  let code = cancellable.run_container(
    "",
    docker_argv(args, cpus),
    stdin: files,
    stdout: docker_tar,
  )?
  exit code unless code == 0
  sha_word(docker_tar, fp"{scratch}/source-tar.sha256")
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  let mode = if argv.is_empty() { "setup" } else { argv[0] }
  if mode != "setup" and mode != "fetch" and mode != "build" {
    io.write_stderr(f"usage: {process.script_path()?} [setup|fetch|build]\n")
    io.flush_stderr()
    exit 2
  }
  let input_lock = fp"{repo_root}/infra/asterinas/inputs.lock"
  if (input_lock.kind(follow_symlinks: true)? ?? "") != "file" {
    reject_early(f"pinned input lock is missing: {input_lock}")
  }

  let cache_dir = fp"{repo_root}/.cache/asterinas"
  let output_dir = fp"{repo_root}/.out/asterinas-firecracker"
  let source_dir = fp"{repo_root}/asterinas"
  let target_dir = cache_dir / "target"
  let cargo_home = cache_dir / "cargo"
  let osdk_output_dir = cache_dir / "osdk-output"
  let initramfs_root = cache_dir / "initramfs/root"
  let firecracker_bin = output_dir / "bin/firecracker"
  let cpus = env.get_or("CPU_SLOT_CPUS", "")?

  let system_out = run.capture --text uname -s
  let system = strip_newlines(system_out.stdout)
  if system != "Linux" {
    reject_early("Firecracker setup requires a Linux host")
  }
  let machine_out = run.capture --text uname -m
  let machine = strip_newlines(machine_out.stdout)
  if machine != "x86_64" {
    reject_early(f"Firecracker setup requires x86_64, found {machine}")
  }
  if mode == "setup" {
    let kvm_kind = p"/dev/kvm".kind()? ?? ""
    let kvm_readable = run.status test -r /dev/kvm > /dev/null 2> /dev/null
    let kvm_writable = run.status test -w /dev/kvm > /dev/null 2> /dev/null
    if kvm_kind != "char" or !kvm_readable.ok or !kvm_writable.ok {
      reject_early("/dev/kvm must exist and be readable and writable by this user")
    }
  }

  for tool in [
    "awk", "cat", "chmod", "cp", "curl", "docker", "find", "git", "grep", "head", "mkdir", "mktemp", "mv",
    "ps", "readelf", "realpath", "rm", "sha256sum", "sleep", "sort", "tail", "tar", "tee", "tr", "uname",
  ] {
    if let Err(_) = process.which(tool) {
      reject_early(f"required host command is missing: {tool}")
    }
  }

  must(["mkdir", "-p", f"{cache_dir}", f"{output_dir}/bin", f"{output_dir}/logs"])
  let console_log = fp"{output_dir}/smoke-console.log"
  let firecracker_log = fp"{output_dir}/smoke-firecracker.log"
  console_log.write("")?
  firecracker_log.write("")?

  let docker_info = cancellable.run_container(
    "",
    ["docker", "info"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )?
  if docker_info != 0 {
    fail_setup("Docker is unavailable to this user", output_dir)
  }
  let scratch_out = run.capture --text mktemp -d f"{cache_dir}/setup.XXXXXX"
  if !scratch_out.status.ok {
    exit scratch_out.status.shell_code()?
  }
  let scratch = fp"{strip_newlines(scratch_out.stdout)}"
  defer { scratch.remove() }

  let asterinas_repository = lock_value(repo_root, "ASTERINAS_REPOSITORY", output_dir)
  let asterinas_commit = lock_value(repo_root, "ASTERINAS_COMMIT", output_dir)
  let dev_version = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_VERSION", output_dir)
  let dev_image_digest_pin = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_DIGEST", output_dir)
  let firecracker_version = lock_value(repo_root, "FIRECRACKER_VERSION", output_dir)
  let firecracker_pin = lock_value(repo_root, "FIRECRACKER_BINARY_SHA256", output_dir)

  if !FULL_COMMIT.matches(asterinas_commit) {
    fail_setup("Asterinas commit pin must be a full Git commit id", output_dir)
  }
  if !FIRE_IMAGE_VERSION.matches(dev_version) {
    fail_setup("invalid pinned Asterinas dev image version", output_dir)
  }
  if !IMAGE_DIGEST.matches(dev_image_digest_pin) {
    fail_setup("Asterinas dev image pin must be a SHA-256 digest", output_dir)
  }
  if !FIRECRACKER_VERSION_PIN.matches(firecracker_version) {
    fail_setup("invalid pinned Firecracker version", output_dir)
  }
  if !SHA256.matches(firecracker_pin) {
    fail_setup("Firecracker binary pin must be a SHA-256 digest", output_dir)
  }

  let git_probe = cancellable.run_container(
    "",
    ["git", "-C", f"{source_dir}", "rev-parse", "--git-dir"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )?
  if git_probe != 0 {
    fail_setup(f"Asterinas submodule is not initialized: {source_dir}; run make asterinas-fetch", output_dir)
  }
  let source_remote = command_text(["git", "-C", f"{source_dir}", "remote", "get-url", "origin"], fp"{scratch}/remote")
  if source_remote != asterinas_repository and source_remote != "git@github.com:laputa-systems/asterinas.git" {
    fail_setup(f"Asterinas submodule origin differs from the fork pin: {source_remote}", output_dir)
  }
  if !FULL_COMMIT.matches(asterinas_commit) {
    fail_setup("Asterinas commit pin must be a full Git commit id", output_dir)
  }
  let source_head = command_text(["git", "-C", f"{source_dir}", "rev-parse", "HEAD"], fp"{scratch}/head")
  if source_head != asterinas_commit {
    fail_setup("checked-out Asterinas source does not match its pin", output_dir)
  }
  let stage = command_text(["git", "-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"], fp"{scratch}/stage")
  var gitlinks: List[Str] = []
  for line in stage.split("\n") {
    let words = line.words()
    if words.len() >= 4 and words[words.len() - 1] == "asterinas" {
      gitlinks += [words[1]]
    }
  }
  if gitlinks.join("\n") != asterinas_commit {
    fail_setup("Asterinas gitlink differs from inputs.lock; update inputs.lock and the gitlink together", output_dir)
  }
  let source_changes = command_text(
    ["git", "-C", f"{source_dir}", "status", "--porcelain", "--untracked-files=normal"],
    fp"{scratch}/changes",
  )
  let local_setting = env.get_or("ASTERINAS_LOCAL", "")?
  let local = if local_setting == "" { "0" } else { local_setting }
  if source_changes != "" and local != "1" {
    fail_setup(
      "Asterinas source has local changes; use ASTERINAS_LOCAL=1 for a fingerprinted developer build",
      output_dir,
    )
  }
  if local != "0" and local != "1" {
    fail_setup("ASTERINAS_LOCAL must be 0 or 1", output_dir)
  }
  let source_state = if source_changes != "" { "working-tree" } else { "clean" }

  let toolchain_file = fp"{source_dir}/rust-toolchain.toml"
  let toolchain_channel_value = if (toolchain_file.kind()? ?? "") == "file" {
    toolchain_channel(toolchain_file.read_text()?)
  } else { "" }
  if toolchain_channel_value == "" {
    fail_setup("Asterinas Rust toolchain pin is missing", output_dir)
  }

  let dockerfile_version = if let Ok(text) = (source_dir / "DOCKER_IMAGE_VERSION").read_text() {
    strip_newlines(text)
  } else { "" }
  if dockerfile_version != dev_version {
    fail_setup(f"pinned Asterinas source expects dev image {dockerfile_version}, lock selects {dev_version}", output_dir)
  }
  let dev_image = f"asterinas/dev:{dev_version}"
  let cached = capture_argv(
    ["docker", "image", "inspect", "--format", "{{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}", dev_image],
    fp"{scratch}/dev-digest",
    stderr: p"/dev/null",
  )
  let cached_digest = strip_newlines(cached.out)
  if cached_digest != f"asterinas/dev@{dev_image_digest_pin}" {
    let pull_log = fp"{output_dir}/logs/dev-image-pull.log"
    let pulled = cancellable.run_container(
      "",
      ["docker", "pull", "--platform", "linux/amd64", dev_image],
      stdout: pull_log,
      stderr: pull_log,
    )?
    if pull_log.exists()? {
      let text = pull_log.read_bytes()?.decode_lossy()
      io.write_stdout(text)
      io.flush_stdout()
    }
    exit pulled unless pulled == 0
  }
  let dev_image_id = command_text(
    ["docker", "image", "inspect", "--format", "{{.Id}}", dev_image],
    fp"{scratch}/dev-id",
  )
  let dev_image_digest = command_text(
    ["docker", "image", "inspect", "--format", "{{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}{{.Id}}{{end}}", dev_image],
    fp"{scratch}/dev-digest-2",
  )
  if dev_image_digest != f"asterinas/dev@{dev_image_digest_pin}" {
    fail_setup(
      f"Asterinas dev image digest mismatch: expected asterinas/dev@{dev_image_digest_pin}, found {dev_image_digest}",
      output_dir,
    )
  }
  let sysroot_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
    "--entrypoint", "/usr/bin/env", dev_image_id, "rustc", "--print", "sysroot",
  ]
  let toolchain_sysroot = command_text(docker_argv(sysroot_args, cpus), fp"{scratch}/sysroot")
  let sysroot_manifest = f"{toolchain_sysroot}/lib/rustlib/src/rust/library/sysroot/Cargo.toml"
  let sysroot_lock = f"{toolchain_sysroot}/lib/rustlib/src/rust/library/Cargo.lock"
  let source_snapshot_hash = asterinas_source_hash(source_dir, dev_image_id, scratch, cpus)
  if !SHA256.matches(source_snapshot_hash) {
    fail_setup("could not fingerprint Asterinas source", output_dir)
  }
  let cargo_version_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/env", dev_image_id, "cargo", "--version",
  ]
  let toolchain_cargo_version = command_text(docker_argv(cargo_version_args, cpus), fp"{scratch}/cargo-version")
  let rustc_version_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/env", dev_image_id, "rustc", "--version",
  ]
  let toolchain_rustc_version = command_text(docker_argv(rustc_version_args, cpus), fp"{scratch}/rustc-version")
  let gcc_version_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/env", dev_image_id, "gcc", "--version",
  ]
  let gcc_output = command_text(docker_argv(gcc_version_args, cpus), fp"{scratch}/gcc-version")
  let gcc_lines = gcc_output.split("\n")
  let toolchain_gcc_version = if gcc_lines.is_empty() { "" } else { gcc_lines[0] }
  print $toolchain_cargo_version
  print $toolchain_rustc_version
  print $toolchain_gcc_version
  for tool in ["cpio", "gzip", "jq"] {
    let version_args = [
      "run", "--rm", "--platform", "linux/amd64", "--network", "none",
      "--entrypoint", "/usr/bin/env", dev_image_id, tool, "--version",
    ]
    must_docker(version_args, cpus)
  }
  let vdso_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/test", dev_image_id, "-d", "/root/linux_vdso",
  ]
  must_docker(vdso_args, cpus)

  let sysroot_hash_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/sha256sum", dev_image_id, sysroot_lock,
  ]
  let sysroot_hash_line = command_text(docker_argv(sysroot_hash_args, cpus), fp"{scratch}/sysroot-hash")
  let sysroot_hash_fields = sysroot_hash_line.words()
  let sysroot_lock_hash = if sysroot_hash_fields.is_empty() { "" } else { sysroot_hash_fields[0] }
  let cargo_digest = match setup_inputs.cargo_input_digest(source_dir) {
    Ok(value) => value,
    Err(problem) => {
      fail_setup(problem.message, output_dir)
      ""
    }
  }
  let cargo_lock_hash = hash.sha256(
    bytes.from_text(f"{cargo_digest}\n{sysroot_lock_hash}\n{toolchain_channel_value}\n{dev_image_digest}\n"),
  ).hex()
  let cargo_lock_stamp = cache_dir / "cargo.lock.sha256"
  must(["mkdir", "-p", f"{cargo_home}", f"{target_dir}", f"{osdk_output_dir}"])
  if mode == "fetch" or mode == "setup" {
    let fetch_base = [
      "run", "--rm", "--platform", "linux/amd64",
      "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--workdir", "/src/asterinas",
      "--env", "CARGO_HOME=/work/asterinas/cargo",
      "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
      "--entrypoint", "/usr/bin/env", dev_image_id, "cargo", "fetch", "--locked",
    ]
    must_docker(fetch_base, cpus)
    let osdk_fetch = [
      "run", "--rm", "--platform", "linux/amd64",
      "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--workdir", "/src/asterinas",
      "--env", "CARGO_HOME=/work/asterinas/cargo",
      "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
      "--entrypoint", "/usr/bin/env", dev_image_id,
      "cargo", "fetch", "--locked", "--manifest-path", "osdk/Cargo.toml",
    ]
    must_docker(osdk_fetch, cpus)
    let sysroot_fetch = [
      "run", "--rm", "--platform", "linux/amd64",
      "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--workdir", "/src/asterinas",
      "--env", "CARGO_HOME=/work/asterinas/cargo",
      "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
      "--entrypoint", "/usr/bin/env", dev_image_id,
      "cargo", "fetch", "--locked", "--manifest-path", sysroot_manifest,
    ]
    must_docker(sysroot_fetch, cpus)
    write_temp(cargo_lock_stamp, f"{cargo_lock_hash}\n")
  } else if read_or_empty(cargo_lock_stamp)? != cargo_lock_hash {
    fail_setup("Asterinas Cargo inputs are not fetched for this lockfile; run make asterinas-fetch", output_dir)
  }

  let firecracker_version_file = output_dir / "firecracker.version"
  let firecracker_sha_file = output_dir / "firecracker.sha256"
  var installed_firecracker_hash = ""
  if (fs.access(firecracker_bin, execute: true) ?? false)
    and (firecracker_version_file.kind()? ?? "") == "file"
    and (firecracker_sha_file.kind()? ?? "") == "file" {
    installed_firecracker_hash = sha_word(firecracker_bin, fp"{scratch}/installed-fc")
  }
  if read_or_empty(firecracker_version_file)? == firecracker_version
    and installed_firecracker_hash == firecracker_pin
    and installed_firecracker_hash == read_or_empty(firecracker_sha_file)? {
    let version_out = run.capture --text $firecracker_bin --version
    if version_out.stderr != "" {
      io.write_stderr(version_out.stderr)
      io.flush_stderr()
    }
    if !version_out.status.ok or !(firecracker_version in version_out.stdout) {
      fail_setup(f"installed Firecracker does not report {firecracker_version}", output_dir)
    }
    print f"Firecracker {firecracker_version} is already installed."
  } else {
    let archive_name = f"firecracker-{firecracker_version}-x86_64.tgz"
    let archive_path = scratch / archive_name
    let checksum_path = scratch / f"{archive_name}.sha256.txt"
    let release_base = f"https://github.com/firecracker-microvm/firecracker/releases/download/{firecracker_version}"
    must(["curl", "--retry", "3", "--fail", "--location", "--silent", "--show-error", f"{release_base}/{archive_name}", "--output", f"{archive_path}"])
    must(["curl", "--retry", "3", "--fail", "--location", "--silent", "--show-error", f"{release_base}/{archive_name}.sha256.txt", "--output", f"{checksum_path}"])
    let checksum_text = checksum_path.read_text()?
    let checksum_lines = checksum_text.split("\n")
    let checksum_fields = if checksum_lines.is_empty() { [] } else { checksum_lines[0].words() }
    let expected_archive_hash = if checksum_fields.len() >= 1 { checksum_fields[0] } else { "" }
    var expected_archive_name = if checksum_fields.len() >= 2 { checksum_fields[1] } else { "" }
    if expected_archive_name.starts_with("*") {
      expected_archive_name = expected_archive_name[1..]
    }
    if !SHA256.matches(expected_archive_hash) or expected_archive_name != archive_name {
      fail_setup(f"invalid checksum file for {archive_name}", output_dir)
    }
    let actual_archive_hash = sha_word(archive_path, fp"{scratch}/archive-sha")
    if actual_archive_hash != expected_archive_hash {
      fail_setup(f"Firecracker archive checksum mismatch for {firecracker_version}", output_dir)
    }
    let extract_dir = scratch / "firecracker"
    extract_dir.mkdir()?
    must(["tar", "-xzf", f"{archive_path}", "-C", f"{extract_dir}"])
    let candidate = command_text(
      ["find", f"{extract_dir}", "-type", "f", "-name", f"firecracker-{firecracker_version}-x86_64", "-print", "-quit"],
      fp"{scratch}/candidate",
    )
    if candidate == "" {
      fail_setup("Firecracker archive did not contain the expected x86_64 executable", output_dir)
    }
    let install_tmp = fp"{firecracker_bin}.tmp.{process.current_pid()?}"
    must(["cp", candidate, f"{install_tmp}"])
    must(["chmod", "755", f"{install_tmp}"])
    let binary_hash = sha_word(install_tmp, fp"{scratch}/binary-sha")
    if binary_hash != firecracker_pin {
      fail_setup(
        f"Firecracker binary checksum mismatch for {firecracker_version}: expected {firecracker_pin}, found {binary_hash}",
        output_dir,
      )
    }
    let downloaded_out = run.capture --text $install_tmp --version
    if downloaded_out.stderr != "" {
      io.write_stderr(downloaded_out.stderr)
      io.flush_stderr()
    }
    if !downloaded_out.status.ok or !(firecracker_version in downloaded_out.stdout) {
      fail_setup(f"downloaded Firecracker binary does not report {firecracker_version}", output_dir)
    }
    must(["mv", "-f", f"{install_tmp}", f"{firecracker_bin}"])
    write_temp(firecracker_version_file, f"{firecracker_version}\n")
    let firecracker_hash = binary_hash
    write_temp(firecracker_sha_file, f"{firecracker_hash}\n")
    print f"Installed Firecracker {firecracker_version} at {firecracker_bin}."
  }

  if mode == "fetch" {
    print f"Fetched pinned Asterinas Cargo inputs, dev image, and Firecracker {firecracker_version}."
    exit 0
  }

  must(["mkdir", "-p", f"{initramfs_root}/bin", f"{initramfs_root}/dev", f"{initramfs_root}/proc", f"{initramfs_root}/sys"])
  let smoke_init_source = cache_dir / "smoke-init.S"
  smoke_init_source.write(INIT_SOURCE)
  let init_source_hash = sha_word(smoke_init_source, fp"{scratch}/smoke-init-sha")
  let initramfs_key = hash.sha256(bytes.from_text(f"{init_source_hash}\n{dev_image_id}\ngcc -nostdlib -static x86_64\n")).hex()
  let compiled_init_key_file = cache_dir / "smoke-init.key"
  let compiled_init_hash_file = cache_dir / "smoke-init.sha256"
  var compiled_init_hash = ""
  if (initramfs_root / "init").kind()? == "file" {
    compiled_init_hash = sha_word(initramfs_root / "init", fp"{scratch}/init-now")
  }
  if read_or_empty(compiled_init_key_file)? != initramfs_key
    or (initramfs_root / "init").kind()? != "file"
    or compiled_init_hash != read_or_empty(compiled_init_hash_file)? {
    let gcc_init_args = [
      "run", "--rm", "--platform", "linux/amd64", "--network", "none",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--entrypoint", "/usr/bin/env", dev_image_id,
      "gcc", "-nostdlib", "-static", "-no-pie", "-Wl,-e,_start", "-Wl,--build-id=none",
      "-o", "/work/asterinas/initramfs/root/init.tmp", "/work/asterinas/smoke-init.S",
    ]
    must_docker(gcc_init_args, cpus)
    let chmod_init_args = [
      "run", "--rm", "--platform", "linux/amd64", "--network", "none",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--entrypoint", "/usr/bin/chmod", dev_image_id, "755", "/work/asterinas/initramfs/root/init.tmp",
    ]
    must_docker(chmod_init_args, cpus)
    must(["mv", "-f", f"{initramfs_root}/init.tmp", f"{initramfs_root}/init"])
    let header = capture_argv(["readelf", "-h", f"{initramfs_root}/init"], fp"{scratch}/init-header")
    if header.code != 0 or FIRE_ARCH.find(header.out).is_empty() {
      fail_setup("smoke init is not an x86_64 executable", output_dir)
    }
    let program_headers = capture_argv(["readelf", "-l", f"{initramfs_root}/init"], fp"{scratch}/init-program")
    if program_headers.code == 0 and "INTERP" in program_headers.out {
      fail_setup("smoke init must be statically linked", output_dir)
    }
    compiled_init_hash = sha_word(initramfs_root / "init", fp"{scratch}/init-built")
    write_temp(compiled_init_key_file, f"{initramfs_key}\n")
    write_temp(compiled_init_hash_file, f"{compiled_init_hash}\n")
  }

  let init_binary_hash = compiled_init_hash
  let initramfs = cache_dir / "smoke-initramfs.cpio.gz"
  let initramfs_archive_key = hash.sha256(bytes.from_text(f"{init_binary_hash}\nnewc gzip -n -9\n")).hex()
  let initramfs_key_file = cache_dir / "smoke-initramfs.key"
  let initramfs_hash_file = cache_dir / "smoke-initramfs.sha256"
  var cached_initramfs_hash = ""
  if (initramfs.kind()? ?? "") == "file" {
    cached_initramfs_hash = sha_word(initramfs, fp"{scratch}/initramfs-now")
  }
  var initramfs_hash = ""
  if (initramfs.kind()? ?? "") != "file"
    or read_or_empty(initramfs_key_file)? != initramfs_archive_key
    or cached_initramfs_hash != read_or_empty(initramfs_hash_file)? {
    let smoke_file_list = scratch / "smoke-initramfs.files"
    let find_raw = scratch / "smoke-initramfs.find"
    let find_code = cd (initramfs_root) {
      let code = cancellable.run_container("", ["find", ".", "-print0"], stdout: find_raw)?
      code
    }?
    exit find_code unless find_code == 0
    let sorted_code = env ({LC_ALL: "C"}) {
      let code = cancellable.run_container("", ["sort", "-z"], stdin: find_raw, stdout: smoke_file_list)?
      code
    }?
    exit sorted_code unless sorted_code == 0
    let smoke_cpio = scratch / "smoke-initramfs.cpio"
    let cpio_args = [
      "run", "--rm", "--interactive", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
      "--mount", f"type=bind,src={initramfs_root},dst=/rootfs,readonly",
      "--workdir", "/rootfs", "--entrypoint", "/usr/bin/cpio", dev_image_id,
      "--null", "--create", "--format=newc", "--reproducible", "--owner=0:0",
    ]
    let cpio_code = cancellable.run_container(
      "",
      docker_argv(cpio_args, cpus),
      stdin: smoke_file_list,
      stdout: smoke_cpio,
    )?
    exit cpio_code unless cpio_code == 0
    let initramfs_tmp = fp"{initramfs}.tmp"
    let gzip_args = [
      "run", "--rm", "--interactive", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
      "--entrypoint", "/usr/bin/gzip", dev_image_id, "-n", "-9", "-c",
    ]
    let gzip_code = cancellable.run_container(
      "",
      docker_argv(gzip_args, cpus),
      stdin: smoke_cpio,
      stdout: initramfs_tmp,
    )?
    exit gzip_code unless gzip_code == 0
    let test_gzip_args = [
      "run", "--rm", "--interactive", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
      "--entrypoint", "/usr/bin/gzip", dev_image_id, "-t", "-",
    ]
    let test_code = cancellable.run_container(
      "",
      docker_argv(test_gzip_args, cpus),
      stdin: initramfs_tmp,
    )?
    exit test_code unless test_code == 0
    must(["mv", "-f", f"{initramfs_tmp}", f"{initramfs}"])
    initramfs_hash = sha_word(initramfs, fp"{scratch}/initramfs-built")
    write_temp(initramfs_key_file, f"{initramfs_archive_key}\n")
    write_temp(initramfs_hash_file, f"{initramfs_hash}\n")
  } else {
    initramfs_hash = cached_initramfs_hash
    print "Asterinas smoke initramfs is unchanged."
  }

  let output_initramfs = output_dir / "smoke-initramfs.cpio.gz"
  if (output_initramfs.kind()? ?? "") != "file"
    or sha_word(output_initramfs, fp"{scratch}/output-initramfs") != initramfs_hash {
    let output_tmp = fp"{output_initramfs}.tmp"
    must(["cp", f"{initramfs}", f"{output_tmp}"])
    must(["mv", "-f", f"{output_tmp}", f"{output_initramfs}"])
  }

  let kernel_key = hash.sha256(bytes.from_text(f"{asterinas_commit}\n{source_snapshot_hash}\n{source_state}\n{dev_version}\n{dev_image_id}\n{dev_image_digest}\n{toolchain_channel_value}\n{initramfs_hash}\n{KERNEL_BUILD_CONFIG}\n")).hex()
  let kernel_source = osdk_output_dir / "asterinas/asterinas-osdk-bin.elf"
  let kernel_output = output_dir / "asterinas.elf"
  let kernel_sha_file = output_dir / "kernel.sha256"
  let kernel_key_file = output_dir / "kernel.key"
  var cached_kernel_hash = ""
  if (kernel_output.kind()? ?? "") == "file" {
    cached_kernel_hash = sha_word(kernel_output, fp"{scratch}/kernel-now")
  }
  if read_or_empty(kernel_key_file)? == kernel_key
    and (kernel_output.kind()? ?? "") == "file"
    and cached_kernel_hash == read_or_empty(kernel_sha_file)? {
    print f"Asterinas PVH kernel for {asterinas_commit} is unchanged."
  } else {
    var host_kache = ""
    if let Ok(path) = process.which("kache") {
      host_kache = f"{path}"
    }
    if host_kache == "" {
      let cargo_base = env.get_or("CARGO_HOME", "")?
      let base = if cargo_base == "" { f"{env.get_or("HOME", "")?}/.cargo" } else { cargo_base }
      host_kache = f"{base}/bin/kache"
    }
    let kache_path = fp"{host_kache}"
    if (kache_path.kind(follow_symlinks: true)? ?? "") != "file"
      or !(fs.access(kache_path, execute: true) ?? false) {
      fail_setup("required host kache executable is missing", output_dir)
    }
    host_kache = command_text(["realpath", host_kache], fp"{scratch}/kache-real")
    var host_kache_engine = ""
    if let Ok(path) = process.which("kache-engine") {
      host_kache_engine = f"{path}"
    }
    if host_kache_engine == "" {
      host_kache_engine = f"{fp"{host_kache}".parent()}/kache-engine"
    }
    let engine_path = fp"{host_kache_engine}"
    if (engine_path.kind(follow_symlinks: true)? ?? "") != "file"
      or !(fs.access(engine_path, execute: true) ?? false) {
      fail_setup("required host kache-engine executable is missing", output_dir)
    }
    host_kache_engine = command_text(["realpath", host_kache_engine], fp"{scratch}/engine-real")
    must(["mkdir", "-p", f"{cache_dir}/kache", f"{repo_root}/.work/tmp/asterinas-kache-runtime"])
    let kache_version_args = [
      "run", "--rm", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
      "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
      "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
      "--entrypoint", "/usr/local/bin/kache", dev_image_id, "--version",
    ]
    let kache_test = cancellable.run_container(
      "",
      docker_argv(kache_version_args, cpus),
      stdout: p"/dev/null",
    )?
    if kache_test != 0 {
      fail_setup("the host kache executable cannot run in the Asterinas dev image", output_dir)
    }
    let osdk_key = hash.sha256(bytes.from_text(f"{asterinas_commit}\n{source_snapshot_hash}\n{dev_image_id}\n{toolchain_channel_value}\n")).hex()
    let osdk_install = cache_dir / f"osdk/{osdk_key}"
    if !(fs.access(osdk_install / "bin/cargo-osdk", execute: true) ?? false) {
      must(["mkdir", "-p", f"{osdk_install}"])
      let osdk_install_args = [
        "run", "--rm", "--platform", "linux/amd64", "--network", "none",
        "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
        "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
        "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
        "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
        "--mount", f"type=bind,src={repo_root}/.work/tmp,dst=/work/laputa-tmp",
        "--workdir", "/src/asterinas",
        "--env", "CARGO_HOME=/work/asterinas/cargo",
        "--env", "CARGO_TARGET_DIR=/work/asterinas/target",
        "--env", "CARGO_BUILD_JOBS",
        "--env", "RUSTC_WRAPPER=/usr/local/bin/kache",
        "--env", "KACHE_CACHE_DIR=/work/asterinas/kache",
        "--env", "KACHE_RUNTIME_DIR=/work/laputa-tmp/asterinas-kache-runtime",
        "--env", "KACHE_AUTO_GC=0",
        "--env", "TMPDIR=/work/laputa-tmp",
        "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
        "--env", "OSDK_LOCAL_DEV=1",
        "--env", f"OSDK_INSTALL_ROOT=/work/asterinas/osdk/{osdk_key}",
        "--entrypoint", "/usr/bin/env", dev_image_id,
        "cargo", "install", "--locked", "--offline", "--force", "cargo-osdk", "--path", "osdk",
        "--root", f"/work/asterinas/osdk/{osdk_key}",
      ]
      must_docker(osdk_install_args, cpus)
      if !(fs.access(osdk_install / "bin/cargo-osdk", execute: true) ?? false) {
        fail_setup("OSDK install did not produce cargo-osdk", output_dir)
      }
    }
    let kernel_build_args = [
      "run", "--rm", "--platform", "linux/amd64", "--network", "none",
      "--mount", f"type=bind,src={source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={cache_dir},dst=/work/asterinas",
      "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
      "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
      "--mount", f"type=bind,src={repo_root}/.work/tmp,dst=/work/laputa-tmp",
      "--mount", f"type=bind,src={source_dir}/.cargo/config.toml,dst=/work/asterinas/cargo/config.toml,readonly",
      "--workdir", "/src/asterinas/kernel",
      "--env", "CARGO_HOME=/work/asterinas/cargo",
      "--env", "CARGO_TARGET_DIR=/work/asterinas/target",
      "--env", "CARGO_BUILD_JOBS",
      "--env", "RUSTC_WRAPPER=/usr/local/bin/kache",
      "--env", "KACHE_CACHE_DIR=/work/asterinas/kache",
      "--env", "KACHE_RUNTIME_DIR=/work/laputa-tmp/asterinas-kache-runtime",
      "--env", "KACHE_AUTO_GC=0",
      "--env", "TMPDIR=/work/laputa-tmp",
      "--env", "CARGO_NET_OFFLINE=true",
      "--env", "KACHE_RUSTC_PATH_NORMALIZE=0",
      "--env", f"RUSTUP_TOOLCHAIN={toolchain_channel_value}",
      "--env", "VDSO_LIBRARY_DIR=/root/linux_vdso",
      "--entrypoint", f"/work/asterinas/osdk/{osdk_key}/bin/cargo-osdk", dev_image_id,
      "osdk", "build", "--initramfs=/work/asterinas/smoke-initramfs.cpio.gz",
      "--boot-method=vmm-direct", "--target-arch=x86_64", "--features", "pvh_boot",
      "--output=/work/asterinas/osdk-output",
    ]
    let kernel_build_log = fp"{output_dir}/kernel-build.log"
    let build_code = cancellable.run_container(
      "",
      docker_argv(kernel_build_args, cpus),
      stdout: kernel_build_log,
      stderr: kernel_build_log,
    )?
    if kernel_build_log.exists()? {
      let text = kernel_build_log.read_bytes()?.decode_lossy()
      io.write_stdout(text)
      io.flush_stdout()
    }
    exit build_code unless build_code == 0
    let after_hash = asterinas_source_hash(source_dir, dev_image_id, scratch, cpus)
    if after_hash != source_snapshot_hash {
      fail_setup("Asterinas source changed during the kernel build; rerun with a stable working tree", output_dir)
    }
    if (kernel_source.kind()? ?? "") != "file" {
      fail_setup(f"Asterinas OSDK did not produce the expected ELF: {kernel_source}", output_dir)
    }
    let kernel_header = capture_argv(["readelf", "-h", f"{kernel_source}"], fp"{scratch}/kernel-header")
    if kernel_header.code != 0 or ELF64_CLASS.find(kernel_header.out).is_empty() {
      fail_setup("Asterinas kernel is not an ELF64 image", output_dir)
    }
    let kernel_notes = capture_argv(["readelf", "-n", f"{kernel_source}"], fp"{scratch}/kernel-notes")
    if kernel_notes.code != 0 or "Unknown note type: (0x00000012)" not in kernel_notes.out {
      fail_setup("Asterinas kernel is missing the Xen PVH physical entry note", output_dir)
    }
    let kernel_tmp = fp"{kernel_output}.tmp.{process.current_pid()?}"
    must(["cp", f"{kernel_source}", f"{kernel_tmp}"])
    must(["chmod", "644", f"{kernel_tmp}"])
    must(["mv", "-f", f"{kernel_tmp}", f"{kernel_output}"])
    let kernel_hash = sha_word(kernel_output, fp"{scratch}/kernel-built")
    write_temp(kernel_key_file, f"{kernel_key}\n")
    write_temp(kernel_sha_file, f"{kernel_hash}\n")
  }

  let cached_header = capture_argv(["readelf", "-h", f"{kernel_output}"], fp"{scratch}/cached-kernel-header")
  if cached_header.code != 0 or ELF64_CLASS.find(cached_header.out).is_empty() {
    fail_setup("cached Asterinas kernel is not an ELF64 image", output_dir)
  }
  let cached_notes = capture_argv(["readelf", "-n", f"{kernel_output}"], fp"{scratch}/cached-kernel-notes")
  if cached_notes.code != 0 or "Unknown note type: (0x00000012)" not in cached_notes.out {
    fail_setup("cached Asterinas kernel is missing the Xen PVH physical entry note", output_dir)
  }
  let kernel_hash = sha_word(kernel_output, fp"{scratch}/kernel-final")

  let setup_text = f"""Asterinas commit: {asterinas_commit}
Asterinas source snapshot SHA-256: {source_snapshot_hash}
Asterinas source state: {source_state}
Rust toolchain channel: {toolchain_channel_value}
Asterinas dev image: {dev_version} ({dev_image_digest})
Kernel build config: {KERNEL_BUILD_CONFIG}
Cargo: {toolchain_cargo_version}
Rustc: {toolchain_rustc_version}
GCC: {toolchain_gcc_version}
Firecracker: {firecracker_version}
Kernel SHA-256: {kernel_hash}
"""
  let setup_file = output_dir / "setup.txt"
  setup_file.write(setup_text)
  if mode == "build" {
    print f"Asterinas PVH kernel for {asterinas_commit} is ready."
    io.write_stdout(setup_text)
    io.flush_stdout()
    exit 0
  }

  let config_tmp = output_dir / "firecracker.json.tmp"
  let config_args = [
    "run", "--rm", "--platform", "linux/amd64", "--network", "none", "--entrypoint", "/usr/bin/jq", dev_image_id,
    "-n", "--arg", "kernel", f"{kernel_output}", "--arg", "initramfs", f"{output_initramfs}",
    CARD,
  ]
  let config_code = cancellable.run_container(
    "",
    docker_argv(config_args, cpus),
    stdout: config_tmp,
  )?
  exit config_code unless config_code == 0
  must(["mv", "-f", f"{config_tmp}", f"{output_dir}/firecracker.json"])

  console_log.write("")?
  firecracker_log.write("")?
  let firecracker_command = process.command_argv(
    f"{firecracker_bin}",
    [f"{firecracker_bin}", "--no-api", "--config-file", f"{output_dir}/firecracker.json"],
    stdin: p"/dev/null",
    stdout: console_log,
    stderr: firecracker_log,
  )
  let firecracker = spawn firecracker_command?
  defer firecracker.cancel(signal: "TERM", kill_after: 5s)
  var booted = false
  var exited: Int? = null
  for _ in range(225) {
    cancellable.checkpoint()
    if file_contains(console_log, "ASTERINAS_PVH_BOOT_OK")? {
      booted = true
      break
    }
    if exited == null {
      let finished = process.wait_timeout([firecracker], timeout: 0ms)?
      if finished != null {
        exited = finished.status.shell_code()?
      }
    }
    if exited != null {
      let status = exited ?? 0
      fail_setup(f"Firecracker exited with status {status} before the Asterinas init marker", output_dir)
    }
    time.sleep(200ms)
  }
  if !booted {
    fail_setup("timed out waiting for the Asterinas PVH guest init marker", output_dir)
  }
  firecracker.cancel(signal: "TERM", kill_after: 5s)?
  let guest_setup_text = f"{setup_text}Guest proof: ASTERINAS_PVH_BOOT_OK observed on ttyS0\n"
  setup_file.write(guest_setup_text)
  (output_dir / "smoke-result.txt").write("Guest proof: ASTERINAS_PVH_BOOT_OK observed on ttyS0\n")
  print ""
  print "Asterinas PVH boot reached the guest init process."
  io.write_stdout(guest_setup_text)
  io.flush_stdout()
  print ""
  print "--- Guest serial output ---"
  let serial = run.status grep -F -e "running /init" -e "ASTERINAS_PVH_BOOT_OK" $console_log
  exit serial.shell_code()? unless serial.ok
  print ""
  print f"Artifacts and logs: {output_dir}"
}

main()
