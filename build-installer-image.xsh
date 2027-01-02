#!/bin/xsh
use installer.host
use installer.installation_profile as installation
use installer.media_host
use installer.package_roots_host
use installer.payload
use installer.rootfs_size
use system.build as system_build
use system.build_store
use system.efi
use system.image as system_image
use system.update_pack

const installer_esp_partuuid = "77777777-7777-7777-7777-777777777777"
# The image that carries both systems. Its next target is 512 MiB.
const COMBINED_CEILING = 768 * 1024 * 1024

proc run_xsh_tool(root: Path, xsh: Path, tool: Path, argv: List[Str]) [fs, process, env, error] {
  host.installer_run_argv(
    xsh,
    ["xsh", tool.display(), "--"].extend(argv),
    root,
    {XSH_MODULE_PATH: root.display(), XSH_UNIX_REAL: "1"},
  )
}

proc ensure_dev_dirs(rootfs: Path) {
  for sub in ["dev", "dev/pts", "dev/shm", "proc", "run", "sys", "tmp"] {
    let dir = fp"{rootfs}/{sub}"

    if ! dir.exists() {
      dir.mkdir()
    }
  }
}

proc append_inittab_line(rootfs: Path, line: Str) {
  let inittab = fp"{rootfs}/etc/inittab"

  return unless inittab.exists()

  var text = inittab.read_text()?

  return when line in text

  if ! text.ends_with("\n") {
    text = f"""{text}
"""
  }

  inittab.write_atomic(
    f"""{text}{line}
""",
  )
}

# The serial console QEMU's machine model provides: the PL011 UART on aarch64
# virt, the 16550 UART on x86_64 pc.
pure serial_console(arch: Str) -> Str {
  return "ttyS0" when arch == "x86_64"

  "ttyAMA0"
}

proc install_installer_tools(root: Path, rootfs: Path, arch: Str) [fs, env, error] {
  let installer_root = fp"{root}/installer"
  host.install_installer_programs(root, rootfs)

  let shells = fp"{rootfs}/etc/shells"
  let listed = shells.read_text()?
  shells.write(listed + "/usr/bin/xsh-login\n") unless "/usr/bin/xsh-login" in listed.lines()

  fp"{rootfs}/usr/bin/setup-laputa".write(
    """#!/bin/xsh
error WrapperError = Failed(message: Str)

proc main(...argv: List[Str]) [process, env, error] {
  let forwarded = ["/bin/xsh", "/usr/lib/laputa-installer/setup-laputa.xsh", "--"].extend(argv)
  let status = process.run(
    process.command_argv(
      p"/bin/xsh",
      forwarded,
      p"/",
      {XSH_MODULE_PATH: "/usr/lib/laputa-installer"},
    ),
  )?

  if ! status.ok {
    if status.exited() {
      exit status.exit_code()?
    }

    return Err(WrapperError.Failed("setup-laputa was signaled"))
  }
}

main(@args)?
""",
    mode: 0o755,
  )

  fs.install(
    fp"{installer_root}/live_root.xsh",
    fp"{rootfs}/usr/lib/init/rc.early.d/live_root.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/laputa-live.boot",
    fp"{rootfs}/usr/lib/init/rc.early.d/00-laputa-live.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/laputa-network.boot",
    fp"{rootfs}/usr/lib/init/rc.d/laputa-network.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  fs.install(
    fp"{installer_root}/setup-laputa-autoinstall.boot",
    fp"{rootfs}/usr/lib/init/rc.d/setup-laputa-autoinstall.boot",
    0o755,
    parents: true,
    overwrite: true,
  )

  append_inittab_line(rootfs, f"{serial_console(arch)}::respawn:/bin/xshi")
}

proc prune_runtime_root(rootfs: Path, arch: Str) {
  fp"{rootfs}/usr/include".remove()
  fp"{rootfs}/usr/lib/libc.a".remove()
  fp"{rootfs}/usr/lib/libclang_rt.builtins-{arch}.a".remove()
  fp"{rootfs}/usr/lib/libcrypt.a".remove()
  fp"{rootfs}/usr/lib/libdl.a".remove()
  fp"{rootfs}/usr/lib/libm.a".remove()
  fp"{rootfs}/usr/lib/libpthread.a".remove()
  fp"{rootfs}/usr/lib/librt.a".remove()
  fp"{rootfs}/usr/lib/libssp_nonshared.a".remove()
  fp"{rootfs}/usr/lib/libutil.a".remove()
  fp"{rootfs}/usr/lib/libxnet.a".remove()
}

