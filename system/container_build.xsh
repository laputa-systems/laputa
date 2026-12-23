##! Native profile execution: one saved PM plan becomes verified artifacts, a runtime generation, and atomic image outputs.
#!/bin/xsh
use pm.generation as pm_generation
use pm.plan_json as pm_plan_json
use pm.types as pm_types
use pm.util as pm_util
use system.container_output
use system.efi
use system.image
use system.installed_activation
use system.profile as system_profile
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

pure container_overlay_root(name: Str) -> Path {
  fp"/src/laputa/profiles/{name}"
}

pure container_guest_proof_source(profile: types.SystemProfile) -> Path {
  fp"/src/laputa/guest/{profile.name}-proof.xsh"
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
  for name in ["activation.xsh", "boot_next.xsh", "efi.xsh", "image.xsh", "installed_activation.xsh", "installed_disk.xsh", "installed_loader.xsh", "installed_state.xsh", "rescue.xsh"] {
    fs.install(fp"{root}/system/{name}", fp"{modules}/system/{name}", 0o644, parents: true, overwrite: true)
  }
  for name in ["installed-state-boot.xsh", "laputa-generation.xsh"] {
    fs.install(fp"{root}/guest/{name}", fp"{modules}/{name}", 0o644, parents: true, overwrite: true)
  }
}

# What a generation needs to run from an installed disk: the early boot hook that mounts state and settles a pending generation, laputa-generation, and the hooks the installer proofs drive.
proc container_install_state_lifecycle(overlay: Path) {
  let root = container_repo_root()
  container_install_lifecycle_programs(root, overlay)
  fs.install(fp"{root}/guest/installed-state-proof.xsh", fp"{overlay}/usr/lib/init/rc.d/01-installed-state-proof.boot", 0o755, parents: true, overwrite: true)
  fs.install(fp"{root}/guest/installed-generation-proof.xsh", fp"{overlay}/usr/lib/init/rc.d/02-installed-generation-proof.boot", 0o755, parents: true, overwrite: true)
  fs.install(fp"{root}/guest/laputa-generation", fp"{overlay}/usr/bin/laputa-generation", 0o755, parents: true, overwrite: true)
  let hook = fp"{overlay}/usr/lib/init/rc.early.d/00-installed-state.boot"
  hook.parent.mkdir()
  hook.write("""#!/bin/xsh
proc main() {
  run XSH_MODULE_PATH=/usr/lib/laputa-lifecycle /bin/xsh /usr/lib/laputa-lifecycle/installed-state-boot.xsh
}
""")
  hook.chmod(0o755)
}

# Copies one entry of the profile overlay rooted at `profile_root`. A link inside that overlay is a link of the finished image, where packages may supply its target, so it is kept.
# A link into another profile shares that profile's entry and has no meaning in the image, so what it names is copied under the other profile's root.
proc copy_overlay_entry(profile_root: Path, source: Path, dest: Path) {
  if ! source.is_symlink() {
    if source.is_dir() {
      dest.mkdir()
      for entry in fs.children(source)? {
        copy_overlay_entry(profile_root, entry.path, fp"{dest}/{entry.name}")
      }
    } else {
      fs.install(source, dest, source.metadata()?.mode.bit_and(0o7777), parents: true, overwrite: true)
    }
    return
  }

  let target = source.readlink()?
  let shared = fp"{source.parent}/{target}".normalize()
  if target.starts_with(p"/") or shared.starts_with(profile_root) {
    dest.symlink(to: target)
    return
  }

  let profiles = profile_root.parent
  guard shared.starts_with(profiles) and shared != profiles else {
    return Err(ContainerBuildError.Failed(f"overlay link {source} leaves the profiles: {target}"))
  }
  let owner = shared.relative_to(profiles).display().split("/")[0]
  copy_overlay_entry(fp"{profiles}/{owner}", shared, dest)
}

## Copies a profile's overlay to `dest`, resolving links into other profiles and keeping links within a profile.
export proc container_copy_overlay(profile_root: Path, dest: Path) [fs, error] -> Result[Unit, Error] {
  let root = profile_root.resolve()?
  copy_overlay_entry(root, root, dest)
}

