#!/bin/xsh --
use infra.asterinas.guest_protocol
use system.qemu
use vmlib.vm

cli main(kernel: Path, initramfs: Path, disk: Path, console: Path, qemu_log: Path, selection: Str, timeout_seconds: Int, memory_mib: Int, tap = "", qmp = "", data_disk = "") [fs, process, env, time, error] {
  let target = vm.host_target()?
  let config = vm.qemu_config(target)?
  let input = qemu.QemuAsterinasReference(kernel:, initramfs:, disk:, memory_mib:, data_disk: if data_disk == "" { qemu.NoDataDisk } else { .DataDisk(fp"{data_disk}") }, network: if tap == "" { qemu.NoNetwork } else { .Tap(tap) }, control: if qmp == "" { qemu.NoControl } else { .QmpSocket(fp"{qmp}") })
  qemu.qemu_run_asterinas_reference(config, input, console, qemu_log, timeout_seconds, qemu.guest_poweroff_timeout_seconds)
  let output = vm.qemu_log_text(console, qemu_log)?
  let missing = guest_protocol.guest_missing_success_markers(output)
  guard missing.is_empty() else { fail f"guest proof is missing: {missing.join(", ")}" }
  if selection != "" {
    for requested in selection.split(" ") {
      guard f"LAPUTA_ASTERINAS_XSH_TEST_START {requested}" in output else {
        fail f"guest did not start the requested XSH test selection: {requested}"
      }
    }
    guard "LAPUTA_ASTERINAS_XSH_TEST_OK" in output else {
      fail "guest did not complete the requested XSH test selection"
    }
    guard "running " in output and !("running 0 tests" in output) and "test result: ok." in output else {
      fail "guest did not report a nonempty passing XSH test selection"
    }
  }
}
