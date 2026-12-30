#!/bin/xsh

proc state_device() [fs, error] -> Result[Path, Error] {
  for entry in fs.children(p"/sys/class/block")? {
    if "PARTNAME=LAPUTA_VM_STATE" in fp"{entry.path}/uevent".read_lines()? {
      return Ok(fp"/dev/{entry.name}")
    }
  }
  Ok(p"/dev/vdb")
}

proc main() {
  return when p"/run/laputa-state/format".exists()

  let receipt = p"/var/lib/laputa/generation.json".read_text()?
  p"/run/laputa-running-generation.json".write(receipt)
  let state = p"/run/laputa-state"
  state.mkdir()
  linux.mount(state_device()?.bytes(), state, fstype: "ext4", options: ["nosuid", "nodev"])
  guard fp"{state}/format".read_text()? == "laputa-maintained-state-1\n" else {
    fail "unsupported maintained state format"
  }
  for name in ["etc", "home", "var"] {
    let source = fp"{state}/{name}"
    guard source.is_dir()? else { fail f"maintained state is missing {name}" }
    let target = fp"/{name}"
    target.mkdir()
    linux.mount(source.bytes(), target, options: ["bind"])
  }
}
