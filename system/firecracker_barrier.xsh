##! A local store of Firecracker barrier snapshots that outlives one test run.
##!
##! A snapshot is only valid for the exact inputs that produced it, so every
##! entry lives under a key that is the SHA-256 of a text naming all of them
##! (see BarrierInputs). A lookup that finds no entry for the key is a miss and
##! the caller builds again; nothing ever restores an entry made for other
##! inputs. An entry is published by renaming a finished staging directory, so a
##! reader sees all of it or none of it, and its files are mode 0444 and are
##! only read.
##!
##! One flock per key, on root/.locks/KEY, is the only coordination. A user holds
##! it shared for the life of its run; a pruner removes an entry only after it
##! takes the lock exclusive without waiting, so a busy entry is skipped.
##! Firecracker maps the memory file privately and an unlinked file stays valid,
##! so removing an entry that a run has already opened harms nothing; the lock
##! only keeps pruning away from entries that are still starting. A prune removes
##! staging directories older than an hour, far past the test timeout, which is
##! how a crashed builder's leftovers are told from a live one's. A missing path is
##! never an error: another process removed it, which is a miss or a no-op.
##!
##! The module is a Laputa test-harness helper. It starts no process, runs no
##! service and knows nothing about Firecracker beyond the inputs it names.

const LOCKS_DIR = ".locks"
const STAGE_PREFIX = ".stage-"
const STALE_STAGE_MS = 3600000
const SNAPSHOT_FILES = ["state", "memory"]

## Everything a barrier snapshot depends on. Two snapshots are interchangeable
## exactly when these records are equal. The harness digest covers the guest's
## boot arguments, vCPU count, drive size and CPU template, which are constants
## in the files it hashes.
export type BarrierInputs = {
  firecracker: Str,
  kernel: Str,
  initramfs: Str,
  harness: Str,
  memory_mib: Int,
  host_cpu: Str,
  host_kernel: Str,
  kvm_params: Str,
}

## An entry in use. Release it when the run that restores from it ends, or let
## its scope end.
export type BarrierLease = {
  key: Str,
  dir: Path,
  lock: FsLock,
}

type RankedEntry = {mtime: Int, key: Str}

## A store failure other than a miss.
export error BarrierError = Failed(message: Str)

## The text the key hashes: one line per input, in a fixed order.
export pure barrier_text(inputs: BarrierInputs) -> Str {
  [
    "laputa-firecracker-barrier 2",
    f"firecracker_sha256={inputs.firecracker}",
    f"kernel_sha256={inputs.kernel}",
    f"initramfs_sha256={inputs.initramfs}",
    f"harness_sha256={inputs.harness}",
    f"memory_mib={inputs.memory_mib}",
    f"host_cpu={inputs.host_cpu}",
    f"host_kernel={inputs.host_kernel}",
    f"kvm_params_sha256={inputs.kvm_params}",
  ].join("\n") + "\n"
}

## The store key of one set of inputs.
export pure barrier_key(inputs: BarrierInputs) -> Str {
  hash.sha256(bytes.from_text(barrier_text(inputs))).hex()
}

## SHA-256 over the named files, in order, each prefixed by its name. The
## harness revision is this over the files that define how a barrier is made.
export proc barrier_files_digest(files: List[Path]) [fs, error] -> Result[Str, Error] {
  var parts: List[Str] = []
  for file in files {
    parts += [f"{file.display()} {hash.digest_file(file, "sha256")?.hex()}"]
  }

  hash.sha256(bytes.from_text(parts.join("\n"))).hex()
}

## The host CPU as a snapshot sees it: vendor, family, model, stepping,
## microcode, model name and a digest of the feature flags of the first core.
export proc barrier_host_cpu() [fs, error] -> Result[Str, Error] {
  var fields: List[Str] = []
  var flags = ""
  for line in fp"/proc/cpuinfo".read_text()?.split("\n") {
    if line.trim() == "" and fields.len() > 0 {
      break
    }

    let at = line.find(":")
    guard let colon = at else {
      continue
    }

    let name = line.byte_slice(0, colon).trim()
    let value = line.byte_slice(colon + 1, line.byte_len()).trim()
    if name == "flags" {
      flags = value
    } else if name in ["vendor_id", "cpu family", "model", "stepping", "microcode", "model name"] {
      fields += [f"{name}={value}"]
    }
  }

  guard fields.len() > 0 else {
    return Err(BarrierError.Failed("/proc/cpuinfo names no CPU model"))
  }

  f"{fields.join(",")},flags_sha256={hash.sha256(bytes.from_text(flags)).hex()}"
}

