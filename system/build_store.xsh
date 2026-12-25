##! Shared/exclusive leases and reference-aware pruning for profile build bundles.
##!
##! Each published generation lives under `builds/<key>/`. A consumer holds a
##! shared flock on `builds/.locks/<key>` for as long as it uses that generation;
##! the pruner takes the exclusive lock without blocking and skips a generation
##! it cannot lock. A publisher also holds the exclusive lock on
##! `builds/.locks/.publish`, so only one build is staged at a time and a second
##! publisher of a key finds the finished generation. `current` and every
##! symlink beside it that names a `builds/<key>` entry are references, as is any generation a rollback pointer
##! names through the same symlink form. No entry is removed by age. An entry
##! being pruned is first renamed to a `.prune-<key>` sibling under its lock, so
##! an interruption leaves the published name absent and the next prune finishes
##! the leftover.

const LOCKS_DIR = ".locks"
const PUBLICATION_LOCK = ".publish"
const PRUNE_PREFIX = ".prune-"

## The published build a path belongs to, when the path resolves inside one.
export type BuildIdentity = {output_root: Path, key: Str}

## A held shared lock on one published generation.
export type BuildLease = {key: Str, dir: Path, lock: FsLock}

type RankedBuild = {mtime: Int, name: Str}

# Derive the published build that a resolved path belongs to, or null.
pure build_identity(resolved: Path) -> BuildIdentity? {
  var candidate = resolved
  for _ in range(4) {
    let parent = candidate.parent()
    if parent.name == "builds" {
      return {output_root: parent.parent(), key: candidate.name}
    }
    candidate = parent
  }
  null
}

proc lock_named(builds: Path, name: Str, shared: Bool = false, nonblocking: Bool = false) [fs, error] -> Result[FsLock, Error] {
  let dir = fp"{builds}/{LOCKS_DIR}"
  dir.mkdir(parents: true)?
  let path = fp"{dir}/{name}"
  for _ in range(16) {
    let lock = fs.lock(path, shared: shared, nonblocking: nonblocking)?
    let held = fs.lock_identity(lock)?
    match fs.stat(path) {
      Ok(seen) => {
        if seen.dev == held.dev and seen.ino == held.ino {
          return lock
        }
      },
      Err(is NotFound) => {},
      Err(problem) => {
        return Err(problem)
      },
    }
    fs.unlock(lock)?
  }
  Err(error.failure(f"lock {name} keeps being removed"))
}

## Hold the published generation that PATH belongs to, or return null when PATH
## is not part of a build store (a disposable copy or a missing path).
export proc lease_path(path: Path) [fs, error] -> Result[BuildLease?, Error] {
  let resolved = match path.resolve() {
    Ok(value) => value,
    Err(_) => { return null },
  }
  guard let found = build_identity(resolved) else {
    return null
  }
  let builds = fp"{found.output_root}/builds"
  let lock = lock_named(builds, found.key, shared: true)?
  let dir = fp"{builds}/{found.key}"
  if ! dir.is_dir() {
    fs.unlock(lock)?
    return Err(error.failure(f"published build {found.key} is no longer present; run laputa build again"))
  }
  Ok({key: found.key, dir: dir, lock: lock})
}

## Hold a shared lease on one named published generation, even before its
## directory exists, so publication and pruning cannot race on its name.
export proc lease_key(output_root: Path, key: Str) [fs, error] -> Result[BuildLease, Error] {
  guard key != "" and ! ("/" in key) and ! ("\\" in key) and key != "." and key != ".." else {
    return Err(error.failure(f"unsafe build key {key}"))
  }
  let builds = fp"{output_root}/builds"
  let lock = lock_named(builds, key, shared: true)?
  Ok({key: key, dir: fp"{builds}/{key}", lock: lock})
}

## Wait to be the only publisher of builds under OUTPUT_ROOT until the returned lock is released.
export proc lock_publication(output_root: Path) [fs, error] -> Result[FsLock, Error] {
  lock_named(fp"{output_root}/builds", PUBLICATION_LOCK)
}

## Hold the published generation that BUNDLE (a bundle directory, `current`, or
## a file inside one) belongs to.
export proc lease_bundle(bundle: Path) [fs, error] -> Result[BuildLease?, Error] {
  lease_path(bundle)
}

## Release a held generation lease.
export proc release_build(held: BuildLease) [fs, error] {
  fs.unlock(held.lock)?
}

proc resolved_builds(output_root: Path) [fs, error] -> Result[Path, Error] {
  let builds = fp"{output_root}/builds"
  guard builds.exists() else {
    fail f"build store is missing: {builds}"
  }
  builds.resolve()?
}

