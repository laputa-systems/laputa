##! Artifact proof for the xnet package: target ELF checks, the installed layout,
##! and the packaged xnet sources loading under the packaged XSH runtime.
use packages.xnet.service as node_service
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "xnet")
  let licenses = fp"{rootfs}/usr/share/licenses/xnet"
  proof.ensure(hash.sha256(fp"{licenses}/LICENSE")?.hex() == "23304219e9383ed7be3fb06561475a0e6a4ab8156dcb490dc65c21e826e727b4", "proof-xnet", "wrong Xnet license")
  proof.ensure(hash.sha256(fp"{licenses}/THIRD-PARTY.txt")?.hex() == "e7ace42e197c1a2e3a0816590f3e6f6b46ca73055a7c3881279c200ae9bf022b", "proof-xnet", "wrong adapter notices")

  proof.target_elf(rootfs, p"usr/bin/xsh", "xsh")
  proof.ensure(! fp"{rootfs}/usr/lib/xnet/bin/xsh".exists()?, "proof-xnet", "unexpected private runtime")
  proof.target_elf(rootfs, p"usr/lib/xnet/bin/xnet-adapter", "xnet")

  let sources = fp"{rootfs}/usr/lib/xnet/src"
  for module in ["node/daemon.xsh", "node/agent.xsh", "contracts/node.xsh"] {
    proof.ensure(fp"{sources}/{module}".exists()?, "proof-xnet", f"missing packaged xnet source {module}")
  }

  let checker = fp"{rootfs}/usr/lib/xnet/configured.xsh"
  proof.ensure(checker.is_file()?, "proof-xnet", "missing configuration check")
  proof.ensure(fp"{rootfs}/usr/lib/xinit/services/xnet.xsh".exists()?, "proof-xnet", "missing xnet xinit service module")
  proof.ensure(fp"{rootfs}/etc/xnet".exists()?, "proof-xnet", "missing /etc/xnet")
  proof.ensure(fp"{rootfs}/var/lib/xnet".exists()?, "proof-xnet", "missing /var/lib/xnet")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"xnet ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let xsh = fp"{rootfs}/usr/bin/xsh"
  let version = run.text $xsh "--version"
  proof.ensure(version.trim().starts_with("xsh "), "proof-xnet", f"packaged xsh reported no version: {version.trim()}")

  # The packaged sources load their contracts on the packaged runtime alone.
  tempdir tmp at fp"{rootfs}/var/tmp/proof-xnet" {
    let agent = fp"{tmp}/agent.json"
    proof.ensure(node_service.boot_targets(agent, xsh, checker, sources).is_empty(), "proof-xnet", "missing config selected for boot")
    agent.write("{}", mode: 0o600)
    proof.ensure(node_service.boot_targets(agent, xsh, checker, sources).is_empty(), "proof-xnet", "invalid config selected for boot")
    agent.write("""{
  "device":"alpha","interface":"wg0","listen_port":51820,"wg_private_key":"","control_seed":"",
  "controller":{"address":"10.0.0.1","port":443,"server_name":"ctrl","ca_file":"/etc/xnet/ca.pem",
    "ca_sha256":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA="},
  "adapter_binary":"/usr/lib/xnet/bin/xnet-adapter","state_dir":"/var/lib/xnet",
  "wg_bind_base":51830,"underlay_bind_base":52840,"lease_ms":600000,"underlay_peers":{},"relay_ca_file":null
}""", mode: 0o600)
    proof.ensure(node_service.boot_targets(agent, xsh, checker, sources) == ["boot"], "proof-xnet", "enrollment config omitted from boot")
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
