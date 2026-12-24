##! Build the pinned Asterinas PVH kernel and Firecracker smoke guest. Usage: xsh infra/asterinas/setup.xsh -- [setup|fetch|build]
use cancellable
use cpu_budget
use ktest
use rust_toolchain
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
const TOOLS = ["curl", "docker", "git", "readelf", "tar"]

type Captured = {code: Int, out: Str}

type Setup = {
  repo_root: Path,
  mode: Str,
  cache_dir: Path,
  output_dir: Path,
  source_dir: Path,
  target_dir: Path,
  cargo_home: Path,
  osdk_output_dir: Path,
  initramfs_root: Path,
  firecracker_bin: Path,
  cpus: Str,
  scratch: Path,
  console_log: Path,
  firecracker_log: Path,
}

type Pins = {
  asterinas_commit: Str,
  dev_version: Str,
  dev_image_digest_pin: Str,
  firecracker_version: Str,
  firecracker_pin: Str,
  source_state: Str,
  toolchain_channel: Str,
  dev_image: Str,
}

type DevImage = {
  image_id: Str,
  digest: Str,
  sysroot_manifest: Str,
  sysroot_lock: Str,
  cargo_version: Str,
  rustc_version: Str,
  gcc_version: Str,
  sysroot_lock_hash: Str,
  source_snapshot_hash: Str,
}

type Initramfs = {output: Path, hash: Str}

type Kernel = {output: Path, hash: Str}

proc reject_early(message: Str) [io, error] {
  io.write_stderr(f"asterinas-setup: {message}\n")
  io.flush_stderr()
  exit 1
}

proc emit_tail(path: Path, title: Str) [fs, io, error] {
  if (path.kind()? ?? "") == "file" {
    let data = if let Ok(bytes) = path.read_bytes() { bytes } else { bytes.from_text("") }
    if data.len() > 0 {
      io.write_stderr(f"\n--- {title} ---\n")
      io.write_stderr(ktest.tail(data.decode_lossy(), 60))
      io.flush_stderr()
    }
  }
}

proc fail_setup(message: Str, output_dir: Path) [fs, io, error] {
  io.write_stderr(f"asterinas-setup: {message}\n")
  emit_tail(fp"{output_dir}/smoke-console.log", "Firecracker guest console")
  emit_tail(fp"{output_dir}/smoke-firecracker.log", "Firecracker diagnostics")
  io.flush_stderr()
  exit 1
}

proc docker_base(
  interactive: Bool = false,
  pull_never: Bool = false,
  network_none: Bool = true,
) -> List[Str] {
  var args = ["run", "--rm"]
  if interactive {
    args += ["--interactive"]
  }
  if pull_never {
    args += ["--pull", "never"]
  }
  args += ["--platform", "linux/amd64"]
  if network_none {
    args += ["--network", "none"]
  }
  args
}

proc docker_argv(args: List[Str], cpus: Str) -> List[Str] {
  ["docker", @cpu_budget.docker_args(args, cpus)]
}

proc must_docker(args: List[Str], cpus: Str) [process, io, time, error] {
  setup_inputs.must(docker_argv(args, cpus))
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
  setup_inputs.strip_newlines(captured.out)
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
    Ok(value) => value
    Err(problem) => {
      fail_setup(problem.message, output_dir)
      ""
    }
  }
}

