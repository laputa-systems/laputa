##! The Asterinas viability bundle identity, manifest, Firecracker configuration and checksums.

const DIGEST = rx"^[0-9a-f]{64}$"

## The ordered members of a bundle's SHA256SUMS.
export const bundle_artifacts = [
  "kernel.elf",
  "laputa-root.ext2",
  "laputa-initramfs.cpio.gz",
  "pm-plan.json",
  "generation.json",
  "inputs.lock",
  "package-tools-image",
  "manifest.json",
  "firecracker.json",
]

## Every input that names a viability bundle and its manifest.
export type BundleIdentity = {
  mode: Str,
  generation: Str,
  xsh_commit: Str,
  xsh_build_inputs_sha256: Str,
  asterinas_commit: Str,
  asterinas_source_snapshot_sha256: Str,
  asterinas_source_state: Str,
  toolchain_channel: Str,
  kernel_build_config: Str,
  dev_version: Str,
  dev_image_id: Str,
  dev_image_digest: Str,
  cargo_version: Str,
  rustc_version: Str,
  gcc_version: Str,
  firecracker_version: Str,
  firecracker_binary_sha256: Str,
  package_tools_image: Str,
  kernel_sha256: Str,
  root_sha256: Str,
  initramfs_sha256: Str,
  proof_source_path: Str,
  proof_source_sha256: Str,
  xsh_test_sha256: Str,
  guest_memory_mib: Int,
}

## The content-addressed bundle key.
export pure bundle_key(identity: BundleIdentity) -> Str {
  let text = f"{identity.mode}\n{identity.generation}\n{identity.xsh_commit}\n{identity.xsh_build_inputs_sha256}\n{identity.asterinas_commit}\n{identity.asterinas_source_snapshot_sha256}\n{identity.asterinas_source_state}\n{identity.toolchain_channel}\n{identity.kernel_build_config}\n{identity.dev_image_id}\n{identity.dev_image_digest}\n{identity.cargo_version}\n{identity.rustc_version}\n{identity.gcc_version}\n{identity.firecracker_version}\n{identity.firecracker_binary_sha256}\n{identity.package_tools_image}\n{identity.kernel_sha256}\n{identity.root_sha256}\n{identity.initramfs_sha256}\n{identity.proof_source_sha256}\n{identity.xsh_test_sha256}\n{identity.guest_memory_mib}\nwritable-runtime-root-v1\n"
  hash.sha256(bytes.from_text(text)).hex()
}

## The bundle manifest.
export proc manifest_json(identity: BundleIdentity, key: Str) -> Result[Str, Error] {
  let corpus: Record? = if identity.xsh_test_sha256 == "" {
    null
  } else {
    {source_sha256: identity.xsh_test_sha256}
  }
  let manifest = {
    schema_version: 1,
    build_key: key,
    profile: identity.mode,
    pm_generation: identity.generation,
    machine: {vcpu_count: 2, memory_mib: identity.guest_memory_mib},
    xsh: {commit: identity.xsh_commit, build_inputs_sha256: identity.xsh_build_inputs_sha256},
    asterinas: {
      commit: identity.asterinas_commit,
      source_snapshot_sha256: identity.asterinas_source_snapshot_sha256,
      source_state: identity.asterinas_source_state,
      kernel_build_config: identity.kernel_build_config,
    },
    toolchain: {
      dev_image: f"asterinas/dev:{identity.dev_version}",
      image_id: identity.dev_image_id,
      digest: identity.dev_image_digest,
      rust_channel: identity.toolchain_channel,
      cargo: identity.cargo_version,
      rustc: identity.rustc_version,
      gcc: identity.gcc_version,
    },
    firecracker: {version: identity.firecracker_version, binary_sha256: identity.firecracker_binary_sha256},
    package_tools_image: identity.package_tools_image,
    guest_tests: {
      profile_proof: {path: identity.proof_source_path, sha256: identity.proof_source_sha256},
      xsh_corpus: corpus,
    },
    artifacts: {
      kernel: {path: "kernel.elf", sha256: identity.kernel_sha256},
      rootfs: {path: "laputa-root.ext2", format: "ext2", sha256: identity.root_sha256},
      initramfs: {path: "laputa-initramfs.cpio.gz", format: "newc+gzip", sha256: identity.initramfs_sha256},
    },
  }
  Ok(json.encode(manifest, pretty: true)? + "\n")
}

