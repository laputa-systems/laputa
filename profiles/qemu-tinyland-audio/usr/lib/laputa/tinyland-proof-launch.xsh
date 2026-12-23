#!/bin/xsh
if "LAPUTA_AUDIO_PROOF=1" in p"/proc/cmdline".read_text()? {
  run /usr/bin/xsh "/usr/lib/laputa/qemu-tinyland-audio-proof.xsh"
}
