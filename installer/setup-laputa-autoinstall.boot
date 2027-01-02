#!/bin/xsh
# The QEMU harness reads the serial console: the PL011 UART on aarch64 virt,
# the 16550 UART on x86_64 pc. The kernel's /dev/console may be tty0 instead.
proc report(marker: Str) {
  print $marker

  for serial in [p"/dev/ttyAMA0", p"/dev/ttyS0"] {
    match serial.exists() {
      Ok(true) => {
        match serial.write(f"""{marker}
""") {
          Ok(_) | Err(_) => {}
        }

        return
      }
      Ok(false) | Err(_) => {}
    }
  }
}

proc main() [fs, process, error] {
  return unless p"/etc/laputa-installer/ci".exists()
  return when p"/etc/laputa-installer/ci.started".exists()

  p"/etc/laputa-installer/ci.started".write("1\n")

  var argv = ["setup-laputa", "--ci"]
  for word in p"/proc/cmdline".read_text()?.trim().split(" ") {
    if word.starts_with("LAPUTA_INSTALLER_PROFILE=") {
      argv += ["--profile", word.split("=", maxsplit: 1)[1]]
    }
    if word == "LAPUTA_INSTALLER_ERASE=1" { argv += ["--erase"] }
  }
  match process.run(process.command_argv(p"/usr/bin/setup-laputa", argv, timeout: 600s)) {
    Ok(status) => report(if status.ok { "LAPUTA_INSTALLER_CI_OK" } else { "LAPUTA_INSTALLER_CI_FAILED" })
    Err(err) => {
      print ${err.message}
      report("LAPUTA_INSTALLER_CI_FAILED")
    }
  }
}

main()