## The host kernel release, which the snapshot's KVM state is tied to.
export proc barrier_host_kernel() [fs, error] -> Result[Str, Error] {
  fp"/proc/sys/kernel/osrelease".read_text()?.trim()
}

## A digest of every KVM module parameter (/sys/module/kvm*/parameters), which
## change what state a snapshot holds and what a restore accepts.
export proc barrier_kvm_params() [fs, error] -> Result[Str, Error] {
  var lines: List[Str] = []
  for kernel_module in fs.children(p"/sys/module")? {
    guard kernel_module.name == "kvm" or kernel_module.name.starts_with("kvm_") else {
      continue
    }

    let params = fp"{kernel_module.path}/parameters"
    guard params.exists()? else {
      continue
    }

    for param in fs.children(params)? {
      let value = match param.path.read_text() {
        Ok(text) => text.trim(),
        Err(_) => "?",
      }
      lines += [f"{kernel_module.name}.{param.name}={value}"]
    }
  }

  hash.sha256(bytes.from_text((lines |> sort()).join("\n"))).hex()
}

proc entry_dir(root: Path, key: Str) -> Path {
  fp"{root}/{key}"
}

proc lock_named(root: Path, name: Str, shared = false, nonblocking = false) [fs, error] -> Result[FsLock, Error] {
  let dir = fp"{root}/{LOCKS_DIR}"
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

  Err(BarrierError.Failed(f"lock {name} keeps being removed"))
}

proc sweep_stages(root: Path) [fs, time, error] {
  for child in fs.children(root)? {
    guard child.name.starts_with(STAGE_PREFIX) else {
      continue
    }

    match fs.stat(child.path) {
      Ok(seen) => {
        if time.now() - seen.mtime_ns / 1000000 > STALE_STAGE_MS {
          match child.path.remove() {
            Ok(_) | Err(is NotFound) => {},
            Err(problem) => {
              return Err(problem)
            },
          }
        }
      },
      Err(is NotFound) => {},
      Err(problem) => {
        return Err(problem)
      },
    }
  }
}

## Remove the entry for a key whoever uses it, for an entry known to be bad. A
## run that already opened its files keeps them; one that has not fails its
## restore and evicts in turn. A reader of a half-removed entry finds it invalid.
## Missing is done.
export proc barrier_evict(root: Path, key: Str) [fs, error] {
  match entry_dir(root, key).remove() {
    Ok(_) | Err(is NotFound) => {},
    Err(problem) => {
      return Err(problem)
    },
  }
}

proc check_entry(root: Path, key: Str, text: Str, memory_bytes: Int) [fs, time, error] -> Result[Bool, Error] {
  let entry = entry_dir(root, key)
  guard fp"{entry}/inputs.txt".read_text()? == text else {
    return false
  }

  guard fp"{entry}/state".metadata()?.size > 0 and fp"{entry}/memory".metadata()?.size == memory_bytes else {
    return false
  }

  fs.set_times(entry, mtime_now: true)?
  true
}

proc entry_usable(root: Path, inputs: BarrierInputs, key: Str) [fs, time, error] -> Result[Bool, Error] {
  match check_entry(root, key, barrier_text(inputs), inputs.memory_mib * 1048576) {
    Ok(usable) => usable,
    Err(is NotFound) => false,
    Err(problem) => {
      return Err(problem)
    },
  }
}

## Hold the entry for these inputs, or return null on a miss: no entry, or one
## that does not match its own record (which is evicted).
export proc barrier_lookup(root: Path, inputs: BarrierInputs) [fs, time, error] -> Result[BarrierLease?, Error] {
  let key = barrier_key(inputs)
  let entry = entry_dir(root, key)
  guard entry.exists()? else {
    return null
  }

  let lock = lock_named(root, key, shared: true)?
  if entry_usable(root, inputs, key)? {
    return {key: key, dir: entry, lock: lock}
  }

  fs.unlock(lock)?
  if entry.exists()? {
    barrier_evict(root, key)?
  }

  null
}

