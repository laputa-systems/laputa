##! LLVM toolchain package definition and build operations.
use pm.util as pm_util

## Package name.
export const name = "llvm-toolchain"

## Explicit payload or metapackage classification.
export const package_kind = "payload"

## Upstream LLVM version.
export const ver = "23.1.5"

## Package release revision.
export const rel = "3"

## Runtime package dependencies.
export const deps = ["musl"]

## Host-side build dependencies.
export let mkdeps_host = []

## The compiler driver wrappers are XSH scripts; they need the `xsh` runner at
## runtime. Build roots get `xsh` from the executor substrate instead.
export const runtime_only_deps = ["xsh"]

## Preserve upstream binaries without stripping.
export const nostrip = true

## Upstream source archives and checksums.
export const upstream_sources = [
  {
    source: p"https://github.com/laputa-systems/llvm-prebuilt-musl/releases/download/llvm-musl-VERSION-dc0d9b9/clang+llvm-VERSION-ARCH-linux-musl.tar.xz => llvm-prebuilt",
    kind: "auto",
    architectures: [
      "all",
    ],
    checksums: [
      {
        arch: "aarch64",
        sha256: "fe0a382993c36a04a505157b59503a7294db97e2ac9923e5630f8b393b78f118",
      },
      {
        arch: "x86_64",
        sha256: "c43f18f143cc17f49814b6c5dda8a1122d17b6bcdff9848b6f77e97b33026dfe",
      },
    ],
  },
]

const filetree_common = [
  {
    path: p"usr",
    kind: "tree",
  },
  {
    path: p"usr/lib/crtbeginS.o",
    kind: "symlink",
  },
  {
    path: p"usr/lib/crtendS.o",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/clang",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/clang++",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/clang-23",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/clang-cl",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/clang-cpp",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/ld.lld",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/ld64.lld",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/lld",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/lld-link",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-ar",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-nm",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-objcopy",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-objdump",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-ranlib",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-readelf",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-readobj",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-size",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-strings",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-strip",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/bin/llvm-symbolizer",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/bin/wasm-ld",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/lib/clang/23/lib/linux/crtbeginS.o",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/lib/clang/23/lib/linux/crtendS.o",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/lib/libLTO.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/lib/libLTO.so.23.1",
    kind: "binary",
  },
  {
    path: p"usr/lib/llvm23/lib/libclang.so",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/lib/libclang.so.23.1",
    kind: "symlink",
  },
  {
    path: p"usr/lib/llvm23/lib/libclang.so.23.1.5",
    kind: "binary",
  },
]

## Installed package file tree.
export let filetree = filetree_common

## Aarch64 file tree, including the compiler-rt helpers that binary128
## long double operations emit.
export let filetree_aarch64 = filetree_common.push({
  path: p"usr/lib/llvm23/lib/clang/23/lib/linux/libclang_rt.builtins-aarch64.a",
  kind: "file",
})

## X86_64 file tree, including the compiler-rt helpers the driver may link.
export let filetree_x86_64 = filetree_common.push({
  path: p"usr/lib/llvm23/lib/clang/23/lib/linux/libclang_rt.builtins-x86_64.a",
  kind: "file",
})

pure bool_literal(value: Bool) -> Str {
  return "true" when value

  "false"
}

