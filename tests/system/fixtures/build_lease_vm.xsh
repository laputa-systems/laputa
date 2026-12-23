use system.build
use system.qemu
use system.types
use vmlib.vm

let output_root = fp"{args[0]}"
let build_dir = fp"{args[1]}"
let qemu_path = fp"{args[2]}"
let config: vm.QemuConfig = {qemu: qemu_path, target: vm.qemu_target("Linux", "x86_64")?}
let profile: types.SystemProfile = {
  name: "qemu-fixture",
  package_roots: ["baselayout"],
  kernel_package: "linux",
  kernel_path: p"boot/vmlinuz",
  qemu_smp: 2,
  qemu_memory: "1536M",
  qemu_width: 1280,
  qemu_height: 800,
  forbidden_packages: [],
  forbidden_sonames: [],
  proof: {
    cmdline_flag: "LAPUTA_QEMU_FIXTURE_PROOF",
    ready_marker: "LAPUTA_QEMU_FIXTURE_PROOF_READY",
    success_marker: "LAPUTA_QEMU_FIXTURE_PROOF_OK",
    failure_marker: "LAPUTA_QEMU_FIXTURE_PROOF_FAILED",
    input_mode: types.ProofPlain,
  },
  qemu_gpu: types.Virtio2d,
  qemu_audio: types.NoAudio,
  development: true,
}
let outputs = {...build.outputs(output_root), disk: fp"{build_dir}/disk.img", kernel: fp"{build_dir}/vmlinuz"}
let _ = qemu.run_until_ready(config, profile, outputs, 30)?
