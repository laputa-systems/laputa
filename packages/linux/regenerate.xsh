##! Regenerate and verify checked-in Linux generator outputs offline.
# Uses the pinned kernel source, the pinned LLVM clang, XSH's in-tree awk
# interpreter, and XSH ports of the Perl perlasm and timeconst generators.
use packages.linux.kbuild as kbuild
use packages.linux.perlasm_poly1305_armv8 as poly1305_arm
use packages.linux.perlasm_poly1305_x86_64 as poly1305_x86
use packages.linux.perlasm_sha2_armv8 as sha2
use packages.linux.timeconst
use packages.llvm-toolchain.PKGBUILD as llvm_recipe
use packages.upstream_pins

enum InputScope: Str {
  Kernel = "kernel",
  Package = "package",
}
enum Architecture: Str {
  Aarch64 = "aarch64",
  X86_64 = "x86_64",
  All = "all",
}
enum ToolName: Str {
  LlvmToolchain = "llvm-toolchain",
  Xsh = "xsh",
}

type PinInput = {path: Str, scope: InputScope, sha256: Str}
type PinTool = {name: ToolName, version: Str}
type GeneratedRecord = {
  file: Str,
  generator: Str,
  architectures: List[Architecture],
  tools: List[PinTool],
  inputs: List[PinInput],
  command: Str,
  sha256: Str,
}
type KernelPin = {version: Str, source_sha256: Str}
type Manifest = {
  version: Int,
  kernel: KernelPin,
  tools: List[PinTool],
  command: Str,
  generated: List[GeneratedRecord],
}

pure valid_sha256(text: Str) -> Bool {
  rx"^[0-9a-f]{64}$".matches(text)
}

pure is_ported_generator(path: Str) -> Bool {
  path.ends_with(".pl") or path.ends_with(".bc")
}

pure tool_version(tools: List[PinTool], name: ToolName) -> Str {
  for tool in tools {
    if tool.name == name {
      return tool.version
    }
  }
  ""
}

pure kbuild_arch(arch: Architecture) -> Str {
  if arch == Aarch64 {
    "arm64"
  } else if arch == X86_64 {
    "x86"
  } else {
    ""
  }
}

proc kernel_release(source: Path) [fs, error] -> Result[Str, Error] {
  let makefile = fp"{source}/Makefile"
  guard makefile.exists()? else {
    return Err(error.failure(f"missing kernel Makefile: {makefile}"))
  }
  var values: Map[Str] = {}
  for line in makefile.read_text()?.split("\n") {
    let parts = line.split(" = ")
    if parts.len() == 2 and parts[0] in ["VERSION", "PATCHLEVEL", "SUBLEVEL", "EXTRAVERSION"] {
      values[parts[0]] = parts[1].trim()
    }
  }
  let major = values.get("VERSION") ?? ""
  let minor = values.get("PATCHLEVEL") ?? ""
  let sublevel = values.get("SUBLEVEL") ?? ""
  let extra = values.get("EXTRAVERSION") ?? ""
  let release = f"{major}.{minor}.{sublevel}{extra}"
  guard release != ".." else {
    return Err(error.failure(f"cannot determine Linux release from {makefile}"))
  }
  Ok(release)
}

proc repo_xsh_pin() [fs, error] -> Result[Str, Error] {
  match fs.gitroot() {
    Ok(root) => {
      let lock = fp"{root}/infra/asterinas/inputs.lock"
      if lock.exists()? {
        for line in lock.read_text()?.split("\n") {
          if line.starts_with("XSH_COMMIT=") {
            let value = line.split("=")[1].trim()
            guard value.byte_len() == 40 else {
              return Err(error.failure(f"XSH_COMMIT in {lock} is not a full commit id"))
            }
            return Ok(value)
          }
        }
      }
    }
    Err(_) => {}
  }
  Ok("")
}

