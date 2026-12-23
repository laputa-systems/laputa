#!/bin/xsh
let cmdline = p"/proc/cmdline".read_text()?
if "LAPUTA_QEMU_TINYLAND_GHOSTTY_PROOF=1" in cmdline {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-ghostty-proof.xsh"
}
if "LAPUTA_QEMU_TINYLAND_BROWSER_PROOF=1" in cmdline {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-browser-proof.xsh"
}
