use installer.rootfs_size

test test_installer_root_size_keeps_the_last_ext4_group_metadata {
  assert rootfs_size.image_size_mib(32252) == 131
}

test test_growable_size_pads_a_short_final_group_and_keeps_every_other_size {
  for groups in [1, 2, 3, 8] {
    let boundary = groups * 128
    assert rootfs_size.ext4_growable_mib(boundary - 1) == boundary - 1
    assert rootfs_size.ext4_growable_mib(boundary) == boundary
    assert rootfs_size.ext4_growable_mib(boundary + 1) == boundary + 3
    assert rootfs_size.ext4_growable_mib(boundary + 2) == boundary + 3
    assert rootfs_size.ext4_growable_mib(boundary + 3) == boundary + 3
    assert rootfs_size.ext4_growable_mib(boundary + 4) == boundary + 4
  }
}

test test_installer_root_partition_drops_a_final_group_too_small_for_metadata {
  let group_sectors = 32768 * 8
  assert rootfs_size.ext4_partition_sectors(4 * group_sectors) == 4 * group_sectors
  assert rootfs_size.ext4_partition_sectors(4 * group_sectors + 515 * 8 + 7) == 4 * group_sectors
  assert rootfs_size.ext4_partition_sectors(4 * group_sectors + 516 * 8 + 7) == 4 * group_sectors + 516 * 8
}
