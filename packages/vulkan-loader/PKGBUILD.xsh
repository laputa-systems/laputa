##! Package recipe metadata and build operations.
use pm.native_build
use pm.util as pm_util
use vmlib.c_build as make

## Package recipe export.
export const name = "vulkan-loader"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Package recipe export.
export const ver = "1.4.363.0"

## Package recipe export.
export const rel = "2"

## Package recipe export.
export const deps = ["musl"]

## Package recipe export.
export const mkdeps_host = ["llvm-toolchain", "vulkan-headers"]

## Package recipe export.
export const upstream_sources = [
  {
    source: p"https://github.com/KhronosGroup/Vulkan-Loader/archive/refs/tags/vulkan-sdk-VERSION.tar.gz",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "all",
        sha256: "941eff558fc74f248745fb7df367640cf89a8457f216dae498a74ae14b6ba6f7",
      },
    ],
  },
  {
    source: p"repository/pm/native_build.xsh => laputa-native-build.xsh",
    kind: "auto",
    architectures: ["all"],
    checksums: [{arch: "all", sha256: "SKIP"}],
  },
]

## Package recipe export.
export const filetree = [
  {path: p"usr/lib/cmake/VulkanLoader", kind: "tree"},
  {path: p"usr/lib/libvulkan.so", kind: "symlink"},
  {path: p"usr/lib/libvulkan.so.1", kind: "symlink"},
  {path: p"usr/lib/libvulkan.so.1.4.363", kind: "binary"},
  {path: p"usr/lib/pkgconfig/vulkan.pc", kind: "file"},
]

# Upstream loader/CMakeLists.txt NORMAL_LOADER_SRCS and OPT_LOADER_SRCS.
# vk_loader_extensions.c is included by loader.c, not a separate object.
const loader_sources = [
  p"loader/allocation.c", p"loader/cJSON.c", p"loader/debug_utils.c", p"loader/extension_manual.c",
  p"loader/loader_environment.c", p"loader/gpa_helper.c", p"loader/loader.c", p"loader/log.c",
  p"loader/loader_json.c", p"loader/settings.c", p"loader/terminator.c", p"loader/trampoline.c",
  p"loader/unknown_function_handling.c", p"loader/wsi.c", p"loader/loader_linux.c",
  p"loader/dev_ext_trampoline.c", p"loader/phys_dev_ext.c",
]

const offset_names = [
  "VULKAN_LOADER_ERROR_BIT", "PTR_SIZE", "CHAR_PTR_SIZE", "FUNCTION_OFFSET_INSTANCE",
  "PHYS_DEV_OFFSET_INST_DISPATCH", "PHYS_DEV_OFFSET_PHYS_DEV_TRAMP", "ICD_TERM_OFFSET_PHYS_DEV_TERM",
  "PHYS_DEV_OFFSET_PHYS_DEV_TERM", "INSTANCE_OFFSET_ICD_TERM", "DISPATCH_OFFSET_ICD_TERM",
  "EXT_OFFSET_DEVICE_DISPATCH",
]

# Compile upstream's offsetof probes for the target, never execute target code.
# This is the GAS path in scripts/parse_asm_values.py, with all values required
# exactly once so a changed upstream probe cannot silently break dispatch.
proc write_offsets(cc: Path, triple: Str, arch: Str, flags: List[Str]) {
  let intermediate = p"obj/asm_offset.s"
  run $cc "-target" $triple "-S" @flags "-O0" "loader/asm_offset.c" "-o" $intermediate
  let text = intermediate.read_text()?
  var output = if arch == "x86_64" { ".set X86_64, 1\n" } else { ".set AARCH_64, 1\n" }
  for offset_name in offset_names {
    let pattern = regex.compile(f"# {offset_name} = ([0-9]+)")?
    let values = collect {
      for line in text.lines() {
        let matches = pattern.captures(line)
        yield matches[1] when matches.len() == 2
      }
    }
    if values.len() != 1 {
      fail f"expected one target assembly offset {offset_name}, found {values.len()}"
    }
    output += f".set {offset_name}, {values[0]}\n"
  }
  p"obj/gen_defines.asm".write(output)
}

