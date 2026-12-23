##! SSH drill: in the built qemu-developer generation, an unprivileged user clones and pushes with git over the packaged `ssh`, against a server the drill starts in the guest.
##!   xsh tests/integration/developer_ssh.xsh -- [--memory 2G] [--minutes 5]
##! The guest gets the server of the pinned oxish release beside the drill, which needs that source in the cache (`pm.xsh -- sources fetch oxish-client`).
use system.build
use system.build_store
use system.installed_drill
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.oxish_release
use vmlib.vm

cli main(memory = "2G", minutes = 5) [fs, process, env, time, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let declared = profile.load_system_profile("qemu-developer", fp"{root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = build.outputs(fp"{root}/target/laputa/qemu-developer")
  guard outputs.kernel.exists()? and outputs.disk.exists()? else { fail "qemu-developer image is missing; run laputa build qemu-developer first" }
  let lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = lease { let _ = build_store.release_build(held) }
  }

  let work = fp"{root}/.work/tmp/developer-ssh"
  work.remove()
  let staging = fp"{work}/inputs"
  staging.mkdir(parents: true)
  oxish_release.stage_git_over_ssh(root, staging)
  let inputs = installed_drill.inputs_disk(work, staging)?
  outputs.qmp_socket.remove()
  let argv = [
    @qemu.append_kernel_words(qemu.qemu_command_argv(config, {...declared, qemu_memory: memory}, outputs, types.Test), "LAPUTA_DEVELOPER_SSH=/dev/vdb"),
    "-drive", f"if=none,id=inputs,format=qcow2,readonly=on,file={inputs}",
    "-device", f"{config.target.block_device},drive=inputs",
  ]
  let guest = vm.start(config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let seen = vm.watch(guest, "LAPUTA_DEVELOPER_OK", ["LAPUTA_DEVELOPER_FAILED", "Kernel panic"], started, started + minutes * 60 * 1000000000)
  for line in vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?.lines() {
    print $line when line.starts_with("LAPUTA_DEVELOPER_")
  }
  match seen {
    Ok(marker) => print f"developer ssh: ok, {marker.elapsed_ms} ms after power-on"
    Err(problem) => { fail f"the SSH drill did not finish: {problem.message}; inspect {outputs.console_log}" }
  }
}
