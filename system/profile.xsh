##! Loading, validation, and deterministic identity for typed Laputa profiles.
use system.types

type SystemProfileModule = module {
  export let profile: types.SystemProfile
}

## Return whether `value` is a simple profile file stem rather than a path.
export proc valid_profile_name(value: Str) [error] -> Result[Bool, Error] {
  if value == "" or "/" in value or "\\" in value or value == "." or value == ".." {
    return false
  }

  let name_re = rx"^[a-z0-9][a-z0-9-]*$"
  name_re.matches(value)
}

## Return whether `value` can name a package at a typed profile boundary.
export proc valid_package_name(value: Str) [error] -> Result[Bool, Error] {
  let package_re = rx"^[a-z0-9][a-z0-9+._-]*$"
  package_re.matches(value)
}

## Validate a complete profile before it is used to construct any build command.
export proc validate_system_profile(value: types.SystemProfile) [error] -> Result[Unit, Error] {
  guard valid_profile_name(value.name) else {
    return Err(types.LaputaError.Profile(f"invalid profile name {value.name}"))
  }

  if value.package_roots.is_empty() {
    return Err(types.LaputaError.Profile(f"{value.name} has no runtime package roots"))
  }

  var roots: Map[Bool] = {}

  for package_name in value.package_roots {
    guard valid_package_name(package_name) else {
      return Err(types.LaputaError.Profile(f"{value.name} has invalid package root {package_name}"))
    }

    if roots.get(package_name) ?? false {
      return Err(types.LaputaError.Profile(f"{value.name} names {package_name} more than once"))
    }

    roots[package_name] = true
  }

  if ! valid_package_name(value.kernel_package) {
    return Err(types.LaputaError.Profile(f"{value.name} has invalid kernel package {value.kernel_package}"))
  }

  if roots.get(value.kernel_package) ?? false {
    return Err(
      types.LaputaError.Profile(f"{value.name} must select {value.kernel_package} only as its kernel package"),
    )
  }

  if value.kernel_path == "" or value.kernel_path.starts_with(p"/") {
    return Err(types.LaputaError.Profile(f"{value.name} has an invalid kernel manifest path"))
  }

  if value.qemu_smp <= 0 or value.qemu_memory == "" or value.qemu_width <= 0 or value.qemu_height <= 0 {
    return Err(types.LaputaError.Profile(f"{value.name} has an invalid QEMU specification"))
  }

  for marker in [value.proof.cmdline_flag, value.proof.ready_marker, value.proof.success_marker, value.proof.failure_marker] {
    if marker == "" or " " in marker {
      return Err(types.LaputaError.Profile(f"{value.name} has an invalid proof marker"))
    }
  }

  var forbidden_packages: Map[Bool] = {}
  for package_name in value.forbidden_packages {
    guard valid_package_name(package_name) else {
      return Err(types.LaputaError.Profile(f"{value.name} has invalid forbidden package {package_name}"))
    }

    if forbidden_packages.get(package_name) ?? false {
      return Err(types.LaputaError.Profile(f"{value.name} names forbidden package {package_name} more than once"))
    }

    forbidden_packages[package_name] = true
  }

  var forbidden_sonames: Map[Bool] = {}
  for soname in value.forbidden_sonames {
    if soname == "" or "/" in soname or "\\" in soname {
      return Err(types.LaputaError.Profile(f"{value.name} has invalid forbidden SONAME {soname}"))
    }

    if forbidden_sonames.get(soname) ?? false {
      return Err(types.LaputaError.Profile(f"{value.name} names forbidden SONAME {soname} more than once"))
    }

    forbidden_sonames[soname] = true
  }
}

## Whether the image of VALUE holds its guest proof and what starts it. The Workstation is a system that ships, so its proofs come on a disk of their own.
export pure image_carries_proof(value: types.SystemProfile) -> Bool {
  value.name != "qemu-workstation"
}

