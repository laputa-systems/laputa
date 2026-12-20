#!/bin/xsh

## Record the first userspace step for boot-phase timing. The file lives in
## /run on every boot, so later proof markers can report boottime_ns without a
## new service or trace format.
proc record_first_userspace() -> Result[Unit, Error] {
  let path_value = p"/run/laputa-boot-probe.json"
  guard ! path_value.exists() else { return Ok() }
  let boot_id = p"/proc/sys/kernel/random/boot_id".read_text()?.trim()
  let encoded = json.encode({
    boot_id,
    first_userspace_boottime_ns: time.boottime()?,
  })?
  path_value.write_atomic(encoded + "\n")
  Ok()
}

proc probe() -> Result[Unit, Error] {
  let cmdline = p"/proc/cmdline".read_text()?.trim()
  guard "LAPUTA_INSTALLED_DISK_PROBE=1" in cmdline.split(" ") else {
    return Ok()
  }

  let receipt_path = p"/var/lib/laputa/generation.json"
  guard receipt_path.exists() else {
    fail "installed disk probe: generation receipt is missing"
  }

  let receipt = json.read(receipt_path)?
  let profile = json.get(receipt, ["profile"], "").require(Str)?
  let generation = json.get(receipt, ["generation_sha256"], "").require(Str)?
  guard profile != "" and generation != "" else {
    fail "installed disk probe: generation receipt is incomplete"
  }

  var root_arg = ""
  for word in cmdline.split(" ") {
    if word.starts_with("root=") {
      root_arg = word
    }
  }

  var root_device = ""
  for line in p"/proc/self/mountinfo".read_text()?.split("\n") {
    let fields = line.split(" ")
    if fields.len() > 4 and fields[4] == "/" {
      let link = fp"/sys/dev/block/{fields[2]}"
      if link.exists() {
        root_device = link.readlink()?.name()
      } else {
        root_device = fields[2]
      }
    }
  }

  guard root_arg != "" and root_device != "" else {
    fail f"installed disk probe: root selection is incomplete root_arg={root_arg} root_device={root_device}"
  }

  let marker = json.encode({
    format: "laputa-guest-boot-1",
    profile,
    generation_sha256: generation,
    root_arg,
    root_device,
  })?
  p"/dev/console".write(f"LAPUTA_BOOT_MARKER {marker}\n")
  p"/dev/console".write("LAPUTA_BOOT_PROBE_READY\n")

  if "LAPUTA_INSTALLED_DISK_SEAL=1" in cmdline.split(" ") {
    process.kill(1, "INT")?
    p"/dev/console".write("LAPUTA_BOOT_PROBE_SEAL_REQUESTED\n")
  }
}

proc main() {
  match record_first_userspace() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_GUEST_BOOT_PROBE_FAILED {problem.message}\n")
    }
  }
  match probe() {
    Ok(_) => {}
    Err(problem) => {
      p"/dev/console".write(f"LAPUTA_GUEST_BOOT_PROBE_FAILED {problem.message}\n")
      fail problem.message
    }
  }
}

main()?