proc reference_names(output_root: Path) [fs, error] -> Result[Set[Str], Error] {
  let builds = resolved_builds(output_root)?
  let current = fp"{output_root}/current"
  guard current.exists() and current.is_symlink() else {
    fail f"profile output has no current build link: {current}"
  }
  let current_target = current.resolve()?
  guard current_target.parent() == builds and current_target.is_dir() else {
    fail f"current does not name a published build: {current}"
  }
  var references: Set[Str] = set.empty()
  references = references.add(current_target.name)
  for child in fs.children(output_root)? {
    guard child.kind == "symlink" else {
      continue
    }
    match child.path.resolve() {
      Ok(target) => {
        if target.parent() == builds and target.is_dir() {
          references = references.add(target.name)
        }
      },
      Err(_) => {},
    }
  }
  references
}

proc prune_leftovers(builds: Path, builds_resolved: Path) [fs, error] -> Result[Int, Error] {
  var removed = 0
  for child in fs.children(builds)? {
    guard child.name.starts_with(PRUNE_PREFIX) else {
      continue
    }
    let key = child.name[PRUNE_PREFIX.byte_len()..]
    guard key != "" else {
      continue
    }
    match lock_named(builds_resolved, key, nonblocking: true) {
      Ok(lock) => {
        let outcome = child.path.remove()
        if let Err(problem) = outcome {
          let _ = fs.unlock(lock)
          return Err(problem)
        }
        if ! fp"{builds}/{key}".exists() {
          match fp"{builds}/{LOCKS_DIR}/{key}".remove() {
            Ok(_) | Err(is NotFound) => {},
            Err(problem) => {
              let _ = fs.unlock(lock)
              return Err(problem)
            },
          }
        }
        fs.unlock(lock)?
        removed += 1
      },
      Err(is WouldBlock) => {},
      Err(problem) => {
        return Err(problem)
      },
    }
  }
  removed
}

## Remove every published generation under OUTPUT_ROOT that neither a pointer
## nor a held lease keeps, retaining at least the newest KEEP generations.
## Returns the number of build directories removed. `current` must name a
## complete published build before any entry is touched.
export proc prune_builds(output_root: Path, keep: Int = 1) [fs, error] -> Result[Int, Error] {
  guard keep >= 1 else {
    return Err(error.failure("build retention keep must be at least 1"))
  }
  let builds = fp"{output_root}/builds"
  if ! builds.exists() {
    return 0
  }
  let builds_resolved = builds.resolve()?
  var removed = prune_leftovers(builds, builds_resolved)?
  let references = reference_names(output_root)?
  var ranked: List[RankedBuild] = []
  for child in fs.children(builds)? {
    guard ! child.name.starts_with(".") else {
      continue
    }
    match fs.stat(child.path) {
      Ok(seen) => {
        ranked += [{mtime: seen.mtime_ns, name: child.name}]
      },
      Err(is NotFound) => {},
      Err(problem) => {
        return Err(problem)
      },
    }
  }
  let newest_first = ranked |> sort-by(desc: true) .mtime
  var retained = references.len()
  var keep_total = if keep < references.len() { references.len() } else { keep }
  var current_references = references
  for entry in newest_first {
    if entry.name in current_references {
      continue
    }
    if retained < keep_total {
      retained += 1
      continue
    }
    match lock_named(builds_resolved, entry.name, nonblocking: true) {
      Ok(lock) => {
        let refreshed = match reference_names(output_root) {
          Ok(value) => value,
          Err(problem) => {
            let _ = fs.unlock(lock)
            return Err(problem)
          },
        }
        current_references = refreshed
        if current_references.len() > keep_total {
          keep_total = current_references.len()
        }
        if retained < current_references.len() {
          retained = current_references.len()
        }
        if entry.name in current_references {
          fs.unlock(lock)?
          continue
        }
        let path = fp"{builds}/{entry.name}"
        let staged = fp"{builds}/{PRUNE_PREFIX}{entry.name}"
        match path.rename(to: staged) {
          Ok(_) => {},
          Err(problem) => {
            let _ = fs.unlock(lock)
            return Err(problem)
          },
        }
        let outcome = staged.remove()
        if let Err(problem) = outcome {
          let _ = fs.unlock(lock)
          return Err(problem)
        }
        match fp"{builds}/{LOCKS_DIR}/{entry.name}".remove() {
          Ok(_) | Err(is NotFound) => {},
          Err(problem) => {
            let _ = fs.unlock(lock)
            return Err(problem)
          },
        }
        fs.unlock(lock)?
        removed += 1
      },
      Err(is WouldBlock) => {
        retained += 1
      },
      Err(problem) => {
        return Err(problem)
      },
    }
  }
  removed
}
