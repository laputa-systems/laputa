##! Replay the clock, process-lifecycle and network fixtures in a disposable qemu-self-hosting guest.
##! The fixtures change the guest's wall clock, kill its processes and reconfigure its network, so they never run on a host.
##!   xsh laputa.xsh -- build qemu-self-hosting
##!   xsh tests/integration/guest_replay.xsh
##! The guest reads this checkout's tracked files and pinned Buildlib modules from a read-only disk. When the clock fixture is ready, the host stops
##! QEMU for three seconds and resumes it.
use system.build
use system.build_store
use system.profile
use system.qemu
use system.types
use vmlib.vm

const PROFILE = "qemu-self-hosting"
const DONE = "LAPUTA_SELF_HOSTING_REPLAYED"
const FAILURES = ["LAPUTA_SELF_HOSTING_FAILED", "Kernel panic"]
const PAUSE_READY = "LAP27_PAUSE_READY"
const RESUMED = "LAP27_RESUME_OBSERVED"

proc write_inputs(root: Path, work: Path) -> Result[Path, Error] {
  let staging = fp"{work}/inputs"
  let image = fp"{work}/inputs.ext4"
  staging.remove()
  image.remove()
  let checkout = fp"{staging}/inputs/laputa"
  let tracked = run.text git "-C" $root ls-files
  for name in [@tracked.lines(), "vmlib/vm.xsh", "vmlib/c_build.xsh", "vmlib/confined_task.xsh"] {
    let source = fp"{root}/{name}"
    continue unless source.is_file()
    fs.install(source, fp"{checkout}/{name}", 0o644, parents: true)
  }
  fp"{staging}/inputs/entry.xsh".symlink(to: p"laputa/guest/self-hosting-replay.xsh")
  let formatter = process.which("mkfs.ext4") ?? p"/sbin/mkfs.ext4"
  run $formatter "-q" "-F" "-d" $staging $image "512M"
  staging.remove()
  image
}

proc console(outputs: build.ProfileOutputs) -> Result[Str, Error] {
  vm.qemu_log_text(outputs.console_log, outputs.qemu_log)
}

cli main(memory = "2G", minutes = 15) [fs, process, net, env, time, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let work = fp"{root}/.work/tmp/guest-replay"
  work.mkdir()
  let lock = fs.lock(fp"{work}/lock", nonblocking: true)?
  defer fs.unlock(lock)
  let intent = {...profile.load_system_profile(PROFILE, fp"{root}/profiles")?, qemu_memory: memory}
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = build.outputs(fp"{root}/target/laputa/{PROFILE}")
  guard outputs.disk.exists() else { fail f"{PROFILE} is missing; run laputa build {PROFILE} first" }
  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let inputs = write_inputs(root, work)?
  let output = fp"{work}/output.raw"
  output.write(bytes.zero(1MiB)?)
  defer inputs.remove()
  defer output.remove()
  outputs.qmp_socket.remove()
  defer outputs.qmp_socket.remove()
  let argv = [
    @qemu.append_kernel_words(qemu.qemu_command_argv(config, intent, outputs, types.Test), "LAPUTA_SELF_HOSTING=1"),
    @qemu.qemu_self_hosting_disks_argv(config.target, inputs, output),
  ]
  let guest = vm.start(config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let deadline = started + minutes * 60 * 1000000000
  let _ = vm.watch(guest, PAUSE_READY, FAILURES, started, deadline)?
  vm.qemu_control(outputs.qmp_socket, vm.QemuStop)
  guard RESUMED not in console(outputs)? else { fail "the guest resumed before QEMU acknowledged the stop" }
  time.sleep(3s)
  vm.qemu_control(outputs.qmp_socket, vm.QemuContinue)
  match vm.watch(guest, DONE, FAILURES, started, deadline) {
    Ok(_) => print "guest replay: ok"
    Err(problem) => { fail f"guest replay did not finish: {problem.message}; inspect {outputs.console_log}" }
  }
}
