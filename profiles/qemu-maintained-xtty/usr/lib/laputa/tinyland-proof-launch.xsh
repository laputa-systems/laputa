#!/bin/xsh
if "LAPUTA_QEMU_XTTY_PROOF=1" in p"/proc/cmdline".read_text()? {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-maintained-xtty-proof.xsh"
}