pure xsh_wrapper_source(real: Path, clang: Bool, cxx: Bool) -> Str {
  let wrapper_template = """#!/bin/xsh
proc has_option_prefix(argv: List[Str], prefix: Str) [] -> Bool {
  for arg in argv {
    if arg.starts_with(prefix) {
      return true
    }
  }

  return false
}

proc compile_only(argv: List[Str]) [] -> Bool {
  return "-c" in argv or "-S" in argv or "-E" in argv
}

proc shared_link(argv: List[Str]) [] -> Bool {
  return "-shared" in argv
}

proc static_link(argv: List[Str]) [] -> Bool {
  return "-static" in argv
}

proc default_runtime(argv: List[Str]) [] -> Bool {
  return "-nostdlib" not in argv and "-nodefaultlibs" not in argv
}

proc default_startfiles(argv: List[Str]) [] -> Bool {
  return default_runtime(argv) and "-nostartfiles" not in argv
}

proc include_controlled(argv: List[Str]) [] -> Bool {
  return "-nostdinc" in argv or "-nostdlibinc" in argv or "-nostdsysteminc" in argv
}

proc sysroot_arg(argv: List[Str]) [env, error] -> Result[Path] {
  var index = 0

  while index < argv.len() {
    let arg = argv[index]

    if arg == "--sysroot" and index + 1 < argv.len() {
      return Path(argv[index + 1])
    }

    if arg.starts_with("--sysroot=") {
      return Path(arg.replace("--sysroot=", with: ""))
    }

    index += 1
  }

  # Artifact proofs and isolated package builds execute the installed wrapper
  # from the host namespace.  Their root is explicit in LAPUTA_ROOT; using it
  # here makes an unqualified `cc` link against the verified runtime closure.
  # Normal installed use has no such variable and deliberately retains `/`.
  let scoped_root = env.get("LAPUTA_ROOT") ?? ""

  if scoped_root != "" {
    return Path(scoped_root)
  }

  return p"/"
}

proc rooted(root: Path, rel: Str) [] -> Path {
  if root.display() == "/" {
    return fp"/{rel}"
  }

  fp"{root}/{rel}"
}

proc source_like(arg: Str) [] -> Bool {
  return arg.ends_with(".c") or arg.ends_with(".cc") or arg.ends_with(".cpp") or arg.ends_with(".cxx") or arg.ends_with(".C") or arg.ends_with(".S")
}

proc needs_frontend_flags(argv: List[Str]) [] -> Bool {
  if "-E" in argv {
    return true
  }

  var index = 0
  var explicit_assembler = false

  while index < argv.len() {
    let arg = argv[index]

    if arg == "-x" and index + 1 < argv.len() {
      explicit_assembler = argv[index + 1] == "assembler"
      index += 2
      continue
    }

    if arg.starts_with("-") {
      if arg in ["-o", "-MF", "-MT", "-MQ", "-include", "-isystem"] and index + 1 < argv.len() {
        index += 2
      } else {
        index += 1
      }
      continue
    }

    if ! explicit_assembler and source_like(arg) {
      return true
    }

    index += 1
  }

  return false
}

proc arch_from_triple(triple: Str) [] -> Str {
  if triple.starts_with("aarch64") or triple.starts_with("arm64") {
    return "aarch64"
  }

  if triple.starts_with("x86_64") or triple.starts_with("amd64") {
    return "x86_64"
  }

  return ""
}

proc host_arch() [env, error] -> Result[Str] {
  let os = system.uname()?

  if os.machine == "arm64" {
    return "aarch64"
  }

  if os.machine == "amd64" {
    return "x86_64"
  }

  return os.machine
}

proc target_triple(argv: List[Str]) [] -> Str {
  var index = 0
  var triple = ""

  while index < argv.len() {
    let arg = argv[index]

    if (arg == "-target" or arg == "--target") and index + 1 < argv.len() {
      triple = argv[index + 1]
      index += 2
      continue
    }

    if arg.starts_with("--target=") {
      triple = arg.replace("--target=", with: "")
    }

    index += 1
  }

  triple
}

proc target_arch(triple: Str) [env, error] -> Result[Str] {
  let arch = arch_from_triple(triple)
  if arch != "" {
    return arch
  }

  host_arch()?
}

proc page_size_controlled(argv: List[Str]) [] -> Bool {
  for arg in argv {
    let parts = if arg.starts_with("-Wl,") { arg.split(",") } else { [arg] }
    for part in parts {
      if part.starts_with("common-page-size=") or part.starts_with("--common-page-size=") {
        return true
      }
      if (part.starts_with("max-page-size=") or part.starts_with("--max-page-size=")) and part != "max-page-size=65536" and part != "--max-page-size=65536" {
        return true
      }
    }
  }

  false
}

proc relocatable_link(argv: List[Str]) [] -> Bool {
  for arg in argv {
    if arg == "-r" or (arg.starts_with("-Wl,") and "-r" in arg.split(",")) {
      return true
    }
  }

  false
}

proc default_march(arch: Str) [] -> Str {
  if arch == "x86_64" {
    return "-march=x86-64-v3"
  }

  if arch == "aarch64" {
    return "-march=armv8-a"
  }

  return ""
}

proc main(...argv: List[Str]) [fs, process, env, error] {
  let real = p"__REAL__"
  let is_clang = __CLANG__
  let is_cxx = __CXX__

  if ! is_clang {
env ({
      LD_LIBRARY_PATH: f"/usr/lib:/usr/lib/llvm23/lib:/lib:{env.get("LD_LIBRARY_PATH") ?? ""}",
    }) {
      run \$real @argv ?
    } ?
    return
  }

  let triple = target_triple(argv)
  let arch = target_arch(triple)?
  let sysroot = sysroot_arg(argv)?
  let resource_dir = rooted(sysroot, "usr/lib/llvm23/lib/clang/23")
  let frontend = needs_frontend_flags(argv)
  let linking = ! compile_only(argv)
  let runtime = default_runtime(argv)
  let startfiles = default_startfiles(argv)
  var exec_args = [
    "--no-default-config",
    f"--target={arch}-linux-musl",
    f"--sysroot={sysroot.display()}",
    "-resource-dir",
    resource_dir.display(),
  ]

  if frontend and ! include_controlled(argv) {
    exec_args = exec_args.push("-nostdinc")

    if is_cxx {
      exec_args = exec_args.extend(["-isystem", rooted(sysroot, "usr/lib/llvm23/include/c++/v1").display()])
      let cxx_target = rooted(sysroot, f"usr/lib/llvm23/include/{arch}-linux-musl/c++/v1")

      if cxx_target.exists()? {
        exec_args = exec_args.extend(["-isystem", cxx_target.display()])
      }
    }

    exec_args = exec_args.extend([
      "-isystem",
      rooted(sysroot, "usr/lib/llvm23/lib/clang/23/include").display(),
      "-isystem",
      rooted(sysroot, "usr/include").display(),
    ])
  }

  if frontend {
    exec_args = exec_args.push("-fno-stack-protector")
    let march = default_march(arch)

    if march != "" and ! has_option_prefix(argv, "-march=") and ! has_option_prefix(argv, "-mcpu=") {
      exec_args = exec_args.push(march)
    }
  }

  if linking {
    exec_args = exec_args.extend([
      "-fuse-ld=lld",
      "-L",
      rooted(sysroot, "usr/lib").display(),
      "-L",
      rooted(sysroot, "usr/lib/llvm23/lib").display(),
    ])

    if runtime and "-ffreestanding" not in argv and ! relocatable_link(argv) and ! page_size_controlled(argv) and arch == "aarch64" and (triple == "" or (arch_from_triple(triple) == "aarch64" and "-linux" in triple)) {
      exec_args = exec_args.push("-Wl,-z,common-page-size=16384")
    }

    if runtime {
      exec_args = exec_args.push("-nostdlib")
    }

    if startfiles and ! shared_link(argv) {
      if static_link(argv) {
        exec_args = exec_args.push(rooted(sysroot, "usr/lib/crt1.o").display())
      } else {
        exec_args = exec_args.push(rooted(sysroot, "usr/lib/Scrt1.o").display())
      }

      exec_args = exec_args.push(rooted(sysroot, "usr/lib/crti.o").display())
    }
  }

  let static_unwinder = linking and "-static-libgcc" in argv and "-lgcc_s" in argv
  var link_args: List[Str] = []

  for arg in argv {
    link_args = link_args.push(arg) unless static_unwinder and arg == "-lgcc_s"
  }

  exec_args = exec_args.extend(link_args)

  if static_unwinder {
    let unwind = rooted(sysroot, "usr/lib/llvm23/lib/libunwind.a")
    guard unwind.exists()? else {
      fail f"-static-libgcc needs the static unwinder {unwind}"
    }
    exec_args = exec_args.push(unwind.display())
  }

  if linking and is_cxx and runtime {
    exec_args = exec_args.extend(["-lc++", "-lc++abi"])
    let unwind = rooted(sysroot, "usr/lib/llvm23/lib/libunwind.a")

    if unwind.exists()? {
      exec_args = exec_args.push(unwind.display())
    }

    exec_args = exec_args.push("-lm")
  }

  if linking and runtime {
    exec_args = exec_args.push("-lc")
  }

  let builtins = rooted(sysroot, f"usr/lib/llvm23/lib/clang/23/lib/linux/libclang_rt.builtins-{arch}.a")

  if linking and runtime and builtins.exists()? {
    exec_args = exec_args.push(builtins.display())
  }

  if linking and startfiles and ! shared_link(argv) {
    exec_args = exec_args.push(rooted(sysroot, "usr/lib/crtn.o").display())
  }

  env ({
    LD_LIBRARY_PATH: f"/usr/lib:/usr/lib/llvm23/lib:/lib:{env.get("LD_LIBRARY_PATH") ?? ""}",
  }) {
    run \$real @exec_args ?
  } ?
}

main(@args)?
"""

  wrapper_template.replace("__REAL__", with: real.display())
    .replace("__CLANG__", with: bool_literal(clang))
    .replace(
      "__CXX__",
      with: bool_literal(
        cxx,
      ),
    )
}

