##! Which group and mode each device node gets, and which program gives it to them at boot.
use packages.baselayout.files.rootfs.usr.lib.laputa-devices.device_policy
use system.profile

const POLICIES: List[device_policy.Name] = [.Standard, .Desktop, .Kiosk]

proc given(name: device_policy.Name, subsystem: Str, node: Str) -> Str {
  let access = device_policy.access_of(device_policy.rules(name), subsystem, node)
  f"{access.group}:{access.mode / 64}{access.mode / 8 % 8}{access.mode % 8}"
}

test test_every_node_gets_what_mdevd_gave_it [fs, error] {
  var checked = 0
  for line in p"tests/system/fixtures/mdevd-access.txt".lines()? {
    continue when line.starts_with("#")
    let fields = line.words()
    let answers = [given(name, fields[0], fields[1]) for name in POLICIES]
    assert answers == fields[2..5], f"{fields[0]} {fields[1]} gets {answers.join(" ")}"
    checked += 1
  }
  assert checked == 90, f"{checked} events"
}

test test_a_rule_covers_whole_names_only {
  for node in ["nulls", "xnull", "ttyS", "ttyS1x", "tty1/x", "kvm2", "drip", "dri", "random/x"] {
    assert given(.Desktop, "misc", node) == "root:660", node
  }
  assert given(.Desktop, "drm", "dri/renderD") == "video:660"
  assert given(.Desktop, "drm", "dri/renderD128x") == "video:660"
  assert given(.Desktop, "misc", "snd/controlC0") == "root:660"
  assert given(.Desktop, "sound", "anything") == "laputa:660"
}

test test_every_group_of_a_policy_exists [fs, error] {
  let groups = [line.split(":")[0] for line in p"packages/baselayout/files/rootfs/etc/group".lines()?]
  for name in POLICIES {
    for rule in device_policy.rules(name) { assert rule.access.group in groups, rule.access.group }
  }
}

test test_a_desktop_profile_settles_devices_before_the_session [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "device-services")?
  let served = collect {
    for entry in fs.children(p"profiles")? |> where .name.ends_with(".xsh") {
      let name = entry.name.replace(".xsh", with: "")
      let services = fp"{root}/{name}/usr/lib/xinit/services"
      profile.prepare_overlay(name, p"profiles", fp"{root}/{name}") when fp"profiles/{name}".exists()
      let installed = "laputa-seat" in profile.load_system_profile(name, p"profiles")?.package_roots
      assert fp"{services}/devices.xsh".exists()? == installed, name
      if installed {
        assert "need: [\"devices\"]" in p"packages/laputa-seat/seat-service.xsh".read_text()?, name
        yield name
      }
    }
  }

  assert "qemu-workstation" in served
  assert "qemu-developer" not in served and "qemu-maintained" not in served
}

test test_boot_settles_devices_only_where_no_service_does [fs, error] {
  let lines = p"packages/baselayout/files/rootfs/usr/lib/init/rc.boot".lines()? |> collect
  let scans = [index for index in range(lines.len()) if "/usr/lib/laputa-devices/devices.xsh" in lines[index]]
  assert scans.len() == 1, "rc.boot has one device scan"
  let condition = lines[scans[0] - 1]
  assert condition == "if ! p\"/usr/lib/xinit/services/devices.xsh\".exists() {", condition
}