proc installer_root_size_mb(rootfs: Path, override_mb: Str) -> Result[Int] {
  guard override_mb == "" else {
    return override_mb as Int
  }

  rootfs_size.image_size_mib(rootfs_size.tree_blocks(rootfs)?)
}

proc profile_bundle(root: Path, profile: media_host.BundleProfile, lease: build_store.BuildLease?) -> Result[media_host.ProfileBundle, Error] {
  let name = media_host.bundle_name(profile)
  let outputs = system_build.outputs(fp"{root}/target/laputa/{name}")
  let dir = lease?.dir ?? outputs.current
  let disk = fp"{dir}/disk.img"
  let receipt = fp"{dir}/generation.json"
  let kernel = fp"{dir}/vmlinuz"
  let stub = fp"{dir}/stubx64.efi"

  for artifact in [disk, receipt, kernel] {
    guard artifact.exists() and artifact.is_file() else {
      fail f"{artifact} is missing; run `laputa build {name}` (make installer-profile) first"
    }
  }

  let efi_stub = if stub.exists() and stub.is_file() { stub } else { null }
  media_host.ProfileBundle(profile:, disk:, receipt:, kernel:, efi_stub:)
}

# What the installer ships for the installed target's ESP, and the media's own ESP partition. On x86_64 the payload carries the stub and kernel separately, so the target's loader is bundled at install time with the target root's PARTUUID; the media bundles the stub with the line that selects the installer root. x86_64 media boot only through firmware, so a profile without the stub cannot make them. aarch64 has no stub yet: its installed loader is the bare kernel and its media have no ESP.
type InstallerLoaders = {installed: media_host.InstalledLoader, media: List[media_host.IsoPayload]}

proc build_loaders(work: Path, arch: Str, kernel: Path, stub: Path?, fat_tools: efi.EfiFatTools) -> Result[InstallerLoaders, Error] {
  if arch == "aarch64" {
    return InstallerLoaders(.BareKernel(kernel), [])
  }

  guard stub != null else {
    fail f"the profile bundle has no stubx64.efi: {arch} installer media boot through UEFI firmware, so the profile must carry laputa-efi-stub"
  }

  let stub_bytes = stub.read_bytes()?
  let kernel_bytes = kernel.read_bytes()?
  let media_loader = fp"{work}/media-loader.efi"
  let media_esp = fp"{work}/media-esp.img"
  media_loader.write(efi.efi_bundle(stub_bytes, kernel_bytes, payload.payload_installer_kernel_cmdline(arch))?)
  efi.efi_write_esp(fat_tools, media_loader, media_esp)
  let esp = {source: media_esp, type_guid: system_image.image_esp_partition_type_guid()?, partuuid: installer_esp_partuuid, name: "LAPUTA_INSTALLER_ESP"}
  InstallerLoaders(.StubKernel(stub, kernel), [esp])
}

proc build_filesystems(
  root: Path,
  work: Path,
  xsh: Path,
  target_esp_mb: Str,
  installer_root_mb_override: Str,
  installer_ci: Str,
) {
  fp"{work}/rootfs-installer/etc/laputa-installer".mkdir()
  fp"{work}/rootfs-installer/etc/laputa-installer/target-esp-mb".write(target_esp_mb)
  let first_boot = host.installer_env_value("LAPUTA_INSTALLER_FIRST_BOOT", "")
  let installed_document = fp"{work}/rootfs-installer/etc/laputa-installer/first-boot"
  if first_boot == "" {
    installed_document.remove(missing_ok: true)
  } else {
    fs.install(fp"{first_boot}", installed_document, 0o600, overwrite: true)
  }

  let boot_hooks = fp"{work}/rootfs-installer/etc/laputa-installer/boot-hooks"
  boot_hooks.remove()
  if installer_ci == "1" {
    fp"{work}/rootfs-installer/etc/laputa-installer/ci".write("")
    for hook in [{source: "installed-state-proof.xsh", name: "01-installed-state-proof.boot"}, {source: "installed-generation-proof.xsh", name: "02-installed-generation-proof.boot"}, {source: "qemu-developer-proof.xsh", name: "03-developer-proof.boot"}, {source: "workstation-proof-hook.xsh", name: "04-workstation-proof.boot"}] {
      fs.install(fp"{root}/guest/{hook.source}", fp"{boot_hooks}/{hook.name}", 0o755)
    }
  } else {
    fp"{work}/rootfs-installer/etc/laputa-installer/ci".remove()
  }

  let installer_root = fp"{work}/installer-root.ext4"
  let installer_root_mb = installer_root_size_mb(fp"{work}/rootfs-installer", installer_root_mb_override)?
  installer_root.write("")
  installer_root.truncate(installer_root_mb * 1024 * 1024)

  run_xsh_tool(
    root,
    xsh,
    fp"{work}/rootfs-tools/usr/bin/mkfs.ext4",
    [
      "-q",
      "-O",
      "^64bit,^metadata_csum",
      "-E",
      "no_copy_xattrs",
      "-L",
      "LAPUTA_ROOT",
      "-d",
      fp"{work}/rootfs-installer".display(),
      installer_root.display(),
    ],
  )
}

