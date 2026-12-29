##! Check the canonical interpreter and the exact producer ELF without using host libraries.
use pm.proof
use pm.util as pm_util
use packages.upstream_pins

proc main(root = p"/rootfs") [fs, env, error] {
  guard proof.package_version(root, "crabc-runtime")? == upstream_pins.crabc_revision else {
    fail "unexpected Crabc runtime revision"
  }
  let arch = pm_util.target_arch()?
  let expected = match arch {
    "x86_64" => "e2ab5e2f2df0dff47f7222e8a08c4a34994540701d09ae5432361ba8dbb1cac4"
    "aarch64" => "7b73fbf19c1e4cd2b6c9a2cee34d6e15cc177e7615bae21e9f64899fe18e57eb"
    else => { fail "unsupported Crabc architecture" }
  }
  let loader = fp"{root}/usr/lib/ld-crabc-{arch}.so.1"
  guard loader.readlink()? == p"crabc/libc.so" and hash.sha256(loader)?.hex() == expected else {
    fail "Crabc interpreter does not resolve to the pinned image"
  }
  print "crabc-runtime ok"
}
