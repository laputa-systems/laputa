##! Static SDK export from pinned PM archives.
use pm.types
use pm.util
use sdk.sysroot

proc package_fixture(root: Path, name: Str, files: List[Path]) -> Result[Record] {
  let tree = fp"{root}/{name}"
  for file in files {
    let item = fp"{tree}/{file}"
    item.parent().mkdir()
    item.write(file.display())
  }
  let artifact_key = hash.sha256(bytes.from_text(name)).hex()
  let tarball = util.remote_binary_rel("x86_64", name, "1", "1", artifact_key)
  let payload = fp"{root}/{tarball}"
  payload.parent().mkdir()
  archive.create(payload, tree, files, .Tar, compression: .Gzip)
  {
    name, arch: "x86_64", ver: "1", rel: "1", deps: [], mkdeps_host: [],
    source_sha256: "", metapackage: false, artifact_key, proof_key: artifact_key,
    tarball: tarball.display(), size: payload.read_bytes()?.len(), sha256: hash.sha256(payload)?.hex(),
  }
}

proc fixture_index(root: Path, rows: List[Record]) -> Result[Str] {
  let index = fp"{root}/index.json"
  index.write_atomic(json.encode(rows)?)
  hash.sha256(index)?.hex()
}

test test_static_sdk_selects_only_target_inputs_and_keeps_existing_output [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "sdk")?
  let output = fp"{root}/sdk.tar.gz"
  let musl = package_fixture(root, "musl", [
    p"usr/include/stdio.h", p"usr/include/bits/alltypes.h", p"usr/include/unistd.h",
    p"usr/lib/libc.a", p"usr/lib/crt1.o", p"usr/lib/Scrt1.o", p"usr/lib/rcrt1.o",
    p"usr/lib/crti.o", p"usr/lib/crtn.o", p"usr/lib/libclang_rt.builtins-x86_64.a",
    p"usr/lib/libclang_rt.builtins-aarch64.a", p"usr/bin/ldd", p"usr/lib/libc.so",
  ])?
  let headers = package_fixture(root, "linux-headers", [
    p"usr/include/linux/version.h", p"usr/include/linux/types.h", p"usr/include/asm/unistd.h",
  ])?
  let target = types.X86_64LinuxMusl
  for rows in [[musl], [musl, headers, headers]] {
    let invalid = fixture_index(root, rows)?
    assert sysroot.export_static_sdk(root, invalid, target, output) is Err(_)
    assert ! output.exists()?
  }
  let pin = fixture_index(root, [musl, headers])?
  assert sysroot.export_static_sdk(root, pin, types.Aarch64LinuxMusl, output) is Err(_)
  assert sysroot.export_static_sdk(root, "wrong", target, output) is Err(_)
  assert ! output.exists()?
  let receipt = sysroot.export_static_sdk(root, pin, target, output)?
  assert receipt.target == "x86_64-linux-musl" and receipt.index_sha256 == pin
  assert receipt.packages[0].name == "musl" and receipt.packages[1].name == "linux-headers"
  let files = [entry.path for entry in archive.list(output, .Tar)?]
  assert files.len() == 13
  assert p"usr/include/unistd.h" in files and p"usr/include/linux/types.h" in files
  assert p"usr/lib/libclang_rt.builtins-x86_64.a" in files and p"usr/lib/crt1.o" in files
  assert p"usr/bin/ldd" not in files and p"usr/lib/libc.so" not in files
  assert p"usr/lib/libclang_rt.builtins-aarch64.a" not in files
  assert sysroot.export_static_sdk(root, pin, target, output) is Err(_)
  assert receipt.sha256 == hash.sha256(output)?.hex()
  let inconsistent = {...receipt.packages[1], sha256: receipt.packages[0].sha256}
  let bad_pin = fixture_index(root, [musl, inconsistent])?
  assert sysroot.export_static_sdk(root, bad_pin, target, fp"{root}/other") is Err(_)
  assert ! fp"{root}/other".exists()?
}

test test_static_sdk_rejects_incomplete_packages [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "missing")?
  let output = fp"{root}/sdk.tar.gz"
  let musl = package_fixture(root, "musl", [p"usr/include/stdio.h"])?
  let headers = package_fixture(root, "linux-headers", [p"usr/include/linux/version.h"])?
  let pin = fixture_index(root, [musl, headers])?
  assert sysroot.export_static_sdk(root, pin, types.X86_64LinuxMusl, output) is Err(_)
  assert ! output.exists()?
}
