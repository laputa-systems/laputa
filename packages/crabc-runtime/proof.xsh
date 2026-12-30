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
    "x86_64" => "3ba7f854ff36e3766c1e0928e6f637e737fda58fafd62eddd799c995a4e52294"
    "aarch64" => "7501c44c9622dc391b96f562c3bf05aabb1266ba84232c95d1b7cd7132b683ad"
    else => { fail "unsupported Crabc architecture" }
  }
  let loader = fp"{root}/usr/lib/ld-crabc-{arch}.so.1"
  guard loader.readlink()? == p"crabc/libc.so" and hash.sha256(loader)?.hex() == expected else {
    fail "Crabc interpreter does not resolve to the pinned image"
  }
  print "crabc-runtime ok"
}