proc asterinas_source_hash(
  source_dir: Path,
  dev_image_id: Str,
  scratch: Path,
  cpus: Str,
) [fs, process, env, io, time, error] -> Str {
  let files = fp"{scratch}/source-files"
  let listed = cancellable.run_container(
    "",
    ["git", "-C", f"{source_dir}", "ls-files", "--cached", "--others", "--exclude-standard", "-z"],
    stdout: files,
  )?
  exit listed unless listed == 0
  let docker_tar = fp"{scratch}/source-tar"
  let args = docker_base(interactive: true, pull_never: true) + [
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
  setup_inputs.file_sha256(docker_tar)?
}

proc validate_pins_and_checkout(ctx: Setup) [fs, process, env, io, time, error] -> Pins {
  let asterinas_repository = lock_value(ctx.repo_root, "ASTERINAS_REPOSITORY", ctx.output_dir)
  let asterinas_commit = lock_value(ctx.repo_root, "ASTERINAS_COMMIT", ctx.output_dir)
  let dev_version = lock_value(ctx.repo_root, "ASTERINAS_DEV_IMAGE_VERSION", ctx.output_dir)
  let dev_image_digest_pin = lock_value(ctx.repo_root, "ASTERINAS_DEV_IMAGE_DIGEST", ctx.output_dir)
  let firecracker_version = lock_value(ctx.repo_root, "FIRECRACKER_VERSION", ctx.output_dir)
  let firecracker_pin = lock_value(ctx.repo_root, "FIRECRACKER_BINARY_SHA256", ctx.output_dir)

  if !FULL_COMMIT.matches(asterinas_commit) {
    fail_setup("Asterinas commit pin must be a full Git commit id", ctx.output_dir)
  }
  if !FIRE_IMAGE_VERSION.matches(dev_version) {
    fail_setup("invalid pinned Asterinas dev image version", ctx.output_dir)
  }
  if !IMAGE_DIGEST.matches(dev_image_digest_pin) {
    fail_setup("Asterinas dev image pin must be a SHA-256 digest", ctx.output_dir)
  }
  if !FIRECRACKER_VERSION_PIN.matches(firecracker_version) {
    fail_setup("invalid pinned Firecracker version", ctx.output_dir)
  }
  if !SHA256.matches(firecracker_pin) {
    fail_setup("Firecracker binary pin must be a SHA-256 digest", ctx.output_dir)
  }

  let git_probe = cancellable.run_container(
    "",
    ["git", "-C", f"{ctx.source_dir}", "rev-parse", "--git-dir"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )?
  if git_probe != 0 {
    fail_setup(f"Asterinas submodule is not initialized: {ctx.source_dir}; run make asterinas-fetch", ctx.output_dir)
  }
  let source_remote = command_text(
    ["git", "-C", f"{ctx.source_dir}", "remote", "get-url", "origin"],
    fp"{ctx.scratch}/remote",
  )
  if source_remote != asterinas_repository and source_remote != "git@github.com:laputa-systems/asterinas.git" {
    fail_setup(f"Asterinas submodule origin differs from the fork pin: {source_remote}", ctx.output_dir)
  }
  let source_head = command_text(
    ["git", "-C", f"{ctx.source_dir}", "rev-parse", "HEAD"],
    fp"{ctx.scratch}/head",
  )
  if source_head != asterinas_commit {
    fail_setup("checked-out Asterinas source does not match its pin", ctx.output_dir)
  }
  let stage = command_text(
    ["git", "-C", f"{ctx.repo_root}", "ls-files", "--stage", "--", "asterinas"],
    fp"{ctx.scratch}/stage",
  )
  var gitlinks: List[Str] = []
  for line in stage.split("\n") {
    let words = line.words()
    if words.len() >= 4 and words[words.len() - 1] == "asterinas" {
      gitlinks += [words[1]]
    }
  }
  if gitlinks.join("\n") != asterinas_commit {
    fail_setup("Asterinas gitlink differs from inputs.lock; update inputs.lock and the gitlink together", ctx.output_dir)
  }
  let source_changes = command_text(
    ["git", "-C", f"{ctx.source_dir}", "status", "--porcelain", "--untracked-files=normal"],
    fp"{ctx.scratch}/changes",
  )
  let local_setting = env.get_or("ASTERINAS_LOCAL", "")?
  let local = if local_setting == "" { "0" } else { local_setting }
  if source_changes != "" and local != "1" {
    fail_setup(
      "Asterinas source has local changes; use ASTERINAS_LOCAL=1 for a fingerprinted developer build",
      ctx.output_dir,
    )
  }
  if local != "0" and local != "1" {
    fail_setup("ASTERINAS_LOCAL must be 0 or 1", ctx.output_dir)
  }
  let source_state = if source_changes != "" { "working-tree" } else { "clean" }

  let toolchain_file = fp"{ctx.source_dir}/rust-toolchain.toml"
  let channel = if (toolchain_file.kind()? ?? "") == "file" {
    toolchain_channel(toolchain_file.read_text()?)
  } else {
    ""
  }
  if channel == "" {
    fail_setup("Asterinas Rust toolchain pin is missing", ctx.output_dir)
  }

  let dockerfile_version = if let Ok(text) = (ctx.source_dir / "DOCKER_IMAGE_VERSION").read_text() {
    setup_inputs.strip_newlines(text)
  } else {
    ""
  }
  if dockerfile_version != dev_version {
    fail_setup(f"pinned Asterinas source expects dev image {dockerfile_version}, lock selects {dev_version}", ctx.output_dir)
  }
  Pins(
    asterinas_commit: asterinas_commit,
    dev_version: dev_version,
    dev_image_digest_pin: dev_image_digest_pin,
    firecracker_version: firecracker_version,
    firecracker_pin: firecracker_pin,
    source_state: source_state,
    toolchain_channel: channel,
    dev_image: f"asterinas/dev:{dev_version}",
  )
}

proc resolve_dev_image_and_toolchain(ctx: Setup, pins: Pins) [fs, process, env, io, time, error] -> DevImage {
  let cached = capture_argv(
    ["docker", "image", "inspect", "--format", "{{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}", pins.dev_image],
    fp"{ctx.scratch}/dev-digest",
    stderr: p"/dev/null",
  )
  let cached_digest = setup_inputs.strip_newlines(cached.out)
  if cached_digest != f"asterinas/dev@{pins.dev_image_digest_pin}" {
    let pull_log = fp"{ctx.output_dir}/logs/dev-image-pull.log"
    let pulled = cancellable.run_container(
      "",
      ["docker", "pull", "--platform", "linux/amd64", pins.dev_image],
      stdout: pull_log,
      stderr: pull_log,
    )?
    if pull_log.exists()? {
      io.write_stdout(pull_log.read_bytes()?.decode_lossy())
      io.flush_stdout()
    }
    exit pulled unless pulled == 0
  }
  let dev_image_id = command_text(
    ["docker", "image", "inspect", "--format", "{{.Id}}", pins.dev_image],
    fp"{ctx.scratch}/dev-id",
  )
  let dev_image_digest = command_text(
    [
      "docker", "image", "inspect", "--format",
      "{{if .RepoDigests}}{{index .RepoDigests 0}}{{else}}{{.Id}}{{end}}", pins.dev_image,
    ],
    fp"{ctx.scratch}/dev-digest-2",
  )
  if dev_image_digest != f"asterinas/dev@{pins.dev_image_digest_pin}" {
    fail_setup(
      f"Asterinas dev image digest mismatch: expected asterinas/dev@{pins.dev_image_digest_pin}, found {dev_image_digest}",
      ctx.output_dir,
    )
  }
  let sums = setup_inputs.read_or_empty(ctx.repo_root / "infra/asterinas/rust-toolchain.sums")?
  match rust_toolchain.install(ctx.cache_dir, sums, pins.toolchain_channel, ctx.scratch, ctx.mode != "build") {
    Ok(installed) => {
      if installed {
        print f"Installed Rust {pins.toolchain_channel} from its pinned archives."
      }
    }
    Err(problem) => fail_setup(problem.message, ctx.output_dir)
  }
  let rust_base = docker_base() + rust_toolchain.docker_args(ctx.cache_dir, pins.toolchain_channel)
  let sysroot_args = rust_base + [
    "--entrypoint", "/usr/bin/env", dev_image_id, "rustc", "--print", "sysroot",
  ]
  let sysroot = command_text(docker_argv(sysroot_args, ctx.cpus), fp"{ctx.scratch}/sysroot")
  let sysroot_manifest = f"{sysroot}/lib/rustlib/src/rust/library/sysroot/Cargo.toml"
  let sysroot_lock = f"{sysroot}/lib/rustlib/src/rust/library/Cargo.lock"
  let source_snapshot_hash = asterinas_source_hash(ctx.source_dir, dev_image_id, ctx.scratch, ctx.cpus)
  if !SHA256.matches(source_snapshot_hash) {
    fail_setup("could not fingerprint Asterinas source", ctx.output_dir)
  }
  let cargo_version_args = rust_base + [
    "--entrypoint", "/usr/bin/env", dev_image_id, "cargo", "--version",
  ]
  let cargo_version = command_text(docker_argv(cargo_version_args, ctx.cpus), fp"{ctx.scratch}/cargo-version")
  let rustc_version_args = rust_base + [
    "--entrypoint", "/usr/bin/env", dev_image_id, "rustc", "--version",
  ]
  let rustc_version = command_text(docker_argv(rustc_version_args, ctx.cpus), fp"{ctx.scratch}/rustc-version")
  let gcc_version_args = docker_base() + [
    "--entrypoint", "/usr/bin/env", dev_image_id, "gcc", "--version",
  ]
  let gcc_output = command_text(docker_argv(gcc_version_args, ctx.cpus), fp"{ctx.scratch}/gcc-version")
  let gcc_lines = gcc_output.split("\n")
  let gcc_version = if gcc_lines.is_empty() { "" } else { gcc_lines[0] }
  print $cargo_version
  print $rustc_version
  print $gcc_version
  for tool in ["cpio", "gzip", "jq"] {
    let version_args = docker_base() + [
      "--entrypoint", "/usr/bin/env", dev_image_id, tool, "--version",
    ]
    must_docker(version_args, ctx.cpus)
  }
  let vdso_args = docker_base() + [
    "--entrypoint", "/usr/bin/test", dev_image_id, "-d", "/root/linux_vdso",
  ]
  must_docker(vdso_args, ctx.cpus)
  let sysroot_hash_args = rust_base + [
    "--entrypoint", "/usr/bin/sha256sum", dev_image_id, sysroot_lock,
  ]
  let sysroot_hash_line = command_text(
    docker_argv(sysroot_hash_args, ctx.cpus),
    fp"{ctx.scratch}/sysroot-hash",
  )
  let sysroot_hash_fields = sysroot_hash_line.words()
  let sysroot_lock_hash = if sysroot_hash_fields.is_empty() { "" } else { sysroot_hash_fields[0] }
  DevImage(
    image_id: dev_image_id,
    digest: dev_image_digest,
    sysroot_manifest: sysroot_manifest,
    sysroot_lock: sysroot_lock,
    cargo_version: cargo_version,
    rustc_version: rustc_version,
    gcc_version: gcc_version,
    sysroot_lock_hash: sysroot_lock_hash,
    source_snapshot_hash: source_snapshot_hash,
  )
}

proc prepare_cargo_inputs(ctx: Setup, pins: Pins, dev: DevImage) [fs, process, env, io, time, error] {
  let cargo_digest = match setup_inputs.cargo_input_digest(ctx.source_dir) {
    Ok(value) => value
    Err(problem) => {
      fail_setup(problem.message, ctx.output_dir)
      ""
    }
  }
  let cargo_lock_hash = hash.sha256(
    bytes.from_text(
      f"{cargo_digest}\n{dev.sysroot_lock_hash}\n{pins.toolchain_channel}\n{dev.digest}\n",
    ),
  ).hex()
  let cargo_lock_stamp = ctx.cache_dir / "cargo.lock.sha256"
  for directory in [ctx.cargo_home, ctx.target_dir, ctx.osdk_output_dir] {
    directory.mkdir(parents: true)?
  }
  if ctx.mode == "fetch" or ctx.mode == "setup" {
    let base = docker_base(network_none: false) + rust_toolchain.docker_args(ctx.cache_dir, pins.toolchain_channel) + [
      "--mount", f"type=bind,src={ctx.source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={ctx.cache_dir},dst=/work/asterinas",
      "--workdir", "/src/asterinas",
      "--env", "CARGO_HOME=/work/asterinas/cargo",
      "--entrypoint", "/usr/bin/env", dev.image_id, "cargo", "fetch", "--locked",
    ]
    must_docker(base, ctx.cpus)
    let osdk_fetch = base + ["--manifest-path", "osdk/Cargo.toml"]
    must_docker(osdk_fetch, ctx.cpus)
    let sysroot_fetch = base + ["--manifest-path", dev.sysroot_manifest]
    must_docker(sysroot_fetch, ctx.cpus)
    setup_inputs.write_temp(cargo_lock_stamp, f"{cargo_lock_hash}\n")
  } else if setup_inputs.read_or_empty(cargo_lock_stamp)? != cargo_lock_hash {
    fail_setup("Asterinas Cargo inputs are not fetched for this lockfile; run make asterinas-fetch", ctx.output_dir)
  }
}

proc ensure_firecracker(ctx: Setup, pins: Pins) [fs, process, env, io, time, error] {
  let config = setup_inputs.FirecrackerInstall(
    mode: "setup",
    output_dir: ctx.output_dir,
    version: pins.firecracker_version,
    binary_sha256: pins.firecracker_pin,
    scratch_parent: ctx.cache_dir,
    directories: [],
    tools: [],
    scratch: ctx.scratch,
  )
  match setup_inputs.install_firecracker(config) {
    Ok(installed) => {
      if installed {
        print f"Installed Firecracker {pins.firecracker_version} at {ctx.firecracker_bin}."
      } else {
        print f"Firecracker {pins.firecracker_version} is already installed."
      }
    }
    Err(problem) => fail_setup(problem.message, ctx.output_dir)
  }
}

proc prepare_smoke_initramfs(ctx: Setup, dev: DevImage) [fs, process, env, io, time, error] -> Initramfs {
  for directory in [
    ctx.initramfs_root / "bin",
    ctx.initramfs_root / "dev",
    ctx.initramfs_root / "proc",
    ctx.initramfs_root / "sys",
  ] {
    directory.mkdir(parents: true)?
  }
  let smoke_init_source = ctx.cache_dir / "smoke-init.S"
  smoke_init_source.write(INIT_SOURCE)
  let init_source_hash = setup_inputs.file_sha256(smoke_init_source)?
  let initramfs_key = hash.sha256(
    bytes.from_text(f"{init_source_hash}\n{dev.image_id}\ngcc -nostdlib -static x86_64\n"),
  ).hex()
  let compiled_init_key_file = ctx.cache_dir / "smoke-init.key"
  let compiled_init_hash_file = ctx.cache_dir / "smoke-init.sha256"
  var compiled_init_hash = ""
  if (ctx.initramfs_root / "init").kind()? == "file" {
    compiled_init_hash = setup_inputs.file_sha256(ctx.initramfs_root / "init")?
  }
  if setup_inputs.read_or_empty(compiled_init_key_file)? != initramfs_key
    or (ctx.initramfs_root / "init").kind()? != "file"
    or compiled_init_hash != setup_inputs.read_or_empty(compiled_init_hash_file)? {
    let gcc_init_args = docker_base() + [
      "--mount", f"type=bind,src={ctx.cache_dir},dst=/work/asterinas",
      "--entrypoint", "/usr/bin/env", dev.image_id,
      "gcc", "-nostdlib", "-static", "-no-pie", "-Wl,-e,_start", "-Wl,--build-id=none",
      "-o", "/work/asterinas/initramfs/root/init.tmp", "/work/asterinas/smoke-init.S",
    ]
    must_docker(gcc_init_args, ctx.cpus)
    let chmod_init_args = docker_base() + [
      "--mount", f"type=bind,src={ctx.cache_dir},dst=/work/asterinas",
      "--entrypoint", "/usr/bin/chmod", dev.image_id, "755", "/work/asterinas/initramfs/root/init.tmp",
    ]
    must_docker(chmod_init_args, ctx.cpus)
    let init_tmp = ctx.initramfs_root / "init.tmp"
    init_tmp.rename(to: ctx.initramfs_root / "init", overwrite: true)?
    let header = capture_argv(
      ["readelf", "-h", f"{ctx.initramfs_root}/init"],
      fp"{ctx.scratch}/init-header",
    )
    if header.code != 0 or FIRE_ARCH.find(header.out).is_empty() {
      fail_setup("smoke init is not an x86_64 executable", ctx.output_dir)
    }
    let program_headers = capture_argv(
      ["readelf", "-l", f"{ctx.initramfs_root}/init"],
      fp"{ctx.scratch}/init-program",
    )
    if program_headers.code == 0 and "INTERP" in program_headers.out {
      fail_setup("smoke init must be statically linked", ctx.output_dir)
    }
    compiled_init_hash = setup_inputs.file_sha256(ctx.initramfs_root / "init")?
    setup_inputs.write_temp(compiled_init_key_file, f"{initramfs_key}\n")
    setup_inputs.write_temp(compiled_init_hash_file, f"{compiled_init_hash}\n")
  }

  let init_binary_hash = compiled_init_hash
  let initramfs = ctx.cache_dir / "smoke-initramfs.cpio.gz"
  let initramfs_archive_key = hash.sha256(
    bytes.from_text(f"{init_binary_hash}\nnewc gzip -n -9\n"),
  ).hex()
  let initramfs_key_file = ctx.cache_dir / "smoke-initramfs.key"
  let initramfs_hash_file = ctx.cache_dir / "smoke-initramfs.sha256"
  var cached_initramfs_hash = ""
  if (initramfs.kind()? ?? "") == "file" {
    cached_initramfs_hash = setup_inputs.file_sha256(initramfs)?
  }
  var initramfs_hash = ""
  if (initramfs.kind()? ?? "") != "file"
    or setup_inputs.read_or_empty(initramfs_key_file)? != initramfs_archive_key
    or cached_initramfs_hash != setup_inputs.read_or_empty(initramfs_hash_file)? {
    let smoke_file_list = ctx.scratch / "smoke-initramfs.files"
    var listed_root: List[Path] = []
    for entry in fs.walk(ctx.initramfs_root, gitignore: false, hidden: true)? {
      let relative = entry.path.relative_to(ctx.initramfs_root)
      if f"{relative}" == "." {
        listed_root += [p"."]
      } else {
        listed_root += [Path.parse_bytes(bytes.concat([b"./", relative.bytes()]))?]
      }
    }
    var chunks: List[Bytes] = []
    for listed in listed_root |> sort() {
      chunks += [listed.bytes(), b"\0"]
    }
    smoke_file_list.write(bytes.concat(chunks))?
    let smoke_cpio = ctx.scratch / "smoke-initramfs.cpio"
    let cpio_args = docker_base(interactive: true, pull_never: true) + [
      "--mount", f"type=bind,src={ctx.initramfs_root},dst=/rootfs,readonly",
      "--workdir", "/rootfs", "--entrypoint", "/usr/bin/cpio", dev.image_id,
      "--null", "--create", "--format=newc", "--reproducible", "--owner=0:0",
    ]
    let cpio_code = cancellable.run_container(
      "",
      docker_argv(cpio_args, ctx.cpus),
      stdin: smoke_file_list,
      stdout: smoke_cpio,
    )?
    exit cpio_code unless cpio_code == 0
    let initramfs_tmp = fp"{initramfs}.tmp"
    let gzip_args = docker_base(interactive: true, pull_never: true) + [
      "--entrypoint", "/usr/bin/gzip", dev.image_id, "-n", "-9", "-c",
    ]
    let gzip_code = cancellable.run_container(
      "",
      docker_argv(gzip_args, ctx.cpus),
      stdin: smoke_cpio,
      stdout: initramfs_tmp,
    )?
    exit gzip_code unless gzip_code == 0
    let test_gzip_args = docker_base(interactive: true, pull_never: true) + [
      "--entrypoint", "/usr/bin/gzip", dev.image_id, "-t", "-",
    ]
    let test_code = cancellable.run_container(
      "",
      docker_argv(test_gzip_args, ctx.cpus),
      stdin: initramfs_tmp,
    )?
    exit test_code unless test_code == 0
    initramfs_tmp.rename(to: initramfs, overwrite: true)?
    initramfs_hash = setup_inputs.file_sha256(initramfs)?
    setup_inputs.write_temp(initramfs_key_file, f"{initramfs_archive_key}\n")
    setup_inputs.write_temp(initramfs_hash_file, f"{initramfs_hash}\n")
  } else {
    initramfs_hash = cached_initramfs_hash
    print "Asterinas smoke initramfs is unchanged."
  }

  let output_initramfs = ctx.output_dir / "smoke-initramfs.cpio.gz"
  var needs_copy = true
  if (output_initramfs.kind()? ?? "") == "file" {
    if setup_inputs.file_sha256(output_initramfs)? == initramfs_hash {
      needs_copy = false
    }
  }
  if needs_copy {
    let output_tmp = fp"{output_initramfs}.tmp"
    initramfs.copy(to: output_tmp, overwrite: true)?
    output_tmp.rename(to: output_initramfs, overwrite: true)?
  }
  Initramfs(output: output_initramfs, hash: initramfs_hash)
}

proc build_kernel(
  ctx: Setup,
  pins: Pins,
  dev: DevImage,
  initramfs: Initramfs,
) [fs, process, env, io, time, error] -> Kernel {
  let kernel_key = hash.sha256(
    bytes.from_text(
      f"{pins.asterinas_commit}\n{dev.source_snapshot_hash}\n{pins.source_state}\n{pins.dev_version}\n{dev.image_id}\n{dev.digest}\n{pins.toolchain_channel}\n{dev.rustc_version}\n{initramfs.hash}\n{KERNEL_BUILD_CONFIG}\n",
    ),
  ).hex()
  let kernel_source = ctx.osdk_output_dir / "asterinas/asterinas-osdk-bin.elf"
  let kernel_output = ctx.output_dir / "asterinas.elf"
  let kernel_sha_file = ctx.output_dir / "kernel.sha256"
  let kernel_key_file = ctx.output_dir / "kernel.key"
  var cached_kernel_hash = ""
  if (kernel_output.kind()? ?? "") == "file" {
    cached_kernel_hash = setup_inputs.file_sha256(kernel_output)?
  }
  if setup_inputs.read_or_empty(kernel_key_file)? == kernel_key
    and (kernel_output.kind()? ?? "") == "file"
    and cached_kernel_hash == setup_inputs.read_or_empty(kernel_sha_file)? {
    print f"Asterinas PVH kernel for {pins.asterinas_commit} is unchanged."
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
      fail_setup("required host kache executable is missing", ctx.output_dir)
    }
    host_kache = f"{kache_path.resolve()?}"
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
      fail_setup("required host kache-engine executable is missing", ctx.output_dir)
    }
    host_kache_engine = f"{engine_path.resolve()?}"
    for directory in [ctx.cache_dir / "kache", ctx.repo_root / ".work/tmp/asterinas-kache-runtime"] {
      directory.mkdir(parents: true)?
    }
    let kache_version_args = docker_base(pull_never: true) + [
      "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
      "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
      "--entrypoint", "/usr/local/bin/kache", dev.image_id, "--version",
    ]
    let kache_test = cancellable.run_container(
      "",
      docker_argv(kache_version_args, ctx.cpus),
      stdout: p"/dev/null",
    )?
    if kache_test != 0 {
      fail_setup("the host kache executable cannot run in the Asterinas dev image", ctx.output_dir)
    }
    let osdk_key = hash.sha256(
      bytes.from_text(
        f"{pins.asterinas_commit}\n{dev.source_snapshot_hash}\n{dev.image_id}\n{pins.toolchain_channel}\n",
      ),
    ).hex()
    let osdk_install = ctx.cache_dir / f"osdk/{osdk_key}"
    if !(fs.access(osdk_install / "bin/cargo-osdk", execute: true) ?? false) {
      osdk_install.mkdir(parents: true)?
      let osdk_install_args = docker_base() + rust_toolchain.docker_args(ctx.cache_dir, pins.toolchain_channel) + [
        "--mount", f"type=bind,src={ctx.source_dir},dst=/src/asterinas,readonly",
        "--mount", f"type=bind,src={ctx.cache_dir},dst=/work/asterinas",
        "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
        "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
        "--mount", f"type=bind,src={ctx.repo_root}/.work/tmp,dst=/work/laputa-tmp",
        "--workdir", "/src/asterinas",
        "--env", "CARGO_HOME=/work/asterinas/cargo",
        "--env", "CARGO_TARGET_DIR=/work/asterinas/target",
        "--env", "CARGO_BUILD_JOBS",
        "--env", "RUSTC_WRAPPER=/usr/local/bin/kache",
        "--env", "KACHE_CACHE_DIR=/work/asterinas/kache",
        "--env", "KACHE_RUNTIME_DIR=/work/laputa-tmp/asterinas-kache-runtime",
        "--env", "KACHE_AUTO_GC=0",
        "--env", "TMPDIR=/work/laputa-tmp",
        "--env", "OSDK_LOCAL_DEV=1",
        "--env", f"OSDK_INSTALL_ROOT=/work/asterinas/osdk/{osdk_key}",
        "--entrypoint", "/usr/bin/env", dev.image_id,
        "cargo", "install", "--locked", "--offline", "--force", "cargo-osdk", "--path", "osdk",
        "--root", f"/work/asterinas/osdk/{osdk_key}",
      ]
      must_docker(osdk_install_args, ctx.cpus)
      if !(fs.access(osdk_install / "bin/cargo-osdk", execute: true) ?? false) {
        fail_setup("OSDK install did not produce cargo-osdk", ctx.output_dir)
      }
    }
    let kernel_build_args = docker_base() + rust_toolchain.docker_args(ctx.cache_dir, pins.toolchain_channel) + [
      "--mount", f"type=bind,src={ctx.source_dir},dst=/src/asterinas,readonly",
      "--mount", f"type=bind,src={ctx.cache_dir},dst=/work/asterinas",
      "--mount", f"type=bind,src={host_kache},dst=/usr/local/bin/kache,readonly",
      "--mount", f"type=bind,src={host_kache_engine},dst=/usr/local/bin/kache-engine,readonly",
      "--mount", f"type=bind,src={ctx.repo_root}/.work/tmp,dst=/work/laputa-tmp",
      "--mount", f"type=bind,src={ctx.source_dir}/.cargo/config.toml,dst=/work/asterinas/cargo/config.toml,readonly",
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
      "--env", "VDSO_LIBRARY_DIR=/root/linux_vdso",
      "--entrypoint", f"/work/asterinas/osdk/{osdk_key}/bin/cargo-osdk", dev.image_id,
      "osdk", "build", "--initramfs=/work/asterinas/smoke-initramfs.cpio.gz",
      "--boot-method=vmm-direct", "--target-arch=x86_64", "--features", "pvh_boot",
      "--output=/work/asterinas/osdk-output",
    ]
    let kernel_build_log = fp"{ctx.output_dir}/kernel-build.log"
    let build_code = cancellable.run_container(
      "",
      docker_argv(kernel_build_args, ctx.cpus),
      stdout: kernel_build_log,
      stderr: kernel_build_log,
    )?
    if kernel_build_log.exists()? {
      io.write_stdout(kernel_build_log.read_bytes()?.decode_lossy())
      io.flush_stdout()
    }
    exit build_code unless build_code == 0
    let after_hash = asterinas_source_hash(ctx.source_dir, dev.image_id, ctx.scratch, ctx.cpus)
    if after_hash != dev.source_snapshot_hash {
      fail_setup("Asterinas source changed during the kernel build; rerun with a stable working tree", ctx.output_dir)
    }
    if (kernel_source.kind()? ?? "") != "file" {
      fail_setup(f"Asterinas OSDK did not produce the expected ELF: {kernel_source}", ctx.output_dir)
    }
    let kernel_header = capture_argv(
      ["readelf", "-h", f"{kernel_source}"],
      fp"{ctx.scratch}/kernel-header",
    )
    if kernel_header.code != 0 or ELF64_CLASS.find(kernel_header.out).is_empty() {
      fail_setup("Asterinas kernel is not an ELF64 image", ctx.output_dir)
    }
    let kernel_notes = capture_argv(
      ["readelf", "-n", f"{kernel_source}"],
      fp"{ctx.scratch}/kernel-notes",
    )
    if kernel_notes.code != 0 or "Unknown note type: (0x00000012)" not in kernel_notes.out {
      fail_setup("Asterinas kernel is missing the Xen PVH physical entry note", ctx.output_dir)
    }
    let kernel_tmp = fp"{kernel_output}.tmp.{process.current_pid()?}"
    kernel_source.copy(to: kernel_tmp, overwrite: true)?
    kernel_tmp.chmod(0o644)?
    kernel_tmp.rename(to: kernel_output, overwrite: true)?
    let kernel_hash = setup_inputs.file_sha256(kernel_output)?
    setup_inputs.write_temp(kernel_key_file, f"{kernel_key}\n")
    setup_inputs.write_temp(kernel_sha_file, f"{kernel_hash}\n")
  }

  let cached_header = capture_argv(
    ["readelf", "-h", f"{kernel_output}"],
    fp"{ctx.scratch}/cached-kernel-header",
  )
  if cached_header.code != 0 or ELF64_CLASS.find(cached_header.out).is_empty() {
    fail_setup("cached Asterinas kernel is not an ELF64 image", ctx.output_dir)
  }
  let cached_notes = capture_argv(
    ["readelf", "-n", f"{kernel_output}"],
    fp"{ctx.scratch}/cached-kernel-notes",
  )
  if cached_notes.code != 0 or "Unknown note type: (0x00000012)" not in cached_notes.out {
    fail_setup("cached Asterinas kernel is missing the Xen PVH physical entry note", ctx.output_dir)
  }
  let kernel_hash = setup_inputs.file_sha256(kernel_output)?
  Kernel(output: kernel_output, hash: kernel_hash)
}

