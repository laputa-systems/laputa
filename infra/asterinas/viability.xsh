##! Build, verify and boot a Laputa Asterinas viability bundle. Usage: xsh infra/asterinas/viability.xsh -- [build|test|viability|boot|shell]
use cancellable
use ktest
use seed.xsh_seed
use setup_inputs
use viability_bundle
use xsh_source

const HEX64 = rx"^[0-9a-f]{64}$"
const INIT_BUILD_FLAGS = [
  "-ffreestanding", "-fno-builtin", "-fno-pie", "-fno-stack-protector", "-mno-sse", "-mno-mmx",
  "-nostdlib", "-static", "-no-pie", "-O2", "-Wl,-e,_start", "-Wl,--build-id=none",
]
const BASE_PACKAGES = ["baselayout", "xsh", "laputa-pm", "xinit", "mdevd-rs"]
const GUEST_PROOFS = "LAPUTA_ASTERINAS_EXT2_MOUNT_OK, LAPUTA_ASTERINAS_SWITCH_ROOT_START, LAPUTA_ASTERINAS_BOOT_SETUP_OK, LAPUTA_ASTERINAS_XINIT_PID1_OK, LAPUTA_ASTERINAS_ROOTFS_OK, LAPUTA_ASTERINAS_LOOPBACK_OK, LAPUTA_ASTERINAS_XSH_OK, LAPUTA_ASTERINAS_TEST_OK"
const SHELL_READY_MESSAGE = "Laputa xshi is ready. Run laputa-exit in the guest to stop Firecracker; Ctrl-C interrupts the guest shell."

type Options = {action: Str, mode: Str, requested_xsh_test: Str, guest_memory_mib: Int}

type Context = {
  repo_root: Path,
  action: Str,
  mode: Str,
  requested_xsh_test: Str,
  guest_memory_mib: Int,
  output_dir: Path,
  console_log: Path,
  firecracker_log: Path,
  firecracker_bin: Path,
}

type Pins = {
  asterinas_commit: Str,
  asterinas_dev_image_digest: Str,
  firecracker_version: Str,
  firecracker_binary_sha256: Str,
  xsh_commit: Str,
}

type Prepared = {
  pins: Pins,
  xsh_root: Str,
  xsh_build_inputs_hash: Str,
  host_xsh: Str,
  xsh_test_selection: Str,
  xsh_test_sha256: Str,
  profile_overlay_path: Str,
  profile_proof_source: Path,
  profile_proof_source_path: Str,
  source_cache: Str,
  environment: Map[Str, Bytes],
}

type ImageResult = {root_image: Path}

type InitramfsResult = {
  kernel_build_config: Str,
  asterinas_source_snapshot_hash: Str,
  asterinas_source_state: Str,
  toolchain_channel: Str,
  toolchain_cargo_version: Str,
  toolchain_rustc_version: Str,
  toolchain_gcc_version: Str,
  dev_version: Str,
  dev_image_id: Str,
  initramfs: Path,
  initramfs_hash: Str,
}

type BundleResult = {
  bundle_key: Str,
  bundle_dir: Path,
  runtime_root: Path,
  kernel_output: Path,
  root_image: Path,
  initramfs: Path,
  firecracker_config: Path,
}

proc emit_tail(path: Path, count: Int, title: Str) [fs, io, error] {
  guard path.exists()? else { return }
  let data = path.read_bytes()?
  return when data.is_empty()
  io.write_stderr(f"\n--- {title} ---\n")
  io.write_stderr(ktest.tail(data.decode_lossy(), count))
}

proc fail_before(ctx: Context, message: Str) [io, error] {
  io.write_stderr(f"asterinas-{ctx.action}: {message}\n")
  io.flush_stderr()
  exit 1
}

proc fail_after(ctx: Context, message: Str) [fs, io, error] {
  io.write_stderr(f"asterinas-{ctx.action}: {message}\n")
  emit_tail(ctx.console_log, 80, "Asterinas guest console")
  emit_tail(ctx.firecracker_log, 60, "Firecracker diagnostics")
  io.flush_stderr()
  exit 1
}

proc is_file(path: Path) [fs, error] -> Result[Bool, Error] {
  Ok((path.kind(follow_symlinks: true)? ?? "") == "file")
}

proc is_dir(path: Path) [fs, error] -> Result[Bool, Error] {
  Ok((path.kind(follow_symlinks: true)? ?? "") == "dir")
}

