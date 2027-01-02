##! Files that people saved in a root slot. An update keeps only the state trees, so these have to be found and copied before the slot is left or overwritten.

## One file or folder of a root filesystem: its path from the root, when its inode last changed, and its inode number.
export type RootEntry = {path: Path, kind: Str, changed_ns: Int, inode: Int}

const partial_name = ".partial"

## What ENTRIES hold that the image did not. The image writer gives every inode the same time, IMAGE_NS, and the lowest numbers. Whatever changes one later gives it the time of the change, and no program can set that back. A new folder stands for all it holds. A socket holds nothing.
export pure saved_entries(entries: List[RootEntry], image_ns: Int) -> List[Path] {
  let shipped = [entry.inode for entry in entries if entry.changed_ns == image_ns] |> sort
  let last_shipped = if shipped.is_empty() { 0 } else { shipped[-1] }
  var new_folders: Set[Path] = set.empty()
  var saved: List[Path] = []
  for entry in entries {
    continue when entry.changed_ns == image_ns or entry.kind == "socket"
    let inside = entry.path.parent() in new_folders
    if entry.kind == "dir" {
      continue when ! inside and entry.inode <= last_shipped
      new_folders = new_folders.add(entry.path)
    }
    saved += [entry.path] when ! inside
  }

  saved
}

## FOLDER and everything below it, each folder before what it holds. A symlink stands for itself.
export proc tree(folder: Path) [fs, error] -> Result[List[Path], Error] {
  return Ok([folder]) when fs.stat(folder)?.kind != "dir"
  Ok([entry.path for entry in fs.walk(folder, gitignore: false, hidden: true)])
}

## Whether LEFT and RIGHT are the same kind of file with the same owner, mode and contents.
export proc same_file(left: Path, right: Path) [fs, error] -> Result[Bool, Error] {
  return Ok(false) unless right.exists(follow_symlinks: false)?
  let ours = fs.stat(left)?
  let theirs = fs.stat(right)?
  return Ok(false) when ours.kind != theirs.kind or ours.uid != theirs.uid or ours.gid != theirs.gid
  return Ok(left.readlink()? == right.readlink()?) when ours.kind == "symlink"
  return Ok(false) when ours.mode != theirs.mode
  return Ok(true) when ours.kind != "file"
  Ok(ours.size == theirs.size and hash.sha256(left)? == hash.sha256(right)?)
}

proc has_copy(root: Path, name: Path, folder: Path) -> Result[Bool, Error] {
  for file in tree(root / name)? {
    continue when fs.stat(file)?.kind == "socket"
    return Ok(false) unless same_file(file, folder / file.strip_prefix(root)?)?
  }

  Ok(true)
}

## The space that NAMES, paths below ROOT, and what they hold take up.
export proc copy_bytes(root: Path, names: List[Path]) [fs, error] -> Result[Int, Error] {
  var total = 0
  for name in names {
    for file in tree(root / name)? { total += fs.stat(file)?.blocks_512 * 512 }
  }

  total
}

# The folders in STORE with copies from GENERATION: its short name, and that name with a number for each later copy.
pure copy_name(generation: Str, number: Int) -> Str {
  let short = generation.byte_slice(0, 12)
  if number == 1 { short } else { f"{short}-{number}" }
}

proc copy_folders(store: Path, generation: Str) -> Result[List[Path], Error] {
  var folders: List[Path] = []
  while (store / copy_name(generation, folders.len() + 1)).exists()? {
    folders += [store / copy_name(generation, folders.len() + 1)]
  }

  folders
}

## The entries of NAMES, paths below ROOT, that STORE holds no equal copy of from GENERATION.
export proc without_copy(root: Path, names: List[Path], store: Path, generation: Str) [fs, error] -> Result[List[Path], Error] {
  let folders = copy_folders(store, generation)?
  collect {
    for name in names {
      var found = false
      for folder in folders { found = found or has_copy(root, name, folder)? }
      yield name unless found
    }
  }
}

const copies_per_command = 200

# cp --parents creates intermediate directories, but some cp implementations leave them with the umask mode. Give those directories their source owners, modes and times. Parent xattrs are not restored.
proc restore_parent_metadata(root: Path, folder: Path, names: List[Path]) [fs, error] -> Result[Unit, Error] {
  var seen: Map[Bool] = {}
  for name in names {
    var parent = name.parent()
    while parent != p"." and parent.display() != "" {
      let key = parent.display()
      if key not in seen {
        seen[key] = true
        let dest = folder / parent
        if dest.exists(follow_symlinks: false)? {
          let meta = fs.stat(root / parent)?
          fs.set_owner(dest, uid: meta.uid, gid: meta.gid)?
          dest.chmod(meta.mode.bit_and(0o7777))?
          fs.set_times(dest, atime_ns: meta.atime_ns, mtime_ns: meta.mtime_ns)?
        }
      }
      parent = parent.parent()
    }
  }
  Ok()
}

## Copy NAMES, paths below ROOT, to the same paths below FOLDER with their owners, modes and times, and write them out.
export proc copy_into(root: Path, names: List[Path], folder: Path, copy: Path = p"/usr/bin/cp") [fs, process, error] -> Result[Unit, Error] {
  let target = path.absolute(folder)?
  var rest = names
  while ! rest.is_empty() {
    let batch = rest |> take(copies_per_command) |> collect
    rest = rest |> drop(copies_per_command) |> collect
    let copied = process.run(process.command_argv(copy, ["cp", "-a", "--parents", "--", @batch, target], root))?
    guard copied.ok else { fail f"{copy} failed" }
  }
  restore_parent_metadata(root, target, names)?

  fs.sync_path(folder, mode: "filesystem")
}

## Copy NAMES, paths below ROOT, with their owners, modes and times to a new folder of STORE for GENERATION and return it. The folder gets its name once all of them are on disk. A failure leaves STORE as it was.
export proc copy_saved(root: Path, names: List[Path], store: Path, generation: Str, copy: Path = p"/usr/bin/cp") [fs, process, error] -> Result[Path, Error] {
  store.mkdir()
  store.chmod(0o700)
  let partial = store / partial_name
  partial.remove(missing_ok: true)
  partial.mkdir()
  if let Err(problem) = copy_into(root, names, partial, copy) {
    partial.remove(missing_ok: true)
    return Err(problem)
  }

  let folder = store / copy_name(generation, copy_folders(store, generation)?.len() + 1)
  partial.rename(to: folder)
  fs.fsync(store)
  folder
}
