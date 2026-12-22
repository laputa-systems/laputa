##! Measure the VMM memory, image sizes and CPU time of the Asterinas and Linux baseline guests. Usage: xsh infra/asterinas/resources.xsh -- linux|asterinas|both [boot|numeric]
use cancellable

const USAGE = "usage: resources.xsh linux|asterinas|both [boot|numeric]"
type Sample = {memory: Str, peak: Int, system: Int, user: Int, vmm: Str}
type Meta = {blocks_512: Int, size: Int}

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

proc capture_text(argv: List[Str]) [process, io, error] -> Result[Str, Error] {
  let out = run.capture --text @argv
  if !out.status.ok {
    io.write_stderr(out.stderr)
    io.flush_stderr()
    exit out.status.shell_code()?
  }
  strip_newlines(out.stdout)
}

proc run_must(argv: List[Str]) [process, io, error] {
  let status = run.status @argv ?
  exit status.shell_code()? unless status.ok
}

proc read_sample(path: Path) [fs, error] -> Result[Sample, Error] {
  let lines = path.read_lines()?
  let fields = if lines.is_empty() { [] } else { lines[0].words() }
  let vmm = if fields.len() >= 1 { fields[0] } else { "" }
  let memory = if fields.len() >= 2 { fields[1] } else { "" }
  let peak = (if fields.len() >= 3 { fields[2] } else { "0" }).parse_int() ?? 0
  let user = (if fields.len() >= 4 { fields[3] } else { "0" }).parse_int() ?? 0
  let system = (if fields.len() >= 5 { fields[4] } else { "0" }).parse_int() ?? 0
  Ok(Sample(memory:, peak:, system:, user:, vmm:))
}

