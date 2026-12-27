##! The GPT layout of an installed disk: ESP, swap, two root slots, and the state partition.
use installer.rootfs_size
use system.installed_disk

## A disk the installer cannot lay out.
export error DiskLayoutError = TooSmall(message: Str) : InvalidData

## The inclusive sector bounds of one partition.
export type Extent = {start: Int, end: Int}

## The partitions of an installed disk.
export type Layout = {esp: Extent, swap: Extent, root_a: Extent, root_b: Extent, state: Extent}

## The identities that differ on every installed disk.
export type LayoutIdentities = {root_a: Str, root_b: Str, state: Str}

## One GPT partition entry the installer writes.
export type PartitionEntry = {index: Int, start: Int, end: Int, size: Int, type: Str, uuid: Str, name: Str}

## The GPT partition table the installer writes to a target disk.
export type PartitionTable = {id: Str, label: Str, sector_size: Int, partitions: List[PartitionEntry]}

## The logical sector size the installer lays out.
export const layout_sector_bytes = 512
## Room each root slot keeps past the installed image, so a larger generation fits it.
export const slot_growth_bytes = 256MiB
## The swap partition of a CI install.
export const ci_swap_bytes = 8MiB
const slot_maximum_bytes = 16GiB
const state_images = 4
const state_free_bytes = 512MiB
const alignment = 2048
const ESP_TYPE = "C12A7328-F81F-11D2-BA4B-00A0C93EC93B"
const SWAP_TYPE = "0657FD6D-A4AB-43C4-84E5-0933C84B4F4F"
const LINUX_TYPE = "0FC63DAF-8483-4772-8E79-3D69D8477DE4"
const INCOMPLETE_ROOT_PARTUUID = "44444444-4444-4444-4444-444444444444"

pure ceil_div(value: Int, divisor: Int) -> Int {
  (value + divisor - 1) / divisor
}

pure align_up(value: Int) -> Int {
  ceil_div(value, alignment) * alignment
}

pure sectors(size: Int) -> Int {
  align_up(ceil_div(size, layout_sector_bytes))
}

## The PARTUUID a root slot carries until its install has finished.
export pure incomplete_root_partuuid() -> Str {
  INCOMPLETE_ROOT_PARTUUID
}

## The size of one extent in bytes.
export pure extent_bytes(extent: Extent) -> Int {
  (extent.end - extent.start + 1) * layout_sector_bytes
}

## The smallest state partition for a generation image: the current, fallback, and pending images, the one being unpacked, and room for /etc, /home, and /var.
export pure state_minimum(image_bytes: Int) -> Int {
  state_images * image_bytes + state_free_bytes
}

pure too_small(total_sectors: Int, esp_bytes: Int, swap_bytes: Int, image_bytes: Int) -> Error {
  DiskLayoutError.TooSmall(f"the disk has {total_sectors * layout_sector_bytes / 1MiB} MiB; this generation needs {target_disk_bytes(esp_bytes, swap_bytes, image_bytes) / 1MiB} MiB, {swap_bytes / 1MiB} MiB of them for swap")
}

## Lay out a disk of TOTAL_SECTORS. A slot takes an eighth of the space after swap, within the image's needs and 16 GiB; state takes the rest.
export pure disk_layout(total_sectors: Int, esp_bytes: Int, swap_bytes: Int, image_bytes: Int) -> Result[Layout, Error] {
  let esp_end = alignment + sectors(esp_bytes)
  let swap_end = esp_end + sectors(swap_bytes)
  let last = total_sectors - alignment
  guard last > swap_end else { return Err(too_small(total_sectors, esp_bytes, swap_bytes, image_bytes)) }
  let share = (last - swap_end) * layout_sector_bytes / 8
  let needed = image_bytes + slot_growth_bytes
  let capped = if share > slot_maximum_bytes { slot_maximum_bytes } else { share }
  let wanted = if capped > needed { capped } else { needed }
  let slot = sectors(wanted)
  let usable = rootfs_size.ext4_partition_sectors(slot)
  let state_start = swap_end + 2 * slot
  guard (last - state_start) * layout_sector_bytes >= state_minimum(image_bytes) else {
    return Err(too_small(total_sectors, esp_bytes, swap_bytes, image_bytes))
  }

  Ok(Layout(
    esp: {start: alignment, end: esp_end - 1},
    swap: {start: esp_end, end: swap_end - 1},
    root_a: {start: swap_end, end: swap_end + usable - 1},
    root_b: {start: swap_end + slot, end: swap_end + slot + usable - 1},
    state: {start: state_start, end: last - 1},
  ))
}

## The smallest disk `disk_layout` accepts for these sizes.
export pure target_disk_bytes(esp_bytes: Int, swap_bytes: Int, image_bytes: Int) -> Int {
  let fixed = 2 * alignment + sectors(esp_bytes) + sectors(swap_bytes) + 2 * sectors(image_bytes + slot_growth_bytes)
  (fixed + sectors(state_minimum(image_bytes))) * layout_sector_bytes
}

## The CI target disk in MiB for an image of IMAGE_MIB, with GROWTH_MIB more than the smallest layout.
export pure ci_target_mib(esp_mib: Int, image_mib: Int, growth_mib: Int) -> Int {
  ceil_div(target_disk_bytes(esp_mib * 1MiB, ci_swap_bytes, image_mib * 1MiB), 1MiB) + growth_mib
}

pure entry(index: Int, extent: Extent, kind: Str, uuid: Str, name: Str) -> PartitionEntry {
  {index, start: extent.start, end: extent.end, size: extent.end - extent.start + 1, type: kind, uuid, name}
}

pure partition_table(layout: Layout, identities: LayoutIdentities, root_name: Str) -> PartitionTable {
  {
    id: "11111111-2222-3333-4444-555555555555",
    label: "gpt",
    sector_size: layout_sector_bytes,
    partitions: [
      entry(1, layout.esp, ESP_TYPE, "11111111-1111-1111-1111-111111111111", "LAPUTA_ESP"),
      entry(2, layout.swap, SWAP_TYPE, "22222222-2222-2222-2222-222222222222", "LAPUTA_SWAP"),
      entry(3, layout.root_a, LINUX_TYPE, identities.root_a, root_name),
      entry(4, layout.root_b, LINUX_TYPE, identities.root_b, "LAPUTA_ROOT_B"),
      entry(5, layout.state, LINUX_TYPE, identities.state, "LAPUTA_STATE"),
    ],
  }
}

## The finished table: root slot A has the name and PARTUUID the system boots by.
export pure final_partition_table(layout: Layout, identities: LayoutIdentities) -> PartitionTable {
  partition_table(layout, identities, "LAPUTA_ROOT")
}

## Zero both GPT headers of DISK, the primary at LBA 1 and the backup at the last of its TOTAL_SECTORS, and write that out. A failed flush is an error, since the disk may then still parse as partitioned.
export proc invalidate_partition_table(disk: Path, total_sectors: Int) [fs, process, error] -> Result[Unit, Error] {
  let _ = bytes.zero_at(disk, layout_sector_bytes, layout_sector_bytes)?
  let _ = bytes.zero_at(disk, (total_sectors - 1) * layout_sector_bytes, layout_sector_bytes)?
  installed_disk.flush_device(disk)
}

## The table while an install runs. Slot A carries a placeholder, so an interrupted install never answers to the target root.
export pure incomplete_partition_table(layout: Layout, identities: LayoutIdentities) -> PartitionTable {
  partition_table(layout, {...identities, root_a: INCOMPLETE_ROOT_PARTUUID}, "LAPUTA_ROOT_INCOMPLETE")
}