proc runtime_xsh_version(xsh: Path) [process, env, error] -> Result[Str, Error] {
  let version = run.capture --text $xsh "--version"
  guard version.status.ok else {
    return Err(error.failure(f"cannot run xsh --version for {xsh.display()}"))
  }
  let line = version.stdout.trim().split("\n")[0]
  let caps = rx"""^xsh [0-9.]+ \(([0-9a-f]{40})\)$""".captures(line)
  guard caps.len() > 1 else {
    return Err(error.failure(f"unexpected xsh --version output: {line}"))
  }
  Ok(caps[1])
}

proc validate_runtime_pin(xsh: Path) [fs, process, env, error] -> Result[Str, Error] {
  let actual = runtime_xsh_version(xsh)?
  let pin = repo_xsh_pin()?
  if pin != "" and actual != pin {
    return Err(error.failure(f"xsh runtime {actual} does not match repository XSH pin {pin}"))
  }
  Ok(actual)
}

proc pinned_clang(llvm_bin: Path) [fs, process, env, error] -> Result[Path, Error] {
  let compiler = fp"{llvm_bin}/clang"
  guard compiler.exists()? else {
    return Err(error.failure(f"missing pinned clang: {compiler}"))
  }
  let version = run.capture --bytes $compiler "--version"
  guard version.status.ok else {
    return Err(error.failure(f"cannot run pinned clang: {compiler}"))
  }
  let first = version.stdout.decode_lossy().split("\n")[0]
  let expected = f"clang version {llvm_recipe.ver}"
  guard first == expected else {
    return Err(error.failure(f"expected pinned clang {expected}, got {first}"))
  }
  Ok(compiler)
}

proc xsh_awk_applet() [fs, env, error] -> Result[Path, Error] {
  let root = e"XSH_ROOT" ?? ""
  if root != "" {
    let candidate = fp"{root}/core/awk.xsh"
    guard candidate.exists()? else {
      return Err(error.failure(f"XSH_ROOT is set but has no awk applet: {candidate}"))
    }
    return Ok(candidate)
  }
  let installed = p"/usr/lib/xsh/core/awk.xsh"
  guard installed.exists()? else {
    return Err(error.failure("cannot locate XSH awk applet; set XSH_ROOT or install core under /usr/lib/xsh/core"))
  }
  Ok(installed)
}

proc awk_one(xsh: Path, applet: Path, script: Path, operand: Path) [process, env, error] -> Result[Bytes, Error] {
  let output = run.capture --bytes $xsh $applet "--" "-f" $script $operand
  guard output.status.ok else {
    return Err(error.failure(f"XSH awk failed for {script.display()}"))
  }
  Ok(output.stdout)
}

proc awk_two(xsh: Path, applet: Path, script: Path, first: Path, second: Path) [process, env, error] -> Result[Bytes, Error] {
  let output = run.capture --bytes $xsh $applet "--" "-f" $script $first $second
  guard output.status.ok else {
    return Err(error.failure(f"XSH awk failed for {script.display()}"))
  }
  Ok(output.stdout)
}

proc config_hz(path: Path) [fs, error] -> Result[Int, Error] {
  let text = path.read_text()?
  var found: List[Int] = []
  for line in text.split("\n") {
    if line.starts_with("CONFIG_HZ=") {
      found += [line.split("=")[1].trim().parse_int()?]
    }
  }
  guard found.len() == 1 else {
    return Err(error.failure(f"expected exactly one CONFIG_HZ in {path}"))
  }
  Ok(found[0])
}

proc require_pristine_source(source: Path) [fs, error] {
  for relative in [
    ".config",
    "include/generated",
    "include/config",
    "init/utsversion-tmp.h",
    "arch/arm64/include/generated",
    "arch/x86/include/generated",
  ] {
    let path = fp"{source}/{relative}"
    if path.exists()? {
      return Err(
        error.failure(
          f"kernel source is not pristine for regeneration: {relative} exists in {source}; use a fresh extracted kernel tree",
        ),
      )?
    }
  }
}

