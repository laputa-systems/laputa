##! Minimal headless system for serial-login qualification.
use system.types

## Direct package roots for an operator login over a serial console: the baselayout accounts and init, the XSH seed with its login core, xinit as PID 1, and the filesystem tools the persistent-state machinery uses. Dependencies are resolved by PM.
export let profile: types.SystemProfile = types.SystemProfile(
  name: "qemu-serial",
  package_roots: [
    "baselayout",
    "xsh",
    "xinit",
    "e2fsprogs",
    "xfsprogs",
  ],
  kernel_package: "linux",
  kernel_path: p"boot/vmlinuz",
  qemu_smp: 2,
  qemu_memory: "1536M",
  qemu_width: 1280,
  qemu_height: 800,
  forbidden_packages: [
    "llvm-toolchain",
    "pkgconf",
    "cmake",
    "gluon",
    "m4",
    "flex",
    "bison",
    "dbus",
    "systemd",
    "python",
  ],
  forbidden_sonames: ["libLLVM", "libclang", "libpython"],
  proof: {
    cmdline_flag: "LAPUTA_SERIAL_PROOF_FLAG",
    ready_marker: "LAPUTA_SERIAL_PROOF_READY",
    success_marker: "LAPUTA_SERIAL_PROOF_OK",
    failure_marker: "LAPUTA_SERIAL_PROOF_FAILED",
    input_mode: .ProofReboot,
  },
  qemu_gpu: .Virtio2d,
  qemu_audio: .NoAudio,
  development: false,
)
