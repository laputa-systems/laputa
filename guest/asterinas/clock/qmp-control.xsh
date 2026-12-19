use vmlib.vm

cli main(socket: Path, control: Str) [fs, process, net, time, error] {
  guard control == "stop" or control == "cont" else { fail f"unknown QEMU control {control}" }
  vm.qemu_control(socket, if control == "stop" { vm.QemuStop } else { vm.QemuContinue })
}
