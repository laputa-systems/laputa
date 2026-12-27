##! Write more to a loop device than the memory filesystem below it can hold, to a file on it and to the device itself, and close it as the installer does. Run only in a mount namespace of its own.
use system.installed_disk

const written_bytes = 8MiB

# Write a file to the ext4 filesystem on DEVICE, mounted at TARGET.
proc write_file(device: Path, target: Path) -> Result[Unit, Error] {
  linux.mount(device.bytes(), target, fstype: "ext4")
  fp"{target}/file".write(random.bytes(written_bytes)?)
  let written = installed_disk.write_out(target)
  linux.umount(target)
  written
}

proc write_device(device: Path) -> Result[Unit, Error] {
  let _ = bytes.write_at(device, 0, random.bytes(written_bytes)?, create: false)?
  installed_disk.flush_device(device)
}

proc report(written: Result[Unit, Error]) [io] {
  match written {
    Ok(_) => print "nothing was reported"
    Err(problem) => print $problem.message
  }
}

# XSH runs the formatter.
proc main(mount: Path, xsh: Path) [fs, process, io, error] {
  linux.mount(b"tmpfs", mount, fstype: "tmpfs", options: ["size=4m"])
  let backing = fp"{mount}/backing"
  let _ = bytes.resize(backing, 64MiB, create: true)?
  let target = fp"{mount}/target"
  target.mkdir()
  run $xsh packages/laputa-fs/files/mkfs.ext4.xsh -- -d $target $backing
  let device = match linux.loop_attach(backing) {
    Ok(attached) => attached
    Err(problem) => {
      guard problem.errno == 1 or problem.errno == 2 else { fail problem.message }
      print f"no loop device: {problem.message}"
      return
    }
  }
  defer linux.loop_detach(device)

  report(write_file(device, target))
  report(write_device(device))
}