proc write_wrapper(dest: Path, wrapper_name: Str, real: Path, clang: Bool = false, cxx: Bool = false) {
  let path_value = fp"{dest}/usr/bin/{wrapper_name}"
  path_value.parent().mkdir()
  path_value.remove()
  path_value.write(xsh_wrapper_source(real, clang, cxx), mode: 0o755)
}

proc require_file(path_value: Path, label: Str) {
  guard path_value.exists() else {
    fail f"missing {label}: {path_value}"
  }
}

proc require_executable(path_value: Path, label: Str) {
  require_file(path_value, label)
  let meta = path_value.metadata()?

  if meta.mode % 0o1000 == 0 {
    fail f"{label} is not executable: {path_value}"
  }
}

proc install_tool_alias(bin: Path, tool_name: Str, target: Str) {
  let link = fp"{bin}/{tool_name}"

  return when link.exists()

  require_file(fp"{bin}/{target}", target)
  link.symlink(to: fp"{target}")
}

proc install_prebuilt_tree(dest: Path) {
  let arch = pm_util.target_arch()?
  let source = p"llvm-prebuilt"
  let target = fp"{dest}/usr/lib/llvm23"

  if ! source.exists() {
    fail "missing staged LLVM prebuilt tree"
  }

  target.remove()
  let _ = fs.copy_tree(source, target, parents: true, overwrite: true)?
  fp"{target}/lib/musl".remove()
  let bin = fp"{target}/bin"
  for config in ["clang.cfg", "clang++.cfg"] {
    fp"{bin}/{config}".remove()
  }
  install_tool_alias(bin, "clang-23", "clang")
  install_tool_alias(bin, "clang++", "clang")
  install_tool_alias(bin, "ld.lld", "lld")
  install_tool_alias(bin, "llvm-readelf", "llvm-readobj")

  for tool in [
    "clang",
    "clang++",
    "ld.lld",
    "llvm-ar",
    "llvm-ranlib",
    "llvm-nm",
    "llvm-objcopy",
    "llvm-objdump",
    "llvm-readelf",
    "llvm-strip",
  ] {
    require_executable(fp"{bin}/{tool}", tool)
  }

  require_file(fp"{target}/lib/clang/23/include/stddef.h", "Clang resource headers")
  require_file(fp"{target}/lib/clang/23/lib/linux/libclang_rt.builtins-{arch}.a", "compiler-rt builtins")

  let compiler_rt = fp"{target}/lib/clang/23/lib/linux"
  for part in ["begin", "end"] {
    let object = fp"{compiler_rt}/clang_rt.crt{part}-{arch}.o"
    require_file(object, f"compiler-rt crt{part}")
    object.rename(to: fp"{compiler_rt}/crt{part}S.o", overwrite: true)
    for alias in [f"clang_rt.crt{part}.o", f"crt{part}.o"] {
      fp"{compiler_rt}/{alias}".remove()
    }
  }
  fp"{compiler_rt}/crtbeginT.o".remove()

  for object in ["crtbeginS.o", "crtendS.o"] {
    let resource_object = fp"llvm23/lib/clang/23/lib/linux/{object}"
    require_file(fp"{dest}/usr/lib/{resource_object}", f"compiler-rt {object}")
    fp"{dest}/usr/lib/{object}".symlink(to: resource_object)
  }
}