proc validate_manifest_structure(manifest: Manifest) [error] {
  if manifest.version != 1 {
    return Err(error.failure(f"unsupported regeneration manifest version {manifest.version}"))?
  }
  if manifest.command == "" {
    return Err(error.failure("regeneration manifest has no command"))?
  }
  var seen_tools: List[ToolName] = []
  for tool in manifest.tools {
    if tool.version == "" {
      return Err(error.failure(f"manifest tool {tool.name} has an empty version"))?
    }
    if tool.name in seen_tools {
      return Err(error.failure(f"duplicate manifest tool {tool.name}"))?
    }
    seen_tools += [tool.name]
  }
  if LlvmToolchain not in seen_tools or Xsh not in seen_tools {
    return Err(error.failure("manifest must declare the llvm-toolchain and xsh tools"))?
  }
  var seen_files: List[Str] = []
  var covers_aarch64 = false
  var covers_x86_64 = false
  for record in manifest.generated {
    if record.file == "" or record.generator == "" or record.command == "" or record.sha256 == "" {
      return Err(error.failure(f"generated record {record.file} is missing generator, command or digest"))?
    }
    if !valid_sha256(record.sha256) {
      return Err(error.failure(f"generated record {record.file} has invalid sha256"))?
    }
    if record.file in seen_files {
      return Err(error.failure(f"duplicate generated record {record.file}"))?
    }
    seen_files += [record.file]
    if record.architectures.is_empty() {
      return Err(error.failure(f"generated record {record.file} has no architectures"))?
    }
    var seen_architectures: List[Architecture] = []
    for arch in record.architectures {
      if arch in seen_architectures {
        return Err(error.failure(f"generated record {record.file} repeats an architecture"))?
      }
      seen_architectures += [arch]
      if arch == Aarch64 or arch == All {
        covers_aarch64 = true
      }
      if arch == X86_64 or arch == All {
        covers_x86_64 = true
      }
    }
    if record.tools.is_empty() {
      return Err(error.failure(f"generated record {record.file} has no pinned tools"))?
    }
    for tool in record.tools {
      if tool.version == "" {
        return Err(error.failure(f"generated record {record.file} has an empty tool record"))?
      }
      if tool.name not in seen_tools {
        return Err(error.failure(f"generated record {record.file} names undeclared tool {tool.name}"))?
      }
      if tool_version(manifest.tools, tool.name) != tool.version {
        return Err(error.failure(f"generated record {record.file} tool {tool.name} version differs from manifest"))?
      }
    }
    if record.inputs.is_empty() {
      return Err(error.failure(f"generated record {record.file} has no pinned inputs"))?
    }
    for input in record.inputs {
      if input.path == "" or input.sha256 == "" {
        return Err(error.failure(f"generated record {record.file} has an empty input record"))?
      }
      if !valid_sha256(input.sha256) {
        return Err(error.failure(f"generated record {record.file} input {input.path} has invalid sha256"))?
      }
    }
  }
  if manifest.generated.is_empty() {
    return Err(error.failure("manifest has no generated records"))?
  }
  if !covers_aarch64 or !covers_x86_64 {
    return Err(error.failure("manifest does not cover both aarch64 and x86_64"))?
  }
}

proc validate_manifest_pins(manifest: Manifest, runtime_xsh: Str) [fs, error] {
  if manifest.kernel.version != upstream_pins.linux_kernel_version {
    return Err(error.failure(f"manifest kernel {manifest.kernel.version} != pinned {upstream_pins.linux_kernel_version}"))?
  }
  if manifest.kernel.source_sha256 != upstream_pins.linux_kernel_source.checksums[0].sha256 {
    return Err(error.failure("manifest kernel tarball digest does not match the upstream pin"))?
  }
  if tool_version(manifest.tools, LlvmToolchain) != llvm_recipe.ver {
    return Err(error.failure(f"manifest llvm-toolchain version must be {llvm_recipe.ver}"))?
  }
  let pin = repo_xsh_pin()?
  let expected_xsh = if pin != "" { pin } else { runtime_xsh }
  if tool_version(manifest.tools, Xsh) != expected_xsh {
    return Err(error.failure(f"manifest xsh version must be {expected_xsh}"))?
  }
}

proc validate_package_inputs(manifest: Manifest, root: Path) [fs, error] {
  for record in manifest.generated {
    for input in record.inputs {
      continue unless input.scope == Package
      let path = fp"{root}/{input.path}"
      if !(path.exists()?) {
        return Err(error.failure(f"missing package input for {record.file}: {input.path}"))?
      }
      let digest = path.read_bytes()?.sha256().hex()
      if digest != input.sha256 {
        return Err(error.failure(f"package input changed for {record.file}: {input.path} ({digest})"))?
      }
    }
  }
}

