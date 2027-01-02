##! Opt-in Mesa-free Tinyland and XTTY reference, with the launcher clients.
use profiles.qemu-xtty as xtty
use system.types

## Keep the existing 2D terminal proof and add the launcher runtime.
export let profile: types.SystemProfile = {
  ...xtty.profile,
  name: "qemu-tinyland-2d",
  package_roots: [@xtty.profile.package_roots, "tinyland-launcher"],
  forbidden_packages: [@xtty.profile.forbidden_packages, "mesa", "mesa-venus", "mesa-aurora", "llvm-static"],
  forbidden_sonames: [@xtty.profile.forbidden_sonames, "libEGL", "libGLESv1_CM", "libGLESv2", "libgbm", "libgallium", "libvulkan_lvp", "libvulkan_virtio", "lvp_icd.json", "virtio_icd.json", "dri_gbm.so"],
  proof: {...xtty.profile.proof, cmdline_flag: "LAPUTA_QEMU_TINYLAND_2D_PROOF"},
}