proc container_prepare_overlay(profile: types.SystemProfile, work: Path) -> Result[Path] {
  let source = container_overlay_root(profile.name)
  let overlay = fp"{work}/overlay"
  let guest_proof = container_guest_proof_source(profile)

  if ! source.exists() or ! source.is_dir() {
    return Err(ContainerBuildError.Failed(f"profile overlay is missing: {source}"))
  }

  if ! guest_proof.exists() or ! guest_proof.is_file() {
    return Err(ContainerBuildError.Failed(f"guest proof source is missing: {guest_proof}"))
  }

  container_copy_overlay(source, overlay)
  fs.install(guest_proof, fp"{overlay}/usr/lib/laputa/{profile.name}-proof.xsh", 0o755, parents: true, overwrite: true)
  fs.install(fp"{container_repo_root()}/system/guest_boot_probe.xsh", fp"{overlay}/usr/lib/init/rc.d/00-laputa-guest-boot-probe.boot", 0o755, parents: true, overwrite: true)
  if profile.name == "qemu-maintained" {
    fs.install(fp"{container_repo_root()}/guest/qemu-maintained-health.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-health.xsh", 0o755, parents: true, overwrite: true)
    fs.install(fp"{container_repo_root()}/guest/qemu-maintained-restore.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-restore.xsh", 0o755, parents: true, overwrite: true)
    fs.install(fp"{container_repo_root()}/guest/qemu-maintained-repo.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-repo.xsh", 0o755, parents: true, overwrite: true)
    fs.install(fp"{container_repo_root()}/guest/qemu-maintained-ntp.xsh", fp"{overlay}/usr/lib/laputa/qemu-maintained-ntp.xsh", 0o755, parents: true, overwrite: true)
  }
  if profile.name == "qemu-tinyland-ghostty" {
    fs.install(fp"{container_repo_root()}/guest/doas-qualification.xsh", fp"{overlay}/usr/lib/laputa/doas-qualification.xsh", 0o755, parents: true, overwrite: true)
  }

  if "e2fsprogs" in profile.package_roots {
    container_install_state_lifecycle(overlay)
  }

  if "ca-certificates" in profile.package_roots {
    container_seed_overlay_trust_store(
      overlay,
      fp"{container_repo_root()}/packages/ca-certificates/files/cacert.pem",
      fp"{container_repo_root()}/packages/ca-certificates/files/trust-policy",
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

proc container_require_no_forbidden_sonames(root: Path, profile: types.SystemProfile) {
  for entry in fs.walk(root, hidden: true) {
    continue unless entry.kind == "file"

    if let Ok(info) = elf.inspect(entry.path) {
      if system_profile.soname_is_forbidden(profile, info.soname) {
        return Err(ContainerBuildError.Failed(f"generation provides forbidden SONAME {info.soname}"))
      }

      for soname in info.needed {
        if system_profile.soname_is_forbidden(profile, soname) {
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

# A generation that carries the EFI stub boots from firmware: its disk gets an ESP holding the kernel bundled behind the stub, with the image root's fixed PARTUUID on its command line, so the image selects its own root beside another disk.
proc container_build_images(work: Path, root: Path) {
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
  let overlay = container_prepare_overlay(profile, work)?
  let saved_generation_plan = pm_generation.read_generation_plan(container_generation_plan_path())?
  if saved_generation_plan != container_generation_plan(build_plan, profile, overlay)? {
    return Err(ContainerBuildError.Failed("saved generation plan differs from the current BuildPlan or overlay"))
  }

  let forbidden = system_profile.forbidden_runtime_packages(
    profile,
    [
      artifact.package_name
      for artifact in saved_generation_plan.artifacts
    ],
  )
  if ! forbidden.is_empty() {
    return Err(
      ContainerBuildError.Failed(f"{profile.name} generation includes forbidden packages: {forbidden.join(", ")}"),
    )
  }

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
    let overlay = container_prepare_overlay(profile, work)?
    let generation_plan = container_generation_plan(container_build_plan_path(), profile, overlay)?
    let staged = fp"{work}/generation-plan.json"
    pm_generation.write_generation_plan(staged, generation_plan)
    container_output.publish_final_file(staged, container_generation_plan_path())
    return
  }

  container_execute_profile(profile, jobs)
}
