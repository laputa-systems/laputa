use installer.phase
use installer.disk_layout
use system.installer_proof as proof
use system.qemu
use system.image
use system.boot_next
use vmlib.vm

test test_power_cut_retains_only_incomplete_gpt_and_no_completion [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "power-cut")?
  let target = fp"{dir}/target.img"
  let log = fp"{dir}/installer.log"
  target.write(bytes.zero(8192)?)
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  log.write(f"{partition}\n")
  let incomplete = boot_next.guid_bytes(disk_layout.incomplete_root_partuuid())?
  let entry = image.image_gpt_entry(bytes.zero(16)?, incomplete, 1, 1, "LAPUTA_ROOT_INCOMPLETE")?
  for header in [512, 7680] {
    let table = if header == 512 { 2 } else { 12 }
    let _ = bytes.write_at(target, header, b"EFI PART", create: false)?
    let _ = bytes.write_at(target, header + 72, bytes.pack_le(table, 8)?, create: false)?
    let _ = bytes.write_at(target, header + 80, bytes.pack_le(3, 4)?, create: false)?
    let _ = bytes.write_at(target, header + 84, bytes.pack_le(128, 4)?, create: false)?
    let _ = bytes.write_at(target, table * 512 + 256, entry, create: false)?
  }
  let saved = target.read_bytes()?
  proof.installer_check_power_cut(log, target)
  target.write(bytes.zero(8192)?)
  assert proof.installer_check_power_cut(log, target) is Err(_)
  for header in [512, 7680] {
    target.write(saved)
    let _ = bytes.write_at(target, header, bytes.zero(8)?, create: false)?
    assert proof.installer_check_power_cut(log, target) is Err(_)
  }
  target.write(saved)
  for table in [2, 12] {
    let _ = bytes.write_at(target, table * 512 + 256 + 16, b"XXXXXXXXXXXXXXXX", create: false)?
    assert proof.installer_check_power_cut(log, target) is Err(_)
    target.write(saved)
    let final = image.image_gpt_entry(bytes.zero(16)?, incomplete, 1, 1, "LAPUTA_ROOT")?
    let _ = bytes.write_at(target, table * 512 + 256, final, create: false)?
    assert proof.installer_check_power_cut(log, target) is Err(_)
    target.write(saved)
  }
  let _ = bytes.write_at(target, 512 + 72, bytes.pack_le(16, 8)?, create: false)?
  assert proof.installer_check_power_cut(log, target) is Err(_)
  target.write(saved)
  let finished = phase.phase_line(.Image, .Passed, 1, {bytes: 1, sha256: "a", expected: "a"})?
  log.write(f"{partition}\n{finished}\n")
  assert proof.installer_check_power_cut(log, target) is Err(_)
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_power_cut(log, target) is Err(_)
  log.write(f"{partition}\nKernel panic\n")
  assert proof.installer_check_power_cut(log, target) is Err(_)
}

