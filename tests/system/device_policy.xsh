##! Device ownership from the installed mdev.conf files, matched the way mdevd matches them, and which of the two device managers applies them at boot.
use system.profile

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

test test_a_profile_runs_mdevd_with_a_coldplug_or_not_at_all [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "device-managers")?
  let managed = collect {
    for entry in fs.children(p"profiles")? |> where .name.ends_with(".xsh") {
      let name = entry.name.replace(".xsh", with: "")
      let services = fp"{root}/{name}/usr/lib/xinit/services"
      profile.copy_overlay(fp"profiles/{name}", fp"{root}/{name}") when fp"profiles/{name}".exists()
      let installed = "mdevd-rs" in profile.load_system_profile(name, p"profiles")?.package_roots
      for service in ["mdevd", "coldplug"] {
        assert fp"{services}/{service}.xsh".exists()? == installed, f"{name}: {service}"
      }
      yield name when installed
    }
  }

  assert "qemu-workstation" in managed
  assert "qemu-developer" not in managed and "qemu-maintained" not in managed
}

test test_boot_scans_devices_only_where_mdevd_does_not_run [fs, error] {
  let lines = p"packages/baselayout/files/rootfs/usr/lib/init/rc.boot".lines()? |> collect
  let scans = [index for index in range(lines.len()) if "/usr/bin/mdev" in lines[index] and lines[index].trim().starts_with("run ")]
  assert scans.len() == 1, "rc.boot has one device scan"
  let condition = lines[scans[0] - 1]
  assert condition == "if p\"/usr/bin/mdev\".exists() and ! p\"/usr/lib/xinit/services/mdevd.xsh\".exists() {", condition
}
