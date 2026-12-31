##! The Laputa Workstation: the desktop and browser profile plus the Developer closure, with Tinyland managing windows.
use profiles.qemu-developer as developer
use profiles.qemu-tinyland-browser as desktop
use system.types

# What the kiosk profiles forbid and the Developer closure is made of.
const build_tools = ["llvm-toolchain", "pkgconf", "cmake", "gluon", "m4", "flex", "bison"]

# What the person at the desk types and neither composed profile needs.
const interactive_tools = ["e", "fastermod", "fz", "gh", "tinyland-launcher", "tmux"]

# Wi-Fi. The services of the interface wlan0 sleep while there is none.
const wireless = ["wpa_supplicant"]

# What /etc/localtime, which the installer links to the chosen zone, points into.
const time_zones = ["tzdata"]

# The encrypted mesh node and the firewall whose narrow rules admit it.
const mesh = ["xnet", "crabtables"]

## The one system the Workstation campaign builds on. Its package roots are those of the two profiles it composes and the interactive tools.
export let profile: types.SystemProfile = {
  ...desktop.profile,
  name: "qemu-workstation",
  package_roots: [
    @[if name == "ghostty-custom" { "xtty" } else { name } for name in desktop.profile.package_roots],
    @[name for name in developer.profile.package_roots if name not in desktop.profile.package_roots],
    @interactive_tools,
    @wireless,
    @time_zones,
    @mesh,
  ],
  qemu_smp: developer.profile.qemu_smp,
  forbidden_packages: [
    "ghostty-custom",
    @[name for name in desktop.profile.forbidden_packages if name not in build_tools],
    @[name for name in developer.profile.forbidden_packages if name not in desktop.profile.forbidden_packages],
  ],
  forbidden_sonames: [name for name in desktop.profile.forbidden_sonames if name != "libclang"],
  proof: {
    cmdline_flag: "LAPUTA_WORKSTATION_PROOF",
    ready_marker: "LAPUTA_WORKSTATION_READY",
    success_marker: "LAPUTA_WORKSTATION_OK",
    failure_marker: "LAPUTA_WORKSTATION_FAILED",
    input_mode: .ProofModifiers,
  },
}