# Refuse media that cannot reconstruct the exact input release.
proc proven_installer_pack(base: update_pack.Base?, target: update_pack.Release, pack: Path, jobs: Int) {
  let _ = update_pack.make(base, target, pack, jobs)?
  let scratch = fs.tempdir_in(pack.parent())?
  let directory = scratch.host_path()?
  let rebuilt = update_pack.Release(root: directory / "root", kernel: directory / "kernel", receipt: directory / "receipt")
  let actual = update_pack.apply(pack, base, rebuilt)?
  guard actual == update_pack.digests(target)? else { fail "installer pack does not rebuild its input" }
}

proc build_host() {
  let root = host.installer_env_path("LAPUTA_ROOT", fs.cwd()?)?
  let arch = host.installer_arch(host.installer_env_value("LAPUTA_INSTALLER_ARCH", "aarch64"))?
  let work = host.installer_env_path("LAPUTA_INSTALLER_WORK", fp"{root}/target/laputa-installer-{arch}")?
  let iso = host.installer_env_path("LAPUTA_INSTALLER_ISO", fp"{work}/laputa-installer-{arch}.iso")?
  let kernel = host.installer_env_path("LAPUTA_INSTALLER_KERNEL", fp"{work}/laputa-installer-{arch}.vmlinuz")?
  let kernel_source_raw = host.installer_env_value("LAPUTA_INSTALLER_KERNEL_SOURCE", "")
  let repo_url = host.installer_env_value("LAPUTA_REPO_URL", host.installer_default_repo_url())
  let selection = media_host.media_selection(host.installer_profile()?)
  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  let target_esp_mb = f"{host.installer_target_esp_mib()?}"
  let installer_root_mb = host.installer_env_value("LAPUTA_INSTALLER_ROOT_MB", "")
  let installer_ci = host.installer_env_value("LAPUTA_INSTALLER_CI", "1")
  let combined = selection is media_host.CombinedMedia
  if combined and arch != "x86_64" {
    fail "combined installer currently supports x86_64 only"
  }
  if combined and kernel_source_raw != "" {
    fail "combined installer requires the server profile kernel"
  }
  let primary_profile = match selection {
    media_host.CombinedMedia => media_host.Combined(installation.Server)
    media_host.NamedProfile(name) => media_host.Single(name)
  }
  let desktop = media_host.Combined(installation.Desktop)
  let outputs = system_build.outputs(fp"{root}/target/laputa/{media_host.bundle_name(primary_profile)}")
  let bundle_lease = build_store.lease_path(outputs.disk)?
  defer {
    if let held = bundle_lease {
      let _ = build_store.release_build(held)
    }
  }
  let desktop_outputs = system_build.outputs(fp"{root}/target/laputa/{media_host.bundle_name(desktop)}")
  let desktop_lease = if combined { build_store.lease_path(desktop_outputs.disk)? } else { null }
  defer {
    if let held = desktop_lease {
      let _ = build_store.release_build(held)
    }
  }
  let bundle = profile_bundle(root, primary_profile, bundle_lease)?
  let desktop_bundle = if combined { profile_bundle(root, desktop, desktop_lease)? } else { null }
  if combined {
    media_host.validate_combined_bundle(bundle, arch)
    if let candidate = desktop_bundle {
      media_host.validate_combined_bundle(candidate, arch)
    }
  }

  let roots = package_roots_host.InstallerRoots(
    installer: fp"{work}/rootfs-installer",
    tools: fp"{work}/rootfs-tools",
  )
  work.mkdir()

  for path_value in [
    fp"{work}/packages",
    roots.installer,
    roots.tools,
    fp"{work}/esp",
    fp"{work}/payload-rootfs.ext4",
    fp"{work}/payload-desktop.ext4",
    fp"{work}/laputa-installer-{arch}.img",
    fp"{work}/laputa-installer-manual-{arch}.img",
  ] {
    path_value.remove()
  }

  let jobs = host.installer_env_value("LAPUTA_INSTALLER_JOBS", "4") as Int
  package_roots_host.prepare(
    root,
    arch,
    repo_url,
    jobs,
    fp"{work}/packages",
    roots,
  )
  ensure_dev_dirs(roots.installer)
  install_installer_tools(root, roots.installer, arch)
  prune_runtime_root(roots.installer, arch)
  let boot_kernel = if kernel_source_raw == "" { bundle.kernel } else { fp"{kernel_source_raw}" }

  if ! boot_kernel.exists() {
    fail f"missing installer kernel source {boot_kernel}"
  }

  boot_kernel.copy(to: kernel, overwrite: true)
  let rootfs = fp"{work}/payload-rootfs.ext4"
  let _ = system_image.extract_root_partition(bundle.disk, rootfs)?
  defer rootfs.remove()
  let loaders = build_loaders(work, arch, boot_kernel, bundle.efi_stub, {xsh, mkfs_vfat: fp"{roots.tools}/usr/bin/mkfs.vfat", fat_put: fp"{roots.tools}/usr/lib/laputa-fs/fat-put"})?
  let linux_type = system_image.image_linux_partition_type_guid()?
  let share = fp"{roots.installer}/usr/share/laputa-installer"
  var image_payloads: List[media_host.IsoPayload] = [
    {source: rootfs, type_guid: linux_type, partuuid: payload.payload_image_partuuid(), name: "LAPUTA_PAYLOAD"},
  ]
  let desktop_rootfs = fp"{work}/payload-desktop.ext4"
  defer desktop_rootfs.remove(missing_ok: true)
  let packs = fs.tempdir_in(work)?
  if let candidate = desktop_bundle {
    let server_pack = packs.host_path()? / "server.pack"
    let desktop_pack = packs.host_path()? / "desktop.pack"
    let _ = system_image.extract_root_partition(candidate.disk, desktop_rootfs)?
    guard let stub = candidate.efi_stub else { fail "desktop profile has no stubx64.efi" }
    let server = update_pack.Release(root: rootfs, kernel: bundle.kernel, receipt: bundle.receipt)
    let desktop_release = update_pack.Release(root: desktop_rootfs, kernel: candidate.kernel, receipt: candidate.receipt)
    proven_installer_pack(null, server, server_pack, jobs)
    proven_installer_pack(update_pack.Base(root: server.root, kernel: server.kernel), desktop_release, desktop_pack, jobs)
    media_host.stage_installer_payload(share / "server", arch, loaders.installed, bundle, rootfs, server_pack)
    media_host.stage_installer_payload(share / "desktop", arch, .StubKernel(stub, candidate.kernel), candidate, desktop_rootfs, desktop_pack)
    image_payloads = media_host.combined_image_payloads(server_pack, desktop_pack, linux_type)
  } else {
    media_host.stage_installer_payload(share, arch, loaders.installed, bundle, rootfs)
  }
  build_filesystems(root, work, xsh, target_esp_mb, installer_root_mb, host.installer_ci_setting(selection, installer_ci, host.installer_env_value("LAPUTA_INSTALLER_QEMU_PROOF", "0")))
  media_host.build_installer_iso(
    iso,
    kernel,
    arch,
    [
      {source: fp"{work}/installer-root.ext4", type_guid: linux_type, partuuid: payload.payload_installer_root_partuuid(), name: "LAPUTA_INSTALLER_ROOT"},
      @image_payloads,
      @loaders.media,
    ],
  )

  if desktop_bundle != null {
    let size = fs.stat(iso)?.size
    fail f"{iso} is {size} bytes, above the ceiling of {COMBINED_CEILING} bytes (docs/INSTALLER.md#size-and-time)" when size > COMBINED_CEILING
  }

  io.write_stdout(f"""{iso}
""")
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error, io] {
  guard argv.is_empty() else {
    fail "build-installer-image.xsh does not accept subcommands"
  }

  build_host()
}
