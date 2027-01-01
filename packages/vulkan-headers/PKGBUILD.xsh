##! Package recipe metadata and build operations.
## Package recipe export.
export const name = "vulkan-headers"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1.4.363.0"

## Package recipe export.
export const rel = "2"

## Package recipe export.
export const deps: List[Str] = []

## Package recipe export.
export const mkdeps_host: List[Str] = []

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://github.com/KhronosGroup/Vulkan-Headers/archive/refs/tags/vulkan-sdk-VERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "4a078be12bef21cfebc09d878b77a63cff9d68f899254a0b00d0e37ef73e7f7e",
      },
    ],
  },
]

## Package recipe export.
export const filetree = [
  {path: p"usr/include/vk_video", kind: "tree"},
  {path: p"usr/include/vulkan", kind: "tree"},
  {path: p"usr/share/cmake/VulkanHeaders", kind: "tree"},
  {path: p"usr/share/vulkan/registry", kind: "tree"},
]

## Install the registry with its executable modes and keep the SDK discovery files relocatable.
export proc build(dest: Path) [fs, error] {
  for dir in ["vk_video", "vulkan"] {
    let _ = fs.copy_tree(fp"include/{dir}", fp"{dest}/usr/include/{dir}")?
  }
  let _ = fs.copy_tree(p"registry", fp"{dest}/usr/share/vulkan/registry")?

  let config = fp"{dest}/usr/share/cmake/VulkanHeaders"
  config.mkdir()
  fp"{config}/VulkanHeadersConfig.cmake".write(
    r"""if(NOT TARGET Vulkan::Headers)
  get_filename_component(_vk_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
  add_library(Vulkan::Headers INTERFACE IMPORTED)
  set_property(TARGET Vulkan::Headers PROPERTY INTERFACE_INCLUDE_DIRECTORIES "${_vk_prefix}/include")
  unset(_vk_prefix)
endif()
""",
  )
  let parts = ver.split(".")
  let version = f"{parts[0]}.{parts[1]}.{parts[2]}"
  fp"{config}/VulkanHeadersConfigVersion.cmake".write(
    """set(PACKAGE_VERSION "@version@")
set(PACKAGE_VERSION_COMPATIBLE FALSE)
if(PACKAGE_FIND_VERSION_MAJOR STREQUAL "1" AND NOT PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION)
  if(NOT PACKAGE_FIND_VERSION_RANGE)
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
    if(PACKAGE_FIND_VERSION STREQUAL PACKAGE_VERSION)
      set(PACKAGE_VERSION_EXACT TRUE)
    endif()
  elseif(PACKAGE_FIND_VERSION_RANGE_MAX STREQUAL "INCLUDE")
    if(PACKAGE_FIND_VERSION_MAX_MAJOR STREQUAL "1" AND NOT PACKAGE_FIND_VERSION_MAX VERSION_LESS PACKAGE_VERSION)
      set(PACKAGE_VERSION_COMPATIBLE TRUE)
    endif()
  elseif(NOT PACKAGE_FIND_VERSION_MAX VERSION_GREATER "2" AND PACKAGE_VERSION VERSION_LESS PACKAGE_FIND_VERSION_MAX)
    set(PACKAGE_VERSION_COMPATIBLE TRUE)
  endif()
endif()
""".replace("@version@", with: version),
  )
}
