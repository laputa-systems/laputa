##! The installed disk layout: five partitions that never overlap, on every disk size the installer accepts.
use installer.disk_layout
use system.installed_state

const identities = disk_layout.LayoutIdentities(root_a: "aaaa", root_b: "bbbb", state: "cccc")

proc check_layout(total: Int, esp: Int, swap: Int, image: Int) -> Result[disk_layout.Layout, Error] {
  let layout = disk_layout.disk_layout(total / 512, esp, swap, image)?
  let extents = [layout.esp, layout.swap, layout.root_a, layout.root_b, layout.state]
  var previous = 2047
  for extent in extents {
    assert extent.start > previous
    assert extent.start % 2048 == 0
    assert extent.end > extent.start
    previous = extent.end
  }
  assert previous * 512 <= total - 1MiB

  assert disk_layout.extent_bytes(layout.esp) >= esp
  assert disk_layout.extent_bytes(layout.swap) >= swap
  assert disk_layout.extent_bytes(layout.root_a) == disk_layout.extent_bytes(layout.root_b)
  assert disk_layout.extent_bytes(layout.root_a) >= image
  assert disk_layout.extent_bytes(layout.state) >= disk_layout.state_minimum(image)
  assert disk_layout.extent_bytes(layout.state) >= installed_state.state_minimum_bytes
  layout
}

test test_layout_fills_disks_from_the_smallest_to_large_ones [error] {
  for image in [300MiB, 1GiB, 2500MiB] {
    let smallest = disk_layout.target_disk_bytes(128MiB, 8GiB, image)
    let _ = check_layout(smallest, 128MiB, 8GiB, image)?
    let refused = disk_layout.disk_layout(smallest / 512 - 2048, 128MiB, 8GiB, image)
    assert refused is Err(disk_layout.DiskLayoutError.TooSmall {message: _})
    for total in [64GiB, 512GiB, 4096GiB] {
      let _ = check_layout(total, 128MiB, 32GiB, image)?
    }
  }
}

test test_a_disk_smaller_than_its_swap_is_refused_with_its_needs [error] {
  let needed = disk_layout.target_disk_bytes(128MiB, 128GiB, 1GiB) / 1MiB
  match disk_layout.disk_layout(64GiB / 512, 128MiB, 128GiB, 1GiB) {
    Ok(_) => fail "a 64 GiB disk took 128 GiB of swap"
    Err(problem) => assert problem.message == f"the disk has 65536 MiB; this generation needs {needed} MiB, 131072 MiB of them for swap"
  }
}

test test_slots_grow_with_the_disk_up_to_their_limit [error] {
  let middle = check_layout(64GiB, 128MiB, 8GiB, 1GiB)?
  let slot = disk_layout.extent_bytes(middle.root_a)
  assert slot > 6GiB and slot <= 7GiB
  let large = check_layout(4096GiB, 128MiB, 8GiB, 1GiB)?
  assert disk_layout.extent_bytes(large.root_a) <= 16GiB
  assert disk_layout.extent_bytes(large.root_a) > 15GiB
  assert disk_layout.extent_bytes(large.state) > 3072GiB
}

test test_the_ci_disk_is_the_smallest_layout_plus_its_growth [error] {
  let mib = disk_layout.ci_target_mib(48, 700, 256)
  let layout = check_layout(mib * 1MiB, 48MiB, disk_layout.ci_swap_bytes, 700MiB)?
  assert disk_layout.extent_bytes(layout.state) >= disk_layout.state_minimum(700MiB) + 255MiB
  assert disk_layout.ci_target_mib(48, 700, 300) == mib + 44
}

test test_an_unfinished_install_never_answers_to_its_final_root [error] {
  let layout = check_layout(64GiB, 128MiB, 8GiB, 1GiB)?
  let finished = disk_layout.final_partition_table(layout, identities)
  assert [part.name for part in finished.partitions] == ["LAPUTA_ESP", "LAPUTA_SWAP", "LAPUTA_ROOT", installed_state.second_slot_name, installed_state.state_partition_name]
  assert [part.uuid for part in finished.partitions][2..] == ["aaaa", "bbbb", "cccc"]
  let running = disk_layout.incomplete_partition_table(layout, identities)
  assert running.partitions[2].name == "LAPUTA_ROOT_INCOMPLETE"
  assert running.partitions[2].uuid == disk_layout.incomplete_root_partuuid()
  assert [part.start for part in running.partitions] == [part.start for part in finished.partitions]
}
