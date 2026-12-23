##! Device ownership from the installed mdev.conf files, matched the way mdevd matches them.

# mdevd tests a rule's device pattern against the whole DEVNAME, which includes
# the directory below /dev, and applies the first rule that matches.
proc owner_of(conf: Path, subsystem: Str, devname: Str) -> Result[Str, Error] {
  for line in conf.lines()? {
    continue when line.trim() == "" or line.starts_with("#")
    let fields = line.words()
    let selectors = fields[0].split(";")
    continue when selectors.len() == 2 and selectors[0] != f"SUBSYSTEM={subsystem}"
    let pattern = selectors[-1]
    return Ok(f"{fields[1]} {fields[2]}") when regex.compile(f"^(?:{pattern})$")?.matches(devname)
  }

  Ok("")
}

test test_input_devices_belong_to_the_input_group [fs, error] {
  for conf in [
    p"packages/baselayout/files/rootfs/etc/mdev.conf",
    p"profiles/qemu-tinyland-ghostty/etc/mdev.conf",
    p"profiles/qemu-tinyland-venus/etc/mdev.conf",
    p"profiles/qemu-workstation/etc/mdev.conf",
  ] {
    for devname in ["input/event0", "input/event12", "input/mouse0", "input/mice"] {
      let owner = owner_of(conf, "input", devname)?
      assert owner == "root:input 660", f"{conf}: {devname} gets '{owner}'"
    }

    assert owner_of(conf, "drm", "dri/card0")? == "root:video 660"
    assert owner_of(conf, "block", "sda1")? == "root:disk 660"
  }
}