test test_a_refused_disk_needs_its_reason_and_no_phase [fs, error] { |ctx|
  let log = fp"{test.temp_dir(ctx, name: "refused")?}/installer.log"
  let refusal = "no blank disk found; pass --erase to destroy the contents of another one"
  log.write(f"{refusal}\r\nLAPUTA_INSTALLER_CI_FAILED\r\n")
  proof.installer_check_refused_target(log)
  log.write("LAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_refused_target(log) is Err(_)
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  log.write(f"{refusal}\n{partition}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_refused_target(log) is Err(_)
}

test test_power_cut_backend_uses_disposable_target_and_no_network [error] {
  let target = vm.qemu_target("Linux", "x86_64")?
  let config = vm.QemuConfig(p"qemu-system-x86_64", target)
  let argv = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio, target_backend: .InstallerTargetPowerCut)
  assert "if=none,id=target,format=raw,throttling.bps-write=33554432,file=/target" in argv
  assert "if=none,id=installer,format=raw,readonly=on,file=/medium" in argv
  assert "-netdev" not in argv and "-nic" in argv
}

test test_power_cut_requires_observed_write_headroom [error] {
  assert proof.installer_power_cut_has_headroom(128MiB, 32MiB)
  assert !proof.installer_power_cut_has_headroom(128MiB, 64MiB)
  assert !proof.installer_power_cut_has_headroom(128MiB, 128MiB)
  assert !proof.installer_power_cut_has_headroom(64MiB, 0)
  assert !proof.installer_power_cut_has_headroom(128MiB, -1)
  assert proof.installer_power_cut_timely(0)
  assert proof.installer_power_cut_timely(1000000000)
  assert !proof.installer_power_cut_timely(1000000001)
  assert !proof.installer_power_cut_timely(-1)
}

test test_cli_refuses_combined_medium_and_disconnect_faults [fs, process, env, error] { |ctx|
  let root = fs.cwd()?
  let executable = ctx.xsh_bin
  let script = fp"{root}/installer-qemu-test.xsh"
  for fault in ["disconnect", "disconnect-esp", "disconnect-grow", "disconnect-state"] {
    let result = run.capture --text LAPUTA_INSTALLER_PROFILE=qemu-workstation LAPUTA_INSTALLER_MEDIUM_FAULT=read-error LAPUTA_INSTALLER_TARGET_FAULT=$fault $executable $script
    assert !result.status.ok
    assert "medium and target faults cannot be combined" in result.stderr
  }
}

test test_cli_recognizes_power_cut_and_refuses_combined_faults [fs, process, env, error] { |ctx|
  let root = fs.cwd()?
  let executable = ctx.xsh_bin
  let script = fp"{root}/installer-qemu-test.xsh"
  for fault in ["power-cut", "power-cut-reconstruction"] {
    let result = run.capture --text LAPUTA_INSTALLER_PROFILE=qemu-workstation LAPUTA_INSTALLER_MEDIUM_FAULT=read-error LAPUTA_INSTALLER_TARGET_FAULT=$fault $executable $script
    assert !result.status.ok
    assert "medium and target faults cannot be combined" in result.stderr
  }
  let invalid = run.capture --text LAPUTA_INSTALLER_PROFILE=qemu-workstation LAPUTA_INSTALLER_TARGET_FAULT=power-cuts $executable $script
  assert !invalid.status.ok
  assert "LAPUTA_INSTALLER_TARGET_FAULT must be" in invalid.stderr
}

test test_disconnect_waits_for_copy_beyond_esp_and_before_completion [error] {
  let partition = phase.PhaseReport(.Partition, true, 1, {bytes: 0, sha256: "", expected: ""})
  let image = phase.PhaseReport(.Image, true, 1, {bytes: 1, sha256: "a", expected: "a"})
  let threshold = 64MiB + 16MiB
  assert !proof.installer_copy_in_progress([], 100, 100 + threshold + 1, 64MiB, true)
  assert !proof.installer_copy_in_progress([partition], 100, 100 + threshold, 64MiB, true)
  assert !proof.installer_copy_in_progress([partition], 100, 101 + threshold, 64MiB, false)
  assert proof.installer_copy_in_progress([partition], 100, 101 + threshold, 64MiB, true)
  assert !proof.installer_copy_in_progress([partition, image], 100, 101 + threshold, 64MiB, true)
  assert !proof.installer_copy_in_progress([{...partition, ok: false}], 100, 101 + threshold, 64MiB, true)
}

test test_disconnect_requires_failed_guest_before_image_completion [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "target-disconnect")?
  let log = fp"{dir}/installer.log"
  let detail = {bytes: 0, sha256: "", expected: ""}
  let partition = phase.phase_line(.Partition, .Passed, 1, detail)?
  let image = phase.phase_line(.Image, .Passed, 1, detail)?
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_disconnect_log(log)
  for marker in ["prefix LAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_FAILED_EXTRA", "LAPUTA_INSTALLER_CI_FAILED\nLAPUTA_INSTALLER_CI_FAILED"] {
    log.write(f"{partition}\n{marker}\n")
    assert proof.installer_check_disconnect_log(log) is Err(_)
  }
  log.write(f"{partition}\n{image}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_log(log) is Err(_)
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_disconnect_log(log) is Err(_)
  log.write("LAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_log(log) is Err(_)
}

test test_nbd_target_uses_unix_socket_and_disables_guest_network [error] {
  let target = vm.qemu_target("Linux", "x86_64")?
  let config = vm.QemuConfig(p"qemu-system-x86_64", target)
  let argv = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio, target_backend: .InstallerTargetNbd(p"/short/nbd"))
  assert "if=none,id=target,format=raw,throttling.bps-write=33554432,file.driver=nbd,file.server.type=unix,file.server.path=/short/nbd" in argv
  assert "if=none,id=installer,format=raw,readonly=on,file=/medium" in argv
  assert "-netdev" not in argv
  assert "none" in argv and "-nic" in argv
}

test test_target_fault_selects_each_partition_start [error] {
  let layout = disk_layout.Layout(esp: {start: 2048, end: 4095}, swap: {start: 4096, end: 8191}, root_a: {start: 8192, end: 16383}, root_b: {start: 16384, end: 24575}, state: {start: 24576, end: 32767})
  assert proof.installer_target_fault_sector(layout, proof.Esp) == 2048
  assert proof.installer_target_fault_sector(layout, proof.Root) == 8192
  assert proof.installer_target_fault_sector(layout, proof.State) == 24576
}

test test_qmp_fault_evidence_rejects_other_devices_and_operations [error] {
  let base = qemu.QmpBlockStats(device: "target", node_name: "", rd_bytes: 0, wr_bytes: 0, rd_operations: 0, wr_operations: 0, failed_rd_operations: null, failed_wr_operations: null)
  assert !proof.installer_target_write_failed([base])
  assert !proof.installer_target_write_failed([{...base, failed_rd_operations: 1}])
  assert !proof.installer_target_write_failed([{...base, device: "installer", failed_wr_operations: 1}])
  assert proof.installer_target_write_failed([{...base, failed_wr_operations: 1}])
  assert !proof.installer_medium_read_failed([{...base, failed_rd_operations: 1}])
  assert !proof.installer_medium_read_failed([{...base, device: "installer", failed_wr_operations: 1}])
  assert proof.installer_medium_read_failed([{...base, device: "installer", failed_rd_operations: 1}])
}

test test_qmp_fault_counters_are_decoded_and_missing_counters_fail_closed [error] {
  let rows = qemu.qmp_parse_blockstats(json.decode("[{\"device\":\"target\",\"stats\":{\"failed_wr_operations\":2}},{\"device\":\"installer\",\"stats\":{\"failed_rd_operations\":3}}]")?)?
  assert proof.installer_target_write_failed(rows)
  assert proof.installer_medium_read_failed(rows)
  let missing = qemu.qmp_parse_blockstats(json.decode("[{\"device\":\"target\",\"stats\":{}},{\"device\":\"installer\",\"stats\":{}}]")?)?
  assert !proof.installer_target_write_failed(missing)
  assert !proof.installer_medium_read_failed(missing)
}

test test_target_write_error_requires_failed_guest_and_invalid_gpt [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "target-write-error")?
  let target = fp"{dir}/target.img"
  let log = fp"{dir}/log"
  target.write(bytes.zero(4096)?)
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  let error_line = "I/O error, dev vdb, sector 2048 op 0x1:(WRITE) flags 0x0"
  log.write(f"{partition}\n{error_line}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_target_write_error(log, target, 2048)
  for offset in [512, 3584] {
    let _ = bytes.write_at(target, offset, b"EFI PART", create: false)?
    assert proof.installer_check_target_write_error(log, target, 2048) is Err(_)
    target.write(bytes.zero(4096)?)
  }
  assert proof.installer_check_target_write_error(log, target, 2049) is Err(_)
  for wrong in ["I/O error, dev vda, sector 2048 op 0x1:(WRITE)", "I/O error, dev vdb, sector 2048 op 0x0:(READ)"] {
    log.write(f"{partition}\n{wrong}\nLAPUTA_INSTALLER_CI_FAILED\n")
    assert proof.installer_check_target_write_error(log, target, 2048) is Err(_)
  }
  log.write(f"{partition}\n{error_line}\nLAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_target_write_error(log, target, 2048) is Err(_)
}

test test_read_error_backend_keeps_target_and_boot_unchanged [error] {
  let target = vm.qemu_target("Linux", "x86_64")?
  let config = vm.QemuConfig(qemu: p"qemu-system-x86_64", target: target)
  let normal = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio)
  let fault = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio, medium: qemu.InstallerReadError(p"/fault"))
  let normal_drive = "if=none,id=installer,format=raw,file=/medium"
  let fault_drive = "if=none,id=installer,format=raw,readonly=on,file=blkdebug:/fault:/medium"
  assert normal_drive in normal and fault_drive in fault
  assert [arg for arg in normal if arg != normal_drive] == [arg for arg in fault if arg != fault_drive]
}