## A fresh directory beside the entries for a builder to fill. One a crashed
## builder left is swept by a prune once an hour old, far past the test timeout.
export proc barrier_stage(root: Path) [fs, process, time, error] -> Result[Path, Error] {
  let stage = fp"{root}/{STAGE_PREFIX}{process.current_pid()?}-{time.monotonic()?}"
  stage.mkdir(parents: true)?
  stage
}

## Publish a finished staging directory as the entry for these inputs and hold
## it. If another process published the same key first, the staging directory is
## discarded and the winner's entry is held instead. `durable` fsyncs the files
## before the rename, for a store that outlives the run.
export proc barrier_publish(root: Path, stage: Path, inputs: BarrierInputs, keep: Int, durable = false) [fs, time, error] -> Result[BarrierLease, Error] {
  let key = barrier_key(inputs)
  for name in SNAPSHOT_FILES {
    guard fp"{stage}/{name}".exists()? else {
      return Err(BarrierError.Failed(f"the staged barrier has no {name}"))
    }

    fp"{stage}/{name}".chmod(0o444)?
  }

  fp"{stage}/inputs.txt".write(barrier_text(inputs), mode: 0o444)
  if durable {
    for name in ["state", "memory", "inputs.txt"] {
      fs.fsync(fp"{stage}/{name}")?
    }

    fs.fsync(stage)?
  }

  let entry = entry_dir(root, key)
  for _ in range(3) {
    let lock = lock_named(root, key, shared: true)?
    match stage.rename(to: entry) {
      Ok(_) => {
        if durable {
          fs.fsync(root)?
        }

        match fs.set_times(entry, mtime_now: true) {
          Ok(_) | Err(_) => {},
        }
        let _ = barrier_prune(root, keep)?
        return {key: key, dir: entry, lock: lock}
      },
      Err(_) => {
        if entry_usable(root, inputs, key)? {
          stage.remove()?
          return {key: key, dir: entry, lock: lock}
        }

        fs.unlock(lock)?
        if entry.exists()? {
          barrier_evict(root, key)?
        }
      },
    }
  }

  stage.remove()?
  Err(BarrierError.Failed(f"barrier {key} could not be published: another process keeps replacing it"))
}

## Give an entry back. It stays until a prune removes it.
export proc barrier_release(held: BarrierLease) [fs, error] {
  fs.unlock(held.lock)?
}

proc prune_one(root: Path, key: Str) [fs, error] -> Result[Bool, Error] {
  match lock_named(root, key, nonblocking: true) {
    Ok(lock) => {
      barrier_evict(root, key)?
      fp"{root}/{LOCKS_DIR}/{key}".remove()?
      fs.unlock(lock)?
      true
    },
    Err(is WouldBlock) => false,
    Err(problem) => {
      return Err(problem)
    },
  }
}

## Keep the newest `keep` entries by last use and remove the rest, skipping any
## that a run holds. Also sweeps staging directories of crashed builders.
## Returns the number of entries removed.
export proc barrier_prune(root: Path, keep: Int) [fs, time, error] -> Result[Int, Error] {
  guard root.exists()? else {
    return 0
  }

  sweep_stages(root)?
  var ranked: List[RankedEntry] = []
  for child in fs.children(root)? {
    guard !child.name.starts_with(".") and child.kind == "dir" else {
      continue
    }

    match fs.stat(child.path) {
      Ok(seen) => {
        ranked += [{mtime: seen.mtime_ns, key: child.name}]
      },
      Err(is NotFound) => {},
      Err(problem) => {
        return Err(problem)
      },
    }
  }

  var removed = 0
  let newest_first = ranked |> sort-by(desc: true) .mtime
  for index in range(newest_first.len()) {
    if index >= keep and prune_one(root, newest_first[index].key)? {
      removed += 1
    }
  }

  removed
}
