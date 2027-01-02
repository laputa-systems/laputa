##! Artifact proof for the oxish-keygen package: target ELF checks and one key pair.
use pm.proof
use pm.util as pm_util

proc main(rootfs = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(rootfs, "oxish-keygen")
  proof.target_elf(rootfs, p"usr/bin/oxish-keygen", "oxish-keygen")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"oxish-keygen ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let keygen = fp"{rootfs}/usr/bin/oxish-keygen"
  let work = fp"{rootfs}/tmp/oxish-keygen-proof-{process.current_pid()?}"
  work.mkdir()
  work.chmod(0o700)
  defer work.remove()
  let key = fp"{work}/key"
  run $keygen "-f" $key "-C" proof
  proof.ensure(key.metadata()?.mode.bit_and(0o777) == 0o600, "proof-oxish-keygen", "the private key is not mode 0600")
  let public = run.text $keygen "-y" "-f" $key
  proof.ensure(public.trim().starts_with("ssh-ed25519 "), "proof-oxish-keygen", f"unexpected public key: {public.trim()}")
  let again = run.status $keygen "-f" $key > /dev/null 2> /dev/null
  proof.ensure(! again.ok, "proof-oxish-keygen", "oxish-keygen replaced an existing key")
  print "oxish-keygen ok: ed25519 key made, private key is 0600, existing key kept"
}
