##! Export the static C sysroot from a pinned local PM mirror.
use pm.digest as pm_digest
use pm.remote
use pm.types
use pm.util

## An external pin for the exported sysroot and the PM inputs that supplied it.
export type StaticSdkReceipt = {target: Str, sha256: Str, index_sha256: Str, packages: List[types.RemotePackage]}

proc sdk_package(rows: List[Record], arch: Str, name: Str) -> Result[types.RemotePackage, Error] {
  let matches = [
    remote.decode_remote_package(row)?
    for row in rows
    if row.get("name")?.require(Str)? == name and row.get("arch")?.require(Str)? == arch
  ]
  if matches.len() != 1 {
    return Err(types.PmError.PackageContract(f"expected one {arch}/{name} package"))
  }
  let pkg = matches[0]
  if pkg.metapackage or ! pm_digest.digest_is_sha256(pkg.artifact_key) or ! pm_digest.digest_is_sha256(pkg.proof_key) {
    return Err(types.PmError.PackageContract(f"missing SDK package provenance for {name}"))
  }
  if pkg.tarball != util.remote_binary_rel(arch, name, pkg.ver, pkg.rel, pkg.artifact_key).display() {
    return Err(types.PmError.PackageContract(f"unexpected SDK payload path for {name}"))
  }
  pkg
}

proc sdk_extract(mirror: FsRoot, pkg: types.RemotePackage, stage: Path, required: List[Path]) -> Result[List[Path], Error] {
  let rel: RelPath = fp"{pkg.tarball}".require()?
  let payload = mirror.read_bytes(rel)?
  if payload.len() != pkg.size or hash.sha256(payload).hex() != pkg.sha256 {
    return Err(types.PmError.PackageContract(f"payload mismatch for {pkg.name}"))
  }
  let selected = collect {
    for entry in archive.list(payload, .Tar, compression: .Gzip)? {
      let name = entry.path.display()
      let mandatory = entry.path in required
      if mandatory or (name.starts_with("usr/include/") and name.ends_with(".h")) {
        if entry.kind != .File or (mandatory and (entry.size ?? 0) == 0) {
          return Err(types.PmError.PackageContract(f"invalid SDK file {name}"))
        }
        yield entry.path
      }
    }
  }
  for file in required {
    if file not in selected {
      return Err(types.PmError.PackageContract(f"{pkg.name} lacks {file}"))
    }
  }
  archive.extract(payload, stage, .Tar, compression: .Gzip, members: selected, modes: .Exact)
  selected
}

## Write a new tar.gz from local PM payloads bound to a caller-supplied index SHA-256.
export proc export_static_sdk(mirror: Path, index_sha256: Str, target: types.Target, output: Path) [fs, error] -> Result[StaticSdkReceipt, Error] {
  let root = fs.open_root(mirror)?
  let index = root.read_bytes(p"index.json")?
  if hash.sha256(index).hex() != index_sha256 {
    return Err(types.PmError.PackageContract("SDK index SHA-256 mismatch"))
  }
  let rows: List[Record] = json.decode(index as Str)?.require()?
  let arch = types.pm_target_arch(target)
  if target == .TargetReserved {
    return Err(types.PmError.PackageContract("unsupported SDK target"))
  }
  let musl = sdk_package(rows, arch, "musl")?
  let headers = sdk_package(rows, arch, "linux-headers")?
  tempdir stage {
    let libc = sdk_extract(root, musl, stage, [
      p"usr/include/stdio.h", p"usr/include/bits/alltypes.h",
      p"usr/lib/libc.a", p"usr/lib/crt1.o", p"usr/lib/Scrt1.o", p"usr/lib/rcrt1.o",
      p"usr/lib/crti.o", p"usr/lib/crtn.o", fp"usr/lib/libclang_rt.builtins-{arch}.a",
    ])?
    let uapi = sdk_extract(root, headers, stage, [
      p"usr/include/linux/version.h", p"usr/include/linux/types.h", p"usr/include/asm/unistd.h",
    ])?
    archive.create(output, stage, libc.extend(uapi), .Tar, compression: .Gzip)
  }
  {target: types.target_text(target), sha256: hash.sha256(output)?.hex(), index_sha256, packages: [musl, headers]}
}
