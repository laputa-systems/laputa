use installer.phase
use system.installer_proof as proof
use system.qemu
use vmlib.vm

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
