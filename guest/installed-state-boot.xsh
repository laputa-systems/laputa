##! Early boot on an installed disk: mount its state, or stop in a console rescue shell.
use system.installed_state

const rescue_consoles = [p"/dev/console", p"/dev/tty1"]

proc announce(message: Str) {
  for console in rescue_consoles {
    if console.exists() ?? false {
      let _ = console.write(f"\n{message}\n")
    }
  }
}

proc rescue_shell(reason: Str) {
  announce(f"LAPUTA_STATE_RESCUE {reason}")
  announce("The state partition was not mounted and no service was started. Your data was not changed further.")
  announce("Repair it with e2fsck, or restore a backup, then leave this shell to reboot.")
  let shells = collect {
    for console in rescue_consoles {
      if console.exists() ?? false {
        let shell = spawn process.command_argv(p"/bin/xshi", ["xshi"], p"/", {HOME: "/root", TERM: "linux"}, stdin: console, stdout: console, stderr: console, new_session: true)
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

proc start() -> Result[Unit, Error] {
  p"/run/laputa-running-generation.json".write(p"/var/lib/laputa/generation.json".read_text()?)
  let number = installed_state.root_device_number(p"/proc/self/mountinfo".read_text()?)?
  let disk = installed_state.installed_disk(p"/sys", number)?
  if let device = installed_state.installed_state_device(disk)? {
    installed_state.mount_installed_state(device)?
    p"/dev/console".write(f"LAPUTA_STATE_MOUNTED {device}\n")
  }
  Ok()
}

proc main() [fs, process, time, error, io] {
  if let Err(problem) = start() {
    rescue_shell(problem.message)
  }
}
