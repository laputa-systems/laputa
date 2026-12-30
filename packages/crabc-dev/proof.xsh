##! Verify that link inputs target the same runtime installed with the development sysroot.
use pm.proof
use pm.util as pm_util
use packages.upstream_pins

type Product = {target: Str, files: Map[Str]}
type Input = {name: Str, target: Str, version: Str, sha256: Str, size: Int}
type Lock = {schema_version: Int, inputs: List[Input]}

proc main(root = p"/rootfs") [fs, env, error] {
  for name in ["crabc-dev", "crabc-runtime"] {
    guard proof.package_version(root, name)? == upstream_pins.crabc_revision else {
      fail f"unexpected {name} revision"
    }
  }
  let target = f"{pm_util.target_arch()?}-unknown-linux-musl"
  let cache = fp"{root}/usr/lib/crabc-dev"
  let lock = json.read(cache / "sources.lock.json")?.require(Lock)?
  guard lock.schema_version == 1 and [item.name for item in lock.inputs] == [f"crabc-{linkage}-{target}.tar.xz" for linkage in ["dynamic", "static"]] else {
    fail "wrong Crabc source lock"
  }
  for item in lock.inputs {
    guard item.target == target and item.version == f"release-{upstream_pins.crabc_revision}" else { fail "wrong Crabc archive identity" }
    let file = cache / item.name
    guard hash.sha256(file)?.hex() == item.sha256 and file.metadata()?.size == item.size else { fail "wrong Crabc archive bytes" }
  }
  let stage = fs.tempdir()?
  defer { stage.close()? }
  let sdk = stage.host_path()?
  archive.extract(cache / lock.inputs[0].name, sdk, .Tar, modes: .Exact)
  let product = json.read(sdk / "share/crabc/manifest.json")?.require(Product)?
  guard product.target == target else { fail "wrong Crabc sysroot target" }
  for name in product.files.keys() {
    guard hash.sha256(sdk / name)?.hex() == product.files.get(name)? else { fail f"Crabc input differs: {name}" }
  }
  guard hash.sha256(fp"{root}/usr/lib/crabc/libc.so")?.hex() == product.files.get("usr/lib/libc.so")? else {
    fail "Crabc runtime differs from link input"
  }
  print "crabc-dev ok"
}
