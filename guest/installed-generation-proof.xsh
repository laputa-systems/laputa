#!/bin/xsh
##! Report the running generation, and drive laputa-generation when the kernel command line asks for it.

const bundle_mount = p"/run/laputa-bundle"
const update_settings = p"/etc/laputa/update.json"
const kept_files = ["root/.ssh/authorized_keys", "usr/local/bin/tool"]
const saved_files = ["usr/share/laputa-proof/settings"]
# Longer than the 60 seconds after which the kernel's watchdog resets the machine.
const watchdog_outlasted = 90s

enum PlainAction { ShowStatus, ActivateGen, ConfirmGen, RollbackGen, ShowReport }

pure word(cmdline: Str, name: Str) -> Str? {
  for item in cmdline.split(" ") {
    return item.replace(f"{name}=", with: "") when item.starts_with(f"{name}=")
  }

  null
}

proc root_device() -> Result[Str, Error] {
  for line in p"/proc/self/mountinfo".read_text()?.lines() {
    let fields = line.split(" ")
    return fp"/sys/dev/block/{fields[2]}".resolve()?.name() when fields.len() > 4 and fields[4] == "/"
  }

  fail "no mounted root filesystem"
}

proc laputa_generation(argv: List[Str]) {
  let result = run.capture --text /usr/bin/laputa-generation @argv
  p"/dev/console".write(f"{result.stdout}{result.stderr}")
  guard result.status.ok else { fail f"laputa-generation {argv[0]} failed" }
}

# Mount the settings on DEVICE once the network is up.
proc mount_settings(device: Path) {
  let lease = p"/run/dhcpc/eth0.status"
  within 90s {
    while ! (lease.exists()? and json.get(json.read(lease)?, ["state"], "").require(Str)? == "bound") { time.sleep(200ms) }
  }
  bundle_mount.mkdir()
  linux.mount(device.bytes(), bundle_mount, fstype: "ext4", options: ["ro"])
  update_settings.parent().mkdir()
}

# Follow the head that the settings on DEVICE name, and install what it offers. The output goes to the console as it comes, so that the host can cut the power in the middle.
proc update(device: Path, options: List[Str]) {
  mount_settings(device)
  fp"{bundle_mount}/update.json".copy(to: update_settings, overwrite: true)
  linux.umount(bundle_mount)
  let console = p"/dev/console"
  let status = process.run(process.command_argv(p"/usr/bin/laputa-update", ["laputa-update", "install", @options], stdout: console, stderr: console))?
  guard status.ok else { fail "laputa-update failed" }
  console.write(f"LAPUTA_UPDATE_PEAK {status.usage()?.max_rss_bytes}\n")
}

# Try to update with each of the settings in refusals on DEVICE, report what laputa-update said, and require that nothing changed. The state filesystem has room for the release head but not for an update with the settings called full.
proc try_refused_updates(device: Path) {
  mount_settings(device)
  let before = run.capture --text /usr/bin/laputa-generation "status"
  for settings in fs.children(fp"{bundle_mount}/refusals")? |> sort-by .name {
    let name = settings.name.split(".")[1]
    settings.path.copy(to: update_settings, overwrite: true)
    if name == "full" {
      fill_state()
      fp"/home/laputa-fill-{16MiB}-0".remove()
      fs.sync()
    }
    let tried = run.capture --text /usr/bin/laputa-update "install"
    empty_state() when name == "full"
    let text = f"{tried.stdout}{tried.stderr}".lines().join(" ")
    p"/dev/console".write(f"LAPUTA_UPDATE_SAID {name} {text}\n")
  }
  linux.umount(bundle_mount)
  let after = run.capture --text /usr/bin/laputa-generation "status"
  guard before.status.ok and after.stdout == before.stdout else { fail f"the status changed to {after.stdout}{after.stderr}" }
}

