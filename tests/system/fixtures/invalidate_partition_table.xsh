##! Invalidate the partition table of the file `disk` in the working directory. The caller puts the stand-in `system.installed_disk` before the real one on the module path.
use installer.disk_layout

const total_sectors = 8

proc main() [fs, process, error] -> Result[Unit, Error] {
  disk_layout.invalidate_partition_table(p"disk", total_sectors)
}
