#!/bin/xsh
if "LAPUTA_QEMU_TINYLAND_2D_PROOF=1" in p"/proc/cmdline".read_text()? {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-2d-proof.xsh"
}
