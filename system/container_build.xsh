##! Native profile execution: one saved PM plan becomes verified artifacts, a runtime generation, and atomic image outputs.
#!/bin/xsh
use pm.generation as pm_generation
use pm.plan_json as pm_plan_json
use pm.types as pm_types
use pm.util as pm_util
use system.activation
use system.container_output
use system.efi
use system.image
use system.installed_activation
use system.kept_files
use system.profile as system_profile
use system.saved_files
use system.types

error ContainerBuildError = Failed : InvalidData

pure container_output_root() -> Path {
  p"/output"
}

pure container_build_plan_path() -> Path {
  fp"{container_output_root()}/build-plan.json"
}

pure container_generation_plan_path() -> Path {
  fp"{container_output_root()}/generation-plan.json"
}

## Shared proofs must resolve to a regular file in the checkout's guest directory.
export proc container_guest_proof_source(root: Path, profile: types.SystemProfile) [fs, error] -> Result[Path, Error] {
  let guest = root.resolve()? / "guest"
  let source = (guest / f"{profile.name}-proof.xsh").resolve()?
  guard source.parent == guest and source.is_file()? else {
    return Err(ContainerBuildError.Failed(f"invalid guest proof source: {source}"))
  }
  Ok(source)
}

pure container_store_root() -> Path {
  p"/artifacts"
}

pure container_repo_root() -> Path {
  p"/src/laputa"
}

# The checkout tools the image build runs. `container_image_tools` lists every one, the system key hashes that list, and the build reaches each only through these accessors, so a tool the build runs cannot be left out of the key.
pure container_tool_mkfs_ext4(root: Path) -> Path {
  fp"{root}/packages/laputa-fs/files/mkfs.ext4.xsh"
}

pure container_tool_mkfs_vfat(root: Path) -> Path {
  fp"{root}/packages/laputa-fs/files/mkfs.vfat.xsh"
}

pure container_tool_fat_put(root: Path) -> Path {
  fp"{root}/packages/laputa-fs/files/fat-put.xsh"
}

## A checkout tool the image build runs, by the name the system key records it under.
export type ImageTool = {name: Str, path: Path}

## Every checkout tool the image build runs; the system key hashes each, so changing one rebuilds the cached disk images.
export pure container_image_tools(root: Path) -> List[ImageTool] {
  [
    {name: "mkfs.ext4", path: container_tool_mkfs_ext4(root)},
    {name: "mkfs.vfat", path: container_tool_mkfs_vfat(root)},
    {name: "fat-put", path: container_tool_fat_put(root)},
  ]
}

# `/output` is a host bind mount and may be case-folding (notably on macOS),
# while the target ext4 generation is case-sensitive.  Keep every mutable root,
# generation, and image path beneath the container-local temporary workspace;
# only one complete, verified system bundle crosses this boundary.
pure container_work_build_plan(work: Path) -> Path {
  fp"{work}/build-plan.json"
}

pure container_work_generation_manifest(work: Path) -> Path {
  fp"{work}/generation.json"
}

pure container_work_kernel(work: Path) -> Path {
  fp"{work}/vmlinuz"
}

pure container_work_rootfs(work: Path) -> Path {
  fp"{work}/rootfs.ext4"
}

pure container_work_disk(work: Path) -> Path {
  fp"{work}/disk.img"
}

proc container_load_profile(name: Str) -> Result[types.SystemProfile] {
  system_profile.load_system_profile(name, p"/src/laputa/profiles")?
}

