##! Artifact proof for the xnet package: target ELF checks, the installed layout,
##! and the packaged xnet sources loading under the packaged XSH runtime.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "xnet")

  proof.target_elf(rootfs, p"usr/lib/xnet/bin/xsh", "xnet")
  proof.target_elf(rootfs, p"usr/lib/xnet/bin/xnet-adapter", "xnet")

  let sources = fp"{rootfs}/usr/lib/xnet/src"
  for module in ["node/daemon.xsh", "node/agent.xsh", "contracts/node.xsh"] {
    proof.ensure(fp"{sources}/{module}".exists()?, "proof-xnet", f"missing packaged xnet source {module}")
  }

  proof.ensure(fp"{rootfs}/usr/lib/xinit/services/xnet.xsh".exists()?, "proof-xnet", "missing xnet xinit service module")
  proof.ensure(fp"{rootfs}/etc/xnet".exists()?, "proof-xnet", "missing /etc/xnet")
  proof.ensure(fp"{rootfs}/var/lib/xnet".exists()?, "proof-xnet", "missing /var/lib/xnet")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"xnet ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let xsh = fp"{rootfs}/usr/lib/xnet/bin/xsh"
  let version = run.text $xsh "--version"
  proof.ensure(version.trim().starts_with("xsh "), "proof-xnet", f"packaged xsh reported no version: {version.trim()}")

  # The packaged sources load their contracts on the packaged runtime alone.
  tempdir tmp at fp"{rootfs}/var/tmp/proof-xnet" {
    let check = fp"{tmp}/contracts.xsh"
    check.write("""use contracts.node as node
proc main(...argv: List[Str]) [error] {
  assert node.MAX_NODE_PEERS == 64
  assert node.parse_host_port("10.0.0.1:52840") is Ok(_)
  print "xnet-contracts-ok"
}
main(@args)?
""", mode: 0o644)
    let checked = env ({XSH_MODULE_PATH: f"{sources}"}) {
      run.capture --text $xsh $check
    }?
    proof.ensure(
      checked.status.ok and "xnet-contracts-ok" in checked.stdout,
      "proof-xnet",
      f"packaged xnet sources did not load: {checked.stderr}",
    )
  }

  print "xnet ok: runtime, adapter, sources and service installed; packaged sources load"
}