test test_write_error_backend_keeps_medium_and_boot_unchanged [error] {
  let target = vm.qemu_target("Linux", "x86_64")?
  let config = vm.QemuConfig(qemu: p"qemu-system-x86_64", target: target)
  let normal = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio)
  let fault = qemu.qemu_installer_argv(config, qemu.DirectKernel, "", "", "512M", p"/kernel", p"/medium", p"/target", qemu.SerialStdio, target_backend: qemu.InstallerTargetWriteError(p"/fault"))
  let normal_drive = "if=none,id=target,format=raw,file=/target"
  let fault_drive = "if=none,id=target,format=raw,file=blkdebug:/fault:/target"
  let normal_medium = "if=none,id=installer,format=raw,file=/medium"
  let readonly_medium = "if=none,id=installer,format=raw,readonly=on,file=/medium"
  assert normal_drive in normal and fault_drive in fault
  assert normal_medium in normal and readonly_medium in fault
  assert [arg for arg in normal if arg != normal_drive and arg != normal_medium] == [arg for arg in fault if arg != fault_drive and arg != readonly_medium]
}

test test_read_error_requires_partition_and_both_invalidated_headers [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "medium-read-error")?
  let target = fp"{dir}/target.img"
  target.write(bytes.zero(4096)?)
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  let log = fp"{dir}/log"
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_medium_read_error(log, target)
  for offset in [512, 3584] {
    let _ = bytes.write_at(target, offset, b"EFI PART", create: false)?
    assert proof.installer_check_medium_read_error(log, target) is Err(_)
    target.write(bytes.zero(4096)?)
  }
  log.write("LAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_medium_read_error(log, target) is Err(_)
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_medium_read_error(log, target) is Err(_)
}