proc metadata_or_exit(path: Path) [fs, io, error] -> Meta {
  if let Ok(entry) = path.metadata() {
    return {blocks_512: entry.blocks_512, size: entry.size}
  }
  io.write_stderr(f"resources: cannot read {path}\n")
  io.flush_stderr()
  exit 1
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  if argv.len() < 1 or argv.len() > 2 {
    refuse(USAGE, 2)
  }
  let backend_arg = argv[0]
  var backends = []
  if backend_arg == "linux" {
    backends = ["linux"]
  } else if backend_arg == "asterinas" {
    backends = ["asterinas"]
  } else if backend_arg == "both" {
    backends = ["linux", "asterinas"]
  } else {
    refuse(f"resources: unsupported backend: {backend_arg}", 2)
  }
  let case_arg = if argv.len() == 2 { argv[1] } else { "" }
  var cases = []
  if case_arg == "" {
    cases = ["boot", "numeric"]
  } else if case_arg == "boot" or case_arg == "numeric" {
    cases = [case_arg]
  } else {
    refuse(f"resources: unknown case: {case_arg}", 2)
  }
  for tool in ["awk", "getconf", "jaq", "perf-gate-ready", "ps", "stat", "tar"] {
    let found = process.which(tool) is Ok(_)
    refuse(f"resources: missing host command: {tool}", 1) unless found
  }

  let output = fp"{repo_root}/.out/asterinas-firecracker"
  let host_xsh = f"{repo_root}/.out/host/x86_64/xsh"
  let qualify_xsh = f"{repo_root}/infra/asterinas/qualify.xsh"
  let sampler_xsh = f"{repo_root}/infra/asterinas/resource_sampler.xsh"
  let package_env = env.get_or("LAPUTA_LINUX_KERNEL_PACKAGE", "")?
  let linux_package = if package_env == "" { f"{output}/linux-package.tar.gz" } else { package_env }
  let ticks_per_second = (capture_text(["getconf", "CLK_TCK"])?).parse_int() ?? 1
  let tmp = fp"{repo_root}/.work/tmp"
  run_must(["mkdir", "-p", f"{tmp}"])

  env ({TMPDIR: f"{tmp}"}) {
    let work = fp"{capture_text(["mktemp", "-d", f"{tmp}/asterinas-resources.XXXXXXXX"])?}"
    defer work.remove()
    let root_pid = f"{process.current_pid()?}"
    var deferred = []
    var measured = 0
    for backend in backends {
      var linux_kernel_bytes = 0
      var linux_initramfs_bytes = 0
      if backend == "linux" {
        let reference_status = cancellable.run_container("", [
          host_xsh, f"{repo_root}/infra/asterinas/linux-reference.xsh", "--", linux_package, f"{work}/linux",
        ])?
        exit reference_status unless reference_status == 0
        linux_kernel_bytes = metadata_or_exit(fp"{work}/linux/linux-kernel").size
        linux_initramfs_bytes = metadata_or_exit(fp"{work}/linux/linux-initramfs.cpio.gz").size
      }
      for case_name in cases {
        let record = fp"{work}/{backend}-{case_name}.record"
        let gate_before_status = process.run(process.command_argv("perf-gate-ready", ["perf-gate-ready"]))?
        let gate_before = if gate_before_status.ok { 0 } else { gate_before_status.shell_code()? }
        let sampler_command = process.command_argv(
          host_xsh,
          [host_xsh, sampler_xsh, "--", root_pid, f"{record}"],
          stdin: p"/dev/null",
          stdout: p"/dev/null",
          stderr: p"/dev/null",
        )
        let sampler = spawn sampler_command?
        defer sampler.cancel(signal: "TERM", kill_after: 1s)
        let qualify_status = cancellable.run_container("", [
          host_xsh, qualify_xsh, "--", "baseline", "--backend", backend, "--case", case_name,
        ])?
        let _ = sampler.cancel(signal: "TERM", kill_after: 1s)?
        exit qualify_status unless qualify_status == 0
        let gate_after_status = process.run(process.command_argv("perf-gate-ready", ["perf-gate-ready", "-1"]))?
        let gate_after = if gate_after_status.ok { 0 } else { gate_after_status.shell_code()? }
        let record_size = if let Ok(entry) = record.metadata() { entry.size } else { 0 }
        if record_size <= 0 {
          refuse(f"resources: no VMM process was observed for {backend} {case_name}", 1)
        }
        let sample = read_sample(record)?
        let bundle = fp"{capture_text(["realpath", f"{output}/current"])?}"
        let kernel_bytes = if backend == "linux" { linux_kernel_bytes } else { metadata_or_exit(fp"{bundle}/kernel.elf").size }
        let initramfs_bytes = if backend == "linux" {
          linux_initramfs_bytes
        } else {
          metadata_or_exit(fp"{bundle}/laputa-initramfs.cpio.gz").size
        }
        let root_meta = metadata_or_exit(fp"{bundle}/laputa-root.ext2")
        let root_bytes = root_meta.size
        let root_allocated_bytes = root_meta.blocks_512 * 512
        var line = f"resources: backend={backend} case={case_name} vmm={sample.vmm} kernel_bytes={kernel_bytes} initramfs_bytes={initramfs_bytes} root_bytes={root_bytes} root_allocated_bytes={root_allocated_bytes} memory_mib={sample.memory} peak_rss_kib={sample.peak}"
        if gate_before == 0 and gate_after == 0 {
          line += f" cpu_user_ms={sample.user * 1000 / ticks_per_second} cpu_sys_ms={sample.system * 1000 / ticks_per_second}"
        } else {
          line += " cpu=deferred"
          deferred += [f"{backend}/{case_name}"]
        }
        print $line
        measured += 1
      }
    }
    if measured <= 0 {
      refuse("resources: nothing was measured", 1)
    }
    if !deferred.is_empty() {
      let listed = deferred.join(" ")
      print f"resources: perf gate deferred: host busy ({listed})"
    }
    print f"resources: measured {measured} runs for {backend_arg}"
  }
}

main()
