#!/bin/xsh
let words = p"/proc/cmdline".read_text()?.words()
if "LAPUTA_WORKSTATION_PROOF=1" in words {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-proof.xsh"
} else if "LAPUTA_WORKSTATION_PRESENTATION=1" in words {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-presentation.xsh"
} else if "LAPUTA_WORKSTATION_SESSION=1" in words {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-session.xsh"
} else if "LAPUTA_WORKSTATION_CENSUS=1" in words {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-census.xsh"
} else if "LAPUTA_WORKSTATION_INSTALLED=1" in words {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-session.xsh" "installed"
}
