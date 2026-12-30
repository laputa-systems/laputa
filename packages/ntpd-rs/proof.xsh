##! Verifies the packaged clock daemon configuration and target binaries.
use pm.proof
use pm.util as pm_util

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "ntpd-rs")
  let loader = proof.shares_crabc(root, p"usr/bin/ntp-ctl", "ntpd-rs")?
  for binary in ["ntp-daemon", "ntp-metrics-exporter"] {
    let _ = proof.shares_crabc(root, fp"usr/bin/{binary}", "ntpd-rs")
  }
  if pm_util.build_arch()? != pm_util.target_arch()? {
    print "ntpd-rs ok: cross-built"
    return
  }
  let tmp = fp"{root}/var/tmp/proof-ntpd-rs"
  tmp.remove()
  tmp.mkdir(true)
  defer tmp.remove()
  let bad = fp"{tmp}/bad.toml"
  bad.write("[[source]]\nmode = \"pps\"\npath = \"/dev/pps0\"\n")
  let ctl = fp"{root}/usr/bin/ntp-ctl"
  run $loader $ctl "validate" "-c" fp"{root}/usr/share/ntpd-rs/ntp.toml"
  let rejected = run.status $loader $ctl "validate" "-c" $bad 2> /dev/null
  proof.ensure(rejected.exited() and rejected.exit_code()? != 0, "proof-ntpd-rs", "unsupported source was accepted")
  print "ntpd-rs ok"
}
