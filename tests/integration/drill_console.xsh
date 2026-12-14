##! Guest serial console reading shared by the QEMU drills.

# Serial output is not guaranteed to be UTF-8; an undecodable line keeps its
# printable runs so ASCII markers on it are still seen.
## The console as text with every line ending normalized, empty while QEMU has
## not created it.
export proc drill_console_text(console: Path) [fs, error] -> Result[Str, Error] {
  return "" unless console.exists()
  let lines = [line.utf8() ?? line.strings(min_len: 1).join(" ") for line in console.read_bytes()?.lines()]
  lines.join("\n").replace("\r\n", with: "\n").replace("\r", with: "\n")
}
