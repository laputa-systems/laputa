##! Experimental Tinyland desktop with XTTY on a software scanout.
use profiles.qemu-tinyland-terminal as terminal
use system.types

## Keep the same unprivileged session, keyboard and multilingual framebuffer proof.
export let profile: types.SystemProfile = {
  ...terminal.profile,
  name: "qemu-xtty",
  package_roots: [if name == "ghostty-custom" { "xtty" } else { name } for name in terminal.profile.package_roots],
  forbidden_packages: [@terminal.profile.forbidden_packages, "ghostty-custom"],
  proof: {...terminal.profile.proof, cmdline_flag: "LAPUTA_QEMU_XTTY_PROOF"},
}
