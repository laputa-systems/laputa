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
    "x86_64" => "6bb51ec0231e99de7461be3bca30fdbc432a2560715b9815beb1977b4a0ee4c7"
    "aarch64" => "1a741806bc694b6136016a8fdd7596efa25b981284ebf2f86fa1570ca8b3c01e"
    else => { fail "unsupported Crabc architecture" }
  }
  let loader = fp"{root}/usr/lib/ld-crabc-{arch}.so.1"
  guard loader.readlink()? == p"crabc/libc.so" and hash.sha256(loader)?.hex() == expected else {
    fail "Crabc interpreter does not resolve to the pinned image"
  }
  print "crabc-runtime ok"
}
