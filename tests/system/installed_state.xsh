##! Finding and checking the state partition of an installed disk, and seeding it.
use installer.desktop_account
use installer.state_seed
use installer.time_zone
use system.installed_state

proc fixture_disk(root: Path, partitions: List[List[Str]]) {
  let disk = fp"{root}/devices/pci/block/vda"
  fp"{root}/dev/block".mkdir()
  disk.mkdir()
  for index in range(partitions.len()) {
    let part = fp"{disk}/{partitions[index][0]}"
    part.mkdir()
    fp"{part}/partition".write(f"{index + 1}\n")
    let label = if partitions[index][1] == "" { "" } else { f"PARTNAME={partitions[index][1]}\n" }
    fp"{part}/uevent".write(f"MAJOR=254\nDEVTYPE=partition\n{label}")
    fp"{root}/dev/block/254:{index + 1}".symlink(to: part)
  }
}

test test_the_state_device_is_on_the_disk_that_holds_the_running_root [fs, error] { |ctx|
  let sys = test.temp_dir(ctx, name: "installed-sys")?
  fixture_disk(sys, [["vda1", "LAPUTA_ESP"], ["vda2", ""], ["vda3", "LAPUTA_ROOT"], ["vda4", "LAPUTA_ROOT_B"], ["vda5", "LAPUTA_STATE"]])
  let number = installed_state.root_device_number("21 1 0:20 / /proc rw - proc proc rw\n22 1 254:3 / / rw - ext4 /dev/root rw\n")?
  assert number == "254:3"
  let disk = installed_state.installed_disk(sys, number)?
  assert disk.disk == "vda"
  assert installed_state.installed_state_device(disk)? == p"/dev/vda5"
}

test test_a_vm_image_has_no_state_and_a_stripped_disk_is_an_error [fs, error] { |ctx|
  let image = test.temp_dir(ctx, name: "image-sys")?
  fixture_disk(image, [["vda1", "LAPUTA_ROOT"], ["vda2", "LAPUTA_ESP"]])
  assert installed_state.installed_state_device(installed_state.installed_disk(image, "254:1")?)? == null

  let stripped = test.temp_dir(ctx, name: "stripped-sys")?
  fixture_disk(stripped, [["vda1", "LAPUTA_ROOT"], ["vda2", "LAPUTA_ROOT_B"]])
  let missing = installed_state.installed_state_device(installed_state.installed_disk(stripped, "254:1")?)
  assert missing is Err(installed_state.InstalledStateError.Unusable {message: _})

  let doubled = test.temp_dir(ctx, name: "doubled-sys")?
  fixture_disk(doubled, [["vda1", "LAPUTA_STATE"], ["vda2", "LAPUTA_STATE"]])
  assert installed_state.installed_disk(doubled, "254:1") is Err(installed_state.InstalledStateError.Unusable {message: _})
}

type BindReport = {outcome: Str, mounted: List[Str], generation: Str, root: Str, packages: Str, kept: Str}

proc bind_in_namespace(ctx: TestContext, resource: Str) -> Result[BindReport, Error] {
  let work = test.temp_dir(ctx, name: f"bind-{resource}")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let output = fp"{work}/report.json"
  let fixture = p"tests/system/fixtures/installed_state_bind.xsh".resolve()?
  let status = linux.run_in_namespaces(
    process.command_argv(ctx.xsh_bin, ["xsh", fixture, "--", fp"{work}/root", resource], fs.cwd()?, {XSH_MODULE_PATH: fs.cwd()?.display()}, stdout: output),
    unshare: ["user", "mnt"],
    map_root_user: true,
    propagation: "private",
  )?
  guard status.ok else { fail f"binding with {resource} failed in its namespace" }
  json.read(output)?.require(BindReport)?
}

test test_a_full_state_filesystem_still_binds_the_running_records [fs, process, error] { |ctx|
  for resource in ["none", "blocks", "inodes"] {
    let report = bind_in_namespace(ctx, resource)?
    assert report.outcome == "bound ", f"{resource}: {report.outcome}"
    assert report.generation == "running\n", resource
    assert report.root == "running root\n", resource
    assert report.packages == "running packages\n", resource
    assert report.kept == "seeded\n", "the state filesystem was written to"
    for tree in ["etc", "home", "var"] { assert tree in report.mounted, f"{resource}: {tree} is not mounted" }
    assert "run/laputa-packages" not in report.mounted
  }
}

