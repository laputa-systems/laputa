##! CI disk selection ignores unrelated sysfs nodes and reads partition metadata.
use installer.disk_selection

const medium = "99999999-9999-4999-8999-999999999999"
const medium_uuids = [medium]

# A sysfs block tree whose disks each have the given partitions, as NAME and PARTUUID pairs.
proc fixture_disk(sys_block: Path, name: Str, major: Int, partitions: List[List[Str]]) {
  let block = fp"{sys_block}/{name}"
  fp"{block}/holders".mkdir()
  fp"{block}/dev".write(f"{major}:0\n")
  for index in range(partitions.len()) {
    let partition = fp"{block}/{name}{index + 1}"
    fp"{partition}/holders".mkdir()
    fp"{partition}/partition".write(f"{index + 1}\n")
    fp"{partition}/dev".write(f"{major}:{index + 1}\n")
    fp"{partition}/uevent".write(f"PARTNAME={partitions[index][0]}\nPARTUUID={partitions[index][1]}\n")
  }
}

proc fixture_candidates(ctx: TestContext) -> Result[List[disk_selection.DiskCandidate], Error] {
  let root = test.temp_dir(ctx, name: "candidates")?
  fixture_disk(root, "sda", 8, [["LAPUTA_INSTALLER", medium]])
  fixture_disk(root, "sdb", 9, [["LAPUTA_ROOT", "b1"], ["LAPUTA_STATE", "b2"]])
  fixture_disk(root, "sdc", 10, [["data", "c1"]])
  fixture_disk(root, "sdd", 11, [["swap", "d1"]])
  fixture_disk(root, "sde", 12, [["member", "e1"]])
  fp"{root}/sde/sde1/holders/dm-0".mkdir()
  fixture_disk(root, "sdf", 13, [])
  fixture_disk(root, "sdg", 14, [])
  let mounted = disk_selection.mounted_numbers("22 1 10:1 / /mnt rw - ext4 /dev/sdc1 rw\n")
  let swaps = disk_selection.swap_devices("Filename Type Size Used Priority\n/dev/sdd1 partition 1 0 -2\n")
  [
    disk_selection.disk_candidate(root, fp"/dev/{name}", medium_uuids, mounted, swaps, if name == "sdf" { ["xfs"] } else { [] })?
    for name in ["sda", "sdb", "sdc", "sdd", "sde", "sdf", "sdg"]
  ]
}

test test_any_exact_installer_uuid_marks_the_disk_as_medium [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "installer-identities")?
  let root_uuid = "11111111-1111-4111-8111-111111111111"
  let image_uuid = "22222222-2222-4222-8222-222222222222"
  let desktop_uuid = "88888888-8888-8888-8888-888888888888"
  fixture_disk(root, "sda", 8, [["root", root_uuid]])
  fixture_disk(root, "sdb", 9, [["image", image_uuid]])
  fixture_disk(root, "sdc", 10, [["desktop", desktop_uuid]])
  fixture_disk(root, "sdd", 11, [["near", f"{root_uuid}-extra"]])
  let installer_uuids = [root_uuid, image_uuid, desktop_uuid]

  for name in ["sda", "sdb", "sdc"] {
    assert disk_selection.disk_candidate(root, fp"/dev/{name}", installer_uuids, [], [], [])?.use == disk_selection.Medium
  }
  assert disk_selection.disk_candidate(root, p"/dev/sdd", installer_uuids, [], [], [])?.use is disk_selection.Occupied(_)
}

test test_each_disk_is_known_by_what_it_holds_and_who_uses_it [fs, error] { |ctx|
  let candidates = fixture_candidates(ctx)?
  assert candidates[0].use == disk_selection.Medium
  assert candidates[1].use == disk_selection.Occupied("partitions LAPUTA_ROOT, LAPUTA_STATE")
  assert candidates[2].use == disk_selection.Busy("sdc1: it is mounted")
  assert candidates[3].use == disk_selection.Busy("sdd1: it holds swap in use")
  assert candidates[4].use == disk_selection.Busy("sde1: dm-0 uses it")
  assert candidates[5].use == disk_selection.Occupied("xfs")
  assert candidates[6].use == disk_selection.Blank
}

test test_an_unattended_installation_takes_only_a_blank_disk [fs, error] { |ctx|
  let candidates = fixture_candidates(ctx)?
  assert disk_selection.choose_disk(candidates, null, auto: true, erase: false)? == disk_selection.Install(p"/dev/sdg")
  assert disk_selection.choose_disk(candidates, null, auto: true, erase: true)? == disk_selection.Install(p"/dev/sdg")

  let occupied = candidates[..6]
  assert disk_selection.choose_disk(occupied, null, auto: true, erase: false) is Err(_)
  assert disk_selection.choose_disk(occupied, null, auto: true, erase: true)? == disk_selection.Install(p"/dev/sdb")
  assert disk_selection.choose_disk(occupied, p"/dev/sdb", auto: true, erase: false) is Err(_)
  assert disk_selection.choose_disk(candidates[..1], null, auto: true, erase: true) is Err(_), "the medium was chosen"
}

