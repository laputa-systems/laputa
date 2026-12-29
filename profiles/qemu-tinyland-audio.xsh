##! The desktop sound profile: the canonical Tinyland closure plus Laputa's sound routing, on an emulated laptop sound card.
use profiles.qemu-tinyland-ghostty as tinyland
use system.types

## The canonical closure with laputa-audio, and a player and a recorder of alsa-lib. tests/integration/audio_guest.xsh drives its proof.
export let profile: types.SystemProfile = {
  ...tinyland.profile,
  name: "qemu-tinyland-audio",
  package_roots: [@tinyland.profile.package_roots, "laputa-audio-native", "alsa-utils-minimal"],
  proof: {
    cmdline_flag: "LAPUTA_AUDIO_PROOF",
    ready_marker: "LAPUTA_AUDIO_READY",
    success_marker: "LAPUTA_AUDIO_OK",
    failure_marker: "LAPUTA_AUDIO_FAILED",
    input_mode: .ProofPlain,
  },
  qemu_audio: .VirtioSnd,
}
