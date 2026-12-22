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

## The bundle manifest as `jq` prints the old filter: two-space indentation, the filter's key order and a final newline.
export proc manifest_json(identity: BundleIdentity, key: Str) -> Result[Str, Error] {
  let q_key = json.encode(key)?
  let q_profile = json.encode(identity.mode)?
  let q_generation = json.encode(identity.generation)?
  let q_xsh_commit = json.encode(identity.xsh_commit)?
  let q_xsh_inputs = json.encode(identity.xsh_build_inputs_sha256)?
  let q_asterinas_commit = json.encode(identity.asterinas_commit)?
  let q_source_snapshot = json.encode(identity.asterinas_source_snapshot_sha256)?
  let q_source_state = json.encode(identity.asterinas_source_state)?
  let q_kernel_config = json.encode(identity.kernel_build_config)?
  let q_dev_image = json.encode(f"asterinas/dev:{identity.dev_version}")?
  let q_image_id = json.encode(identity.dev_image_id)?
  let q_digest = json.encode(identity.dev_image_digest)?
  let q_channel = json.encode(identity.toolchain_channel)?
  let q_cargo = json.encode(identity.cargo_version)?
  let q_rustc = json.encode(identity.rustc_version)?
  let q_gcc = json.encode(identity.gcc_version)?
  let q_firecracker = json.encode(identity.firecracker_version)?
  let q_firecracker_sha = json.encode(identity.firecracker_binary_sha256)?
  let q_package_tools = json.encode(identity.package_tools_image)?
  let q_proof_path = json.encode(identity.proof_source_path)?
  let q_proof_sha = json.encode(identity.proof_source_sha256)?
  let q_kernel_sha = json.encode(identity.kernel_sha256)?
  let q_root_sha = json.encode(identity.root_sha256)?
  let q_initramfs_sha = json.encode(identity.initramfs_sha256)?
  var lines = [
    "{",
    "  \"schema_version\": 1,",
    f"  \"build_key\": {q_key},",
    f"  \"profile\": {q_profile},",
    f"  \"pm_generation\": {q_generation},",
    "  \"machine\": {",
    "    \"vcpu_count\": 2,",
    f"    \"memory_mib\": {identity.guest_memory_mib}",
    "  },",
    "  \"xsh\": {",
    f"    \"commit\": {q_xsh_commit},",
    f"    \"build_inputs_sha256\": {q_xsh_inputs}",
    "  },",
    "  \"asterinas\": {",
    f"    \"commit\": {q_asterinas_commit},",
    f"    \"source_snapshot_sha256\": {q_source_snapshot},",
    f"    \"source_state\": {q_source_state},",
    f"    \"kernel_build_config\": {q_kernel_config}",
    "  },",
    "  \"toolchain\": {",
    f"    \"dev_image\": {q_dev_image},",
    f"    \"image_id\": {q_image_id},",
    f"    \"digest\": {q_digest},",
    f"    \"rust_channel\": {q_channel},",
    f"    \"cargo\": {q_cargo},",
    f"    \"rustc\": {q_rustc},",
    f"    \"gcc\": {q_gcc}",
    "  },",
    "  \"firecracker\": {",
    f"    \"version\": {q_firecracker},",
    f"    \"binary_sha256\": {q_firecracker_sha}",
    "  },",
    f"  \"package_tools_image\": {q_package_tools},",
    "  \"guest_tests\": {",
    "    \"profile_proof\": {",
    f"      \"path\": {q_proof_path},",
    f"      \"sha256\": {q_proof_sha}",
    "    },",
  ]
  if identity.xsh_test_sha256 == "" {
    lines += ["    \"xsh_corpus\": null"]
  } else {
    let q_test_sha = json.encode(identity.xsh_test_sha256)?
    lines += [
      "    \"xsh_corpus\": {",
      f"      \"source_sha256\": {q_test_sha}",
      "    }",
    ]
  }
  lines += [
    "  },",
    "  \"artifacts\": {",
    "    \"kernel\": {",
    "      \"path\": \"kernel.elf\",",
    f"      \"sha256\": {q_kernel_sha}",
    "    },",
    "    \"rootfs\": {",
    "      \"path\": \"laputa-root.ext2\",",
    "      \"format\": \"ext2\",",
    f"      \"sha256\": {q_root_sha}",
    "    },",
    "    \"initramfs\": {",
    "      \"path\": \"laputa-initramfs.cpio.gz\",",
    "      \"format\": \"newc+gzip\",",
    f"      \"sha256\": {q_initramfs_sha}",
    "    }",
    "  }",
    "}",
  ]
  Ok(lines.join("\n") + "\n")
}

## The Firecracker configuration as `jq` prints it, with the final newline.
export proc firecracker_json(
  kernel: Path,
  initramfs: Path,
  root: Path,
  guest_memory_mib: Int,
) -> Result[Str, Error] {
  let q_kernel = json.encode(f"{kernel}")?
  let q_initramfs = json.encode(f"{initramfs}")?
  let q_root = json.encode(f"{root}")?
  let lines = [
    "{",
    "  \"boot-source\": {",
    f"    \"kernel_image_path\": {q_kernel},",
    f"    \"initrd_path\": {q_initramfs},",
    "    \"boot_args\": \"console=ttyS0 earlycon loglevel=error i8042.exist rdinit=/init\"",
    "  },",
    "  \"drives\": [",
    "    {",
    "      \"drive_id\": \"laputa-root\",",
    f"      \"path_on_host\": {q_root},",
    "      \"is_root_device\": true,",
    "      \"is_read_only\": false",
    "    }",
    "  ],",
    "  \"machine-config\": {",
    "    \"vcpu_count\": 2,",
    f"    \"mem_size_mib\": {guest_memory_mib}",
    "  }",
    "}",
  ]
  Ok(lines.join("\n") + "\n")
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