test test_packed_medium_rejection_requires_failure_and_untouched_target [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "packed-medium-rejection")?
  let target = fp"{dir}/target.img"
  target.write(bytes.zero(8192)?)
  let log = fp"{dir}/log"
  let message = "does not match its manifest"
  log.write(f"setup-laputa: the pack on /dev/vdb {message}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_packed_medium_rejected(log, target, message)
  assert proof.installer_check_packed_medium_rejected(log, target, "another message") is Err(_)
  let _ = bytes.write_at(target, 0, b"x", create: false)?
  assert proof.installer_check_packed_medium_rejected(log, target, message) is Err(_)
  target.write(bytes.zero(8192)?)
  for offset in [512, 8192 - 512] {
    let _ = bytes.write_at(target, offset, b"EFI PART", create: false)?
    assert proof.installer_check_packed_medium_rejected(log, target, message) is Err(_)
    target.write(bytes.zero(8192)?)
  }
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_packed_medium_rejected(log, target, message) is Err(_)
  log.write(f"LAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_packed_medium_rejected(log, target, message) is Err(_)
}

proc medium_fixture(dir: Path) -> Result[Path, Error] {
  let source = fp"{dir}/source.img"
  source.write(bytes.zero(32768)?)
  let _ = bytes.write_at(source, 512, b"EFI PART", create: false)?
  let _ = bytes.write_at(source, 1024 + 128 + 16, b"ffffffffffffffff", create: false)?
  let _ = bytes.write_at(source, 1024 + 128 + 32, bytes.pack_le(48, 8)?, create: false)?
  let _ = bytes.write_at(source, 1024 + 128 + 40, bytes.pack_le(62, 8)?, create: false)?
  source
}

test test_corrupt_copy_changes_only_one_payload_byte [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "medium-fault")?
  let source = medium_fixture(dir)?
  let before = source.read_bytes()?
  let copy = fp"{dir}/copy.img"
  proof.installer_corrupt_medium(source, copy)
  let after = copy.read_bytes()?
  assert source.read_bytes()? == before
  assert after[0..24576] == before[0..24576]
  assert after[24576..24577] == b"\x01"
  assert after[24577..] == before[24577..]
  assert proof.installer_corrupt_medium(source, copy) is Err(_)
  let _ = bytes.write_at(source, 24576, b"\x01", create: false)?
  let odd_copy = fp"{dir}/odd-copy.img"
  proof.installer_corrupt_medium(source, odd_copy)
  assert bytes.read_at(odd_copy, 24576, 1)? == b"\x00"
  let _ = bytes.write_at(source, 1024 + 256 + 16, b"ffffffffffffffff", create: false)?
  assert proof.installer_medium_payload_offset(source) is Err(_)
}

