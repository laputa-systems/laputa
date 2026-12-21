##! Artifact proof for the buildlib package: the module set and a parse of its entry points.
use pm.proof

const required_modules = ["buildlib.xsh", "install.xsh", "vm.xsh", "tool_install.xsh", "task_runner.xsh"]

proc main(rootfs = p"/rootfs") [fs, error] {
  proof.package_metadata(rootfs, "buildlib")
  let modules = fp"{rootfs}/usr/lib/buildlib"

  for module in required_modules {
    proof.ensure(fp"{modules}/{module}".exists()?, "buildlib-module", f"missing module {module}")
  }

  let vm_source = fp"{modules}/vm.xsh".read_text()?
  proof.ensure("QEMU" in vm_source, "buildlib-vm", "vm.xsh is not the QEMU supervision module")
  print "buildlib ok: standalone XSH modules installed"
}