proc validate_outputs(manifest: Manifest, root: Path) [fs, error] {
  var recorded: List[Str] = []
  for record in manifest.generated {
    let path = fp"{root}/{record.file}"
    if !(path.exists()?) {
      return Err(error.failure(f"recorded generated file is missing: {record.file}"))?
    }
    let digest = path.read_bytes()?.sha256().hex()
    if digest != record.sha256 {
      return Err(error.failure(f"generated file bytes differ from manifest for {record.file}: {digest}"))?
    }
    recorded += [record.file]
  }
  if "files/sysreg-defs.h" not in recorded {
    return Err(error.failure("generated file files/sysreg-defs.h has no recorded generator"))?
  }
  let generated_dir = fp"{root}/files/generated"
  let entries = fs.children(generated_dir)?
  for entry in entries {
    let relative = f"files/generated/{entry.name}"
    if relative not in recorded {
      return Err(error.failure(f"generated file has no recorded generator: {relative}"))?
    }
  }
}

proc validate_source_inputs(manifest: Manifest, source: Path) [fs, error] {
  let release = kernel_release(source)?
  if release != upstream_pins.linux_kernel_version or release != manifest.kernel.version {
    return Err(error.failure(f"kernel source release {release} does not match pinned {manifest.kernel.version}"))?
  }
  for record in manifest.generated {
    for input in record.inputs {
      continue unless input.scope == Kernel
      let path = fp"{source}/{input.path}"
      if !(path.exists()?) {
        return Err(error.failure(f"missing kernel input for {record.file}: {input.path}"))?
      }
      let digest = path.read_bytes()?.sha256().hex()
      if digest != input.sha256 {
        if is_ported_generator(input.path) {
          return Err(error.failure(f"ported upstream generator changed for {record.file}: {input.path} ({digest})"))?
        }
        return Err(error.failure(f"kernel input changed for {record.file}: {input.path} ({digest})"))?
      }
    }
  }
}

proc check_ported_generators(manifest: Manifest, source: Path) [fs, error] {
  for record in manifest.generated {
    for input in record.inputs {
      continue unless input.scope == Kernel and is_ported_generator(input.path)
      let path = fp"{source}/{input.path}"
      if !(path.exists()?) {
        return Err(error.failure(f"missing kernel input for {record.file}: {input.path}"))?
      }
      let digest = path.read_bytes()?.sha256().hex()
      if digest != input.sha256 {
        return Err(
          error.failure(
            f"ported upstream generator changed for {record.file}: {input.path} ({digest}); review the XSH port before regenerating",
          ),
        )?
      }
    }
  }
}

proc refreshed_inputs(record: GeneratedRecord, source: Path, root: Path) [fs, error] -> Result[List[PinInput], Error] {
  var inputs: List[PinInput] = []
  for input in record.inputs {
    let path = if input.scope == Package {
      fp"{root}/{input.path}"
    } else {
      fp"{source}/{input.path}"
    }
    guard path.exists()? else {
      return Err(error.failure(f"missing input for {record.file}: {input.path}"))
    }
    let digest = path.read_bytes()?.sha256().hex()
    inputs += [{path: input.path, scope: input.scope, sha256: digest}]
  }
  Ok(inputs)
}