test test_a_full_state_filesystem_without_a_record_binds_and_says_so [fs, process, error] { |ctx|
  let report = bind_in_namespace(ctx, "missing-records")?
  assert report.outcome.starts_with("bound "), report.outcome
  assert "root.json is not available" in report.outcome, report.outcome
  assert report.generation == "running\n"
  assert report.root == "absent"
}

test test_a_failed_binding_leaves_only_the_state_filesystem_mounted [fs, process, error] { |ctx|
  let report = bind_in_namespace(ctx, "record-directory")?
  assert report.outcome.starts_with("failed "), report.outcome
  assert report.mounted == ["run/laputa-state"], report.mounted.join(",")
  assert "still mounted" not in report.outcome, report.outcome
}

test test_superblocks_name_what_a_state_partition_holds [error] {
  let blank = bytes.zero(4096)?
  assert installed_state.state_content(blank)? == installed_state.UnknownState
  assert installed_state.state_content(bytes.concat([b"XFSB", blank[4..]]))? == installed_state.XfsState
  assert installed_state.state_content(bytes.concat([b"LUKS", blank[4..]]))? == installed_state.LuksState
}

proc fixture_generation(root: Path) {
  for name in ["etc", "var/lib/xsh-pm/packages/musl"] {
    fp"{root}/{name}".mkdir()
  }
  fp"{root}/etc/hostname".write("factory\n")
  fp"{root}/etc/shadow".write("root:!:1::::::\n", mode: 0o600)
  fp"{root}/etc/passwd".write("root:x:0:0:root:/root:/bin/xshi\n")
  fp"{root}/etc/group".write("root:x:0:\nxinit-admin:x:990:\n")
  fp"{root}/etc/link".symlink(to: p"hostname")
  fp"{root}/var/lib/xsh-pm/packages/musl/metadata.json".write("{}")
}

test test_a_password_from_the_installer_reaches_the_seeded_desktop_and_locks_its_start [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "seed-password")?
  let root = fp"{work}/root"
  let state = fp"{work}/state"
  state.mkdir()
  fixture_generation(root)
  assert ! desktop_account.has_desktop(root)?
  fp"{root}/etc/tinyland".mkdir()
  fp"{root}/etc/tinyland/desktop.conf".write("# lock-after 600\n")
  assert desktop_account.has_desktop(root)?
  let shadow = "root:!:1::::::\nlaputa:*:1:0:99999:7:::\nlaputa2:*:1::::::\n"
  fp"{root}/etc/shadow".write(shadow)
  let hash = applet.hash_password("aB3", "sha512")?
  state_seed.seed_state(root, state, null, hash)

  assert fp"{state}/etc/shadow".read_text()? == f"root:!:1::::::\nlaputa:{hash}:1:0:99999:7:::\nlaputa2:*:1::::::\n"
  assert fp"{state}/etc/shadow".metadata()?.mode % 512 == 0o600
  assert applet.verify_password("aB3", hash) and ! applet.verify_password("", hash)
  assert fp"{state}/etc/tinyland/desktop.conf".read_text()? == "# lock-after 600\nlock-at-start yes\n"
  assert fp"{root}/etc/shadow".read_text()? == shadow, "the installed generation itself stays as it was"

  let integration = p"profiles/qemu-workstation/usr/share/laputa/tinyland/desktop.conf".read_lines()?
  assert "unlock-check /usr/bin/doas /usr/lib/laputa/check-password.xsh" in integration
  let policy = [line for line in fp"{state}/etc/doas.conf".read_lines()? if ! line.starts_with("#")]
  assert policy == ["permit :wheel", "permit nopass root", "permit nopass :wheel as root cmd /usr/lib/laputa/check-password.xsh args", "permit nopass :wheel as root cmd /usr/lib/laputa/drives-root.xsh args", "permit nopass :wheel as root cmd /usr/lib/laputa/wifi-root.xsh args"]

  fp"{root}/etc/shadow".write("root:!:1::::::\n")
  let nobody = fp"{work}/nobody"
  nobody.mkdir()
  assert state_seed.seed_state(root, nobody, null, hash) is Err(_)
  assert installed_state.check_state_trees(nobody) is Err(_), "a disk without the user is not seeded"
}

