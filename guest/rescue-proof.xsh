#!/bin/xsh
use system.rescue

proc expected_status() -> Result[Int] {
  for token in p"/proc/cmdline".read_text()?.words() {
    return token.split("=")[1] as Int when token.starts_with("LAPUTA_RESCUE_EXPECT=")
  }
  fail "LAPUTA_RESCUE_EXPECT is missing from the kernel command line"
}

proc mounted_read_only(mount_point: Str) -> Result[Bool] {
  for line in p"/proc/mounts".read_lines()? {
    let fields = line.words()
    return "ro" in fields[3].split(",") when fields.len() > 3 and fields[1] == mount_point
  }
  fail f"{mount_point} is not mounted"
}

proc network_free() -> Result[Bool] {
  for entry in fs.children(p"/sys/class/net")? {
    return false when fp"/sys/class/net/{entry.name}/device".exists()
  }
  true
}

pure class_text(class: rescue.RescueClass) -> Str {
  match class {
    rescue.RescueClean => "clean"
    rescue.RescueRepaired => "repaired"
    rescue.RescueUnrecoverable => "unrecoverable"
    rescue.RescueFailed => "failed"
  }
}

proc run_proof() {
  let expected = expected_status()?
  guard mounted_read_only("/") else { fail "rescue root is not read-only" }
  guard network_free() else { fail "rescue guest has a network device" }
  p"/dev/console".write("LAPUTA_RESCUE_ISOLATED read-only root, no network\n")
  wait until p"/dev/vdb".exists() within 30s every 100ms
  let argv = rescue.rescue_repair_argv(p"/usr/bin/e2fsck", p"/dev/vdb", rescue.RescueUnmounted)?
  let status = process.run(process.command_argv(argv[0], argv))?
  let code = status.shell_code()?
  p"/dev/console".write(f"LAPUTA_RESCUE_RESULT {code}\n")
  guard code == expected else { fail f"expected e2fsck status {expected}, got {code}" }
  let class = rescue.rescue_classify(code, rescue.RescueUnmounted)?
  p"/dev/console".write(f"LAPUTA_RESCUE_CLASS {class_text(class)}\n")
  if class == rescue.RescueClean or class == rescue.RescueRepaired {
    p"/run/repaired".mkdir()
    linux.mount(b"/dev/vdb", p"/run/repaired", fstype: "ext4", options: ["ro"])
    let actual = hash.sha256(p"/run/repaired/payload")?.hex()
    p"/dev/console".write(f"LAPUTA_RESCUE_PAYLOAD {actual}\n")
    linux.umount(p"/run/repaired")
  }
  p"/dev/console".write(f"LAPUTA_RESCUE_PROOF_OK status {code}\n")
}

proc main() -> Result[Unit, Error] {
  match run_proof() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_RESCUE_PROOF_FAILED {problem.message}\n")
      return Err(problem)
    }
  }
}

main()
