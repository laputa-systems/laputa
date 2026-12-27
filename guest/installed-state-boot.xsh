##! Early boot on an installed disk: mount its state, or stop in a console rescue shell.
use system.activation
use system.installed_activation
use system.installed_loader
use system.installed_state

const rescue_consoles = [p"/dev/console", p"/dev/tty1"]
const kept = p"/var/laputa-kept"
const watchdog = p"/dev/watchdog"
const watchdog_program = "/usr/lib/laputa-lifecycle/generation-watchdog.xsh"

proc announce(message: Str) {
  for console in rescue_consoles {
    if console.exists() ?? false {
      let _ = console.write(f"\n{message}\n")
    }
  }
}

proc state_standing() -> Str {
  let mountinfo = p"/proc/self/mountinfo".read_text() ?? ""
  if f" {installed_state.installed_state_root} " in mountinfo {
    f"The state partition is still mounted at {installed_state.installed_state_root}; unmount it before you repair it."
  } else {
    "The state partition is not mounted."
  }
}

proc rescue_shell(reason: Str) {
  announce(f"LAPUTA_STATE_RESCUE {reason}")
  announce(f"{state_standing()} No service was started. Your data was not changed further.")
  announce("Repair it with xfs_repair, or restore a backup, then leave this shell to reboot.")
  # What a shell writes to its home, such as its history, must not stay in the root slot. The next boot would take it for a file that a person saved there.
  let shells = collect {
    for console in rescue_consoles {
      if console.exists() ?? false {
        let shell = spawn process.command_argv(p"/bin/xshi", ["xshi"], p"/", {HOME: "/run", TERM: "linux"}, stdin: console, stdout: console, stderr: console, new_session: true)
        if let Ok(handle) = shell { yield handle }
      }
    }
  }

  if shells.is_empty() {
    announce("No rescue shell could start. Power the machine off and boot the installer medium.")
    loop { time.sleep(3600s) }
  }

  let _ = process.wait_any(shells)
  fs.sync()
  linux.reboot()
}

# Count this boot of a pending generation, or return the disk to the generation its record names. A failure here leaves the running system up, because its state is already mounted.
proc settle_generation() -> Result[Unit, Error] {
  let system = installed_activation.installed_system()?
  return Ok() when system == null
  return Ok() unless fp"{system.state_dir}/{activation.ACTIVATION_RECORD_NAME}".exists()?

  let settled = installed_activation.settle_boot(system)?
  for notice in settled.notices { p"/dev/console".write(f"{notice}\n") }
  if settled.reboot {
    fs.sync()
    linux.reboot()
  }
}

# Put the folders that updates keep in their places. A failure leaves the running system with its own, as a system without them has.
proc bind_kept_folders() -> Result[Unit, Error] {
  let system = installed_activation.installed_system()?
  return Ok() when system == null
  let notices = [
    @installed_state.create_kept_places(p"/")?,
    @installed_activation.fill_kept_folders(system, p"/dev/console")?,
    @installed_state.bind_kept(kept, p"/")?,
  ]
  for notice in notices { p"/dev/console".write(f"LAPUTA_STATE_NOTICE {notice}\n") }
}

# The installed loader has the kernel start its watchdog at boot. Take it over before anything here can take long, such as replaying the log of the state filesystem.
proc take_watchdog() -> Result[Unit, Error] {
  let target = installed_loader.loader_target(p"/proc/cmdline".read_text()?.trim())
  return Ok() when target == null or ! watchdog.exists()?

  let keeper = process.command_argv(p"/bin/xsh", ["xsh", watchdog_program, "--", target.generation], p"/", stdout: watchdog, detach: true, new_session: true)
  if let Err(problem) = process.spawn(keeper) {
    watchdog.write("V")
    return Err(problem)
  }
}

proc start() -> Result[Unit, Error] {
  p"/run/laputa-running-generation.json".write(p"/var/lib/laputa/generation.json".read_text()?)
  let number = installed_state.root_device_number(p"/proc/self/mountinfo".read_text()?)?
  let disk = installed_state.installed_disk(p"/sys", number)?
  if let device = installed_state.installed_state_device(disk)? {
    let notices = installed_state.mount_installed_state(device)?
    p"/dev/console".write(f"LAPUTA_STATE_MOUNTED {device}\n")
    for notice in notices { p"/dev/console".write(f"LAPUTA_STATE_NOTICE {notice}\n") }
    if let Err(problem) = settle_generation() {
      announce(f"LAPUTA_GENERATION_ERROR {problem.message}")
    }
    if let Err(problem) = bind_kept_folders() {
      announce(f"LAPUTA_STATE_NOTICE /root, /opt, /srv, /mnt and /usr/local are the running system's own: {problem.message}")
    }
  }
  Ok()
}

proc main() [fs, process, time, error, io] {
  if let Err(problem) = take_watchdog() { announce(f"LAPUTA_GENERATION_NOTICE the watchdog is off: {problem.message}") }
  if let Err(problem) = start() {
    rescue_shell(problem.message)
  }
}
