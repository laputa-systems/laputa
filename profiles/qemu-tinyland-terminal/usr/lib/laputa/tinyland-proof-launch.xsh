#!/bin/xsh
if "LAPUTA_QEMU_TINYLAND_TERMINAL_PROOF=1" in p"/proc/cmdline".read_text()? {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-terminal-proof.xsh"
}
