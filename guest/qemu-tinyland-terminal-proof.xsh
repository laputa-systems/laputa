#!/bin/xsh
##! The host injects a shifted line and checks the multilingual terminal framebuffer.
proc wait_for(marker: Path) {
  var seconds = 0
  while ! marker.exists() {
    guard seconds < 60 else { fail f"missing {marker}" }
    time.sleep(1s)
    seconds += 1
  }
}

proc terminal_proof() {
  let cmdline = p"/proc/cmdline".read_text()?
  if "LAPUTA_QEMU_XTTY_PROOF=1" in cmdline or "LAPUTA_QEMU_TINYLAND_2D_PROOF=1" in cmdline {
    let auxv = p"/proc/self/auxv".read_bytes()?
    var size = 0
    for index in range(auxv.len() / 16) {
      let offset = index * 16
      let tag = bytes.unpack_le(auxv, 8, offset:)?
      break when tag == 0
      if tag == 6 { size = bytes.unpack_le(auxv, 8, offset: offset + 8)? }
    }
    guard size > 0 else { fail "missing AT_PAGESZ" }
    p"/dev/console".write(f"LAPUTA_XTTY AT_PAGESZ={size}\n")
  }
  let account = user.lookup("laputa")?
  let runtime = fp"/run/user/{account.uid}"
  p"/run/tinyland-proof-prepared".write("ready\n")
  wait_for(fp"{runtime}/laputa-ghostty-read-started")
  let session = fp"{runtime}/laputa-session-id".read_text()?
  guard fp"{runtime}/laputa-ghostty-read-ready".read_text()? == session else { fail "stale reader" }
  guard fp"{runtime}/laputa-direct-denied".read_text()?.trim() == "denied" else { fail "missing device denial" }
  p"/dev/console".write("LAPUTA_TINYLAND_TERMINAL_PROOF_READY\n")
  let input = fp"{runtime}/laputa-ghostty-input.txt"
  wait_for(input)
  guard input.read_text()?.trim() == "LAPUTA!" else { fail "incorrect terminal input" }
  guard fp"{runtime}/laputa-session-id".read_text()? == session else { fail "session restarted" }
  p"/dev/console".write("LAPUTA_PROOF_SCREENSHOT ghostty-text\n")
  time.sleep(5s)
}

match terminal_proof() {
  Ok(_) => { p"/dev/console".write("LAPUTA_TINYLAND_TERMINAL_PROOF_OK\n") }
  Err(problem) => { p"/dev/console".write(f"LAPUTA_TINYLAND_TERMINAL_PROOF_FAILED {problem.message}\n") }
}
