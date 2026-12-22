##! Compile one regression witness, inject it into a guest root, boot the chosen backend and accept the run only with a zero VM status, the witness marker and a complete guest proof. Usage: xsh infra/asterinas/run-witness.xsh -- asterinas|linux WITNESS_SOURCE RESULT_DIR
use cancellable

const USAGE = "usage: run-witness.xsh asterinas|linux WITNESS_SOURCE RESULT_DIR"
const ANSI = rx"\x1b\[[0-9;]*m"
const SUMMARY = rx"WITNESS|summary|passed|failed|panic|NoMemory"

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

pure writable(mode: Int) -> Int {
  if mode / 0o200 % 2 == 1 { mode } else { mode + 0o200 }
}

proc emit_summary(console: Path) [fs, io, error] {
  let data = if let Ok(value) = console.read_bytes() { value } else { bytes.from_text("") }
  let text = ANSI.replace(data.decode_lossy(), with: "").replace("\r", with: "")
  var emitted = 0
  for line in text.split("\n") {
    break when emitted >= 20
    if SUMMARY.matches(line) {
      print $line
      emitted += 1
    }
  }
  io.flush_stdout()
}

proc run_witness(repo_root: Path, backend: Str, source_file: Path, result_dir: Path) [fs, process, env, io, time, error] {
  let output = fp"{repo_root}/.out/asterinas-firecracker"
  let xsh_bin = f"{repo_root}/.out/host/x86_64/xsh"
  let bundle = fp"{output}/current".resolve()?
  let regression_root = fp"{repo_root}/asterinas/test/initramfs/src/regression"
  let base_name = source_file.basename()
  let name = if base_name.ends_with(".c") and base_name != ".c" {
    base_name[0..base_name.byte_len() - 2]
  } else {
    base_name
  }

  let version = fp"{repo_root}/asterinas/DOCKER_IMAGE_VERSION".read_text()?.trim_end()
  let image_name = f"asterinas/dev:{version}"
  let inspected = run.capture --text docker image inspect --format "{{.Id}}" $image_name
  cancellable.checkpoint()
  if !inspected.status.ok {
    io.write_stderr(inspected.stderr)
    exit inspected.status.shell_code()?
  }
  let dev_image = inspected.stdout.trim_end()

  let config = json.read(fp"{bundle}/firecracker.json")?
  let memory_mib = json.get(config, ["machine-config", "mem_size_mib"])?.require(Int)?
  let configured_root = json.get(config, ["drives", 0, "path_on_host"])?.require(Str)?

  let relative = source_file.strip_prefix(regression_root)?
  let relative_text = relative.display()
  var compile_argv: List[Str] = [
    "docker", "run", "--rm", "--pull", "never", "--platform", "linux/amd64", "--network", "none",
    "--entrypoint", "/usr/bin/gcc",
    "--mount", f"type=bind,src={regression_root},dst=/regression,readonly",
    "--mount", f"type=bind,src={result_dir},dst=/out",
    dev_image, "-Wall", "-Werror", "-static", "-pthread",
  ]
  if backend == "asterinas" {
    compile_argv += ["-D__asterinas__"]
  }
  compile_argv += ["-o", "/out/witness", f"/regression/{relative_text}"]
  cancellable.checkpoint()
  let compile_status = cancellable.run_container("", compile_argv)?
  exit compile_status unless compile_status == 0
  fp"{result_dir}/witness.name".write(f"{name}\n")

  var root = fp"{result_dir}/root.ext2"
  if backend == "asterinas" {
    root = fp"{configured_root}"
    root.parent().mkdir()
  } else {
    let configured_package = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
    let package = if configured_package == "" { fp"{output}/linux-package.tar.gz" } else { fp"{configured_package}" }
    let reference_argv = [
      xsh_bin, f"{repo_root}/infra/asterinas/linux-reference.xsh", "--",
      f"{package}", f"{result_dir}/linux-reference",
    ]
    let reference_status = cancellable.run_container("", reference_argv)?
    exit reference_status unless reference_status == 0
  }

  fp"{bundle}/laputa-root.ext2".copy(to: root, overwrite: true)
  let mode = root.metadata()?.mode % 0o10000
  root.chmod(writable(mode))

  let inject_script = f"{repo_root}/infra/asterinas/inject-guest-file.xsh"
  let inject_argv_a = [xsh_bin, inject_script, "--", f"{root}", f"{result_dir}/witness", "usr/lib/asterinas/witness", dev_image]
  cancellable.checkpoint()
  let inject_a = cancellable.run_container("", inject_argv_a)?
  exit inject_a unless inject_a == 0
  let inject_argv_b = [xsh_bin, inject_script, "--", f"{root}", f"{result_dir}/witness.name", "usr/lib/asterinas/witness.name", dev_image]
  cancellable.checkpoint()
  let inject_b = cancellable.run_container("", inject_argv_b)?
  exit inject_b unless inject_b == 0

  let console_log = fp"{result_dir}/console.log"
  let command_log = fp"{result_dir}/command.log"
  let check_log = fp"{result_dir}/check.log"
  let vm_status = if backend == "asterinas" {
    let vm_argv = [
      xsh_bin, f"{repo_root}/infra/asterinas/run-test-vm.xsh", "--",
      f"{output}/bin/firecracker", f"{bundle}/firecracker.json",
      f"{console_log}", f"{console_log}.firecracker", "", "1500",
    ]
    cancellable.run_container("", vm_argv, stdout: command_log, stderr: command_log)?
  } else {
    let qemu_argv = [
      xsh_bin, f"{repo_root}/infra/asterinas/run-linux.xsh", "--",
      f"{result_dir}/linux-reference/linux-kernel", f"{result_dir}/linux-reference/linux-initramfs.cpio.gz",
      f"{root}", f"{console_log}", f"{console_log}.qemu", "", "600", f"{memory_mib}",
    ]
    cancellable.run_container("", qemu_argv, stdout: command_log, stderr: command_log)?
  }

  emit_summary(console_log)

  var accepted = vm_status == 0
  if accepted {
    let data = if let Ok(value) = console_log.read_bytes() { value } else { bytes.from_text("") }
    accepted = data.find(bytes.from_text("LAPUTA_ASTERINAS_WITNESS_OK")) != null
  }
  if accepted {
    let check_argv = [xsh_bin, f"{repo_root}/infra/asterinas/check-guest-output.xsh", "--", f"{console_log}"]
    let check_command = process.command_argv(
      check_argv[0],
      check_argv,
      env: {XSH_MODULE_PATH: f"{repo_root}"},
      stdout: check_log,
      stderr: check_log,
    )
    let check_status = process.run(check_command)?
    accepted = check_status.ok
  }
  cancellable.checkpoint()
  if accepted {
    print f"run-witness: {name} passed on {backend}"
  } else {
    io.write_stderr(f"run-witness: {name} failed on {backend}; see {command_log} and {check_log}\n")
    io.flush_stderr()
    exit 1
  }
  Ok(())
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let argv = args
  if argv.len() != 3 {
    refuse(USAGE, 2)
  }
  let source_resolved = fp"{argv[1]}".resolve_lenient()
  if source_resolved is Err(_) {
    refuse(f"run-witness: cannot resolve {argv[1]}", 1)
  }
  let source_file = source_resolved ?? p"/"
  let backend = argv[0]
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let regression_root = fp"{repo_root}/asterinas/test/initramfs/src/regression"
  if backend != "asterinas" and backend != "linux" {
    refuse(f"run-witness: unknown backend: {backend}", 2)
  }
  let prefix = f"{regression_root}/"
  let source_display = source_file.display()
  if !(source_display.starts_with(prefix) and source_display.ends_with(".c")) {
    refuse(f"run-witness: the witness must be a C file under {regression_root}", 2)
  }

  let tmp = fp"{repo_root}/.work/tmp"
  tmp.mkdir()
  let result_path = fp"{argv[2]}"
  result_path.mkdir()
  let result_dir = result_path.resolve()?
  env ({TMPDIR: f"{tmp}", XSH_MODULE_PATH: f"{repo_root}"}) {
    run_witness(repo_root, backend, source_file, result_dir)
  }
}

main()
