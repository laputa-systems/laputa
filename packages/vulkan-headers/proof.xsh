##! XSH module `proof` package and build operations.
use pm.proof

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "vulkan-headers")
  let header = fp"{root}/usr/include/vulkan/vulkan_core.h".read_text()?
  proof.ensure(
    "#define VK_HEADER_VERSION 363\n" in header,
    "vulkan-header-version",
    "vulkan_core.h does not declare VK_HEADER_VERSION 363",
  )
  proof.ensure(
    fp"{root}/usr/include/vulkan/vulkan_wayland.h".exists()?,
    "vulkan-wayland-header",
    "vulkan_wayland.h is missing",
  )
  let dir = fp"{root}/usr/share/cmake/VulkanHeaders"
  let config = fp"{dir}/VulkanHeadersConfigVersion.cmake".read_text()?
  proof.ensure(
    "set(PACKAGE_VERSION \"1.4.363\")" in config,
    "vulkan-headers-cmake-version",
    "VulkanHeadersConfigVersion.cmake does not report 1.4.363",
  )
  let targets = fp"{dir}/VulkanHeadersConfig.cmake".read_text()?
  proof.ensure(
    "add_library(Vulkan::Headers INTERFACE IMPORTED)" in targets and "INTERFACE_INCLUDE_DIRECTORIES" in targets,
    "vulkan-headers-target",
    "missing SDK include target",
  )
  for path in ["usr/include/vk_video/vulkan_video_codecs_common.h", "usr/share/vulkan/registry/vk.xml"] {
    proof.ensure(fp"{root}/{path}".is_file()?, "vulkan-headers-data", f"missing {path}")
  }
  print "vulkan-headers ok: 1.4.363 headers and CMake package"
}
