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
    "x86_64" => "71b8820877e5c5a1c9aab6a5b6157c9e45c10c21a54c5fcac453c641c5c076da"
    "aarch64" => "27cc86840ad1bedc98ea64ba0fa261fce8bad123922bfa13243160d9dd299b40"
    else => { fail "unsupported Crabc architecture" }
  }
  let loader = fp"{root}/usr/lib/ld-crabc-{arch}.so.1"
  guard loader.readlink()? == p"crabc/libc.so" and hash.sha256(loader)?.hex() == expected else {
    fail "Crabc interpreter does not resolve to the pinned image"
  }
  print "crabc-runtime ok"
}