pure kbuild_cflags(arch: Architecture) -> List[Str] {
  if arch == Aarch64 {
    [
      "-D__KERNEL__", "-DCONFIG_CC_HAS_K_CONSTRAINT=1", "-std=gnu11", "-Wall", "-Wundef",
      "-Werror=strict-prototypes", "-Wno-trigraphs", "-fno-strict-aliasing", "-fno-common",
      "-fshort-wchar", "-funsigned-char", "-fno-PIE", "-fms-extensions",
      "-fno-asynchronous-unwind-tables", "-fno-unwind-tables", "-fno-delete-null-pointer-checks",
      "-O2", "-fno-stack-protector", "-fno-omit-frame-pointer", "-fno-optimize-sibling-calls",
      "-ftrivial-auto-var-init=zero", "-fexperimental-late-parse-attributes",
      "-fno-stack-clash-protection", "-fstrict-flex-arrays=3", "-fno-strict-overflow",
      "-fno-stack-check", "-fno-builtin-wcslen", "-falign-functions=4",
      "-fno-function-sections", "-fno-data-sections", "-mlittle-endian", "-mgeneral-regs-only",
      "-mbranch-protection=none", "-Wa,-march=armv8.5-a", "-DARM64_ASM_ARCH=\"armv8.5-a\"",
      "-Wno-psabi", "-Wno-address-of-packed-member", "-Wno-pointer-sign",
      "-Wno-microsoft-anon-tag", "-Wno-gnu-variable-sized-type-not-at-end",
      "-Wno-initializer-overrides",
    ]
  } else if arch == X86_64 {
    [
      "-D__KERNEL__", "-std=gnu11", "-Wall", "-Wundef", "-Werror=strict-prototypes",
      "-Wno-trigraphs", "-fno-strict-aliasing", "-fno-common", "-fshort-wchar",
      "-funsigned-char", "-fno-PIE", "-fms-extensions", "-fno-asynchronous-unwind-tables",
      "-fno-unwind-tables", "-fno-delete-null-pointer-checks", "-O2", "-fno-stack-protector",
      "-fno-omit-frame-pointer", "-fno-optimize-sibling-calls", "-ftrivial-auto-var-init=zero",
      "-fexperimental-late-parse-attributes", "-fno-stack-clash-protection",
      "-fstrict-flex-arrays=3", "-fno-strict-overflow", "-fno-stack-check",
      "-fno-builtin-wcslen", "-fno-function-sections", "-fno-data-sections", "-mcmodel=kernel",
      "-march=x86-64", "-mtune=generic", "-mno-mmx", "-mno-sse", "-mno-sse2", "-mno-3dnow",
      "-mno-red-zone", "-Wno-address-of-packed-member", "-Wno-pointer-sign",
      "-Wno-microsoft-anon-tag", "-Wno-gnu-variable-sized-type-not-at-end",
      "-Wno-initializer-overrides", "-Wno-sometimes-uninitialized", "-Wno-ignored-attributes",
    ]
  } else {
    []
  }
}

pure kbuild_includes(source: Path, arch: Architecture) -> List[Str] {
  if arch == Aarch64 {
    [
      "-nostdinc", f"-I{source}/arch/arm64/include", f"-I{source}/arch/arm64/include/generated",
      f"-I{source}/include", f"-I{source}/arch/arm64/include/uapi",
      f"-I{source}/arch/arm64/include/generated/uapi", f"-I{source}/include/uapi",
      f"-I{source}/include/generated/uapi", "-include", f"{source}/include/linux/compiler-version.h",
      "-include", f"{source}/include/linux/kconfig.h", "-include", f"{source}/include/linux/compiler_types.h",
    ]
  } else if arch == X86_64 {
    [
      "-nostdinc", f"-I{source}/arch/x86/include", f"-I{source}/arch/x86/include/generated",
      f"-I{source}/include", f"-I{source}/arch/x86/include/uapi",
      f"-I{source}/arch/x86/include/generated/uapi", f"-I{source}/include/uapi",
      f"-I{source}/include/generated/uapi", "-include", f"{source}/include/linux/compiler-version.h",
      "-include", f"{source}/include/linux/kconfig.h", "-include", f"{source}/include/linux/compiler_types.h",
    ]
  } else {
    []
  }
}

