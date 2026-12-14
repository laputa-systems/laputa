##! Print a stable snapshot of an installed tree.
##! Linked binaries are reduced to a marker; their symbols are compared by the
##! build gate. Everything else is compared by content hash.

pure is_binary_magic(head: Bytes) -> Bool {
  head.starts_with(b"\x7fELF") or head.starts_with(b"!<arch>\n") or head.starts_with(b"\xcf\xfa\xed\xfe") or head.starts_with(
    b"\xce\xfa\xed\xfe",
  ) or head.starts_with(b"\xfe\xed\xfa\xcf") or head.starts_with(b"\xfe\xed\xfa\xce") or head.starts_with(
    b"\xca\xfe\xba\xbe",
  ) or head.starts_with(b"\xbe\xba\xfe\xca")
}

pure octal(value: Int) -> Str {
  var rest = value / 8
  var digits = f"{value % 8}"
  while rest > 0 {
    digits = f"{rest % 8}{digits}"
    rest = rest / 8
  }

  digits
}

# An unreadable or vanished file has no magic, so hashing it reports the failure.
proc magic(file: Path) -> Bytes {
  let head = try {
    let size = fs.stat(file)?.size
    bytes.read_at(file, 0, if size < 8 { size } else { 8 })?
  }
  head ?? b""
}

proc digest(file: Path) -> Result[Str] {
  return "binary" when is_binary_magic(magic(file))
  hash.sha256(file)?.hex()
}

proc rows(dir: Path, prefix: Bytes) -> Result[List[Bytes]] {
  var found = []
  let listed = try { fs.children(dir)?.collect() }
  guard let children = listed else { return found }
  for child in children {
    let relative = bytes.concat([prefix, child.path.relative_to(child.path.parent()).bytes()])
    if child.kind == "symlink" {
      let target_kind = try { fs.stat(child.path, follow_symlinks: true)?.kind }
      continue when (target_kind ?? "") == "dir"
      let target = child.path.readlink()?.bytes()
      found += [bytes.concat([b"l\t-\t", relative, b"\t", target])]
    } else {
      let mode = bytes.from_text(octal(fs.stat(child.path)?.mode % 4096))
      if child.kind == "dir" {
        found += [bytes.concat([b"d\t", mode, b"\t", relative])]
        found += rows(child.path, bytes.concat([relative, b"/"]))?
      } else {
        let content = bytes.from_text(digest(child.path)?)
        found += [bytes.concat([b"f\t", mode, b"\t", relative, b"\t", content])]
      }
    }
  }

  found
}

proc main(...argv: List[Str]) {
  guard argv.len() == 1 else {
    eprint "usage: install_snapshot.xsh <root>"
    exit 2
  }
  return when argv[0] == ""
  let root = fp"{argv[0]}"
  let found = rows(root, b"") ?? {
    eprint f"install_snapshot: {.message}"
    exit 1
  }
  for row in set.from(found).to_list() {
    io.write_stdout_bytes(bytes.concat([row, b"\n"]))
  }
}
