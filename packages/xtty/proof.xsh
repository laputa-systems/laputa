##! Check the installed candidate independently of the compositor.
use pm.proof
use pm.util as pm_util

const pt_gnu_relro = 1685382482
const pt_gnu_stack = 1685382481
const df_1_pie_now = 134217729

proc check_segments(binary: Path) {
  let header = bytes.read_at(binary, 0, 64)?
  let offset = bytes.unpack_le(header, 8, offset: 32)?
  let count = bytes.unpack_le(header, 2, offset: 56)?
  guard bytes.unpack_le(header, 2, offset: 54)? == 56 and count > 0 and
      offset >= 64 and offset <= fs.stat(binary)?.size - count * 56 else { fail "invalid ELF64 program headers" }
  let headers = bytes.read_at(binary, offset, count * 56)?
  var relro = false
  var stack = false
  for index in range(count) {
    let start = index * 56
    let kind = bytes.unpack_le(headers, 4, offset: start)?
    if kind == pt_gnu_relro {
      relro = bytes.unpack_le(headers, 8, offset: start + 40)? > 0
    } else if kind == pt_gnu_stack {
      guard bytes.unpack_le(headers, 4, offset: start + 4)? == 6 else { fail "expected non-executable stack" }
      stack = true
    }
  }
  guard relro and stack else { fail "missing GNU_RELRO or GNU_STACK" }
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "xtty")
  let binary = root / "usr/bin/xtty"
  let info = elf.inspect(binary)?
  guard info.machine == pm_util.target_arch()? and info.class == "ELF64" and info.endian == "little" and
      info.type == "shared" and info.interpreter == "" and info.needed.is_empty() else { fail "expected target static PIE" }
  let flags = [entry.value for entry in info.dynamic_tags if entry.tag == "DT_FLAGS_1"]
  guard flags.len() == 1 and flags[0].bit_and(df_1_pie_now) == df_1_pie_now else { fail "expected DF_1_PIE and DF_1_NOW" }
  for entry in info.dynamic_tags {
    guard entry.tag != "DT_TEXTREL" and (entry.tag != "DT_FLAGS" or entry.value.bit_and(4) == 0) else { fail "text relocations" }
  }
  check_segments(binary)
  let version = run.text $binary "--version"
  guard version.trim() == f"xtty {proof.package_version(root, "xtty")?}" else { fail "wrong XTTY version" }
  let database = root / "usr/share/terminfo"
  guard (database / "x/xterm-ghostty").is_file() else { fail "missing terminal description" }
  guard (database / "g/ghostty").readlink()? == p"../x/xterm-ghostty" else { fail "wrong Ghostty terminfo alias" }
}
