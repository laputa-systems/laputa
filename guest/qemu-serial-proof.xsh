#!/bin/xsh

proc run_proof() {
  return unless "LAPUTA_SERIAL_PROOF_FLAG=1" in p"/proc/cmdline".read_text()?

  let login = p"/usr/lib/xsh/core/login"
  guard login.exists()? else { fail "core login applet is missing" }
  guard p"/usr/bin/getty".exists()? else { fail "getty command is missing" }
  let version = run.text /usr/bin/xsh --version
  guard "xsh " in version else { fail f"unexpected xsh version: {version}" }
  let files = [p"/etc/passwd", p"/var/lib/laputa/generation.json"]
  let hashes = [hash.sha256(item)?.hex() for item in files].join("\n") + "\n"
  let baseline = p"/var/lib/laputa/serial-proof-before-reboot"
  if baseline.exists() {
    let prior = baseline.read_text()?
    if prior == hashes {
      p"/dev/console".write("LAPUTA_SERIAL_PROOF_OK identity survived guest reboot\n")
    } else {
      p"/dev/console".write(f"LAPUTA_SERIAL_BASELINE_MISMATCH prior={prior} current={hashes}\n")
      fail "identity changed across reboot"
    }
  } else {
    baseline.write(hashes)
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
