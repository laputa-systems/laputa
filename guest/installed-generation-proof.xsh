#!/bin/xsh
##! Report the running generation, and drive laputa-generation when the kernel command line asks for it.

const bundle_device = p"/dev/vdb"
const bundle_mount = p"/run/laputa-bundle"

pure word(cmdline: Str, name: Str) -> Str? {
  for item in cmdline.split(" ") {
    return item.replace(f"{name}=", with: "") when item.starts_with(f"{name}=")
  }

  null
}

proc root_device() -> Result[Str, Error] {
  for line in p"/proc/self/mountinfo".read_text()?.lines() {
    let fields = line.split(" ")
    return fp"/sys/dev/block/{fields[2]}".resolve()?.name() when fields.len() > 4 and fields[4] == "/"
  }

  fail "no mounted root filesystem"
}

proc laputa_generation(argv: List[Str]) {
  let result = run.capture --text /usr/bin/laputa-generation @argv
  p"/dev/console".write(f"{result.stdout}{result.stderr}")
  guard result.status.ok else { fail f"laputa-generation {argv[0]} failed" }
}

proc prove() {
  let cmdline = p"/proc/cmdline".read_text()?.trim()
  let action = word(cmdline, "LAPUTA_GENERATION_PROOF")
  return when action == null

  let generation = word(cmdline, "LAPUTA_INSTALLED_GENERATION") ?? "none"
  let running = json.encode({release: system.uname()?.release, root: root_device()?, generation})?
  p"/dev/console".write(f"LAPUTA_GENERATION_RUNNING {running}\n")
  let stop = word(cmdline, "LAPUTA_GENERATION_PROOF_STOP_AT")
  let options = if stop == null { [] } else { ["--stop-at", stop] }
  if action == "activate" {
    bundle_mount.mkdir()
    linux.mount(bundle_device.bytes(), bundle_mount, fstype: "ext4", options: ["ro"])
    laputa_generation(["activate", f"{bundle_mount}", @options])
    linux.umount(bundle_mount)
  } else if action != "report" {
    laputa_generation([action, @options])
  }
  laputa_generation(["status"])
  p"/dev/console".write(f"LAPUTA_GENERATION_PROOF_OK {action}\n")
}

proc main() {
  if let Err(problem) = prove() {
    p"/dev/console".write(f"LAPUTA_GENERATION_PROOF_FAILED {problem.message}\n")
  }
}