# A copy of the mounted bundle whose receipt expects another state format, with sums that match it.
proc other_state_bundle() -> Result[Path, Error] {
  let bundle = p"/run/laputa-other-state"
  let receipt = fp"{bundle}/generation.json"
  bundle.mkdir()
  for name in ["vmlinuz", "disk.img"] { fp"{bundle}/{name}".symlink(to: fp"{bundle_mount}/{name}") }
  let original = fp"{bundle_mount}/generation.json".read_text()?
  let changed = original.replace("laputa-maintained-state-1", with: "laputa-maintained-state-2")
  guard changed != original else { fail "the bundle's receipt does not declare laputa-maintained-state-1" }
  receipt.write(changed)
  let sums = [
    if line.ends_with("  generation.json") { f"{bytes.from_text(changed).sha256().hex()}  generation.json" } else { line }
    for line in fp"{bundle_mount}/SHA256SUMS".read_lines()?
  ]
  fp"{bundle}/SHA256SUMS".write_lines(sums)
  bundle
}

# Use up the state filesystem, the space reserved for root included.
proc fill_state() {
  let block = bytes.zero(16MiB)?
  for size in [16MiB, 4096] {
    for index in range(100000) {
      let file = fp"/home/laputa-fill-{size}-{index}"
      let filled = try {
        file.write(block[..size])
        fs.fsync(file)?
      }
      break when filled is Err(_)
    }
  }
  guard p"/var/laputa-fill-probe".write(block[..4096]) is Err(_) else { fail "the state filesystem is not full" }
  fs.sync()
}

# Give back what fill_state took.
proc empty_state() {
  for file in fs.children(p"/home")? { file.path.remove() when file.name.starts_with("laputa-fill-") }
  fs.sync()
}

# Save files where an update keeps them and where it does not, and require activate to name only the others and stop.
proc save_files_and_activate(options: List[Str]) {
  for name in [@kept_files, @saved_files] {
    let file = fp"/{name}"
    file.parent().mkdir()
    file.write(f"{name}\n")
  }
  let refused = run.capture --text /usr/bin/laputa-generation "activate" $bundle_mount
  guard ! refused.status.ok else { fail "activate left saved files behind" }
  let named = [line.trim() for line in refused.stderr.lines() if line.starts_with("  /")]
  guard named == ["/usr/share/laputa-proof"] else { fail f"activate named {named.join(" ")}: {refused.stderr}" }
  laputa_generation(["activate", "--save-files", f"{bundle_mount}", @options])
}

# The next generation has the files that an update keeps in their places, and copies of the others.
proc require_copies() {
  for name in kept_files {
    guard fp"/{name}".read_text()? == f"{name}\n" else { fail f"/{name} is not in its place" }
  }
  for name in saved_files {
    guard ! fp"/{name}".exists()? else { fail f"/{name} is in this generation" }
    let copies = [entry.path / name for entry in fs.children(p"/var/laputa-saved")? if (entry.path / name).exists()?]
    guard copies.len() == 1 and copies[0].read_text()? == f"{name}\n" else { fail f"/{name} has {copies.len()} copies" }
  }
}

# Stop the program that keeps the watchdog from firing, as a system does that no longer runs its processes.
proc stall() {
  let keepers = [entry.pid for entry in process.list()? if "generation-watchdog.xsh" in entry.argv]
  guard keepers.len() == 1 else { fail f"{keepers.len()} programs keep the watchdog" }
  process.kill(keepers[0], signal: "STOP")
  p"/dev/console".write("LAPUTA_GENERATION_STALLED\n")
}

pure plain_action(part: Str) -> PlainAction? {
  match part {
    "status" => ShowStatus,
    "activate" => ActivateGen,
    "confirm" => ConfirmGen,
    "rollback" => RollbackGen,
    "report" => ShowReport,
    else => null
  }
}

# A comma-separated list of plain laputa-generation verbs, or empty for a special proof action.
pure plain_actions(action: Str) -> List[PlainAction] {
  collect {
    for part in action.split(",") {
      if let parsed = plain_action(part) {
        yield parsed
      } else {
        return []
      }
    }
  }
}

