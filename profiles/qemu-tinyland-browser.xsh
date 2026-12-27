##! Laputa kiosk profile: the canonical Tinyland desktop closure plus the
##! released Chromium browser, the desktop sound, the packaged fonts and the pointer pictures.
use profiles.qemu-tinyland-ghostty as tinyland
use system.types

## The browser profile at the canonical Tinyland desktop closure.
export let profile: types.SystemProfile = {
  ...tinyland.profile,
  name: "qemu-tinyland-browser",
  package_roots: [
    @tinyland.profile.package_roots,
    "chromium",
    "laputa-audio",
    "font-ttf-dejavu-sans",
    "font-ttf-hack",
    "cursor-theme-hackneyed",
  ],
  qemu_memory: "4096M",
  forbidden_sonames: [
    "libLLVM",
    "libclang",
    "libpython",
    "libgtk",
    "libglib",
    "libX11",
    "libxcb",
    "libdbus",
    "libpango",
    "libpipewire",
    "libpulse",
    "libwlroots",
    "libinput",
    "libsystemd",
  ],
  proof: {
    cmdline_flag: "LAPUTA_QEMU_TINYLAND_BROWSER_PROOF",
    ready_marker: "LAPUTA_TINYLAND_BROWSER_PROOF_READY",
    success_marker: "LAPUTA_TINYLAND_BROWSER_PROOF_OK",
    failure_marker: "LAPUTA_TINYLAND_BROWSER_PROOF_FAILED",
    input_mode: .ProofBrowser,
  },
  qemu_audio: .VirtioSnd,
}