proc setup_summary(
  pins: Pins,
  dev: DevImage,
  kernel: Kernel,
) -> Str {
  f"""Asterinas commit: {pins.asterinas_commit}
Asterinas source snapshot SHA-256: {dev.source_snapshot_hash}
Asterinas source state: {pins.source_state}
Rust toolchain channel: {pins.toolchain_channel}
Asterinas dev image: {pins.dev_version} ({dev.digest})
Kernel build config: {KERNEL_BUILD_CONFIG}
Cargo: {dev.cargo_version}
Rustc: {dev.rustc_version}
GCC: {dev.gcc_version}
Firecracker: {pins.firecracker_version}
Kernel SHA-256: {kernel.hash}
"""
}

proc smoke_boot(
  ctx: Setup,
  dev: DevImage,
  initramfs: Initramfs,
  kernel: Kernel,
  summary: Str,
) [fs, process, env, io, time, error] {
  let config_tmp = ctx.output_dir / "firecracker.json.tmp"
  let config_args = docker_base() + [
    "--entrypoint", "/usr/bin/jq", dev.image_id,
    "-n", "--arg", "kernel", f"{kernel.output}", "--arg", "initramfs", f"{initramfs.output}",
    CARD,
  ]
  let config_code = cancellable.run_container(
    "",
    docker_argv(config_args, ctx.cpus),
    stdout: config_tmp,
  )?
  exit config_code unless config_code == 0
  config_tmp.rename(to: ctx.output_dir / "firecracker.json", overwrite: true)?

  ctx.console_log.write("")?
  ctx.firecracker_log.write("")?
  let firecracker_command = process.command_argv(
    f"{ctx.firecracker_bin}",
    [f"{ctx.firecracker_bin}", "--no-api", "--config-file", f"{ctx.output_dir}/firecracker.json"],
    stdin: p"/dev/null",
    stdout: ctx.console_log,
    stderr: ctx.firecracker_log,
  )
  let firecracker = spawn firecracker_command?
  defer firecracker.cancel(signal: "TERM", kill_after: 5s)
  var booted = false
  var exited: Int? = null
  for _ in range(225) {
    cancellable.checkpoint()
    if setup_inputs.file_contains(ctx.console_log, "ASTERINAS_PVH_BOOT_OK")? {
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
      fail_setup(f"Firecracker exited with status {status} before the Asterinas init marker", ctx.output_dir)
    }
    time.sleep(200ms)
  }
  if !booted {
    fail_setup("timed out waiting for the Asterinas PVH guest init marker", ctx.output_dir)
  }
  firecracker.cancel(signal: "TERM", kill_after: 5s)?
  let guest_summary = f"{summary}Guest proof: ASTERINAS_PVH_BOOT_OK observed on ttyS0\n"
  (ctx.output_dir / "setup.txt").write(guest_summary)
  (ctx.output_dir / "smoke-result.txt").write("Guest proof: ASTERINAS_PVH_BOOT_OK observed on ttyS0\n")
  print ""
  print "Asterinas PVH boot reached the guest init process."
  io.write_stdout(guest_summary)
  io.flush_stdout()
  print ""
  print "--- Guest serial output ---"
  let serial_text = if ctx.console_log.exists()? {
    ctx.console_log.read_bytes()?.decode_lossy()
  } else {
    ""
  }
  for line in serial_text.split("\n") {
    if "running /init" in line or "ASTERINAS_PVH_BOOT_OK" in line {
      print $line
    }
  }
  print ""
  print f"Artifacts and logs: {ctx.output_dir}"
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

  let identity = system.uname()?
  if let message = setup_inputs.host_error(identity.sysname, identity.machine, "Firecracker setup") {
    reject_early(message)
  }
  if mode == "setup" {
    let kvm = p"/dev/kvm"
    let kvm_kind = kvm.kind()? ?? ""
    let kvm_ok = match fs.access(kvm, read: true, write: true) {
      Ok(value) => value
      Err(_) => false
    }
    if kvm_kind != "char" or !kvm_ok {
      reject_early("/dev/kvm must exist and be readable and writable by this user")
    }
  }

  for tool in TOOLS {
    if let Err(_) = process.which(tool) {
      reject_early(f"required host command is missing: {tool}")
    }
  }

  for directory in [cache_dir, output_dir / "bin", output_dir / "logs"] {
    directory.mkdir(parents: true)?
  }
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
  let scratch_root = fs.tempdir_in(cache_dir)?
  let scratch = scratch_root.host_path()?
  defer {
    match scratch_root.close() {
      Ok(_) => {}
      Err(_) => {}
    }
  }

  let ctx = Setup(
    repo_root: repo_root,
    mode: mode,
    cache_dir: cache_dir,
    output_dir: output_dir,
    source_dir: source_dir,
    target_dir: target_dir,
    cargo_home: cargo_home,
    osdk_output_dir: osdk_output_dir,
    initramfs_root: initramfs_root,
    firecracker_bin: firecracker_bin,
    cpus: cpus,
    scratch: scratch,
    console_log: console_log,
    firecracker_log: firecracker_log,
  )
  let pins = validate_pins_and_checkout(ctx)
  let dev = resolve_dev_image_and_toolchain(ctx, pins)
  prepare_cargo_inputs(ctx, pins, dev)
  ensure_firecracker(ctx, pins)
  if mode == "fetch" {
    print f"Fetched pinned Asterinas Cargo inputs, dev image, and Firecracker {pins.firecracker_version}."
    exit 0
  }
  let initramfs = prepare_smoke_initramfs(ctx, dev)
  let kernel = build_kernel(ctx, pins, dev, initramfs)
  let summary = setup_summary(pins, dev, kernel)
  let setup_file = output_dir / "setup.txt"
  setup_file.write(summary)
  if mode == "build" {
    print f"Asterinas PVH kernel for {pins.asterinas_commit} is ready."
    io.write_stdout(summary)
    io.flush_stdout()
    exit 0
  }
  smoke_boot(ctx, dev, initramfs, kernel, summary)
}

main()