proc compile_offset(source: Path, compiler: Path, arch: Architecture, name: Str, source_rel: Str, guard_name: Str, asm_out: Path, header_out: Path, work: Path) [fs, process, env, error] {
  let arch_name = kbuild_arch(arch)
  if arch_name == "" {
    return Err(error.failure("offset header generation requires a concrete architecture"))?
  }
  let triple = if arch == Aarch64 { "aarch64-linux-gnu" } else { "x86_64-linux-gnu" }
  var argv = [compiler.display(), "-target", triple, "-Wno-unused-command-line-argument", "-S"]
  argv += kbuild_cflags(arch)
  argv += kbuild_includes(source, arch)
  argv += [
    f"-DKBUILD_BASENAME=\"{name}\"",
    f"-DKBUILD_MODNAME=\"{name}\"",
    f"-D__KBUILD_MODNAME={name}",
    f"{source}/{source_rel}",
    "-o", asm_out.display(),
  ]
  let log_path = fp"{work}/{arch_name}-{name}.stderr"
  let command = process.command_argv(argv[0], argv, stderr: log_path)
  let status = process.run(command)?
  if !status.ok {
    let log = if log_path.exists()? { log_path.read_text()? } else { "" }
    return Err(error.failure(f"clang failed for {name} ({arch_name}): {log}"))?
  }
  kbuild.generate_offsets_header(asm_out, header_out, guard_name)
}

proc produce(source: Path, root: Path, out_dir: Path, work: Path, compiler: Path, xsh: Path, applet: Path) [fs, process, env, error] {
  let generated_dir = fp"{out_dir}/files/generated"
  generated_dir.mkdir()
  let files_dir = fp"{out_dir}/files"
  files_dir.mkdir()

  let arm64_fragment = fp"{root}/files/config/aarch64/base-aarch64.fragment"
  let x86_fragment = fp"{root}/files/config/x86_64/base-x86_64.fragment"
  let arm64_hz = config_hz(arm64_fragment)?
  let x86_hz = config_hz(x86_fragment)?
  if arm64_hz != x86_hz {
    return Err(error.failure(f"CONFIG_HZ differs between architectures: {arm64_hz} and {x86_hz}"))?
  }
  let timeconst_text = timeconst.linux_timeconst(arm64_hz)?
  fp"{generated_dir}/timeconst.h".write_atomic(timeconst_text)

  let sysreg_bytes = awk_one(
    xsh,
    applet,
    fp"{source}/arch/arm64/tools/gen-sysreg.awk",
    fp"{source}/arch/arm64/tools/sysreg",
  )?
  fp"{out_dir}/files/sysreg-defs.h".write_atomic(sysreg_bytes)

  let cpumask_bytes = awk_two(
    xsh,
    applet,
    fp"{source}/arch/x86/tools/cpufeaturemasks.awk",
    fp"{source}/arch/x86/include/asm/cpufeatures.h",
    x86_fragment,
  )?
  fp"{generated_dir}/cpufeaturemasks-x86.h".write_atomic(cpumask_bytes)

  let inat_bytes = awk_one(
    xsh,
    applet,
    fp"{source}/arch/x86/tools/gen-insn-attr-x86.awk",
    fp"{source}/arch/x86/lib/x86-opcode-map.txt",
  )?
  fp"{generated_dir}/inat-tables-x86.c".write_atomic(inat_bytes)

  let conmakehash_binary = work / "conmakehash"
  let conmakehash_binary_text = conmakehash_binary.display()
  let compile = run.capture --bytes $compiler "-O2" "-o" $conmakehash_binary_text fp"{source}/drivers/tty/vt/conmakehash.c"
  if !compile.status.ok {
    return Err(error.failure("pinned clang failed to compile conmakehash"))?
  }
  let consolemap = run.capture --bytes $conmakehash_binary fp"{source}/drivers/tty/vt/cp437.uni"
  if !consolemap.status.ok {
    return Err(error.failure("conmakehash failed on cp437.uni"))?
  }
  fp"{generated_dir}/consolemap_deftbl.c".write_atomic(consolemap.stdout)

  poly1305_arm.generate(source, fp"{generated_dir}/poly1305-core.S")
  poly1305_x86.generate(source, fp"{generated_dir}/poly1305-x86_64-cryptogams.S")
  sha2.generate(source, 256, fp"{generated_dir}/sha256-core.S")
  sha2.generate(source, 512, fp"{generated_dir}/sha512-core.S")

  let timeconst_bytes = bytes.from_text(timeconst_text)
  let arm64_sysreg_target = fp"{source}/arch/arm64/include/generated/asm/sysreg-defs.h"
  let x86_cpumask_target = fp"{source}/arch/x86/include/generated/asm/cpufeaturemasks.h"
  var arm64_rq: Bytes = bytes.from_text("")
  for arch in [Aarch64, X86_64] {
    let arch_name = kbuild_arch(arch)
    let fragment = if arch == Aarch64 { arm64_fragment } else { x86_fragment }
    let source_config = fp"{source}/.config"
    source_config.write(fragment.read_text()?)
    kbuild.write_config_headers(source_config, source, upstream_pins.linux_kernel_version, arch_name)
    kbuild.write_build_headers(source, upstream_pins.linux_kernel_version, arch_name)
    kbuild.write_asm_generic_wrappers(source, arch_name)
    fp"{source}/include/generated/timeconst.h".write_atomic(timeconst_bytes)
    if arch == Aarch64 {
      kbuild.generate_arm64_cpucap_defs(source)
      kbuild.generate_arm64_kernel_hwcaps(source)
      kbuild.generate_arm64_syscall_tables(source)
      arm64_sysreg_target.parent().mkdir()
      arm64_sysreg_target.write_atomic(sysreg_bytes)
    } else {
      kbuild.generate_x86_syscall_tables(source)
      x86_cpumask_target.parent().mkdir()
      x86_cpumask_target.write_atomic(cpumask_bytes)
    }
    let bounds_asm = work / f"{arch_name}-bounds.s"
    let bounds_header = work / f"{arch_name}-bounds.h"
    compile_offset(source, compiler, arch, "bounds", "kernel/bounds.c", "__LINUX_BOUNDS_H__", bounds_asm, bounds_header, work)
    kbuild.copy_text_if_changed(bounds_header, fp"{source}/include/generated/bounds.h")
    if arch == Aarch64 {
      bounds_header.copy(to: fp"{generated_dir}/bounds.h", overwrite: true)
    }
    let rq_asm = work / f"{arch_name}-rq-offsets.s"
    let rq_header = if arch == Aarch64 { fp"{generated_dir}/rq-offsets.h" } else { work / "x86-rq-offsets.h" }
    compile_offset(source, compiler, arch, "rq-offsets", "kernel/sched/rq-offsets.c", "__RQ_OFFSETS_H__", rq_asm, rq_header, work)
    if arch == Aarch64 {
      arm64_rq = rq_header.read_bytes()?
    } else {
      let x86_rq = rq_header.read_bytes()?
      if x86_rq != arm64_rq {
        return Err(error.failure("x86_64 and aarch64 rq-offsets.h outputs differ"))?
      }
    }
  }
}

