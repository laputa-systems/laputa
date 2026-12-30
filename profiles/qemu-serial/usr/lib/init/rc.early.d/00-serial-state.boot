#!/bin/xsh
if "LAPUTA_SERIAL_PROOF_FLAG=1" in p"/proc/cmdline".read_text()? {
  run /usr/lib/laputa/serial-state
}