## The Firecracker configuration for one bundle.
export proc firecracker_json(
  kernel: Path,
  initramfs: Path,
  root: Path,
  guest_memory_mib: Int,
) -> Result[Str, Error] {
  let configuration = {
    "boot-source": {
      kernel_image_path: f"{kernel}",
      initrd_path: f"{initramfs}",
      boot_args: "console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init",
    },
    drives: [{drive_id: "laputa-root", path_on_host: f"{root}", is_root_device: true, is_read_only: false}],
    "machine-config": {vcpu_count: 2, mem_size_mib: guest_memory_mib},
  }
  Ok(json.encode(configuration, pretty: true)? + "\n")
}

## Write SHA256SUMS for the ordered bundle members.
export proc write_checksums(directory: Path) [fs, error] {
  var lines: List[Str] = []
  for name in bundle_artifacts {
    let digest = hash.digest_file(fp"{directory}/{name}", "sha256")?.hex()
    lines += [f"{digest}  {name}"]
  }
  fp"{directory}/SHA256SUMS".write(lines.join("\n") + "\n")
}

## The output `sha256sum -c` produces for one directory's SHA256SUMS.
export type ChecksumCheck = {ok: Bool, stdout: Str, stderr: Str}

## Verify a bundle directory's SHA256SUMS, reporting the standard tool's output lines.
export proc verify_checksums(directory: Path) [fs, error] -> Result[ChecksumCheck, Error] {
  let sums_path = fp"{directory}/SHA256SUMS"
  guard (sums_path.kind()? ?? "") == "file" else {
    return Ok(ChecksumCheck(
      ok: false,
      stdout: "",
      stderr: "sha256sum: SHA256SUMS: No such file or directory\n",
    ))
  }
  let text = sums_path.read_text()?
  var lines: List[Str] = []
  if text != "" {
    let parts = text.split("\n")
    let count = if text.ends_with("\n") { parts.len() - 1 } else { parts.len() }
    for index in range(count) {
      lines += [parts[index]]
    }
  }
  if lines.is_empty() {
    return Ok(ChecksumCheck(
      ok: false,
      stdout: "",
      stderr: "sha256sum: SHA256SUMS: no checksum lines found\n",
    ))
  }
  var out: List[Str] = []
  var err: List[Str] = []
  var mismatches = 0
  var total = 0
  for line in lines {
    total += 1
    var expected = ""
    var name = ""
    if line.byte_len() >= 66 {
      let marker = line.byte_slice(64, 2)
      if (marker == "  " or marker == " *") and DIGEST.matches(line.byte_slice(0, 64)) {
        expected = line.byte_slice(0, 64)
        name = line.byte_slice(66, line.byte_len() - 66)
      }
    }
    if expected == "" {
      mismatches += 1
      continue
    }
    let path = fp"{directory}/{name}"
    let kind = path.kind(follow_symlinks: true)? ?? ""
    if kind != "file" {
      out += [f"{name}: FAILED"]
      err += [f"sha256sum: can't open '{name}': No such file or directory"]
      mismatches += 1
      continue
    }
    let digest = hash.digest_file(path, "sha256")?.hex()
    if digest == expected {
      out += [f"{name}: OK"]
    } else {
      out += [f"{name}: FAILED"]
      mismatches += 1
    }
  }
  if mismatches > 0 {
    err += [f"sha256sum: WARNING: {mismatches} of {total} computed checksums did NOT match"]
  }
  let stdout = if out.is_empty() { "" } else { out.join("\n") + "\n" }
  let stderr = if err.is_empty() { "" } else { err.join("\n") + "\n" }
  Ok(ChecksumCheck(ok: mismatches == 0, stdout:, stderr:))
}

## The lines of `path` with `prefix` at the start removed, as `sed -n 's/^prefix//p'` prints them.
export proc strip_prefix_lines(path: Path, prefix: Str) [fs, error] -> Result[Str, Error] {
  let text = path.read_text()?
  var lines: List[Str] = []
  if text != "" {
    let parts = text.split("\n")
    let count = if text.ends_with("\n") { parts.len() - 1 } else { parts.len() }
    for index in range(count) {
      lines += [parts[index]]
    }
  }
  var matched: List[Str] = []
  for line in lines {
    if line.starts_with(prefix) {
      matched += [line[prefix.byte_len()..]]
    }
  }
  Ok(matched.join("\n"))
}
