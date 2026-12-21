##! Developer-guest drill: boot the built qemu-developer generation on KVM through Buildlib's vm.xsh, with a blank
##! work disk, and let the guest clone XSH, build it and run xsht from that build with only its installed tools.
##!   xsh tests/integration/developer_guest.xsh -- [--xsh-rev SHA] [--memory 12G] [--cpus 4] [--jobs 4]
##!     [--tests PATH,PATH|ALL] [--minutes 120] [--fresh]
use seed.xsh_seed
use system.build
use system.profile
use system.qemu
use system.types
use vmlib.vm

const FAILURES = ["LAPUTA_DEVELOPER_FAILED", "Kernel panic", "Uncaught panic"]

proc repository_root() -> Result[Path, Error] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

proc work_disk(path_value: Path, fresh: Bool) [fs, process, error] -> Result[Unit, Error] {
  path_value.parent.mkdir()
  path_value.remove() when fresh
  return when path_value.exists()?
  run unshare "-Ur" /sbin/mkfs.ext4 "-q" "-F" $path_value 24G
  path_value.chmod(0o600)
}

proc cgroup_peak() [fs, error] -> Result[Int] {
  let own = p"/proc/self/cgroup".read_text()?.trim().split(":")
  let leaf = fp"/sys/fs/cgroup{own[own.len() - 1]}/memory.peak"
  return -1 unless leaf.exists()?
  leaf.read_text()?.trim() as Int
}

cli main(
  xsh_rev = "",
  memory = "12G",
  cpus = 4,
  jobs = 4,
  tests = "core/tests/test-uu-sort-",
  minutes = 120,
  fresh = false,
  url = "https://github.com/laputa-systems/xsh",
) [fs, process, net, env, time, io, error] {
  let root = repository_root()?
  let revision = if xsh_rev == "" { xsh_seed.locked_xsh_commit(root)? } else { xsh_rev }
  let declared = profile.load_system_profile("qemu-developer", fp"{root}/profiles")?
  let intent = {...declared, qemu_memory: memory, qemu_smp: cpus}
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = build.outputs(fp"{root}/target/laputa/qemu-developer")
  guard outputs.kernel.exists()? and outputs.disk.exists()? else {
    fail "qemu-developer image is missing; run laputa build qemu-developer first"
  }

  let disk = fp"{root}/.work/tmp/developer/work.ext4"
  work_disk(disk, fresh)?
  outputs.qmp_socket.remove()
  let words = f"LAPUTA_DEVELOPER_XSH_REV={revision} LAPUTA_DEVELOPER_XSH_URL={url} LAPUTA_DEVELOPER_JOBS={jobs} LAPUTA_DEVELOPER_TESTS={tests}"
  let argv = [
    @qemu.append_kernel_words(qemu.qemu_command_argv(config, intent, outputs, types.Test), words),
    "-drive", f"if=none,id=work,format=raw,file={disk}",
    "-device", f"{config.target.block_device},drive=work",
  ]
  let guest = vm.start(config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let seen = vm.watch(guest, "LAPUTA_DEVELOPER_OK", FAILURES, started, started + minutes * 60 * 1000000000)
  let log = vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?
  for line in log.split("\n") {
    print $line when line.starts_with("LAPUTA_DEVELOPER_")
  }

  let elapsed = (time.monotonic()? - started) / 1000000
  let host_peak = cgroup_peak()?
  print f"developer guest wall_ms={elapsed} host_cgroup_peak_bytes={host_peak}"
  match seen {
    Ok(_) => print "developer guest: ok"
    Err(problem) => { fail f"developer guest did not finish: {problem.message}; inspect {outputs.console_log}" }
  }
}