## Install the installed-disk lifecycle programs and their imports under
## `/usr/lib/laputa-lifecycle`, the only module path they run with.
export proc container_install_lifecycle_programs(root: Path, overlay: Path) [fs, error] {
  let modules = fp"{overlay}/usr/lib/laputa-lifecycle"
  fs.install(
    fp"{root}/installer/rootfs_size.xsh",
    fp"{modules}/installer/rootfs_size.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )
  for name in ["distribution.xsh", "signed_head.xsh"] {
    fs.install(fp"{root}/pm/{name}", fp"{modules}/pm/{name}", 0o644, parents: true, overwrite: true)
  }
  for name in ["activation.xsh", "boot_next.xsh", "efi.xsh", "ext4_files.xsh", "image.xsh", "installed_activation.xsh", "installed_disk.xsh", "installed_loader.xsh", "installed_state.xsh", "kept_files.xsh", "release_head.xsh", "saved_files.xsh", "update_pack.xsh", "updater.xsh"] {
    fs.install(fp"{root}/system/{name}", fp"{modules}/system/{name}", 0o644, parents: true, overwrite: true)
  }
  for name in ["generation-watchdog.xsh", "installed-state-boot.xsh", "laputa-generation.xsh", "laputa-update.xsh"] {
    fs.install(fp"{root}/guest/{name}", fp"{modules}/{name}", 0o644, parents: true, overwrite: true)
  }
}

# What a generation needs to run from an installed disk: the early boot hook that mounts state and settles a pending generation, laputa-generation, and laputa-update.
proc container_install_state_lifecycle(root: Path, overlay: Path) {
  container_install_lifecycle_programs(root, overlay)
  for name in ["laputa-generation", "laputa-update"] {
    fs.install(fp"{root}/guest/{name}", fp"{overlay}/usr/bin/{name}", 0o755, parents: true, overwrite: true)
  }
  let hook = fp"{overlay}/usr/lib/init/rc.early.d/00-installed-state.boot"
  hook.parent.mkdir()
  hook.write("""#!/bin/xsh
proc main() {
  run XSH_MODULE_PATH=/usr/lib/laputa-lifecycle /bin/xsh /usr/lib/laputa-lifecycle/installed-state-boot.xsh
}
""")
  hook.chmod(0o755)
}

proc container_install_proof(root: Path, profile: types.SystemProfile, overlay: Path) {
  let guest_proof = container_guest_proof_source(root, profile)?

  fs.install(guest_proof, fp"{overlay}/usr/lib/laputa/{profile.name}-proof.xsh", 0o755, parents: true, overwrite: true)
  fs.install(fp"{root}/system/guest_boot_probe.xsh", fp"{overlay}/usr/lib/init/rc.d/00-laputa-guest-boot-probe.boot", 0o755, parents: true, overwrite: true)
}

## Assemble the exact profile inputs used by PM for composition and census verification.
export proc container_prepare_overlay(root: Path, profile: types.SystemProfile, work: Path) -> Result[Path, Error] {
  let source = fp"{root}/profiles/{profile.name}"
  let overlay = fp"{work}/overlay"
  if ! source.exists() or ! source.is_dir() {
    return Err(ContainerBuildError.Failed(f"profile overlay is missing: {source}"))
  }

  system_profile.prepare_overlay(profile.name, fp"{root}/profiles", overlay)
  pm_generation.overlay_declare_state_format(overlay, activation.ACTIVATION_STATE_FORMAT)
  if system_profile.image_carries_proof(profile) {
    container_install_proof(root, profile, overlay)
  }
  if profile.proof.input_mode == .ProofReboot {
    fs.install(fp"{root}/profiles/qemu-maintained/usr/lib/init/rc.early.d/00-maintained-state.boot",
      fp"{overlay}/usr/lib/laputa/serial-state", 0o755, parents: true, overwrite: true)
  }
  if profile.name == "qemu-maintained" or profile.name == "qemu-maintained-xtty" {
    fs.install(fp"{root}/guest/qemu-maintained-health.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-health.xsh", 0o755, parents: true, overwrite: true)
  }
  if profile.name == "qemu-maintained" {
    fs.install(fp"{root}/guest/qemu-maintained-restore.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-restore.xsh", 0o755, parents: true, overwrite: true)
    fs.install(fp"{root}/guest/qemu-maintained-repo.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-repo.xsh", 0o755, parents: true, overwrite: true)
    fs.install(fp"{root}/guest/qemu-maintained-ntp.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-ntp.xsh", 0o755, parents: true, overwrite: true)
  }
  if profile.name == "qemu-tinyland-ghostty" {
    fs.install(fp"{root}/guest/doas-qualification.xsh", fp"{overlay}/usr/lib/laputa/doas-qualification.xsh", 0o755, parents: true, overwrite: true)
  }

  if "e2fsprogs" in profile.package_roots {
    container_install_state_lifecycle(root, overlay)
  }

  if "ca-certificates" in profile.package_roots {
    container_seed_overlay_trust_store(
      overlay,
      fp"{root}/packages/ca-certificates/files/cacert.pem",
      fp"{root}/packages/ca-certificates/files/trust-policy",
    )
  }

  pm_util.normalize_checkout_tree(overlay)
  overlay
}

## Factories the versioned trust store into a profile overlay from pinned
## package seeds, so composed images boot with readable CA roots and distrust
## policy before first network use. Only profiles whose closure includes the
## CA package get factory trust state; the bytes are ordinary overlay inputs
## covered by the generation overlay digest, not post-receipt mutations.
## container_seed_overlay_trust_store.
export proc container_seed_overlay_trust_store(overlay: Path, seed_bundle: Path, seed_policy: Path) [fs, error] -> Result[Unit, Error] {
  let generations = fp"{overlay}/var/lib/laputa/trust/generations/1"
  generations.mkdir()
  seed_bundle.copy(to: fp"{generations}/ca-certificates.crt", overwrite: true)
  seed_policy.copy(to: fp"{generations}/trust-policy", overwrite: true)
  fp"{generations}/owner".write(bytes.from_text("package-seed\n"))
  fp"{overlay}/var/lib/laputa/trust/accepted".write(bytes.from_text("1\n"))
  fp"{overlay}/var/lib/laputa/trust/active".symlink(to: p"generations/1")
}

## Reject forbidden package names in the saved generation plan.
export proc container_require_no_forbidden_packages(profile: types.SystemProfile, packages: List[Str]) [error] {
  let forbidden = system_profile.forbidden_runtime_packages(profile, packages)
  if ! forbidden.is_empty() {
    return Err(ContainerBuildError.Failed(f"{profile.name} generation includes forbidden packages: {forbidden.join(", ")}"))
  }
}

## Reject forbidden file names and ELF metadata in the composed root.
export proc container_require_no_forbidden_sonames(root: Path, profile: types.SystemProfile) [fs, error] {
  for entry in fs.walk(root, gitignore: false, hidden: true) {
    continue unless entry.kind == "file" or entry.kind == "symlink"
    if system_profile.soname_is_forbidden(profile, entry.name) {
      return Err(ContainerBuildError.Failed(f"generation contains forbidden file {entry.path}"))
    }
    continue unless entry.kind == "file"

    if let Ok(info) = elf.inspect(entry.path) {
      if system_profile.soname_is_forbidden(profile, info.soname) {
        return Err(ContainerBuildError.Failed(f"generation provides forbidden SONAME {info.soname}"))
      }

      for soname in info.needed {
        # A NEEDED entry with a slash names a path.
        if system_profile.soname_is_forbidden(profile, fp"{soname}".name) {
          return Err(ContainerBuildError.Failed(f"generation needs forbidden SONAME {soname}"))
        }
      }
    }
  }
}

proc container_stage_build_plan(work: Path) -> Result[Path] {
  let source = container_build_plan_path()
  let staged = container_work_build_plan(work)

  if ! source.exists() or ! source.is_file() or source.metadata()?.size <= 0 {
    return Err(ContainerBuildError.Failed(f"saved BuildPlan is missing or empty: {source}"))
  }

  source.copy(to: staged)

  if hash.sha256(source)?.hex() != hash.sha256(staged)?.hex() {
    return Err(ContainerBuildError.Failed("container-local BuildPlan staging does not match the saved manifest"))
  }

  staged
}

pure container_pm_argv(args: List[Str]) -> List[Str] {
  ["/bin/xsh", "/src/laputa/pm.xsh", "--"].extend(args)
}

proc container_pm(args: List[Str]) [fs, process, error] {
  let status = process.run(
    process.command_argv(
      p"/bin/xsh",
      container_pm_argv(args),
      container_repo_root(),
    ),
  )?

  if ! status.ok {
    return Err(
      ContainerBuildError.Failed(
        f"PM public command failed: {args.join(" ")}; the mounted PM checkout may not support this command",
      ),
    )
  }
}

proc container_pm_repo_build(build_plan: Path, jobs: Int) [fs, net, process, env, time, error] {
  container_pm(
    [
      "repo",
      "build",
      build_plan.display(),
      "--store",
      container_store_root().display(),
      "--jobs",
      f"{jobs}",
    ],
  )
}

proc container_generation_plan(
  build_plan: Path,
  profile: types.SystemProfile,
  overlay: Path,
) -> Result[pm_types.GenerationPlan] {
  let overlay_profile = pm_generation.overlay_profile(overlay)?
  if overlay_profile.name != profile.name {
    return Err(ContainerBuildError.Failed("generation overlay profile does not match the system profile"))
  }

  let plan = pm_plan_json.read(build_plan)?
  pm_generation.plan_profile(plan, system_profile.runtime_roots(profile, pm_types.pm_target_arch(plan.target)), overlay_profile)?
}

proc container_extract_kernel(build_plan: Path, profile: types.SystemProfile, output: Path) {
  container_pm(
    [
      "store",
      "extract",
      build_plan.display(),
      "--store",
      container_store_root().display(),
      "--package",
      profile.kernel_package,
      "--path",
      profile.kernel_path.display(),
      "--output",
      output.display(),
    ],
  )

  if ! output.exists() or ! output.is_file() or output.metadata()?.size <= 0 {
    return Err(ContainerBuildError.Failed(f"PM did not extract profile kernel {profile.kernel_path}"))
  }
}

## Bundle STUB and KERNEL into the fallback loader for a generation disk image, naming the image root's fixed PARTUUID.
export proc container_disk_loader(stub: Bytes, kernel: Bytes) [error] -> Result[Bytes, Error] {
  efi.efi_bundle(stub, kernel, image.image_root_cmdline())
}

## Refuse a ROOT with files in the folders that an installed disk keeps across updates: their bind would hide them.
export proc container_require_empty_kept_folders(root: Path) [fs, error] -> Result[Unit, Error] {
  for name in kept_files.kept_folders {
    continue unless (root / name).exists()?
    for file in saved_files.tree(root / name)? {
      guard fs.stat(file)?.kind == "dir" else { fail f"a package installs /{file.strip_prefix(root)?}, which an installed disk hides under its own /{name}" }
    }
  }
}

# A generation that carries the EFI stub boots from firmware: its disk gets an ESP holding the kernel bundled behind the stub, with the image root's fixed PARTUUID on its command line, so the image selects its own root beside another disk.
proc container_build_images(work: Path, root: Path) {
  container_require_empty_kept_folders(root)
  let rootfs = container_work_rootfs(work)
  let disk = container_work_disk(work)
  image.image_write_rootfs(root, container_tool_mkfs_ext4(container_repo_root()), rootfs)
  let stub = fp"{root}/{efi.efi_stub_path}"

  if stub.exists() {
    let loader = fp"{work}/bootx64.efi"
    let esp = fp"{work}/esp.img"
    loader.write(container_disk_loader(stub.read_bytes()?, container_work_kernel(work).read_bytes()?)?)
    let tool_root = container_repo_root()
    efi.efi_write_esp({xsh: p"/bin/xsh", mkfs_vfat: container_tool_mkfs_vfat(tool_root), fat_put: container_tool_fat_put(tool_root)}, loader, esp)
    image.write_disk(rootfs, disk, esp:)
  } else {
    image.write_disk(rootfs, disk)
  }

  image.verify_disk(disk, rootfs.metadata()?.size)
}

## The cache key of one system bundle: its generation, kernel and image format, plus the digest of each checkout tool the image build runs from `repo_root`.
export proc container_system_key(
  build_plan: Path,
  generation_manifest: Path,
  profile: types.SystemProfile,
  repo_root: Path,
) [fs, error] -> Result[Str, Error] {
  let manifest = json.read(generation_manifest)?.require(Record)?
  let generation_sha256: Str = manifest.get("generation_sha256")?.require()?
  let plan_value = json.read(build_plan)?.require(Record)?
  let nodes: List[Record] = plan_value.get("nodes")?.require()?
  var kernel_key = ""
  for node in nodes {
    let name: Str = node.get("name")?.require()?
    if name == profile.kernel_package {
      kernel_key = node.get("artifact_key")?.require(Str)?
    }
  }

  if generation_sha256.count_chars() != 64 or kernel_key.count_chars() != 64 {
    return Err(ContainerBuildError.Failed("saved plan or generation manifest has an invalid system identity"))
  }

  var tool_digests = ""
  for tool in container_image_tools(repo_root) {
    tool_digests = f"{tool_digests}{tool.name}\t{hash.sha256(tool.path)?.hex()}\n"
  }

  bytes.from_text(
    f"laputa-qemu-system-1\ngeneration\t{generation_sha256}\nkernel\t{kernel_key}\nimage-format-epoch\t5\n{tool_digests}",
  )
    .sha256()
    .hex()
}

# The bundle carries the generation's EFI stub, when it has one, so the installer image can bundle the same kernel for its own medium.
proc container_publish_execution(work: Path, root: Path, profile: types.SystemProfile) {
  let key = container_system_key(container_work_build_plan(work), container_work_generation_manifest(work), profile, container_repo_root())?
  let stub = fp"{root}/{efi.efi_stub_path}"
  let published = [
    {name: "build-plan.json", source: container_work_build_plan(work)},
    {name: "generation.json", source: container_work_generation_manifest(work)},
    {name: "vmlinuz", source: container_work_kernel(work)},
    {name: "disk.img", source: container_work_disk(work)},
  ]
  let files = if stub.exists() { [@published, {name: "stubx64.efi", source: stub}] } else { published }
  let sums = fp"{work}/{installed_activation.bundle_sums_name}"
  container_output.write_bundle_sums(sums, files)
  container_output.publish_bundle(container_output_root(), key, [@files, {name: installed_activation.bundle_sums_name, source: sums}])
}

proc container_execute_profile(profile: types.SystemProfile, jobs: Int) {
  let handle = fs.tempdir()?
  let work = handle.host_path()?
  let build_plan = container_stage_build_plan(work)?
  let overlay = container_prepare_overlay(container_repo_root(), profile, work)?
  let saved_generation_plan = pm_generation.read_generation_plan(container_generation_plan_path())?
  if saved_generation_plan != container_generation_plan(build_plan, profile, overlay)? {
    return Err(ContainerBuildError.Failed("saved generation plan differs from the current BuildPlan or overlay"))
  }

  container_require_no_forbidden_packages(profile, [artifact.package_name for artifact in saved_generation_plan.artifacts])

  container_pm_repo_build(build_plan, jobs)
  let root = fp"{work}/generation"
  let _ = pm_generation.compose(saved_generation_plan, container_store_root(), root, overlay)?
  let embedded_manifest = fp"{root}/var/lib/laputa/generation.json"
  if ! embedded_manifest.exists() or ! embedded_manifest.is_file() {
    return Err(ContainerBuildError.Failed("PM generation compose did not write /var/lib/laputa/generation.json"))
  }

  embedded_manifest.copy(to: container_work_generation_manifest(work))
  container_require_no_forbidden_sonames(root, profile)
  container_extract_kernel(build_plan, profile, container_work_kernel(work))
  container_build_images(work, root)
  container_publish_execution(work, root, profile)
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error] {
  if argv.len() != 3 or (argv[0] != "plan" and argv[0] != "build") {
    return Err(ContainerBuildError.Failed("usage: container_build <plan|build> <profile-name> <jobs>"))
  }

  let profile = container_load_profile(argv[1])?
  let jobs = argv[2] as Int
  return Err(ContainerBuildError.Failed("jobs must be positive")) when jobs < 1

  if argv[0] == "plan" {
    let handle = fs.tempdir()?
    let work = handle.host_path()?
    let overlay = container_prepare_overlay(container_repo_root(), profile, work)?
    let generation_plan = container_generation_plan(container_build_plan_path(), profile, overlay)?
    let staged = fp"{work}/generation-plan.json"
    pm_generation.write_generation_plan(staged, generation_plan)
    container_output.publish_final_file(staged, container_generation_plan_path())
    return
  }

  container_execute_profile(profile, jobs)
}
