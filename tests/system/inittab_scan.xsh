##! Shipped inittabs own the boot graph through one scanner.

const scanner_entry = "::respawn:/usr/bin/xinit scan boot"

pure scanner_entries(text: Str) -> List[Str] {
  collect {
    for line in text.lines() {
      let entry = line.trim()
      yield entry when entry == scanner_entry
    }
  }
}

pure daemon_supervisors(text: Str) -> List[Str] {
  collect {
    for line in text.lines() {
      let entry = line.trim()
      if entry.starts_with("::once:") and ("xinit supervise" in entry or "mdev.supervise" in entry) {
        yield entry
      }
    }
  }
}

test test_baselayout_inittab_runs_one_boot_scanner [fs, error] {
  let text = p"packages/baselayout/files/rootfs/etc/inittab".read_text()?
  assert scanner_entries(text).len() == 1
  assert daemon_supervisors(text).is_empty()
}

test test_baselayout_group_carries_the_xinit_control_group [fs, error] {
  let baselayout = p"packages/baselayout/files/rootfs/etc/group".read_lines()?

  assert "xinit-admin:x:124:" in baselayout
}
