use system.build
use system.build_store
use system.profile
use system.qemu
use system.types
use vmlib.vm

proc main(repository: Path, output: Path, socket: Path, mode: Str) [fs, process, net, env, time, error] {
  assert output.normalize().starts_with(fp"{repository}/.work".normalize())
  assert "/.work/" in socket.normalize().display()
  let intent = profile.load_system_profile("qemu-self-hosting", fp"{repository}/profiles")?
  assert intent.qemu_smp == 2 and intent.qemu_memory == "4G"
  let config = vm.qemu_config(vm.host_target()?)?
  let paths = {...build.outputs(output), qmp_socket: socket}
  let lease = build_store.lease_path(paths.disk)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  paths.console_log.remove()
  paths.qemu_log.remove()
  socket.remove()
  defer socket.remove()
  var argv = qemu.qemu_command_argv(config, intent, paths, types.Test)
  for index in range(argv.len()) {
    if argv[index] == "-append" { argv[index + 1] += " LAPUTA_SELF_HOSTING=1" }
    if argv[index] == "-netdev" {
      argv[index + 1] = if mode == "external-nts" { "user,id=net0" } else { "user,id=net0,restrict=on" }
    }
  }
  argv += qemu.qemu_self_hosting_disks_argv(config.target, fp"{output}/inputs.ext4", fp"{output}/output.ext4")
  let child = spawn process.command_argv(config.qemu, argv, output, env: {TMPDIR: output.display()}, stdout: paths.console_log, stderr: paths.qemu_log)?
  defer child.cancel(signal: "TERM", kill_after: 5s)
  let deadline_seconds = if mode == "external-nts" { 360 } else if mode == "slew" or mode == "chrony-slew" { 420 } else { 180 }
  let start = time.monotonic()?
  var paused = false
  while true {
    let completed = process.wait_timeout([child], timeout: 50ms)?
    fail "QEMU exited before the guest proof" when completed != null
    let log = vm.qemu_log_text(paths.console_log, paths.qemu_log)?
    fail f"guest failed; inspect {paths.console_log}" when "LAPUTA_SELF_HOSTING_FAILED" in log or "Kernel panic" in log
    if ! paused and "NTP_PAUSE_READY" in log {
      vm.qemu_control(socket, vm.QemuStop)?
      fail "guest resumed before the QMP stop acknowledgment" when "NTP_RESUME_OBSERVED" in vm.qemu_log_text(paths.console_log, paths.qemu_log)?
      time.sleep(3s)
      vm.qemu_control(socket, vm.QemuContinue)?
      paused = true
    }
    if "LAPUTA_NTP_GUEST_OK" in log {
      print "in-guest NTP proof completed"
      return
    }
    fail f"guest deadline exceeded; inspect {paths.console_log}" when time.monotonic()? - start >= deadline_seconds * 1000 * 1000 * 1000
  }
}

main(@args)?
