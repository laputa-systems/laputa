##! Maintained Tinyland XTTY desktop with the OxiSH SSH service, firewall and network stack.
use profiles.qemu-xtty as xtty
use system.types

## Keep the desktop closure and add the maintained service roots required by OxiSH.
export let profile: types.SystemProfile = {
  ...xtty.profile,
  name: "qemu-maintained-xtty",
  package_roots: [
    @xtty.profile.package_roots,
    "oxish",
    "crabtables",
    "laputa-net",
    "laputa-net-ipv6",
    "mesa-aurora",
  ],
  development: false,
}
