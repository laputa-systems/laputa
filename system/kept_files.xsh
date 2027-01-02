##! The folders outside /etc, /home and /var that an update keeps. They live in one folder of the state filesystem, and early boot binds each over its place. What people saved in a root slot instead, before the machine kept these folders or while it could not, is copied there first.
use system.saved_files

## The folders of a root filesystem that an update keeps, beside the state trees.
export const kept_folders = [p"root", p"opt", p"srv", p"mnt", p"usr/local"]
const taken_name = ".taken"
const partial_name = ".partial"
const replaced_name = "kept"

## What has to be copied from the root filesystem of one generation: FILES, which the kept folders do not have, NEWER, which they have in an older version, and CLASHES, whose place is taken by something newer. LINKS are kept folders that are a link or a file there, which nothing is copied from. TAKEN is what counts as copied afterwards.
export type Takeover = {generation: Str, files: List[Path], newer: List[Path], clashes: List[Path], links: List[Path], size: Int, taken: Map[Int], changed: Bool}

proc taken_file(kept: Path, generation: Str) -> Path { fp"{kept}/{taken_name}/{generation}" }

## When each file last changed that was copied to KEPT from GENERATION.
export proc taken_from(kept: Path, generation: Str) [fs, error] -> Result[Map[Int], Error] {
  let record = taken_file(kept, generation)
  if record.exists()? { json.read(record)?.require(Map[Int]) } else { Ok({}) }
}

# Whether KEPT can't hold NAME, because one of the folders above it is something else there.
proc blocked(kept: Path, name: Path) -> Result[Bool, Error] {
  var above = name.parent()
  while above not in kept_folders {
    let folder = kept / above
    return Ok(true) when folder.exists(follow_symlinks: false)? and fs.stat(folder)?.kind != "dir"
    above = above.parent()
  }

  Ok(false)
}

## Compare ENTRIES, what the kept folders hold in the root filesystem of GENERATION mounted at ROOT, with KEPT. A file counts once: when it was copied before and has not changed since, it is left alone, whatever became of the copy. COPIED is when the files last changed that this boot copied from another slot, because their copies only have the time of the copy.
export proc takeover(root: Path, generation: Str, kept: Path, entries: List[saved_files.RootEntry], image_ns: Int, copied: Map[Int]) [fs, error] -> Result[Takeover, Error] {
  let before = taken_from(kept, generation)?
  var taken: Map[Int] = {}
  var files: List[Path] = []
  var newer: List[Path] = []
  var clashes: List[Path] = []
  var links: List[Path] = []
  var size = 0
  var changed = false
  for entry in entries {
    continue when entry.changed_ns == image_ns or entry.kind == "socket"
    if entry.path in kept_folders and entry.kind != "dir" {
      links += [entry.path]
      continue
    }
    let key = entry.path.display()
    taken[key] = entry.changed_ns
    continue when (before.get(key) ?? -1) == entry.changed_ns
    changed = true
    continue when entry.path in kept_folders
    let source = root / entry.path
    # A folder comes with what it holds.
    continue when entry.kind == "dir" and ! (fs.children(source)? |> collect).is_empty()
    let target = kept / entry.path
    let apart = blocked(kept, entry.path)?
    let there = ! apart and target.exists(follow_symlinks: false)?
    continue when there and (entry.kind == "dir" or saved_files.same_file(source, target)?)
    size += fs.stat(source)?.blocks_512 * 512
    if ! there and ! apart {
      files += [entry.path]
    } else if there and fs.stat(target)?.kind != "dir" and (copied.get(key) ?? fs.stat(target)?.ctime_ns) < entry.changed_ns {
      size += fs.stat(target)?.blocks_512 * 512
      newer += [entry.path]
    } else {
      clashes += [entry.path]
    }
  }

  Takeover(generation:, files:, newer:, clashes:, links:, size:, taken:, changed:)
}

# KEPT also lists what root's own folder holds, so only root can open it. The kept folders are reached through their places.
proc create_store(kept: Path) {
  kept.mkdir()
  kept.chmod(0o700)
}

## Create the kept folders that KEPT does not have yet. Only root can open root's own. /usr/local/bin is one that every image brings, and a copy to a missing folder would become a file.
export proc create_kept_folders(kept: Path) [fs, error] -> Result[Unit, Error] {
  create_store(kept)
  for name in kept_folders {
    let folder = kept / name
    continue when folder.exists()?
    folder.mkdir()
    folder.chmod(if name == p"root" { 0o700 } else { 0o755 })
    (folder / "bin").mkdir() when name == p"usr/local"
  }
}

# Move what SOURCE holds to TARGET. Nothing that is there is replaced.
proc move_into(source: Path, target: Path) {
  let entries = fs.children(source)? |> collect
  for entry in entries {
    let place = target / entry.name
    if ! place.exists(follow_symlinks: false)? {
      entry.path.rename(to: place, overwrite: false)
    } else if entry.kind == "dir" {
      move_into(entry.path, place)
    }
  }
}

# Copy NAMES, paths below ROOT, to STORE unless it has them.
proc put_aside(root: Path, names: List[Path], store: Path, origin: Str, copy: Path) {
  let missing = saved_files.without_copy(root, names, store, origin)?
  if ! missing.is_empty() { let _ = saved_files.copy_saved(root, missing, store, origin, copy)? }
}

proc copy_over(root: Path, plan: Takeover, kept: Path, store: Path, partial: Path, copy: Path) {
  partial.mkdir()
  saved_files.copy_into(root, [@plan.files, @plan.newer], partial, copy)
  put_aside(root, plan.clashes, store, plan.generation, copy)
  put_aside(kept, plan.newer, store, replaced_name, copy)
  create_kept_folders(kept)
  move_into(partial, kept)
  for name in plan.newer { (partial / name).rename(to: kept / name, overwrite: true) }
  let record = taken_file(kept, plan.generation)
  record.parent().mkdir()
  record.write_atomic(json.encode(plan.taken)? + "\n")
  fs.sync_path(kept, mode: "filesystem")
}

## Copy what PLAN names from the root filesystem mounted at ROOT to KEPT, with owners, modes and times. Of two versions the one that changed last gets the place, and the other goes to STORE. The files get their places once all are on disk, and only then count as copied. A failure leaves out all of them, and the next boot starts again.
export proc take_over(root: Path, plan: Takeover, kept: Path, store: Path, copy: Path = p"/usr/bin/cp") [fs, process, error] -> Result[Unit, Error] {
  return Ok() unless plan.changed
  create_store(kept)
  let partial = kept / partial_name
  partial.remove(missing_ok: true)
  let copied = copy_over(root, plan, kept, store, partial, copy)
  partial.remove(missing_ok: true)
  copied
}

## Forget what was copied to KEPT from any generation but GENERATIONS, the ones that a root slot still holds.
export proc forget_others(kept: Path, generations: List[Str]) [fs, error] -> Result[Unit, Error] {
  let records = kept / taken_name
  return Ok() unless records.exists()?
  let known = fs.children(records)? |> collect
  for entry in known { entry.path.remove() unless entry.name in generations }
}