test test_a_time_zone_from_the_installer_reaches_the_seeded_state [fs, process, error] { |ctx|
  let work = test.temp_dir(ctx, name: "seed-zone")?
  let root = fp"{work}/root"
  let state = fp"{work}/state"
  state.mkdir()
  fixture_generation(root)
  assert ! time_zone.has_zones(root)?
  let zones = fp"{root}/usr/share/zoneinfo"
  fp"{zones}/America/Argentina".mkdir()
  fp"{zones}/America/Argentina/Buenos_Aires".write("TZif2...")
  fp"{zones}/GMT+0".write("TZif2...")
  fp"{zones}/zone1970.tab".write("# codes\n")
  fp"{work}/outside".write("TZif2...")
  assert time_zone.has_zones(root)?
  for name in ["America/Argentina/Buenos_Aires", "GMT+0"] { assert time_zone.is_zone(root, name)?, name }
  for name in ["", "/", "America", "America/", "Mars/Olympus", "zone1970.tab", "../../../../outside", "./GMT+0", "America//Argentina/Buenos_Aires", "buenos aires"] {
    assert ! time_zone.is_zone(root, name)?, name
  }

  state_seed.seed_state(root, state, null, zone: "America/Argentina/Buenos_Aires")
  assert fp"{state}/etc/localtime".readlink()? == p"/usr/share/zoneinfo/America/Argentina/Buenos_Aires"
  assert ! fp"{root}/etc/localtime".exists(follow_symlinks: false)?, "the installed generation itself stays as it was"

  let plain = fp"{work}/plain"
  plain.mkdir()
  state_seed.seed_state(root, plain, null)
  assert ! fp"{plain}/etc/localtime".exists(follow_symlinks: false)?, "no zone means UTC"
}

test test_seeded_state_is_the_generation_without_its_package_records [fs, error] { |ctx|
  let work = test.temp_dir(ctx, name: "seed")?
  let root = fp"{work}/root"
  let state = fp"{work}/state"
  state.mkdir()
  fixture_generation(root)
  let policy = "permit nopass :wheel\npermit nopass root\n"
  fp"{root}/etc/doas.conf".write(policy)
  assert installed_state.check_state_trees(state) is Err(installed_state.InstalledStateError.Unusable {message: _})
  state_seed.seed_state(root, state, null)
  installed_state.check_state_trees(state)
  assert fp"{state}/etc/hostname".read_text()? == "factory\n"
  assert fp"{state}/etc/link".readlink()? == p"hostname"
  assert fp"{state}/etc/doas.conf".read_text()? == policy, "without a password doas asks for none"
  assert fp"{state}/etc/shadow".metadata()?.mode % 512 == 0o600
  assert ! fp"{state}/var/lib/xsh-pm".exists()?
  assert ! fp"{state}/seed".exists()?
  assert [entry.name for entry in fs.children(fp"{state}/home")?] == [], "a generation without /home gets an empty one"

  fp"{state}/format".write("laputa-maintained-state-2\n")
  assert installed_state.check_state_trees(state) is Err(installed_state.InstalledStateError.Unusable {message: _})
}

test test_boot_hooks_go_to_the_state_and_not_to_the_generation [fs, error] { |ctx|
  let work = test.temp_dir(ctx, name: "seed-hooks")?
  let root = fp"{work}/root"
  let state = fp"{work}/state"
  let hooks = fp"{work}/hooks"
  state.mkdir()
  hooks.mkdir()
  fixture_generation(root)
  fp"{hooks}/01-proof.boot".write("#!/bin/xsh\n", mode: 0o600)
  state_seed.seed_state(root, state, null, boot_hooks: hooks)

  assert fp"{state}/etc/rc.d/01-proof.boot".read_text()? == "#!/bin/xsh\n"
  assert fp"{state}/etc/rc.d/01-proof.boot".metadata()?.mode % 512 == 0o755
  assert ! fp"{root}/etc/rc.d".exists()?
}

test test_a_first_boot_document_changes_only_state [fs, error] { |ctx|
  let work = test.temp_dir(ctx, name: "seed-document")?
  let root = fp"{work}/root"
  let state = fp"{work}/state"
  state.mkdir()
  fixture_generation(root)
  let owner = fs.stat(work)?
  fp"{root}/etc/passwd".write(f"root:x:0:0:root:/root:/bin/xshi\nprobe:x:{owner.uid}:{owner.gid}::/home/probe:/bin/xshi\n")
  state_seed.seed_state(root, state, p"tests/integration/fixtures/first-boot.document".read_text()?)
  installed_state.check_state_trees(state)
  assert fp"{state}/etc/hostname".read_text()? == "laputa-guest\n"
  assert "probe ssh-ed25519 " in fp"{state}/etc/oxish/accounts".read_text()?
  assert fs.stat(fp"{state}/home/probe")?.uid == owner.uid
  assert fp"{root}/etc/hostname".read_text()? == "factory\n"

  let refused = fp"{work}/refused"
  refused.mkdir()
  assert state_seed.seed_state(root, refused, "operator only\n") is Err(_)
  assert ! fp"{refused}/format".exists()?
}
