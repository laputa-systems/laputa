##! Tinyland and Ghostty for hosts with a 2D virtio scanout and no virgl.
use profiles.qemu-tinyland-ghostty as kiosk
use system.types

## Preserve the kiosk's terminal fonts and device mediation without a media player.
export let profile: types.SystemProfile = {
  ...kiosk.profile,
  name: "qemu-tinyland-terminal",
  package_roots: [name for name in kiosk.profile.package_roots if name not in ["play", "ffmpeg"]].push("font-ttf-dejavu-sans"),
  forbidden_packages: [@kiosk.profile.forbidden_packages, "play", "chromium"],
  qemu_gpu: .Virtio2d,
  proof: {
    cmdline_flag: "LAPUTA_QEMU_TINYLAND_TERMINAL_PROOF",
    ready_marker: "LAPUTA_TINYLAND_TERMINAL_PROOF_READY",
    success_marker: "LAPUTA_TINYLAND_TERMINAL_PROOF_OK",
    failure_marker: "LAPUTA_TINYLAND_TERMINAL_PROOF_FAILED",
    input_mode: .ProofModifiers,
  },
}
