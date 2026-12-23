##! Run the kernel unit tests of one pinned-source Asterinas crate in QEMU with KVM. Usage: xsh infra/asterinas/run-ktest.xsh -- CRATE_DIR_UNDER_ASTERINAS (for example ostd)
use cpu_budget
use ktest
use rust_toolchain

proc refuse(message: Str, code: Int) [io, error] {
  eprint $message
  exit code
}

cli main(crate_dir: Str) [fs, process, env, io, time, error] {
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let source_dir = fp"{repo_root}/asterinas"
  let cache_dir = fp"{repo_root}/.cache/asterinas"
  refuse(f"run-ktest: no crate at {source_dir}/{crate_dir}", 2) unless fp"{source_dir}/{crate_dir}/Cargo.toml".kind()? == "file"
  let kvm = p"/dev/kvm"
  let writable = run.status test -w /dev/kvm > /dev/null 2> /dev/null
  refuse("run-ktest: /dev/kvm is not writable", 1) unless (kvm.kind()? ?? "") == "char" and writable.ok
  var osdk_bin = ""
  var newest = -1
  for candidate in cache_dir.glob("osdk/*/bin/cargo-osdk")? {
    let modified = candidate.metadata()?.modified
    if modified > newest {
      newest = modified
      osdk_bin = f"{candidate}"
    }
  }
  let osdk = Path(osdk_bin)
  refuse("run-ktest: cargo-osdk is not installed; run make asterinas-build first", 1) unless osdk_bin != "" and osdk.executable()?
  let dev_image = f"asterinas/dev:{fp"{source_dir}/DOCKER_IMAGE_VERSION".read_text()?.trim_end()}"
  let channel = ktest.toolchain(fp"{source_dir}/rust-toolchain.toml".read_text()?) ?? ""
  let rust = match rust_toolchain.read_lock(repo_root, channel) {
    Ok(value) => value
    Err(problem) => {
      refuse(f"run-ktest: {problem.message}", 1)
      exit 1
    }
  }
  if let Err(problem) = rust_toolchain.prepare(rust, cache_dir, false) {
    refuse(f"run-ktest: {problem.message}", 1)
  }
  fp"{source_dir}/test/initramfs/build".mkdir(parents: true)?
  for image in ["ext2", "exfat", "ltp_dev", "nvme0n1"] {
    let target = fp"{source_dir}/test/initramfs/build/{image}.img"
    if !target.exists()? {
      target.write("")?
      target.truncate(8 * 1024 * 1024)?
    }
  }
  let tmp = fp"{repo_root}/.work/tmp"
  tmp.mkdir(parents: true)?
  let output = fs.temp_sibling(fp"{tmp}/run-ktest")?
  defer output.remove()
  output.write("")?
  let jobs = env.get_or("CARGO_BUILD_JOBS", "")?
  let argv = cpu_budget.docker_args(
    ktest.docker_args(source_dir, cache_dir, crate_dir, dev_image, rust_toolchain.docker_args(rust, cache_dir), if jobs == "" { "8" } else { jobs }, osdk.parent().parent().name()),
    env.get_or("CPU_SLOT_CPUS", "")?,
  )
  let command = process.command_argv("docker", ["docker", @argv], env: {TMPDIR: f"{tmp}"}, stdout: output, stderr: output, stdout_append: true, stderr_append: true)
  let status = process.run(command)?.shell_code()?
  let text = output.read_bytes()?.decode_lossy()
  for line in ktest.summary(text) {
    print $line
  }
  if !ktest.passed(status, text) {
    eprint f"run-ktest: {crate_dir} kernel tests failed; tail follows"
    io.write_stderr(ktest.tail(text, 40))?
    exit 1
  }
}
