##! Host-side helpers shared by the installer build, size report, and QEMU scripts.
use installer.installation_profile
use installer.media_host

## Read an environment setting, treating an unset or blank value as absent so
## an empty `VAR=` from a Makefile or wrapper falls back to the default.
export proc installer_env_value(name: Str, fallback: Str) [env] -> Str {
  let value = (env.get(name) ?? "").trim()

  return fallback when value == ""

  value
}

## The persistent file repository used by installer entry points when no override is set.
export proc installer_default_repo_url() [env] -> Str {
  f"file://{installer_env_value("HOME", "")}/.local/share/laputa/mirror"
}

## Read a path-valued environment setting with `installer_env_value` rules.
export proc installer_env_path(name: Str, fallback: Path) [env, error] -> Result[Path, Error] {
  fp"{installer_env_value(name, fallback.display())}"
}

## Normalize a Docker or kernel architecture spelling to the installer's arch name.
export pure installer_arch(arch: Str) -> Result[Str, Error] {
  return "aarch64" when arch == "arm64" or arch == "aarch64"

  return "x86_64" when arch == "amd64" or arch == "x86_64"

  fail f"unsupported installer arch {arch}"
}

## The profile whose composed generation the installer deploys, which `make` passes as LAPUTA_INSTALLER_PROFILE.
export proc installer_profile() [env, error] -> Result[Str, Error] {
  let profile = installer_env_value("LAPUTA_INSTALLER_PROFILE", "")

  guard profile != "" else {
    fail "LAPUTA_INSTALLER_PROFILE names the profile the installer deploys; run through make (INSTALLER_PROFILE)"
  }

  profile
}

## The profile a host installer test installs, and the explicit choice made on combined media.
export type InstallerTestProfile = {profile_name: Str, choice: installation_profile.InstallerProfile?}

## Resolve a host test's argument list against the media profile. Single-profile media take no arguments; combined media require `--profile server` or `--profile desktop`.
export proc installer_test_profile(media_profile: Str, argv: List[Str]) -> Result[InstallerTestProfile, Error] {
  match media_host.media_selection(media_profile) {
    media_host.NamedProfile(name) => {
      if !argv.is_empty() {
        return Err(error.failure(f"{name} media take no profile argument"))
      }
      return Ok(InstallerTestProfile(profile_name: name, choice: null))
    }
    media_host.CombinedMedia => {}
  }
  var choice: installation_profile.InstallerProfile? = null
  var index = 0
  while index < argv.len() {
    let arg = argv[index]
    if arg == "--profile" {
      if choice != null { return Err(error.failure("--profile may only be passed once")) }
      index += 1
      if index >= argv.len() or argv[index] == "" or argv[index].starts_with("--") {
        return Err(error.failure("--profile requires server or desktop"))
      }
      let value = argv[index]
      let parsed = installation_profile.installation_profile_parse(value) ?? { |_|
        return Err(error.failure(f"invalid profile {value}"))
      }
      choice = parsed
    } else {
      return Err(error.failure(f"unknown argument {arg}"))
    }
    index += 1
  }
  guard let selected = choice else {
    return Err(error.failure("combined media require --profile server or desktop"))
  }
  Ok(InstallerTestProfile(
    profile_name: installation_profile.installation_profile_candidate(selected),
    choice: selected,
  ))
}

## Selects the caller-specific values in the installer image build environment.
export enum InstallerBuildPurpose { Manual, QemuProof }

## Select the manual installer image build environment.
export pure installer_manual_build_purpose() -> InstallerBuildPurpose {
  Manual
}

## The CI target's ESP size in MiB. It holds the running loader, the previous one, and the one being written.
export proc installer_target_esp_mib() [env, error] -> Result[Int, Error] {
  installer_env_value("LAPUTA_TARGET_ESP_MB", "48") as Int
}

## Select the QEMU proof image build environment.
export pure installer_qemu_proof_build_purpose() -> InstallerBuildPurpose {
  QemuProof
}

## Combined media may be unattended only when the QEMU proof explicitly requested it.
export pure installer_ci_setting(selection: media_host.MediaSelection, ci: Str, qemu_proof: Str) -> Str {
  match selection {
    media_host.NamedProfile(_) => ci
    media_host.CombinedMedia => if qemu_proof == "1" and ci == "1" { "1" } else { "0" }
  }
}

## Build the environment passed to either installer image builder.
export pure installer_build_environment(
  purpose: InstallerBuildPurpose,
  xsh: Path,
  root: Path,
  work: Path,
  installer_iso: Path,
  installer_kernel: Path,
  profile: Str,
  kernel_source: Str?,
  first_boot: Path? = null,
) -> Record {
  let shared = {
    XSH_HOST: xsh.display(),
    LAPUTA_ROOT: root.display(),
    LAPUTA_INSTALLER_WORK: work.display(),
    LAPUTA_INSTALLER_ISO: installer_iso.display(),
    LAPUTA_INSTALLER_KERNEL: installer_kernel.display(),
    LAPUTA_INSTALLER_PROFILE: profile,
    LAPUTA_INSTALLER_FIRST_BOOT: if first_boot == null { "" } else { first_boot.display() },
  }

  let ci = match purpose {
    Manual => "0"
    QemuProof => "1"
  }

  if kernel_source == null {
    {...shared, LAPUTA_INSTALLER_CI: ci, LAPUTA_INSTALLER_QEMU_PROOF: ci}
  } else {
    {...shared, LAPUTA_INSTALLER_CI: ci, LAPUTA_INSTALLER_QEMU_PROOF: ci, LAPUTA_INSTALLER_KERNEL_SOURCE: kernel_source}
  }
}

## Run one step of the installer pipeline. A failing child aborts this script
## with the child's own exit code, so make and nested scripts report the
## original status instead of a wrapped error; only a signaled child is an error.
export proc installer_run_argv(target: Path, argv: List[Str], cwd: Path, envs: Record = {}) [process, error] {
  let status = process.run(process.command_argv(target, argv, cwd, envs))?

  return when status.ok

  if status.exited() {
    exit status.exit_code()?
  }

  fail f"{argv[0]} was signaled"
}

## Install the target installer's programs and their imports under
## `/usr/lib/laputa-installer`, the only module path the installer medium has.
export proc install_installer_programs(root: Path, rootfs: Path) [fs, error] {
  let library = fp"{rootfs}/usr/lib/laputa-installer"

  for name in ["setup-laputa.xsh", "installation_profile.xsh", "desktop_account.xsh", "disk_layout.xsh", "disk_selection.xsh", "phase.xsh", "payload.xsh", "state_seed.xsh", "time_zone.xsh", "verify-medium.xsh"] {
    fs.install(fp"{root}/installer/{name}", fp"{library}/{name}", 0o644, parents: true, overwrite: true)
  }

  fs.install(
    fp"{root}/installer/rootfs_size.xsh",
    fp"{library}/installer/rootfs_size.xsh",
    0o644,
    parents: true,
    overwrite: true,
  )

  for name in ["activation.xsh", "boot_next.xsh", "efi.xsh", "ext4_files.xsh", "first_boot.xsh", "image.xsh", "installed_activation.xsh", "installed_disk.xsh", "installed_loader.xsh", "installed_state.xsh", "kept_files.xsh", "saved_files.xsh", "update_pack.xsh"] {
    fs.install(fp"{root}/system/{name}", fp"{library}/system/{name}", 0o644, parents: true, overwrite: true)
  }
}