proc environment_with(base: Map[Str, Bytes], overrides: Map[Str, Str]) -> Map[Str, Bytes] {
  var merged = base
  for {key, value} in overrides {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc run_inherited(environment: Map[Str, Bytes], argv: List[Str]) [process, env, time, error] -> Result[Int, Error] {
  cancellable.run_container("", argv, clear_environment: true, environment:)
}

proc capture_command(
  ctx: Context,
  environment: Map[Str, Bytes],
  name: Str,
  argv: List[Str],
) [fs, env, process, time, error] -> Result[Str, Error] {
  let path = fp"{ctx.output_dir}/logs/.{name}.{process.current_pid()?}"
  let code = cancellable.run_container(
    "",
    argv,
    stdout: path,
    clear_environment: true,
    environment: environment,
  )?
  let text = if path.exists()? { path.read_bytes()?.decode_lossy() } else { "" }
  if path.exists()? {
    path.remove()
  }
  exit code unless code == 0
  Ok(setup_inputs.strip_newlines(text))
}

proc parse_options() [env, io, error] -> Options {
  let argv = args
  let requested_mode = if argv.is_empty() or argv[0] == "" { "test" } else { argv[0] }
  var action = "test"
  var mode = "viability"
  if requested_mode == "build" {
    action = "build"
  } else if requested_mode == "test" or requested_mode == "viability" {
    action = "test"
  } else if requested_mode == "boot" or requested_mode == "shell" {
    action = "boot"
    mode = "shell"
  } else {
    io.write_stderr(f"usage: {process.script_path()?} [build|test|boot]\n")
    io.flush_stderr()
    exit 2
  }
  let requested_xsh_test = env.get_or("XSH_TEST", "")?
  if requested_xsh_test != "" and mode != "viability" {
    io.write_stderr(f"asterinas-{action}: XSH_TEST is supported only with the automated viability profile\n")
    io.flush_stderr()
    exit 2
  }
  let guest_memory_mib = if requested_xsh_test != "" { 4096 } else { 1024 }
  Options(action:, mode:, requested_xsh_test:, guest_memory_mib:)
}

proc host_checks(ctx: Context, environment: Map[Str, Bytes]) [fs, process, env, time, error, io] {
  for tool in ["cc", "docker", "make"] {
    if process.which(tool) is Err(_) {
      fail_before(ctx, f"required host command is missing: {tool}")
    }
  }
  fp"{ctx.output_dir}/logs".mkdir(parents: true)?
  ctx.console_log.write("")?
  ctx.firecracker_log.write("")?
  if ctx.action == "test" {
    let result_file = fp"{ctx.output_dir}/viability-result.txt"
    if (result_file.kind()? ?? "") != "" {
      result_file.remove()
    }
  }
  let identity = system.uname()?
  if identity.sysname != "Linux" or identity.machine != "x86_64" {
    fail_after(ctx, "requires an x86_64 Linux host")
  }
  if ctx.action != "build" {
    let kvm = p"/dev/kvm"
    let kvm_ok = match fs.access(kvm, read: true, write: true) {
      Ok(value) => value
      Err(_) => false
    }
    if (kvm.kind()? ?? "") != "char" or !kvm_ok {
      fail_after(ctx, "/dev/kvm must exist and be readable and writable by this user")
    }
  }
  let docker_info = cancellable.run_container(
    "",
    ["docker", "info"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
    clear_environment: true,
    environment: environment,
  )?
  if docker_info != 0 {
    fail_after(ctx, "Docker is unavailable to this user")
  }
}

proc read_pins(repo_root: Path) [fs, error] -> Result[Pins, Error] {
  Ok(Pins(
    asterinas_commit: xsh_seed.locked_input(repo_root, "ASTERINAS_COMMIT")?,
    asterinas_dev_image_digest: xsh_seed.locked_input(repo_root, "ASTERINAS_DEV_IMAGE_DIGEST")?,
    firecracker_version: xsh_seed.locked_input(repo_root, "FIRECRACKER_VERSION")?,
    firecracker_binary_sha256: xsh_seed.locked_input(repo_root, "FIRECRACKER_BINARY_SHA256")?,
    xsh_commit: xsh_seed.locked_input(repo_root, "XSH_COMMIT")?,
  ))
}

proc prepare_inputs(ctx: Context, environment: Map[Str, Bytes]) [fs, process, env, time, error, io] -> Result[Prepared, Error] {
  let pins = read_pins(ctx.repo_root)?
  let install_code = cancellable.run_container(
    "",
    ["make", "-C", f"{ctx.repo_root}", "ARCH=x86_64", "host-xsh"],
    stdout: p"/dev/null",
    clear_environment: true,
    environment: environment,
  )?
  if install_code != 0 {
    fail_after(ctx, "could not install the pinned host XSH")
  }
  let xsh_bin_dir = f"{ctx.repo_root}/.out/host/x86_64"
  let host_xsh = f"{xsh_bin_dir}/xsh"
  let module_override = environment_with(environment, {XSH_MODULE_PATH: f"{ctx.repo_root}"})
  let prepared_text = capture_command(
    ctx,
    module_override,
    "prepare-xsh",
    [host_xsh, f"{ctx.repo_root}/infra/asterinas/prepare-xsh.xsh"],
  )?
  let prepared_lines = setup_inputs.split_lines(prepared_text)
  if prepared_lines.len() != 2 {
    fail_after(ctx, "pinned XSH snapshot helper returned invalid output")
  }
  let xsh_root = prepared_lines[0]
  let xsh_build_inputs_hash = prepared_lines[1]
  var profile_overlay_path = f"/src/laputa/guest/asterinas/{ctx.mode}/overlay"
  var profile_proof_source_path = f"guest/asterinas/{ctx.mode}/overlay/usr/lib/asterinas/shell-ready.xsh"
  if ctx.mode == "viability" {
    profile_proof_source_path = "guest/asterinas/viability/overlay/usr/lib/asterinas/boot-proof.xsh"
  }
  var profile_proof_source = fp"{ctx.repo_root}/{profile_proof_source_path}"
  var xsh_test_selection = ""
  var xsh_test_sha256 = ""
  if ctx.requested_xsh_test != "" {
    let staged_text = capture_command(
      ctx,
      module_override,
      "stage-xsh-test",
      [
        host_xsh, f"{ctx.repo_root}/infra/asterinas/stage-xsh-test.xsh", "--",
        xsh_root, ctx.requested_xsh_test, f"{ctx.output_dir}",
      ],
    )?
    let staged = setup_inputs.split_lines(staged_text)
    if staged.len() != 3 {
      fail_after(ctx, "XSH test staging helper returned invalid output")
    }
    if staged[0] != f"{ctx.output_dir}/xsh-test-overlay"
      or staged[1] != ctx.requested_xsh_test
      or !HEX64.matches(staged[2]) {
      fail_after(ctx, "XSH test staging helper returned invalid provenance")
    }
    profile_overlay_path = "/src/laputa/.out/asterinas-firecracker/xsh-test-overlay"
    xsh_test_selection = staged[1]
    xsh_test_sha256 = staged[2]
    profile_proof_source_path = "guest/asterinas/viability/overlay/usr/lib/asterinas/boot-proof.xsh"
    profile_proof_source = fp"{ctx.repo_root}/{profile_proof_source_path}"
  }

  let setup_code = run_inherited(
    module_override,
    [host_xsh, f"{ctx.repo_root}/infra/asterinas/setup.xsh", "--", "build"],
  )?
  exit setup_code unless setup_code == 0
  let install_again = run_inherited(
    environment,
    ["make", "-C", f"{ctx.repo_root}", f"XSH_ROOT={xsh_root}", f"XSH_BIN_DIR={xsh_bin_dir}", "ARCH=x86_64", "host-xsh"],
  )?
  exit install_again unless install_again == 0
  let xsh_executable = match fs.access(fp"{host_xsh}", execute: true) {
    Ok(value) => value
    Err(_) => false
  }
  if !xsh_executable {
    fail_after(ctx, f"host XSH is missing: {host_xsh}")
  }
  let configured_cache = env.get_or("SOURCE_CACHE", "")?
  let source_cache = if configured_cache == "" {
    f"{ctx.repo_root}/.cache/sources"
  } else {
    configured_cache
  }
  let original_path = env.get_or("PATH", "")?
  let exported = environment_with(environment, {
    XSH_ROOT: xsh_root,
    XSH_MODULE_PATH: f"{ctx.repo_root}",
    XSH_HOST: host_xsh,
    PATH: f"{xsh_bin_dir}:{original_path}",
    LAPUTA_SOURCE_CACHE: source_cache,
  })
  Ok(Prepared(
    pins:,
    xsh_root:,
    xsh_build_inputs_hash:,
    host_xsh:,
    xsh_test_selection:,
    xsh_test_sha256:,
    profile_overlay_path: profile_overlay_path,
    profile_proof_source:,
    profile_proof_source_path:,
    source_cache:,
    environment: exported,
  ))
}

proc make_argv(ctx: Context, xsh_root: Str, arguments: List[Str]) -> List[Str] {
  [
    "make", "-C", f"{ctx.repo_root}",
    f"XSH_ROOT={xsh_root}",
    f"XSH_BIN_DIR={ctx.repo_root}/.out/host/x86_64",
    "ARCH=x86_64",
    @arguments,
  ]
}

proc run_make(ctx: Context, environment: Map[Str, Bytes], xsh_root: Str, arguments: List[Str]) [process, env, time, error] -> Result[Int, Error] {
  run_inherited(environment, make_argv(ctx, xsh_root, arguments))
}

proc fetch_seed_inputs(ctx: Context, prepared: Prepared) [process, env, time, error] -> Result[Unit, Error] {
  let environment = prepared.environment
  let fetch_code = run_make(ctx, environment, prepared.xsh_root, ["fetch-seed"])?
  exit fetch_code unless fetch_code == 0
  let pm_code = run_inherited(
    environment,
    [
      prepared.host_xsh, f"{ctx.repo_root}/pm.xsh", "--", "sources", "fetch",
      "--repo", f"{ctx.repo_root}", "--target", "x86_64-linux-musl", "llvm-toolchain",
    ],
  )?
  exit pm_code unless pm_code == 0
  Ok(())
}

proc extra_packages() [env, error] -> Result[List[Str], Error] {
  let configured = env.get_or("ASTERINAS_EXTRA_PACKAGES", "")?
  Ok(configured.words())
}

proc seed_and_packages(ctx: Context, prepared: Prepared, use_xshi_seed: Bool) [fs, process, env, time, error, io] -> Result[Unit, Error] {
  let environment = prepared.environment
  let seed_target = if use_xshi_seed { "seed-asterinas-shell" } else { "seed" }
  let seed_code = run_make(ctx, environment, prepared.xsh_root, [seed_target])?
  exit seed_code unless seed_code == 0
  let extras = extra_packages()?
  let packages = [@BASE_PACKAGES, @extras]
  fp"{ctx.output_dir}/extra-packages".write(extras.join("\n") + "\n")
  let selection = packages.join(" ")
  let plan_code = run_make(ctx, environment, prepared.xsh_root, ["plan", f"PKGS={selection}"])?
  exit plan_code unless plan_code == 0
  let plan_path = fp"{ctx.repo_root}/.out/world/x86_64/plan.json"
  if !is_file(plan_path)? {
    fail_after(ctx, f"PM did not write its plan: {plan_path}")
  }
  let fetch_code = run_inherited(
    environment_with(environment, {XSH_PM_REPOSITORY_ROOT: f"{ctx.repo_root}"}),
    [prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/fetch-plan-sources.xsh", "--", f"{plan_path}"],
  )?
  exit fetch_code unless fetch_code == 0
  let build_code = run_make(ctx, environment, prepared.xsh_root, ["build", f"PKGS={selection}"])?
  exit build_code unless build_code == 0
  Ok(())
}

proc build_image(ctx: Context, prepared: Prepared) [fs, process, env, time, error, io] -> Result[ImageResult, Error] {
  let compose_code = run_inherited(
    prepared.environment,
    [prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/compose-image.xsh", "--", "x86_64", prepared.profile_overlay_path],
  )?
  exit compose_code unless compose_code == 0
  let root_image = fp"{ctx.output_dir}/laputa-root.ext2"
  if !is_file(root_image)? {
    fail_after(ctx, "PM image builder did not produce the ext2 root")
  }
  Ok(ImageResult(root_image:))
}

proc prepare_initramfs(ctx: Context, prepared: Prepared) [fs, process, env, time, error, io] -> Result[InitramfsResult, Error] {
  let environment = prepared.environment
  let dev_version = setup_inputs.strip_newlines(fp"{ctx.repo_root}/asterinas/DOCKER_IMAGE_VERSION".read_text()?)
  let dev_image_id = capture_command(
    ctx,
    environment,
    "dev-image",
    ["docker", "image", "inspect", "--format", "{{.Id}}", f"asterinas/dev:{dev_version}"],
  )?
  let setup_path = fp"{ctx.output_dir}/setup.txt"
  let kernel_build_config = viability_bundle.strip_prefix_lines(setup_path, "Kernel build config: ")?
  let asterinas_source_snapshot_hash = viability_bundle.strip_prefix_lines(setup_path, "Asterinas source snapshot SHA-256: ")?
  let asterinas_source_state = viability_bundle.strip_prefix_lines(setup_path, "Asterinas source state: ")?
  let toolchain_channel = viability_bundle.strip_prefix_lines(setup_path, "Rust toolchain channel: ")?
  let toolchain_cargo_version = viability_bundle.strip_prefix_lines(setup_path, "Cargo: ")?
  let toolchain_rustc_version = viability_bundle.strip_prefix_lines(setup_path, "Rustc: ")?
  let toolchain_gcc_version = viability_bundle.strip_prefix_lines(setup_path, "GCC: ")?
  if !HEX64.matches(asterinas_source_snapshot_hash)
    or !(asterinas_source_state == "clean" or asterinas_source_state == "working-tree")
    or toolchain_channel == ""
    or kernel_build_config == ""
    or toolchain_cargo_version == ""
    or toolchain_rustc_version == ""
    or toolchain_gcc_version == "" {
    fail_after(ctx, "Asterinas setup did not record its build configuration and toolchain versions")
  }
  let initramfs_root = fp"{ctx.output_dir}/initramfs-root"
  let initramfs = fp"{ctx.output_dir}/laputa-initramfs.cpio.gz"
  let initramfs_key_file = fp"{ctx.output_dir}/laputa-initramfs.key"
  let initramfs_sha_file = fp"{ctx.output_dir}/laputa-initramfs.sha256"
  let init_source = fp"{ctx.repo_root}/guest/asterinas/initramfs/init.c"
  let init_binary = fp"{ctx.output_dir}/initramfs-init"
  let init_build_key_file = fp"{ctx.output_dir}/initramfs-init.key"
  let init_source_hash = setup_inputs.file_sha256(init_source)?
  let cc_text = capture_command(ctx, environment, "cc-version", ["cc", "--version"])?
  let cc_lines = setup_inputs.split_lines(cc_text)
  let compiler_version = if cc_lines.is_empty() { "" } else { cc_lines[0] }
  let flags_text = INIT_BUILD_FLAGS.join(" ")
  let init_build_key = hash.sha256(
    bytes.from_text(f"{init_source_hash}\n{compiler_version}\n{flags_text}\n"),
  ).hex()
  var compile_init = true
  if is_file(init_binary)? and setup_inputs.read_or_empty(init_build_key_file)? == init_build_key {
    compile_init = false
  }
  if compile_init {
    let init_tmp = fp"{init_binary}.tmp"
    let compile_code = run_inherited(
      environment,
      ["cc", @INIT_BUILD_FLAGS, f"{init_source}", "-o", f"{init_tmp}"],
    )?
    exit compile_code unless compile_code == 0
    init_tmp.rename(to: init_binary, overwrite: true)?
    setup_inputs.write_temp(init_build_key_file, f"{init_build_key}\n")
  }
  let init_hash = setup_inputs.file_sha256(init_binary)?
  let initramfs_key = hash.sha256(bytes.from_text(f"{init_hash}\n{dev_image_id}\n")).hex()
  var initramfs_hash = if is_file(initramfs)? {
    setup_inputs.file_sha256(initramfs)?
  } else {
    ""
  }
  var rebuild = true
  if is_file(initramfs)?
    and setup_inputs.read_or_empty(initramfs_key_file)? == initramfs_key
    and initramfs_hash == setup_inputs.read_or_empty(initramfs_sha_file)? {
    rebuild = false
  }
  if rebuild {
    if (initramfs_root.kind()? ?? "") != "" {
      initramfs_root.remove()
    }
    for directory in ["dev", "newroot", "proc", "sys"] {
      fp"{initramfs_root}/{directory}".mkdir(parents: true)?
    }
    init_binary.copy(to: fp"{initramfs_root}/init", overwrite: true)?
    fp"{initramfs_root}/init".chmod(0o755)?
    let pack_code = run_inherited(
      environment,
      [
        prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/pack-initramfs.xsh", "--",
        f"{initramfs_root}", f"{initramfs}", dev_image_id,
      ],
    )?
    exit pack_code unless pack_code == 0
    initramfs_hash = setup_inputs.file_sha256(initramfs)?
    setup_inputs.write_temp(initramfs_key_file, f"{initramfs_key}\n")
    setup_inputs.write_temp(initramfs_sha_file, f"{initramfs_hash}\n")
  } else {
    print "Laputa initramfs is unchanged."
  }
  Ok(InitramfsResult(
    kernel_build_config:,
    asterinas_source_snapshot_hash:,
    asterinas_source_state:,
    toolchain_channel:,
    toolchain_cargo_version:,
    toolchain_rustc_version:,
    toolchain_gcc_version:,
    dev_version:,
    dev_image_id:,
    initramfs:,
    initramfs_hash:,
  ))
}

proc make_bundle_read_only(stage: Path) [fs, error] {
  for entry in fs.walk(stage, gitignore: false, hidden: true)? {
    if entry.kind != "symlink" {
      entry.path.chmod(xsh_source.read_only(entry.mode % 0o10000))?
    }
  }
  let root_mode = stage.metadata()?.mode % 0o10000
  stage.chmod(xsh_source.read_only(root_mode))?
}

proc build_bundle(
  ctx: Context,
  prepared: Prepared,
  image: ImageResult,
  init: InitramfsResult,
) [fs, io, error] -> Result[BundleResult, Error] {
  let generation = setup_inputs.strip_newlines(fp"{ctx.output_dir}/generation.path".read_text()?)
  if !HEX64.matches(generation) {
    fail_after(ctx, "PM generation identity is invalid")
  }
  let generation_path = fp"{ctx.output_dir}/generations/{generation}"
  let package_tools_image = setup_inputs.strip_newlines(fp"{ctx.output_dir}/package-tools-image".read_text()?)
  let kernel_hash = setup_inputs.file_sha256(fp"{ctx.output_dir}/asterinas.elf")?
  let root_hash = setup_inputs.file_sha256(image.root_image)?
  let initramfs_hash = setup_inputs.file_sha256(init.initramfs)?
  let proof_source_hash = setup_inputs.file_sha256(prepared.profile_proof_source)?
  let identity = viability_bundle.BundleIdentity(
    mode: ctx.mode,
    generation:,
    xsh_commit: prepared.pins.xsh_commit,
    xsh_build_inputs_sha256: prepared.xsh_build_inputs_hash,
    asterinas_commit: prepared.pins.asterinas_commit,
    asterinas_source_snapshot_sha256: init.asterinas_source_snapshot_hash,
    asterinas_source_state: init.asterinas_source_state,
    toolchain_channel: init.toolchain_channel,
    kernel_build_config: init.kernel_build_config,
    dev_version: init.dev_version,
    dev_image_id: init.dev_image_id,
    dev_image_digest: prepared.pins.asterinas_dev_image_digest,
    cargo_version: init.toolchain_cargo_version,
    rustc_version: init.toolchain_rustc_version,
    gcc_version: init.toolchain_gcc_version,
    firecracker_version: prepared.pins.firecracker_version,
    firecracker_binary_sha256: prepared.pins.firecracker_binary_sha256,
    package_tools_image:,
    kernel_sha256: kernel_hash,
    root_sha256: root_hash,
    initramfs_sha256: initramfs_hash,
    proof_source_path: prepared.profile_proof_source_path,
    proof_source_sha256: proof_source_hash,
    xsh_test_sha256: prepared.xsh_test_sha256,
    guest_memory_mib: ctx.guest_memory_mib,
  )
  let key = viability_bundle.bundle_key(identity)
  let bundle_dir = fp"{ctx.output_dir}/builds/{key}"
  let runtime_root = fp"{ctx.output_dir}/runtime/{key}/laputa-root.ext2"
  fp"{ctx.output_dir}/builds".mkdir(parents: true)?
  if is_dir(bundle_dir)? {
    let check = viability_bundle.verify_checksums(bundle_dir)?
    if check.stdout != "" {
      io.write_stdout(check.stdout)
    }
    if check.stderr != "" {
      io.write_stderr(check.stderr)
    }
    io.flush_stdout()
    io.flush_stderr()
    if !check.ok {
      fail_after(ctx, f"immutable bundle failed checksum verification: {bundle_dir}")
    }
  } else {
    let stage = fp"{ctx.output_dir}/builds/.{key}.tmp.{process.current_pid()?}"
    if (stage.kind()? ?? "") != "" {
      stage.remove()
    }
    stage.mkdir()?
    fp"{ctx.output_dir}/asterinas.elf".copy(to: stage / "kernel.elf", overwrite: true)?
    image.root_image.copy(to: stage / "laputa-root.ext2", overwrite: true)?
    init.initramfs.copy(to: stage / "laputa-initramfs.cpio.gz", overwrite: true)?
    fp"{ctx.repo_root}/.out/world/x86_64/plan.json".copy(to: stage / "pm-plan.json", overwrite: true)?
    fp"{generation_path}/var/lib/laputa/generation.json".copy(to: stage / "generation.json", overwrite: true)?
    fp"{ctx.repo_root}/infra/asterinas/inputs.lock".copy(to: stage / "inputs.lock", overwrite: true)?
    (stage / "package-tools-image").write(f"{package_tools_image}\n")
    (stage / "manifest.json").write(viability_bundle.manifest_json(identity, key)?)
    (stage / "firecracker.json").write(
      viability_bundle.firecracker_json(
        bundle_dir / "kernel.elf",
        bundle_dir / "laputa-initramfs.cpio.gz",
        runtime_root,
        ctx.guest_memory_mib,
      )?,
    )
    viability_bundle.write_checksums(stage)?
    make_bundle_read_only(stage)?
    stage.rename(to: bundle_dir)
  }
  let current_tmp = fp"{ctx.output_dir}/current.tmp.{process.current_pid()?}"
  if (current_tmp.kind()? ?? "") != "" {
    current_tmp.remove()
  }
  current_tmp.symlink(to: fp"builds/{key}")?
  current_tmp.rename(to: fp"{ctx.output_dir}/current", overwrite: true)?
  print f"Asterinas Laputa bundle: {bundle_dir}"
  Ok(BundleResult(
    bundle_key: key,
    bundle_dir:,
    runtime_root:,
    kernel_output: bundle_dir / "kernel.elf",
    root_image: bundle_dir / "laputa-root.ext2",
    initramfs: bundle_dir / "laputa-initramfs.cpio.gz",
    firecracker_config: bundle_dir / "firecracker.json",
  ))
}

proc pump_console(console: Path, offset: Int) [fs, io, error] -> Result[Int, Error] {
  if !console.exists()? {
    return Ok(offset)
  }
  let data = console.read_bytes()?
  if data.len() > offset {
    let chunk = data[offset..data.len()]
    io.write_stdout_bytes(chunk)
    io.flush_stdout()
    return Ok(data.len())
  }
  Ok(offset)
}

proc shell_mode(
  ctx: Context,
  prepared: Prepared,
  bundle: BundleResult,
) [fs, process, env, io, time, error] {
  if !unix.isatty(0) {
    fail_after(ctx, "make asterinas-boot needs an interactive terminal")
  }
  let command = process.command_argv(
    ctx.firecracker_bin,
    [f"{ctx.firecracker_bin}", "--no-api", "--config-file", f"{bundle.firecracker_config}"],
    env_clear: true,
    env: prepared.environment,
    stdin: p"/dev/tty",
    stdout: ctx.console_log,
    stderr: ctx.firecracker_log,
    same_group: true,
  )
  let firecracker = spawn command?
  defer {
    let _ = match firecracker.cancel(signal: "TERM", kill_after: 5s) {
      Ok(_) => {}
      Err(_) => {}
    }
  }
  var offset = 0
  var ready = false
  for _ in range(600) {
    cancellable.checkpoint()?
    offset = pump_console(ctx.console_log, offset)?
    if setup_inputs.file_contains(ctx.console_log, "LAPUTA_ASTERINAS_TEST_FAILED")? {
      fail_after(ctx, "guest reported a failed shell boot check")
    }
    if setup_inputs.file_contains(ctx.console_log, "LAPUTA_ASTERINAS_SHELL_READY")? {
      ready = true
      break
    }
    let finished = process.wait_timeout([firecracker], timeout: 0ms)?
    if finished != null {
      let vm_status = finished.status.shell_code()?
      fail_after(ctx, f"Firecracker exited with status {vm_status} before xshi started")
    }
    time.sleep(200ms)
  }
  if !ready {
    fail_after(ctx, "timed out waiting for xinit and the interactive xshi shell")
  }
  offset = pump_console(ctx.console_log, offset)?
  print ""
  print $SHELL_READY_MESSAGE
  io.flush_stdout()
  while true {
    cancellable.checkpoint()?
    offset = pump_console(ctx.console_log, offset)?
    if setup_inputs.file_contains(ctx.console_log, "LAPUTA_ASTERINAS_SHELL_EXIT")? {
      let _ = match firecracker.cancel(signal: "TERM", kill_after: 5s) {
        Ok(_) => {}
        Err(_) => {}
      }
      offset = pump_console(ctx.console_log, offset)?
      print "Firecracker shell session ended."
      io.flush_stdout()
      exit 0
    }
    if setup_inputs.file_contains(ctx.console_log, "LAPUTA_ASTERINAS_TEST_FAILED")? {
      fail_after(ctx, "guest reported a failed shell session")
    }
    let finished = process.wait_timeout([firecracker], timeout: 0ms)?
    if finished != null {
      let vm_status = finished.status.shell_code()?
      fail_after(ctx, f"Firecracker exited with status {vm_status} during the shell session")
    }
    time.sleep(200ms)
  }
}

proc write_result(
  ctx: Context,
  prepared: Prepared,
  init: InitramfsResult,
  bundle: BundleResult,
) [fs, process, io, error] {
  let generation = setup_inputs.strip_newlines(fp"{ctx.output_dir}/generation.path".read_text()?)
  let kernel_hash = setup_inputs.file_sha256(bundle.kernel_output)?
  let root_hash = setup_inputs.file_sha256(bundle.root_image)?
  let firecracker_version = setup_inputs.strip_newlines(fp"{ctx.output_dir}/firecracker.version".read_text()?)
  let asterinas_commit = viability_bundle.strip_prefix_lines(fp"{ctx.output_dir}/setup.txt", "Asterinas commit: ")?
  let selection = prepared.xsh_test_selection
  let guest_proofs = if selection != "" {
    f"{GUEST_PROOFS}, LAPUTA_ASTERINAS_XSH_TEST_OK"
  } else {
    GUEST_PROOFS
  }
  let selection_text = if selection == "" { "none" } else { selection }
  let sha_text = if prepared.xsh_test_sha256 == "" { "none" } else { prepared.xsh_test_sha256 }
  let lines = [
    f"PM generation: {generation}",
    f"Bundle key: {bundle.bundle_key}",
    f"Bundle directory: {bundle.bundle_dir}",
    f"Asterinas commit: {asterinas_commit}",
    f"XSH commit: {prepared.pins.xsh_commit}",
    f"XSH build inputs SHA-256: {prepared.xsh_build_inputs_hash}",
    f"Firecracker: {firecracker_version}",
    f"Kernel build config: {init.kernel_build_config}",
    f"Toolchain image: asterinas/dev:{init.dev_version} ({init.dev_image_id})",
    f"Toolchain: {init.toolchain_cargo_version}; {init.toolchain_rustc_version}; {init.toolchain_gcc_version}",
    f"Kernel SHA-256: {kernel_hash}",
    f"Ext2 root SHA-256: {root_hash}",
    f"Guest memory: {ctx.guest_memory_mib} MiB",
    f"Guest proofs: {guest_proofs}",
    f"XSH test selection: {selection_text}",
    f"Selected XSH test SHA-256: {sha_text}",
    "VM completion: the guest powered off after all guest proof markers",
    f"Guest serial log: {ctx.console_log}",
    f"Firecracker log: {ctx.firecracker_log}",
  ]
  let result = lines.join("\n") + "\n"
  fp"{ctx.output_dir}/viability-result.txt".write(result)
  io.write_stdout(result)
  print f"Guest serial log: {ctx.console_log}"
  io.flush_stdout()
}

proc run_step(
  ctx: Context,
  prepared: Prepared,
  init: InitramfsResult,
  bundle: BundleResult,
) [fs, process, env, io, time, error] {
  if ctx.action == "build" {
    return
  }
  let environment = prepared.environment
  bundle.runtime_root.parent().mkdir(parents: true)?
  bundle.root_image.copy(to: bundle.runtime_root, overwrite: true)?
  setup_inputs.make_writable(bundle.runtime_root)?
  let copies_match = setup_inputs.file_sha256(bundle.runtime_root)?
    == setup_inputs.file_sha256(bundle.root_image)?
  if !copies_match {
    fail_after(ctx, "writable Firecracker root copy does not match the verified bundle image")
  }
  if prepared.xsh_test_selection != "" {
    let inject_code = run_inherited(
      environment,
      [
        prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/inject-guest-file.xsh", "--",
        f"{bundle.runtime_root}", f"{ctx.output_dir}/xsh-test.selection",
        "usr/lib/asterinas/xsh-test.selection", init.dev_image_id,
      ],
    )?
    if inject_code != 0 {
      fail_after(ctx, "could not place the XSH test selection in the writable root copy")
    }
  }
  if ctx.mode == "shell" {
    shell_mode(ctx, prepared, bundle)
  }
  let selection = prepared.xsh_test_selection
  let completion_checks = if selection == "all" {
    15000
  } else if selection == "" {
    300
  } else {
    let requested = selection.words().len()
    let computed = 1500 * requested
    if computed > 15000 { 15000 } else { computed }
  }
  let vm_code = run_inherited(
    environment,
    [
      prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/run-test-vm.xsh", "--",
      f"{ctx.firecracker_bin}", f"{bundle.firecracker_config}",
      f"{ctx.console_log}", f"{ctx.firecracker_log}", selection, f"{completion_checks}",
    ],
  )?
  exit vm_code unless vm_code == 0
  let check_code = run_inherited(
    environment,
    [prepared.host_xsh, f"{ctx.repo_root}/infra/asterinas/check-guest-output.xsh", "--", f"{ctx.console_log}"],
  )?
  if check_code != 0 {
    fail_after(ctx, "guest completion is missing a required proof marker")
  }
  write_result(ctx, prepared, init, bundle)
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let options = parse_options()
  let output_dir = fp"{repo_root}/.out/asterinas-firecracker"
  let ctx = Context(
    repo_root:,
    action: options.action,
    mode: options.mode,
    requested_xsh_test: options.requested_xsh_test,
    guest_memory_mib: options.guest_memory_mib,
    output_dir:,
    console_log: fp"{output_dir}/{options.action}-console.log",
    firecracker_log: fp"{output_dir}/{options.action}-firecracker.log",
    firecracker_bin: fp"{output_dir}/bin/firecracker",
  )
  var environment = setup_inputs.inherited_environment()?
  var xsh_root = ""
  var restore_standard_seed = false
  defer {
    if restore_standard_seed {
      let seed_code = run_make(ctx, environment, xsh_root, ["seed"])?
      if seed_code != 0 {
        io.write_stderr("asterinas-boot: could not restore the ordinary XSH seed\n")
        io.flush_stderr()
      }
    }
  }
  host_checks(ctx, environment)
  let prepared = prepare_inputs(ctx, environment)?
  environment = prepared.environment
  xsh_root = prepared.xsh_root
  let use_xshi_seed = ctx.mode == "shell" or ctx.requested_xsh_test != ""
  fetch_seed_inputs(ctx, prepared)?
  restore_standard_seed = use_xshi_seed
  seed_and_packages(ctx, prepared, use_xshi_seed)?
  if use_xshi_seed {
    let seed_code = run_make(ctx, environment, xsh_root, ["seed"])?
    exit seed_code unless seed_code == 0
    restore_standard_seed = false
  }
  let image = build_image(ctx, prepared)?
  let init = prepare_initramfs(ctx, prepared)?
  let bundle = build_bundle(ctx, prepared, image, init)?
  run_step(ctx, prepared, init, bundle)
}

main()