# Vulkan::Loader consumers rely on the Release soname and version queries.
proc install_metadata(dest: Path) {
  let cmake_dir = fp"{dest}/usr/lib/cmake/VulkanLoader"
  cmake_dir.mkdir()
  fp"{cmake_dir}/VulkanLoaderConfig.cmake".write(r"""
    if(NOT TARGET Vulkan::Loader)
      get_filename_component(_vulkan_prefix "${CMAKE_CURRENT_LIST_DIR}/../../.." ABSOLUTE)
      add_library(Vulkan::Loader SHARED IMPORTED)
      include("${CMAKE_CURRENT_LIST_DIR}/VulkanLoaderConfig-release.cmake")
      unset(_vulkan_prefix)
    endif()
    """)
  fp"{cmake_dir}/VulkanLoaderConfig-release.cmake".write(r"""
    set_property(TARGET Vulkan::Loader APPEND PROPERTY IMPORTED_CONFIGURATIONS RELEASE)
    set_target_properties(Vulkan::Loader PROPERTIES
      IMPORTED_LOCATION_RELEASE "${_vulkan_prefix}/lib/libvulkan.so.1.4.363"
      IMPORTED_SONAME_RELEASE "libvulkan.so.1")
    if(NOT EXISTS "${_vulkan_prefix}/lib/libvulkan.so.1.4.363")
      message(FATAL_ERROR "Vulkan::Loader library is missing")
    endif()
    """)
  native_build.install_version(fp"{cmake_dir}/VulkanLoaderConfigVersion.cmake", native_build.vulkan_version(ver), .SameMajor)
  let pc_dir = fp"{dest}/usr/lib/pkgconfig"
  pc_dir.mkdir()
  let pc = p"loader/vulkan.pc.in".read_text()?
    .replace("@CMAKE_INSTALL_PREFIX@", with: "/usr")
    .replace("@CMAKE_INSTALL_LIBDIR_PC@", with: "lib")
    .replace("@CMAKE_INSTALL_INCLUDEDIR_PC@", with: "include")
    .replace("@VULKAN_LOADER_VERSION@", with: native_build.vulkan_version(ver))
    .replace("@VULKAN_LIB_SUFFIX@", with: "")
  fp"{pc_dir}/vulkan.pc".write(pc)
}

## Wayland only; use Vulkan-Headers directly. Preserve the upstream GAS
## trampolines so unknown device and physical-device extensions still work.
export proc build(dest: Path) [fs, process, env, error] {
  let cc = process.which("cc")?
  let arch = pm_util.target_arch()?
  if arch != "x86_64" and arch != "aarch64" {
    fail f"unsupported Vulkan loader architecture: {arch}"
  }
  let triple = f"{arch}-linux-musl"
  var flags = [
    "-std=c99", "-O3", "-DNDEBUG", "-fvisibility=hidden", "-Wall", "-Wextra",
    "-Wno-missing-field-initializers", "-fno-strict-aliasing", "-Wpointer-arith",
    "-D_GNU_SOURCE", "-DHAVE_ALLOCA_H", "-DHAVE_SECURE_GETENV", "-DHAVE_REALPATH",
    "-DLOADER_ENABLE_LINUX_SORT", "-DUNKNOWN_FUNCTIONS_SUPPORTED", "-DVK_ENABLE_BETA_EXTENSIONS",
    "-DVK_USE_PLATFORM_WAYLAND_KHR", "-DFALLBACK_CONFIG_DIRS=\"/etc/xdg\"",
    "-DFALLBACK_DATA_DIRS=\"/usr/local/share:/usr/share\"", "-DSYSCONFDIR=\"/etc\"",
    "-Iloader", "-Iloader/generated", "-Iobj",
  ]
  var asm_flags = ["-Iobj"]
  if arch == "x86_64" {
    # The pinned Clang resource headers provide cet.h, as detected by upstream.
    flags += ["-DHAVE_CET_H"]
    asm_flags += ["-DHAVE_CET_H"]
  }
  p"obj".mkdir()
  write_offsets(cc, triple, arch, flags)
  let objects = make.compile_lo_tasks(cc, triple, flags, [], [], p".", loader_sources, p"obj/loader")
  let asm_source = if arch == "x86_64" { p"loader/unknown_ext_chain_gas_x86.S" } else { p"loader/unknown_ext_chain_gas_aarch.S" }
  let assembly = make.compile_asm_lo_task(cc, triple, asm_flags, asm_source, p"obj/loader/unknown_ext_chain.lo")
  let library = p"obj/libvulkan.so.1.4.363"
  let all_objects = [@objects.objects, @assembly.outputs]
  let link = make.link_shared_task(cc, triple, all_objects, "libvulkan.so.1", [], library, [@objects.deps, assembly.name])
  # Link libraries after objects, as upstream does, even under --as-needed.
  let link_argv = [cc, "-target", triple, "-shared", "-Wl,-soname,libvulkan.so.1", "-Wl,-z,relro,-z,now", @all_objects, "-ldl", "-lm", "-o", library]
  # Clang preprocesses .S through a temporary file. Keep it inside the confined build tree.
  let work = fs.cwd()?
  env ({TMPDIR: fp"{work}/obj".display()}) {
    make.run_tasks([@objects.tasks, assembly, {...link, argv: link_argv}], make.jobs()?)
  }
  let libdir = fp"{dest}/usr/lib"
  libdir.mkdir()
  fs.install(library, fp"{libdir}/libvulkan.so.1.4.363", 0o755, parents: true, overwrite: true)
  fp"{libdir}/libvulkan.so.1".symlink(to: p"libvulkan.so.1.4.363")
  fp"{libdir}/libvulkan.so".symlink(to: p"libvulkan.so.1")
  install_metadata(dest)
}