## Load one named profile from `profiles_root` and validate its typed export.
export proc load_system_profile(name: Str, profiles_root: Path) [fs, error] -> Result[types.SystemProfile, Error] {
  guard valid_profile_name(name) else {
    return Err(types.LaputaError.Profile(f"invalid profile name {name}"))
  }

  let source = fp"{profiles_root}/{name}.xsh"

  return Err(types.LaputaError.Profile(f"unknown profile {name}")) unless source.exists()

  let exports = module.load(source)?.require(SystemProfileModule)?
  let value = exports.profile
  validate_system_profile(value)
  value
}

## Copy the overlay in SOURCE to the new directory OUTPUT. A link inside the overlay stays a link, because its target may exist only in the image; a link to another profile's file becomes that file.
export proc copy_overlay(source: Path, output: Path) [fs, error] -> Result[Unit, Error] {
  let root = path.absolute(source)?.normalize()
  let _ = fs.copy_tree(root, output, parents: true, overwrite: true)?
  for entry in fs.walk(root, hidden: true)? {
    continue unless entry.kind == "symlink"
    let link = entry.path.readlink()?
    continue when f"{link}".starts_with("/")
    let target = fp"{entry.path.parent()}/{link}".normalize()
    continue when f"{target}".starts_with(f"{root}/")
    let copy = fp"{output}/{entry.path.relative_to(root)}"
    copy.unlink()
    let _ = fs.copy_file(target, copy)?
  }
}

## Compute a canonical digest from all semantic profile fields.
export proc digest(value: types.SystemProfile) [error] -> Result[Str, Error] {
  validate_system_profile(value)
  let development = if value.development { "true" } else { "false" }
  let body = f"""laputa-system-profile-2
name\t{value.name}
development\t{development}
roots\t{value.package_roots.join(",")}
kernel-package\t{value.kernel_package}
kernel-path\t{value.kernel_path}
smp\t{value.qemu_smp}
memory\t{value.qemu_memory}
width\t{value.qemu_width}
height\t{value.qemu_height}
gpu\t{types.qemu_gpu_text(value.qemu_gpu)}
audio\t{types.qemu_audio_text(value.qemu_audio)}
forbidden-packages\t{value.forbidden_packages.join(",")}
forbidden-sonames\t{value.forbidden_sonames.join(",")}
proof-flag\t{value.proof.cmdline_flag}
proof-ready\t{value.proof.ready_marker}
proof-success\t{value.proof.success_marker}
proof-failure\t{value.proof.failure_marker}
proof-input-mode\t{types.proof_input_mode_text(value.proof.input_mode)}
"""
  bytes.from_text(body).sha256().hex()
}

## Packages whose recipes declare x86_64 only. The catalog omits a package whose
## architectures exclude a target, so a profile that names one of these roots is
## planned without it on another architecture. `tests/system/profile.xsh` keeps
## this list equal to the recipes' declared architectures.
export const x86_64_only_packages: List[Str] = [
  "amd-ucode",
  "chromium",
  "laputa-efi-stub",
  "linux-exec-trace",
  "linux-hwsim",
  "play",
]

## The package roots VALUE selects for ARCH. A root whose package is built only
## for x86_64 is left out on another architecture, where no recipe exists for it.
export pure runtime_roots(value: types.SystemProfile, arch: Str) -> List[Str] {
  [name for name in value.package_roots if arch == "x86_64" or !(name in x86_64_only_packages)]
}

## The runtime packages of a generation that the profile forbids, in generation order.
export pure forbidden_runtime_packages(value: types.SystemProfile, runtime_packages: List[Str]) -> List[Str] {
  [name for name in runtime_packages if name in value.forbidden_packages]
}

## Whether `soname` belongs to a library the profile forbids.
export pure soname_is_forbidden(value: types.SystemProfile, soname: Str) -> Bool {
  for entry in value.forbidden_sonames {
    return true when soname == entry

    if soname.starts_with(entry) and soname.byte_len() > entry.byte_len() {
      let next = soname.byte_slice(entry.byte_len(), 1)
      return true when next == "." or next == "-" or next in ["0", "1", "2", "3", "4", "5", "6", "7", "8", "9"]
    }
  }

  false
}