proc refreshed_manifest(manifest: Manifest, source: Path, root: Path, target_root: Path, xsh_version: Str) [fs, error] -> Result[Manifest, Error] {
  var updated_tools: List[PinTool] = []
  for tool in manifest.tools {
    let version = if tool.name == LlvmToolchain {
      llvm_recipe.ver
    } else if tool.name == Xsh {
      xsh_version
    } else {
      tool.version
    }
    updated_tools += [{name: tool.name, version: version}]
  }
  var updated_records: List[GeneratedRecord] = []
  for record in manifest.generated {
    let inputs = refreshed_inputs(record, source, root)?
    var tools: List[PinTool] = []
    for tool in record.tools {
      tools += [{name: tool.name, version: tool_version(updated_tools, tool.name)}]
    }
    let output = fp"{target_root}/{record.file}"
    guard output.exists()? else {
      return Err(error.failure(f"generator did not write {record.file}"))
    }
    let digest = output.read_bytes()?.sha256().hex()
    updated_records += [{
      file: record.file,
      generator: record.generator,
      architectures: record.architectures,
      tools: tools,
      inputs: inputs,
      command: record.command,
      sha256: digest,
    }]
  }
  let kernel = KernelPin(
    version: upstream_pins.linux_kernel_version,
    source_sha256: upstream_pins.linux_kernel_source.checksums[0].sha256,
  )
  Ok(Manifest(
    version: manifest.version,
    kernel: kernel,
    tools: updated_tools,
    command: manifest.command,
    generated: updated_records,
  ))
}