pure bundle_device(cmdline: Str) -> Path {
  if let device = word(cmdline, "LAPUTA_GENERATION_BUNDLE_DISK") {
    fp"{device}"
  } else {
    p"/dev/vdb"
  }
}

pure verb(action: PlainAction) -> Str {
  match action {
    ShowStatus => "status"
    ActivateGen => "activate"
    ConfirmGen => "confirm"
    RollbackGen => "rollback"
    ShowReport => "report"
  }
}

proc run_plain_actions(actions: List[PlainAction], bundle: Path, options: List[Str]) {
  let uses_bundle = ActivateGen in actions
  if uses_bundle {
    bundle_mount.mkdir()
    linux.mount(bundle.bytes(), bundle_mount, fstype: "ext4", options: ["ro"])
  }
  for action in actions {
    match action {
      ActivateGen => laputa_generation(["activate", f"{bundle_mount}", @options])
      ConfirmGen | RollbackGen => laputa_generation([verb(action), @options])
      ShowStatus | ShowReport => {}
    }
  }
  if uses_bundle { linux.umount(bundle_mount) }
}

proc prove(argv: List[Str]) {
  let cmdline = p"/proc/cmdline".read_text()?.trim()
  let action = word(cmdline, "LAPUTA_GENERATION_PROOF")
  return when action == null
  if action.starts_with("update") and argv.is_empty() {
    # The network starts after the boot hooks.
    let _ = process.spawn(process.command_argv(
      p"/etc/rc.d/02-installed-generation-proof.boot",
      ["02-installed-generation-proof.boot", "after-boot"],
      p"/",
      {PATH: "/usr/bin:/bin"},
      stdout: p"/dev/console",
      stderr: p"/dev/console",
      detach: true,
      new_session: true,
    ))?
    return
  }

  let generation = word(cmdline, "LAPUTA_INSTALLED_GENERATION") ?? "none"
  let running = json.encode({release: system.uname()?.release, root: root_device()?, generation})?
  p"/dev/console".write(f"LAPUTA_GENERATION_RUNNING {running}\n")
  let stop = word(cmdline, "LAPUTA_GENERATION_PROOF_STOP_AT")
  let options = if stop == null { [] } else { ["--stop-at", stop] }
  let plain = plain_actions(action)
  if ! plain.is_empty() {
    run_plain_actions(plain, bundle_device(cmdline), options)
  } else if action in ["activate", "activate-and-fill", "activate-other-state", "activate-saving", "activate-copying"] {
    bundle_mount.mkdir()
    linux.mount(bundle_device(cmdline).bytes(), bundle_mount, fstype: "ext4", options: ["ro"])
    let bundle = if action == "activate-other-state" { other_state_bundle()? } else { bundle_mount }
    match action {
      "activate-saving" => save_files_and_activate(options)
      "activate-copying" => laputa_generation(["activate", "--save-files", f"{bundle}", @options])
      else => laputa_generation(["activate", f"{bundle}", @options])
    }
    linux.umount(bundle_mount)
    fill_state() when action == "activate-and-fill"
  } else if action == "update" {
    let named = word(cmdline, "LAPUTA_GENERATION_PROOF_NAMED")
    update(bundle_device(cmdline), if named == null { options } else { [named, @options] })
  } else if action == "update-from-damage" {
    fp"/run/laputa-state/generations/images/{generation}/disk".write("damaged")
    update(bundle_device(cmdline), options)
  } else if action == "update-refusals" {
    try_refused_updates(bundle_device(cmdline))
  } else if action == "stall" {
    stall()
  } else if action == "outlast" {
    time.sleep(watchdog_outlasted)
  } else if action == "report-saved" {
    require_copies()
  } else if action != "report" {
    laputa_generation([action, @options])
  }
  laputa_generation(["status"])
  p"/dev/console".write(f"LAPUTA_GENERATION_PROOF_OK {action}\n")
}

proc main(...argv: List[Str]) {
  if let Err(problem) = prove(argv) {
    p"/dev/console".write(f"LAPUTA_GENERATION_PROOF_FAILED {problem.message}\n")
  }
}
