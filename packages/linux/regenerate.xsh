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

type PinInput = {path: Str, scope: Str, sha256: Str}
type PinTool = {name: Str, version: Str}
type GeneratedRecord = {
  file: Str,
  generator: Str,
  architectures: List[Str],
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

proc validate_manifest_shape(manifest: Manifest) [error] {
  if manifest.version != 1 {
    return Err(error.failure(f"unsupported regeneration manifest version {manifest.version}"))?
  }
  if manifest.command == "" {
    return Err(error.failure("regeneration manifest has no command"))?
  }
  if manifest.kernel.version != upstream_pins.linux_kernel_version {
    return Err(error.failure(f"manifest kernel {manifest.kernel.version} != pinned {upstream_pins.linux_kernel_version}"))?
  }
  if manifest.kernel.source_sha256 != upstream_pins.linux_kernel_source.checksums[0].sha256 {
    return Err(error.failure("manifest kernel tarball digest does not match the upstream pin"))?
  }
  let allowed_tools = ["llvm-toolchain", "xsh"]
  var declared: Map[Str] = {}
  for tool in manifest.tools {
    if tool.name == "" or tool.version == "" or tool.name not in allowed_tools {
      return Err(error.failure(f"invalid manifest tool record {tool.name} {tool.version}"))?
    }
    if tool.name in declared {
      return Err(error.failure(f"duplicate manifest tool {tool.name}"))?
    }
    declared[tool.name] = tool.version
  }
  if (declared.get("llvm-toolchain") ?? "") != llvm_recipe.ver {
    return Err(error.failure(f"manifest llvm-toolchain version must be {llvm_recipe.ver}"))?
  }
  let allowed_architectures = ["aarch64", "x86_64", "all"]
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
    for arch in record.architectures {
      if arch not in allowed_architectures {
        return Err(error.failure(f"generated record {record.file} has unknown architecture {arch}"))?
      }
      if arch == "aarch64" or arch == "all" {
        covers_aarch64 = true
      }
      if arch == "x86_64" or arch == "all" {
        covers_x86_64 = true
      }
    }
    if record.tools.is_empty() {
      return Err(error.failure(f"generated record {record.file} has no pinned tools"))?
    }
    for tool in record.tools {
      if tool.name == "" or tool.version == "" {
        return Err(error.failure(f"generated record {record.file} has an empty tool record"))?
      }
      if tool.name not in declared {
        return Err(error.failure(f"generated record {record.file} names undeclared tool {tool.name}"))?
      }
      if (declared.get(tool.name) ?? "") != tool.version {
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
      if input.scope not in ["kernel", "package"] {
        return Err(error.failure(f"generated record {record.file} has invalid input scope {input.scope}"))?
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

proc validate_package_inputs(manifest: Manifest, root: Path) [fs, error] {
  for record in manifest.generated {
    for input in record.inputs {
      continue unless input.scope == "package"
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
      continue unless input.scope == "kernel"
      let path = fp"{source}/{input.path}"
      if !(path.exists()?) {
        return Err(error.failure(f"missing kernel input for {record.file}: {input.path}"))?
      }
      let digest = path.read_bytes()?.sha256().hex()
      if digest != input.sha256 {
        return Err(error.failure(f"kernel input changed for {record.file}: {input.path} ({digest})"))?
      }
    }
  }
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
    if candidate.exists()? {
      return Ok(candidate)
    }
  }
  let installed = p"/usr/lib/xsh/core/awk.xsh"
  if installed.exists()? {
    return Ok(installed)
  }
  Err(error.failure("cannot locate XSH awk applet; set XSH_ROOT or install core under /usr/lib/xsh/core"))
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

pure kbuild_cflags(arch: Str) -> List[Str] {
  if arch == "arm64" {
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
  } else {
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
  }
}

pure kbuild_includes(source: Path, arch: Str) -> List[Str] {
  if arch == "arm64" {
    [
      "-nostdinc", f"-I{source}/arch/arm64/include", f"-I{source}/arch/arm64/include/generated",
      f"-I{source}/include", f"-I{source}/arch/arm64/include/uapi",
      f"-I{source}/arch/arm64/include/generated/uapi", f"-I{source}/include/uapi",
      f"-I{source}/include/generated/uapi", "-include", f"{source}/include/linux/compiler-version.h",
      "-include", f"{source}/include/linux/kconfig.h", "-include", f"{source}/include/linux/compiler_types.h",
    ]
  } else {
    [
      "-nostdinc", f"-I{source}/arch/x86/include", f"-I{source}/arch/x86/include/generated",
      f"-I{source}/include", f"-I{source}/arch/x86/include/uapi",
      f"-I{source}/arch/x86/include/generated/uapi", f"-I{source}/include/uapi",
      f"-I{source}/include/generated/uapi", "-include", f"{source}/include/linux/compiler-version.h",
      "-include", f"{source}/include/linux/kconfig.h", "-include", f"{source}/include/linux/compiler_types.h",
    ]
  }
}

proc compile_offset(source: Path, compiler: Path, arch: Str, name: Str, source_rel: Str, guard_name: Str, asm_out: Path, header_out: Path, work: Path) [fs, process, env, error] {
  let triple = if arch == "arm64" { "aarch64-linux-gnu" } else { "x86_64-linux-gnu" }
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
  let log_path = fp"{work}/{arch}-{name}.stderr"
  let command = process.command_argv(argv[0], argv, stderr: log_path)
  let status = process.run(command)?
  if !status.ok {
    let log = if log_path.exists()? { log_path.read_text()? } else { "" }
    return Err(error.failure(f"clang failed for {name} ({arch}): {log}"))?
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
  for arch in ["arm64", "x86"] {
    let fragment = if arch == "arm64" { arm64_fragment } else { x86_fragment }
    let source_config = fp"{source}/.config"
    source_config.write(fragment.read_text()?)
    kbuild.write_config_headers(source_config, source, upstream_pins.linux_kernel_version, arch)
    kbuild.write_build_headers(source, upstream_pins.linux_kernel_version, arch)
    kbuild.write_asm_generic_wrappers(source, arch)
    fp"{source}/include/generated/timeconst.h".write_atomic(timeconst_bytes)
    if arch == "arm64" {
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
    let bounds_asm = work / f"{arch}-bounds.s"
    let bounds_header = work / f"{arch}-bounds.h"
    compile_offset(source, compiler, arch, "bounds", "kernel/bounds.c", "__LINUX_BOUNDS_H__", bounds_asm, bounds_header, work)
    kbuild.copy_text_if_changed(bounds_header, fp"{source}/include/generated/bounds.h")
    if arch == "arm64" {
      bounds_header.copy(to: fp"{generated_dir}/bounds.h", overwrite: true)
    }
    let rq_asm = work / f"{arch}-rq-offsets.s"
    let rq_header = if arch == "arm64" { fp"{generated_dir}/rq-offsets.h" } else { work / "x86-rq-offsets.h" }
    compile_offset(source, compiler, arch, "rq-offsets", "kernel/sched/rq-offsets.c", "__RQ_OFFSETS_H__", rq_asm, rq_header, work)
    if arch == "arm64" {
      arm64_rq = rq_header.read_bytes()?
    } else {
      let x86_rq = rq_header.read_bytes()?
      if x86_rq != arm64_rq {
        return Err(error.failure("x86_64 and aarch64 rq-offsets.h outputs differ"))?
      }
    }
  }
}

proc check_manifest(manifest_path: Path, root: Path) [fs, error] {
  let manifest = json.read(manifest_path)?.require(Manifest)?
  validate_manifest_shape(manifest)
  validate_package_inputs(manifest, root)
  validate_outputs(manifest, root)
  print f"verified {manifest.generated.len()} recorded generated files in {root}"
}

cli main check(manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux") [fs, env, error] {
  check_manifest(manifest, root)
}

cli main generate(source: Path, llvm: Path, out: Path, manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux") [fs, process, env, error] {
  let pins = json.read(manifest)?.require(Manifest)?
  validate_manifest_shape(pins)
  validate_package_inputs(pins, root)
  let source_root = path.absolute(source)?
  validate_source_inputs(pins, source_root)
  let compiler = pinned_clang(path.absolute(llvm)?)?
  let applet = xsh_awk_applet()?
  let xsh = process.which("xsh")?
  let out_root = path.absolute(out)?
  out_root.mkdir()
  tempdir work {
    produce(source_root, root, out_root, work, compiler, xsh, applet)
  }
  for record in pins.generated {
    let output = fp"{out_root}/{record.file}"
    guard output.exists()? else {
      return Err(error.failure(f"generator did not write {record.file}"))?
    }
    let digest = output.read_bytes()?.sha256().hex()
    print f"generated {record.file} {digest}"
  }
}

cli main verify(source: Path, llvm: Path, manifest: Path = p"packages/linux/regeneration.json", root: Path = p"packages/linux") [fs, process, env, error] {
  let pins = json.read(manifest)?.require(Manifest)?
  validate_manifest_shape(pins)
  validate_package_inputs(pins, root)
  validate_outputs(pins, root)
  let source_root = path.absolute(source)?
  validate_source_inputs(pins, source_root)
  let compiler = pinned_clang(path.absolute(llvm)?)?
  let applet = xsh_awk_applet()?
  let xsh = process.which("xsh")?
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
