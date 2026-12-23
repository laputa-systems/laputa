#!/bin/xsh
if "LAPUTA_WORKSTATION_PROOF=1" in p"/proc/cmdline".read_text()?.words() {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-workstation-proof.xsh"
}
