##! CI disk selection ignores unrelated sysfs nodes and reads partition metadata.
use installer.disk_selection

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
