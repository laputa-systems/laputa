##! Print install names of shared libraries in an installed tree.
##! Binaries are masked as "binary" by install_snapshot.xsh, so install names
##! (SONAME / LC_ID_DYLIB) and Darwin compatibility/current versions are
##! compared separately here.

pure is_macho(head: Bytes) -> Bool {
  head.starts_with(b"\xcf\xfa\xed\xfe") or head.starts_with(b"\xce\xfa\xed\xfe") or head.starts_with(
    b"\xfe\xed\xfa\xcf",
  ) or head.starts_with(b"\xfe\xed\xfa\xce") or head.starts_with(b"\xca\xfe\xba\xbe") or head.starts_with(
    b"\xbe\xba\xfe\xca",
  )
}

pure dylib_id(load_commands: List[Str]) -> Str {
  var inside = false
  var name = ""
  var compatibility = ""
  var current = ""
  for entry in load_commands {
    let stripped = entry.trim()
    if ! inside {
      inside = stripped == "cmd LC_ID_DYLIB"
    } else if stripped.starts_with("cmd ") or stripped.starts_with("Load command") {
      break
    } else if stripped.starts_with("name ") {
      name = stripped.byte_slice(5).split(" (offset")[0].trim()
    } else if stripped.starts_with("compatibility version ") {
      compatibility = stripped.words()[2]
    } else if stripped.starts_with("current version ") {
      current = stripped.words()[2]
    }
  }

  if inside { f"{name} {compatibility} {current}".trim() } else { "" }
}

proc macho_id(file: Path) -> Result[Str] {
  match try run.capture --text otool -l $file {
    Ok(out) => if out.status.ok { dylib_id(out.stdout.lines()) } else { "" }
    Err(ProcessError.NotFound {..}) => ""
    Err(error) => Err(error)
  }
}

pure soname(dynamic_section: List[Str]) -> Str {
  for line in dynamic_section {
    if "(SONAME)" in line and "[" in line { return line.split("[", maxsplit: 1)[1].split("]", maxsplit: 1)[0] }
  }

  ""
}

proc elf_soname(file: Path) -> Result[Str] {
  match try run.capture --text readelf -d $file {
    Ok(out) => if out.status.ok { soname(out.stdout.lines()) } else { "" }
    Err(ProcessError.NotFound {..}) => ""
    Err(error) => Err(error)
  }
}

proc magic(file: Path) -> Bytes {
  let head = try {
    let size = fs.stat(file)?.size
    bytes.read_at(file, 0, if size < 8 { size } else { 8 })?
  }
  head ?? b""
}

proc install_id(file: Path) -> Result[Str] {
  let head = magic(file)
  return elf_soname(file) when head.starts_with(b"\x7fELF")
  return macho_id(file) when is_macho(head)
  ""
}

proc rows(dir: Path, prefix: Bytes) -> Result[List[Bytes]] {
  var found = []
  let listed = try { fs.children(dir)?.collect() }
  guard let children = listed else { return found }
  for child in children {
    if child.kind == "dir" {
      found += rows(child.path, bytes.concat([prefix, child.path.relative_to(child.path.parent()).bytes(), b"/"]))?
    } else if child.kind != "symlink" {
      let identifier = install_id(child.path)?
      if identifier != "" {
        found += [
          bytes.concat(
            [
              prefix,
              child.path.relative_to(child.path.parent()).bytes(),
              b"\t",
              bytes.from_text(identifier),
            ],
          ),
        ]
      }
    }
  }

  found
}

proc main(...argv: List[Str]) {
  guard argv.len() == 1 else {
    eprint "usage: install_ids.xsh <root>"
    exit 2
  }
  return when argv[0] == ""
  let root = fp"{argv[0]}"
  let found = rows(root, b"") ?? {
    eprint f"install_ids: {.message}"
    exit 1
  }
  for row in set.from(found).to_list() {
    io.write_stdout_bytes(bytes.concat([row, b"\n"]))
  }
}
