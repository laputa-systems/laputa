##! The Linux x86_64 Developer profile: the compiler, Git, jaq and Buildlib closure that builds and tests XSH inside the guest.
use system.types

## Runtime packages for a serial-only guest. The guest has the network service but no SSH and no state disk; its writable work disk is a host drill input, or the home directory of an installed disk.
export let profile: types.SystemProfile = types.SystemProfile(
  name: "qemu-developer",
  package_roots: [
    "baselayout",
    "ca-certificates",
    "xsh",
    "laputa-pm",
    "xinit",
    "e2fsprogs",
    "xfsprogs",
    "laputa-efi-stub",
    "laputa-net",
    "build-essential-native",
    "rust-nightly",
    "git",
    "epsh",
    "gzip",
    "jaq",
    "make",
    "buildlib",
  ],
  kernel_package: "linux",
  kernel_path: p"boot/vmlinuz",
  qemu_smp: 4,
  qemu_memory: "12G",
  qemu_width: 640,
  qemu_height: 480,
  forbidden_packages: ["python", "uv", "nodejs", "lean", "zig"],
  forbidden_sonames: ["libpython"],
  proof: {
    cmdline_flag: "LAPUTA_DEVELOPER_PROOF",
    ready_marker: "LAPUTA_DEVELOPER_READY",
    success_marker: "LAPUTA_DEVELOPER_OK",
    failure_marker: "LAPUTA_DEVELOPER_FAILED",
    input_mode: .ProofPlain,
  },
  qemu_gpu: .Virtio2d,
  qemu_audio: .NoAudio,
  development: true,
)
