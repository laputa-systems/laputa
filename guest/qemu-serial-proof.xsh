#!/bin/xsh

type Baseline = {boot: Str, hashes: List[Str]}

proc run_proof() {
  return unless "LAPUTA_SERIAL_PROOF_FLAG=1" in p"/proc/cmdline".read_text()?

  let login = p"/usr/lib/xsh/core/login"
  guard login.exists()? else { fail "core login applet is missing" }
  guard p"/usr/bin/getty".exists()? else { fail "getty command is missing" }
  let version = run.text /usr/bin/xsh --version
  guard "xsh " in version else { fail f"unexpected xsh version: {version}" }
  let files = [p"/etc/passwd", p"/run/laputa-running-generation.json"]
  guard p"/run/laputa-state/format".read_text()? == "laputa-maintained-state-1\n" else { fail "missing maintained state" }
  let boot = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
  let hashes = [hash.sha256(item)?.hex() for item in files]
  let baseline = p"/var/lib/laputa/serial-proof-before-reboot"
  if baseline.exists() {
    let prior = json.read(baseline)?.require_exact(Baseline)?
    if prior.boot != boot and prior.hashes == hashes {
      baseline.remove()
      fs.fsync(baseline.parent)
      p"/dev/console".write("LAPUTA_SERIAL_PROOF_OK identity survived guest reboot\n")
    } else {
      fail "expected a new boot with unchanged account and generation digests"
    }
  } else {
    baseline.write_atomic(json.encode(Baseline(boot:, hashes:))?)
    fs.fsync(baseline)
    fs.fsync(baseline.parent)
    p"/dev/console".write("LAPUTA_SERIAL_PROOF_READY rebooting through pid 1\n")
    process.kill(1, signal: "TERM")?
  }
}

proc main() -> Result[Unit, Error] {
  match run_proof() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_SERIAL_PROOF_FAILED {problem.message}\n")
      return Err(problem)
    }
  }
}