test test_an_operator_gets_no_default_but_a_blank_disk_and_confirms_an_erasure [fs, error] { |ctx|
  let candidates = fixture_candidates(ctx)?
  assert disk_selection.choose_disk(candidates, null, auto: false, erase: false)? == disk_selection.Ask(p"/dev/sdg")
  assert disk_selection.choose_disk(candidates[..6], null, auto: false, erase: true)? == disk_selection.Ask(null)
  assert disk_selection.choose_disk(candidates, p"/dev/sdb", auto: false, erase: false)? == disk_selection.Confirm(candidates[1])
  assert disk_selection.choose_disk(candidates, p"/dev/sdb", auto: false, erase: true)? == disk_selection.Install(p"/dev/sdb")
  assert disk_selection.choose_disk(candidates, p"/dev/sdg", auto: false, erase: false)? == disk_selection.Install(p"/dev/sdg")
}

test test_the_medium_and_a_disk_in_use_are_refused_whatever_was_asked [fs, error] { |ctx|
  let candidates = fixture_candidates(ctx)?
  for name in ["sda", "sdc", "sdd", "sde", "sdb1", "sdz"] {
    assert disk_selection.choose_disk(candidates, fp"/dev/{name}", auto: false, erase: true) is Err(_), name
  }
}

test test_ci_target_installed_skips_non_partition_sysfs_entries [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "installer-sys-block")?
  let block = fp"{root}/vda"
  block.mkdir()
  fp"{block}/device".write(
    """not a partition
""",
  )
  fp"{block}/vda1".mkdir()
  fp"{block}/vda1/partition".write(
    """1
""",
  )
  fp"{block}/vda1/uevent".write(
    """PARTNAME=LAPUTA_ROOT_INCOMPLETE
PARTUUID=44444444-4444-4444-4444-444444444444
""",
  )

  assert disk_selection.ci_target_installed(root, [p"/dev/vda"])? == false

  fp"{block}/vda1/uevent".write(
    """X=PARTNAME=LAPUTA_ROOT
""",
  )
  assert disk_selection.ci_target_installed(root, [p"/dev/vda"])? == false

  fp"{block}/vda1/uevent".write(
    """PARTNAME=LAPUTA_ROOT
PARTUUID=33333333-3333-3333-3333-333333333333
""",
  )
  assert disk_selection.ci_target_installed(root, [p"/dev/vda"])? == true
}

test test_partition_lookup_requires_exact_unique_partuuid [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "partition-identity")?
  fixture_disk(root, "sda", 8, [["root", "root-id-extra"], ["payload", "payload-id"]])
  assert disk_selection.partition_device(root, "root-id") is Err(_)
  fp"{root}/sda/sda1/uevent".write("X=PARTUUID=root-id\n")
  assert disk_selection.partition_device(root, "root-id") is Err(_)
  assert disk_selection.partition_device(root, "") is Err(_)
  assert disk_selection.partition_device(root, "payload-id")? == p"/dev/sda2"
  fixture_disk(root, "sdb", 9, [["copy", "payload-id"]])
  assert disk_selection.partition_device(root, "payload-id") is Err(_)
}

test test_partition_lookup_is_bound_to_unique_root_disk [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "partition-medium")?
  fixture_disk(root, "sda", 8, [["root", "root-id"], ["payload", "payload-id"]])
  fixture_disk(root, "sdb", 9, [["other", "other-id"]])
  assert disk_selection.partition_device_on_medium(root, "root-id", "payload-id")? == p"/dev/sda2"
  assert disk_selection.partition_device_on_medium(root, "root-id", "other-id") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "missing", "payload-id") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "root-id", "missing") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "", "payload-id") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "root-id", "") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "root", "payload-id") is Err(_)
  assert disk_selection.partition_device_on_medium(root, "root-id", "payload") is Err(_)
  fp"{root}/sdb/sdb1/uevent".write("PARTUUID=root-id\n")
  assert disk_selection.partition_device_on_medium(root, "root-id", "payload-id") is Err(_)
  fp"{root}/sdb/sdb1/uevent".write("PARTUUID=payload-id\n")
  assert disk_selection.partition_device_on_medium(root, "root-id", "payload-id") is Err(_)
}
