use system.qemu
use vmlib.vm

test test_usb_sata_install_and_reboot [error] {
  let config: vm.QemuConfig = {qemu: p"/usr/bin/qemu-system-x86_64", target: {arch: "x86_64", qemu_name: "qemu-system-x86_64", machine: "pc", machine_args: [], cpu: "host", console: "ttyS0", block_device: "virtio-blk-pci"}}
  let firmware: vm.Firmware = {code: p"/firmware/code", vars: p"/firmware/vars"}
  let install = qemu.qemu_usb_sata_installer_argv(config, firmware, "LAPUTA_TEST=1", p"/work/install.iso", p"/work/target.raw", qemu.SerialFile(p"/work/install.log"), p"/work/qmp")?
  assert install == [
    "/usr/bin/qemu-system-x86_64", "-M", "q35,accel=tcg", "-cpu", "Broadwell-v2", "-smp", "2", "-m", "4096",
    "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=/firmware/code",
    "-drive", "if=pflash,format=raw,unit=1,snapshot=on,file=/firmware/vars",
    "-smbios", "type=11,value=laputa.cmdline-extra=LAPUTA_TEST=1",
    "-nic", "none", "-no-reboot", "-device", "qemu-xhci,id=usb",
    "-drive", "if=none,id=installer,format=raw,readonly=on,file=/work/install.iso",
    "-device", "usb-storage,drive=installer,bootindex=0",
    "-drive", "if=none,id=target,format=raw,file=/work/target.raw",
    "-device", "ide-hd,drive=target,bus=ide.0", "-qmp", "unix:/work/qmp,server,nowait",
    "-display", "none", "-serial", "file:/work/install.log", "-monitor", "none",
  ]
  assert "q35,accel=tcg" in install and "Broadwell-v2" in install and "4096" in install
  assert "if=none,id=installer,format=raw,readonly=on,file=/work/install.iso" in install
  assert "usb-storage,drive=installer,bootindex=0" in install
  assert "if=none,id=target,format=raw,file=/work/target.raw" in install
  assert "ide-hd,drive=target,bus=ide.0" in install
  assert "-nic" in install and "none" in install and "-netdev" not in install and "-kernel" not in install
  let reboot = qemu.qemu_sata_reboot_argv(config, firmware, p"/work/target.raw", qemu.SerialFile(p"/work/boot.log"), p"/work/qmp")?
  assert reboot == [
    "/usr/bin/qemu-system-x86_64", "-M", "q35,accel=tcg", "-cpu", "Broadwell-v2", "-smp", "2", "-m", "4096",
    "-drive", "if=pflash,format=raw,unit=0,readonly=on,file=/firmware/code",
    "-drive", "if=pflash,format=raw,unit=1,snapshot=on,file=/firmware/vars",
    "-smbios", "type=11,value=laputa.cmdline-extra=", "-nic", "none", "-no-reboot",
    "-drive", "if=none,id=target,format=raw,snapshot=on,file=/work/target.raw",
    "-device", "ide-hd,drive=target,bus=ide.0,bootindex=0", "-qmp", "unix:/work/qmp,server,nowait",
    "-display", "none", "-serial", "file:/work/boot.log", "-monitor", "none",
  ]
  assert "if=none,id=target,format=raw,snapshot=on,file=/work/target.raw" in reboot
  assert "ide-hd,drive=target,bus=ide.0,bootindex=0" in reboot
  assert "-nic" in reboot and "none" in reboot and "-netdev" not in reboot and "-kernel" not in reboot
  assert "usb-storage,drive=installer,bootindex=0" not in reboot
  assert qemu.qemu_usb_sata_installer_argv(config, firmware, "", p"/work/same", p"/work/same", qemu.SerialStdio, p"/work/qmp") is Err(_)
  assert qemu.qemu_usb_sata_installer_argv(config, firmware, "", p"/work/a,b", p"/work/target", qemu.SerialStdio, p"/work/qmp") is Err(_)
  assert qemu.qemu_sata_reboot_argv({...config, target: {...config.target, arch: "aarch64"}}, firmware, p"/work/target", qemu.SerialStdio, p"/work/qmp") is Err(_)
}
