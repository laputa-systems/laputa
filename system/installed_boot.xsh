##! Boot an installed disk under QEMU and wait for its console markers.
use system.build as system_build
use system.qemu
use system.types
use vmlib.vm

## The installed system under test and how to boot it. Each boot keeps its logs in its own directory below WORK.
export type InstalledBootPlan = {
  config: vm.QemuConfig,
  profile: types.SystemProfile,
  kernel_boot: qemu.QemuKernelBoot,
  kernel: Path,
  work: Path,
  root_words: List[Str],
  timeout_seconds: Int,
}

## One running boot. SOCKET is its serial console.
export type InstalledBoot = {guest: vm.Guest, outputs: system_build.ProfileOutputs, socket: Path, started: Int, deadline: Int}

## The console and QEMU output of BOOT so far.
export proc boot_console(boot: InstalledBoot) [fs, error] -> Result[Str, Error] {
  vm.qemu_log_text(boot.outputs.console_log, boot.outputs.qemu_log)?.replace("\r", with: "")
}

## Print the end of BOOT's console and return MESSAGE as an error.
export proc fail_boot(boot: InstalledBoot, message: Str) [fs, error] -> Error {
  let lines = (boot_console(boot) ?? "").lines()
  let tail = if lines.len() > 120 { lines[lines.len() - 120..] } else { lines }
  print $tail.join("\n")
  error.failure(f"installed disk: {message}; inspect {boot.outputs.console_log}")
}

## Start DISK with WORDS on its kernel command line. The caller owns the guest and must stop it.
export proc start_boot(
  plan: InstalledBootPlan,
  label: Str,
  disk: Path,
  storage: qemu.QemuDiskStorage,
  words: List[Str],
  extra_disk: qemu.QemuExtraDisk = qemu.NoExtraDisk,
) [fs, process, time, error] -> Result[InstalledBoot, Error] {
  let dir = fp"{plan.work}/{label}"
  dir.mkdir(parents: true)
  let outputs = {...system_build.outputs(dir), disk, kernel: plan.kernel}
  let socket = system_build.qmp_socket_path(fp"{dir}/console")
  outputs.qmp_socket.remove()
  socket.remove()
  let base = qemu.qemu_command_argv(plan.config, plan.profile, outputs, types.Test, plan.kernel_boot, storage, extra_disk, qemu.InstalledState)
  let argv = qemu.append_kernel_words(base, [@plan.root_words, @words, "LAPUTA_GENERATION_ID=current", "LAPUTA_BOOT_SERIAL=1"].join(" "))
  let serial = [index for index in range(argv.len()) if argv[index] == "-serial"]
  guard serial.len() == 1 else { fail "the QEMU argv must have one serial console" }
  let console = vm.console_argv(socket, outputs.console_log)?
  let guest = vm.start(plan.config.qemu, [@argv[..serial[0]], @console, @argv[serial[0] + 2..]], fp"{dir}/stdout.log", outputs.qemu_log)?
  let started = time.monotonic()?
  InstalledBoot(guest: {...guest, console_log: outputs.console_log}, outputs:, socket:, started:, deadline: started + plan.timeout_seconds * 1000000000)
}

## Wait for MARKER and return the milliseconds since power-on. Any of FAILURES, an exit, or the deadline is an error.
export proc await_marker(boot: InstalledBoot, marker: Str, failures: List[Str]) [fs, process, time, error] -> Result[Int, Error] {
  match vm.watch(boot.guest, marker, failures, boot.started, boot.deadline) {
    Ok(seen) => Ok(seen.elapsed_ms)
    Err(problem) => Err(fail_boot(boot, f"no {marker}: {problem.message}"))
  }
}
