##! The Tinyland terminal desktop with the combined Crabc browser and software rendering.
use profiles.qemu-tinyland-terminal as desktop
use system.types

## Opt-in x86-64 desktop qualification. Keep Chromium out of this closure.
export let profile: types.SystemProfile = {
  ...desktop.profile,
  name: "qemu-tinyland-manganese",
  package_roots: [@desktop.profile.package_roots, "manganese"],
  qemu_memory: "2048M",
  qemu_audio: .VirtioSnd,
  proof: {
    cmdline_flag: "LAPUTA_QEMU_TINYLAND_MANGANESE_PROOF",
    ready_marker: "LAPUTA_TINYLAND_MANGANESE_PROOF_READY",
    success_marker: "LAPUTA_TINYLAND_MANGANESE_PROOF_OK",
    failure_marker: "LAPUTA_TINYLAND_MANGANESE_PROOF_FAILED",
    input_mode: .ProofAddress,
  },
}
