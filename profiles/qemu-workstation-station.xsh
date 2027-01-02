##! Experimental: the Workstation with the native Wi-Fi station in place of wpa_supplicant. Only its own drill and census build it.
use profiles.qemu-workstation as workstation
use system.types

# The station and its control client replace these.
const replaced = ["wpa_supplicant"]

## The Workstation, whose overlay `system.profile.prepare_overlay` puts under the one of this profile.
export let profile: types.SystemProfile = {
  ...workstation.profile,
  name: "qemu-workstation-station",
  package_roots: [name for name in workstation.profile.package_roots if name not in replaced],
  forbidden_packages: [@workstation.profile.forbidden_packages, @replaced],
}
