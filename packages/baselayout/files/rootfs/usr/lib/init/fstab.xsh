##! Mount the filesystems and turn on the swap areas that `/etc/fstab` lists, while the system boots.

## Mount what `/etc/fstab` lists. A line that fails is named on the console and holds up neither the others nor the boot.
## Without that file there is nothing to mount.
export proc mount_fstab(seconds: Int) [fs, process, time, error] {
  return when ! p"/etc/fstab".exists()?
  let deadline = time.monotonic()? + seconds * 1000000000
  var waited = false
  loop {
    var missing = false
    let failures = collect {
      for result in [linux.mount_all(), linux.swapon_all()] {
        if let Err(problem) = result {
          missing = missing or problem is NotFound
          for line in problem.message.lines() { yield line }
        }
      }
    }
    # A disk can show up some time after its driver, so a missing one is looked for again.
    if missing and time.monotonic()? < deadline {
      if ! waited { eprint --flush f"waiting up to {seconds} seconds for a disk that /etc/fstab lists" }
      waited = true
      time.sleep(250ms)
      continue
    }
    for failure in failures { eprint --flush f"NOT MOUNTED: {failure}" }
    return
  }
}