proc check_manifest(manifest_path: Path, root: Path, runtime_xsh: Str) [fs, error] {
  let manifest = json.read(manifest_path)?.require(Manifest)?
  validate_manifest_structure(manifest)
  validate_manifest_pins(manifest, runtime_xsh)
  validate_package_inputs(manifest, root)
  validate_outputs(manifest, root)
  print f"verified {manifest.generated.len()} recorded generated files in {root}"
}

cli main check(manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux") [fs, process, env, error] {
  validate_manifest_structure(json.read(manifest)?.require(Manifest)?)
  let xsh = process.which("xsh")?
  let runtime_xsh = validate_runtime_pin(xsh)?
  check_manifest(manifest, root, runtime_xsh)
}

cli main generate(source: Path, llvm: Path, out: Path = p"", manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux", write = false) [fs, process, env, error] {
  let pins = json.read(manifest)?.require(Manifest)?
  validate_manifest_structure(pins)
  let source_root = path.absolute(source)?
  let release = kernel_release(source_root)?
  if release != upstream_pins.linux_kernel_version {
    return Err(error.failure(f"kernel source release {release} does not match pinned {upstream_pins.linux_kernel_version}"))?
  }
  require_pristine_source(source_root)
  check_ported_generators(pins, source_root)
  let xsh = process.which("xsh")?
  let runtime_xsh = validate_runtime_pin(xsh)?
  let pin = repo_xsh_pin()?
  let manifest_xsh = if pin != "" { pin } else { runtime_xsh }
  let compiler = pinned_clang(path.absolute(llvm)?)?
  let applet = xsh_awk_applet()?
  let root_abs = path.absolute(root)?
  let target_root = if write {
    root_abs
  } else {
    if out.display() == "" {
      return Err(error.failure("generate requires OUTPUT_DIR unless --write is used"))?
    }
    path.absolute(out)?
  }
  if !write {
    target_root.mkdir()
  }
  tempdir work {
    produce(source_root, root_abs, target_root, work, compiler, xsh, applet)
  }
  let updated = refreshed_manifest(pins, source_root, root_abs, target_root, manifest_xsh)?
  let updated_manifest = if write { manifest } else { fp"{target_root}/regeneration.json" }
  let encoded = json.encode(updated, pretty: true)?
  updated_manifest.write_atomic(encoded)
  for record in updated.generated {
    let output = fp"{target_root}/{record.file}"
    print f"generated {record.file} {record.sha256}"
  }
  print f"wrote {updated_manifest.display()}"
}

cli main verify(source: Path, llvm: Path, manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux") [fs, process, env, error] {
  let pins = json.read(manifest)?.require(Manifest)?
  validate_manifest_structure(pins)
  let xsh = process.which("xsh")?
  let runtime_xsh = validate_runtime_pin(xsh)?
  validate_manifest_pins(pins, runtime_xsh)
  validate_package_inputs(pins, root)
  validate_outputs(pins, root)
  let source_root = path.absolute(source)?
  require_pristine_source(source_root)
  validate_source_inputs(pins, source_root)
  let compiler = pinned_clang(path.absolute(llvm)?)?
  let applet = xsh_awk_applet()?
  tempdir work {
    let out_dir = work / "out"
    out_dir.mkdir()
    produce(source_root, root, out_dir, work, compiler, xsh, applet)
    for record in pins.generated {
      let generated = fp"{out_dir}/{record.file}"
      guard generated.exists()? else {
        return Err(error.failure(f"generator did not write {record.file}"))?
      }
      let generated_digest = generated.read_bytes()?.sha256().hex()
      if generated_digest != record.sha256 {
        return Err(error.failure(f"regenerated bytes differ for {record.file}: {generated_digest} != {record.sha256}"))?
      }
      let checked_digest = fp"{root}/{record.file}".read_bytes()?.sha256().hex()
      if checked_digest != generated_digest {
        return Err(error.failure(f"checked-in bytes differ for {record.file}: {checked_digest} != {generated_digest}"))?
      }
      print f"verified {record.file} {generated_digest}"
    }
  }
}
