#!/bin/xsh
##! Start the Workstation proof that LAPUTA_PROOF_PROGRAM names from the disk LAPUTA_PROOF_DISK, when the kernel command line has both.
##! Only the installer's CI medium has this hook. The proof's own programs come from the attached disk on every boot, so they reach the generation that runs.
const PROOF = p"/run/laputa-proof"

proc word(name: Str) -> Result[Str?, Error] {
  for word in p"/proc/cmdline".read_text()?.words() {
    return Ok(word.replace(f"{name}=", with: "")) when word.starts_with(f"{name}=")
  }

  Ok(null)
}

proc start() {
  let device = word("LAPUTA_PROOF_DISK")?
  let program = word("LAPUTA_PROOF_PROGRAM")?
  return when device == null or program == null

  PROOF.mkdir()
  linux.mount(bytes.from_text(device), PROOF, fstype: "ext4", options: ["ro", "noload", "nosuid", "nodev"])
  run /usr/bin/xsh fp"{PROOF}/setup.xsh"
  let words = program.split(",")
  # The boot goes on while the proof waits for the desktop.
  let _ = process.spawn(process.command_argv(
    p"/usr/bin/xsh",
    ["xsh", f"/usr/lib/laputa/{words[0]}", @words[1..]],
    p"/",
    {PATH: "/usr/bin:/bin"},
    stdout: p"/dev/console",
    stderr: p"/dev/console",
    detach: true,
    new_session: true,
  ))?
}

proc main() {
  if let Err(problem) = start() {
    p"/dev/console".write(f"LAPUTA_WORKSTATION_FAILED the proof did not start: {problem.message}\n")
  }
}
