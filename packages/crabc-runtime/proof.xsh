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
    "x86_64" => "770bfc2c97a24ca20cab171876bbbc72c609e01e8c154362e45cf9e8face88ab"
    "aarch64" => "5a22bc6126fffee705f034ec8115af088a3042a316949911f295483806acc667"
    else => { fail "unsupported Crabc architecture" }
  }
  let loader = fp"{root}/usr/lib/ld-crabc-{arch}.so.1"
  guard loader.readlink()? == p"crabc/libc.so" and hash.sha256(loader)?.hex() == expected else {
    fail "Crabc interpreter does not resolve to the pinned image"
  }
  print "crabc-runtime ok"
}
