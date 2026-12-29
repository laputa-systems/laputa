#!/bin/xsh
if "LAPUTA_QEMU_TINYLAND_MANGANESE_PROOF=1" in p"/proc/cmdline".read_text()? {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-manganese-proof.xsh"
}