## Install target-specific compiler wrapper links.
export proc install_wrappers(dest: Path) [fs, error] {
  write_wrapper(dest, "cc", p"/usr/lib/llvm23/bin/clang", clang: true)
  write_wrapper(dest, "clang", p"/usr/lib/llvm23/bin/clang", clang: true)
  write_wrapper(dest, "c++", p"/usr/lib/llvm23/bin/clang++", clang: true, cxx: true)
  write_wrapper(dest, "clang++", p"/usr/lib/llvm23/bin/clang++", clang: true, cxx: true)
  write_wrapper(dest, "ld", p"/usr/lib/llvm23/bin/ld.lld")
  write_wrapper(dest, "ld.lld", p"/usr/lib/llvm23/bin/ld.lld")
  write_wrapper(dest, "ar", p"/usr/lib/llvm23/bin/llvm-ar")
  write_wrapper(dest, "ranlib", p"/usr/lib/llvm23/bin/llvm-ranlib")
  write_wrapper(dest, "nm", p"/usr/lib/llvm23/bin/llvm-nm")
  write_wrapper(dest, "objcopy", p"/usr/lib/llvm23/bin/llvm-objcopy")
  write_wrapper(dest, "objdump", p"/usr/lib/llvm23/bin/llvm-objdump")
  write_wrapper(dest, "readelf", p"/usr/lib/llvm23/bin/llvm-readelf")
  write_wrapper(dest, "strip", p"/usr/lib/llvm23/bin/llvm-strip")

  for tool in ["ar", "ranlib", "nm", "objcopy", "objdump", "readelf", "strip"] {
    write_wrapper(dest, f"llvm-{tool}", fp"/usr/lib/llvm23/bin/llvm-{tool}")
  }
}

## Build and install the LLVM toolchain package.
export proc build(dest: Path) [fs, process, env, error] {
  install_prebuilt_tree(dest)
  install_wrappers(dest)
}