test test_fault_requires_hash_failure_after_partitioning_and_no_gpt_headers [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "medium-fault-result")?
  let target = fp"{dir}/target.img"
  target.write(bytes.zero(4096)?)
  let _ = bytes.write_at(target, 1024 + 2 * 128 + 32, bytes.pack_le(4, 8)?, create: false)?
  let _ = bytes.write_at(target, 1024 + 2 * 128 + 40, bytes.pack_le(5, 8)?, create: false)?
  let _ = bytes.write_at(target, 2048, b"abc", create: false)?
  let intact = target.read_bytes()?
  let partition = phase.phase_line(.Partition, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  let failed = phase.phase_line(.Medium, .Failed, 1, {bytes: 3, sha256: b"abc".sha256().hex(), expected: b"abd".sha256().hex()})?
  let log = fp"{dir}/log"
  log.write(f"{partition}\n{failed}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_medium_fault(log, target)
  for offset in [512, 3584] {
    let _ = bytes.write_at(target, offset, b"EFI PART", create: false)?
    assert proof.installer_check_medium_fault(log, target) is Err(_)
    target.write(intact)
  }
  let _ = bytes.write_at(target, 2048, b"z", create: false)?
  assert proof.installer_check_medium_fault(log, target) is Err(_)
  target.write(intact)
  log.write(f"{partition}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_medium_fault(log, target) is Err(_)
  log.write(f"{partition}\n{failed}\nLAPUTA_INSTALLER_CI_OK\n")
  assert proof.installer_check_medium_fault(log, target) is Err(_)
}

test test_disconnect_phase_requires_progress_between_exact_phase_boundaries [error] {
  let detail = {bytes: 0, sha256: "", expected: ""}
  let partition = phase.PhaseReport(.Partition, true, 1, detail)
  let image = phase.PhaseReport(.Image, true, 1, detail)
  let esp = phase.PhaseReport(.Esp, true, 1, detail)
  let grow = phase.PhaseReport(.Grow, true, 1, detail)
  let receipt = phase.PhaseReport(.Receipt, true, 1, detail)
  let state = phase.PhaseReport(.State, true, 1, detail)
  let medium = phase.PhaseReport(.Medium, true, 1, detail)
  let esp_window = [partition, image]
  let grow_window = [partition, image, esp]
  let state_window = [partition, image, esp, grow, receipt]
  let base = qemu.QmpBlockStats(device: "target", node_name: "", rd_bytes: 0, wr_bytes: 100, rd_operations: 0, wr_operations: 3, failed_rd_operations: null, failed_wr_operations: 0)
  let moved = {...base, wr_bytes: 101, wr_operations: 4}
  assert proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, moved)
  assert proof.installer_disconnect_phase_progress(grow_window, [partition, medium, image, esp], .GrowWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(esp_window, grow_window, .GrowWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(grow_window, [partition, image, esp, grow], .GrowWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(grow_window, grow_window, .GrowWrite, base, base)
  assert !proof.installer_disconnect_phase_progress(grow_window, grow_window, .GrowWrite, base, {...moved, failed_wr_operations: null})
  assert !proof.installer_disconnect_phase_progress(grow_window, grow_window, .GrowWrite, base, {...moved, device: "installer"})
  assert proof.installer_disconnect_phase_progress(state_window, [partition, medium, image, esp, grow, receipt], .StateWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress([partition], esp_window, .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(esp_window, [partition, image, esp], .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(state_window, [partition, image, esp, grow, receipt, state], .StateWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(state_window, state_window, .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .Copy, base, moved)
  assert !proof.installer_disconnect_phase_progress([image, partition], [image, partition], .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress([partition, image, image], [partition, image, image], .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress([partition, {...image, ok: false}], esp_window, .EspWrite, base, moved)
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, base)
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, {...moved, wr_operations: 3})
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, {...moved, wr_bytes: 100})
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, {...moved, device: "installer"})
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, {...base, failed_wr_operations: null}, moved)
  assert !proof.installer_disconnect_phase_progress(esp_window, esp_window, .EspWrite, base, {...moved, failed_wr_operations: 1})
}

test test_live_disconnect_samples_wait_for_complete_reports [error] {
  let detail = {bytes: 0, sha256: "", expected: ""}
  let partition = phase.phase_line(.Partition, .Passed, 1, detail)?
  let image = phase.phase_line(.Image, .Passed, 1, detail)?
  let esp = phase.phase_line(.Esp, .Passed, 1, detail)?
  let complete = f"{partition}\n{image}\n{esp}\n"
  let base = qemu.QmpBlockStats(device: "target", node_name: "", rd_bytes: 0, wr_bytes: 100, rd_operations: 0, wr_operations: 3, failed_rd_operations: null, failed_wr_operations: 0)
  let moved = {...base, wr_bytes: 101, wr_operations: 4}
  assert proof.installer_disconnect_live_progress(complete, complete, .GrowWrite, base, moved)? == true
  for fragment in ["LAPUTA_INSTA", "LAPUTA_INSTALL_PHASE {\"phase\":\"grow\""] {
    let partial = f"{complete}{fragment}"
    assert proof.installer_disconnect_live_progress(partial, complete, .GrowWrite, base, moved)? == null
    assert proof.installer_disconnect_live_progress(complete, partial, .GrowWrite, base, moved)? == null
  }
  let malformed = f"{complete}LAPUTA_INSTALL_PHASE {{bad}}\n"
  assert proof.installer_disconnect_live_progress(malformed, complete, .GrowWrite, base, moved) is Err(_)
  assert proof.installer_disconnect_live_progress(complete, malformed, .GrowWrite, base, moved) is Err(_)
  assert proof.installer_disconnect_live_progress(complete, f"{malformed}LAPUTA_INST", .GrowWrite, base, moved) is Err(_)
}

test test_disconnect_phase_requires_exact_failure_and_partition_write [fs, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "disconnect-phases")?
  let log = fp"{dir}/installer.log"
  let detail = {bytes: 0, sha256: "", expected: ""}
  let partition = phase.phase_line(.Partition, .Passed, 1, detail)?
  let image = phase.phase_line(.Image, .Passed, 1, detail)?
  let esp = phase.phase_line(.Esp, .Passed, 1, detail)?
  let grow = phase.phase_line(.Grow, .Passed, 1, detail)?
  let receipt = phase.phase_line(.Receipt, .Passed, 1, detail)?
  let state = phase.phase_line(.State, .Passed, 1, detail)?
  let range = disk_layout.Extent(start: 2048, end: 4095)
  let good = "[ 1.0] I/O error, dev vdb, sector 2048 op 0x1:(WRITE) flags 0x8800"
  let esp_window = f"{partition}\n{image}\n"
  let grow_window = f"{esp_window}{esp}\n"
  let state_window = f"{esp_window}{esp}\n{grow}\n{receipt}\n"
  log.write(f"{esp_window}{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_disconnect_phase_log(log, .EspWrite, range)
  log.write(f"{grow_window}{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_disconnect_phase_log(log, .GrowWrite, range)
  log.write(f"{esp_window}{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .GrowWrite, range) is Err(_)
  log.write(f"{grow_window}{grow}\n{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .GrowWrite, range) is Err(_)
  log.write(f"{grow_window}I/O error, dev vdb, sector 4096 op 0x1:(WRITE)\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .GrowWrite, range) is Err(_)
  log.write(f"{state_window}{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_disconnect_phase_log(log, .StateWrite, range)
  log.write(f"{esp_window}I/O error, dev vdb, sector 4095 op 0x1:(WRITE)\nLAPUTA_INSTALLER_CI_FAILED\n")
  proof.installer_check_disconnect_phase_log(log, .EspWrite, range)
  for wrong in [
    "I/O error, dev vda, sector 2048 op 0x1:(WRITE) flags 0x0",
    "I/O error, dev vdb, sector 2047 op 0x1:(WRITE) flags 0x0",
    "I/O error, dev vdb, sector 4096 op 0x1:(WRITE) flags 0x0",
    "I/O error, dev vdb, sector 2048 op 0x0:(READ) flags 0x0",
    "I/O error, dev vdb, sector 2048 op 0x1:(WRITE)extra",
    "I/O error, dev vdb, sector +2048 op 0x1:(WRITE)",
    "I/O error, dev vdb, sector 0 op 0x1:(WRITE) flags 0x0",
  ] {
    log.write(f"{esp_window}{wrong}\nLAPUTA_INSTALLER_CI_FAILED\n")
    assert proof.installer_check_disconnect_phase_log(log, .EspWrite, range) is Err(_)
  }
  for marker in ["prefix LAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_FAILED_EXTRA", "LAPUTA_INSTALLER_CI_FAILED\nLAPUTA_INSTALLER_CI_FAILED", "LAPUTA_INSTALLER_CI_FAILED\nLAPUTA_INSTALLER_CI_OK"] {
    log.write(f"{esp_window}{good}\n{marker}\n")
    assert proof.installer_check_disconnect_phase_log(log, .EspWrite, range) is Err(_)
  }
  log.write(f"{partition}\n{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .EspWrite, range) is Err(_)
  log.write(f"{esp_window}{esp}\n{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .EspWrite, range) is Err(_)
  log.write(f"{state_window}{state}\n{good}\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .StateWrite, range) is Err(_)
  log.write(f"{esp_window}{good}\nKernel panic\nLAPUTA_INSTALLER_CI_FAILED\n")
  assert proof.installer_check_disconnect_phase_log(log, .EspWrite, range) is Err(_)
}

test test_reconstruction_cut_requires_writes_within_its_boundaries [error] {
  let start = phase.phase_reconstruction_start
  let end = phase.phase_root_copy_start
  let base = qemu.QmpBlockStats(device: "target", node_name: "", rd_bytes: 0, wr_bytes: 100, rd_operations: 0, wr_operations: 3, failed_rd_operations: null, failed_wr_operations: 0)
  let moved = {...base, wr_bytes: 101, wr_operations: 4}
  assert proof.installer_reconstruction_progress(start, start, base, moved)
  assert !proof.installer_reconstruction_progress("", start, base, moved)
  assert !proof.installer_reconstruction_progress(start, end, base, moved)
  assert !proof.installer_reconstruction_progress(start, f"{start} {end}", base, moved)
  assert !proof.installer_reconstruction_progress(start, start, base, base)
  assert !proof.installer_reconstruction_progress(start, start, base, {...moved, failed_wr_operations: null})
  assert !proof.installer_reconstruction_progress(start, start, base, {...moved, device: "installer"})
  let medium = phase.phase_line(.Medium, .Passed, 1, {bytes: 0, sha256: "", expected: ""})?
  assert !proof.installer_reconstruction_progress(start, f"{start} {medium}", base, moved)
}
