##! A local store of Firecracker barrier snapshots that outlives one test run.
##!
##! A snapshot is only valid for the exact inputs that produced it, so every
##! entry lives under a key that is the SHA-256 of a text naming all of them
##! (see BarrierInputs). A lookup that finds no entry for the key is a miss and
##! the caller builds again; nothing ever restores an entry made for other
##! inputs. An entry is published by renaming a finished staging directory, so a
##! reader sees all of it or none of it, and its files are mode 0444 and are
##! only read; they are fsynced before the rename, so a power cut leaves no entry
##! or a whole one. Each user takes a lease, a file named for its process and start
##! time, and pruning keeps the newest keys by last use but never removes an
##! entry that a live process leases.
##!
##! The module is a Laputa test-harness helper. It starts no process, runs no
##! service and knows nothing about Firecracker beyond the inputs it names.

const META_DIR = ".meta"
const STAGE_PREFIX = ".stage-"
const TRASH_PREFIX = ".trash-"
const MARKER_PREFIX = "PRUNING."
const SNAPSHOT_FILES = ["state", "memory"]

## Everything a barrier snapshot depends on. Two snapshots are interchangeable
## exactly when these records are equal.
export type BarrierInputs = {
  firecracker: Str,
  kernel: Str,
  initramfs: Str,
  harness: Str,
  boot_args: Str,
  memory_mib: Int,
  vcpu_count: Int,
  drive_mib: Int,
  cpu_template: Str,
  host_cpu: Str,
  host_kernel: Str,
}

## A held entry. Release it when the run that restores from it ends.
export type BarrierLease = {
  key: Str,
  dir: Path,
  lease: Path,
}

## A staging directory a builder fills with the snapshot files.
export type BarrierStage = {
  dir: Path,
  owner: Str,
}

## A store failure other than a miss.
export error BarrierError = Failed(message: Str)

## The text the key hashes: one line per input, in a fixed order.
export pure barrier_text(inputs: BarrierInputs) -> Str {
  [
    "laputa-firecracker-barrier 1",
    f"firecracker_sha256={inputs.firecracker}",
    f"kernel_sha256={inputs.kernel}",
    f"initramfs_sha256={inputs.initramfs}",
    f"harness_sha256={inputs.harness}",
    f"boot_args_sha256={hash.sha256(bytes.from_text(inputs.boot_args)).hex()}",
    f"memory_mib={inputs.memory_mib}",
    f"vcpu_count={inputs.vcpu_count}",
    f"drive_mib={inputs.drive_mib}",
    f"cpu_template={inputs.cpu_template}",
    f"host_cpu={inputs.host_cpu}",
    f"host_kernel={inputs.host_kernel}",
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

proc process_start(pid: Int) [fs, error] -> Result[Str, Error] {
  match fp"/proc/{pid}/stat".read_text() {
    Ok(text) => {
      let parts = text.trim().split(") ")
      let after = parts[parts.len() - 1].split(" ")
      if after.len() > 19 and after[0] != "Z" {
        after[19]
      } else {
        ""
      }
    },
    Err(_) => "",
  }
}

proc own_owner() [fs, process, error] -> Result[Str, Error] {
  let pid = process.current_pid()?
  f"{pid}-{process_start(pid)?}"
}

proc owner_alive(owner: Str) [fs, error] -> Result[Bool, Error] {
  let fields = owner.split("-")
  guard fields.len() >= 2 else {
    return false
  }

  let pid = fields[0].parse_int_decimal() ?? 0
  guard pid > 0 else {
    return false
  }

  process_start(pid)? == fields[1]
}

proc entry_dir(root: Path, key: Str) -> Path {
  fp"{root}/{key}"
}

proc meta_dir(root: Path, key: Str) -> Path {
  fp"{root}/{META_DIR}/{key}"
}

proc leases_of(root: Path, key: Str) -> Path {
  fp"{root}/{META_DIR}/{key}/leases"
}

proc unique(owner: Str) [time, error] -> Result[Str, Error] {
  f"{owner}-{time.monotonic()?}"
}

proc live_markers(root: Path, key: Str) [fs, error] -> Result[Int, Error] {
  let meta = meta_dir(root, key)
  guard meta.exists()? else {
    return 0
  }

  var live = 0
  for child in fs.children(meta)? {
    guard child.name.starts_with(MARKER_PREFIX) else {
      continue
    }

    if owner_alive(child.name.byte_slice(MARKER_PREFIX.byte_len(), child.name.byte_len()))? {
      live += 1
    } else {
      child.path.remove()?
    }
  }

  live
}

proc live_leases(root: Path, key: Str) [fs, error] -> Result[Int, Error] {
  let leases = leases_of(root, key)
  guard leases.exists()? else {
    return 0
  }

  var live = 0
  for child in fs.children(leases)? {
    if owner_alive(child.name)? {
      live += 1
    } else {
      child.path.remove()?
    }
  }

  live
}

proc take_lease(root: Path, key: Str) [fs, process, time, error] -> Result[Path, Error] {
  let leases = leases_of(root, key)
  leases.mkdir()?
  let lease = fp"{leases}/{unique(own_owner()?)?}"
  lease.write_new("")?
  lease
}

proc drop_lease(lease: Path) [fs, error] {
  lease.remove()?
}

proc touch_used(root: Path, key: Str) [fs, time, error] {
  meta_dir(root, key).mkdir()?
  fp"{meta_dir(root, key)}/used".write_atomic(f"{time.now()}\n")?
}

proc last_used(root: Path, key: Str) [fs, error] -> Result[Int, Error] {
  match fp"{meta_dir(root, key)}/used".read_text() {
    Ok(text) => text.trim().parse_int_decimal() ?? 0,
    Err(_) => 0,
  }
}

## Remove one entry unless a live process leases it. A pruner announces itself
## before it looks for leases and a user takes its lease before it looks for a
## pruner, so one of them always sees the other: either the entry stays or the
## user treats the key as a miss. Returns whether the entry was removed.
export proc barrier_remove(root: Path, key: Str) [fs, process, time, error] -> Result[Bool, Error] {
  let meta = meta_dir(root, key)
  meta.mkdir()?
  let marker = fp"{meta}/{MARKER_PREFIX}{own_owner()?}"
  match marker.write_new("") {
    Ok(_) => {},
    Err(_) => {},
  }
  if live_leases(root, key)? > 0 {
    marker.remove()?
    return false
  }

  let entry = entry_dir(root, key)
  if entry.exists()? {
    let trash = fp"{root}/{TRASH_PREFIX}{unique(own_owner()?)?}"
    entry.rename(to: trash)?
    trash.remove()?
  }

  marker.remove()?
  true
}

proc entry_valid(root: Path, key: Str, text: Str, memory_bytes: Int) [fs, error] -> Result[Bool, Error] {
  let entry = entry_dir(root, key)
  guard fp"{entry}/inputs.txt".exists()? else {
    return false
  }

  guard fp"{entry}/inputs.txt".read_text()? == text else {
    return false
  }

  for name in SNAPSHOT_FILES {
    guard fp"{entry}/{name}".exists()? else {
      return false
    }
  }

  fp"{entry}/memory".metadata()?.size == memory_bytes and fp"{entry}/state".metadata()?.size > 0
}

## Take a lease on the entry for these inputs, or return null on a miss: no
## entry, an entry that is being pruned, or one that does not match its own
## record. A miss leaves nothing leased.
export proc barrier_lookup(root: Path, inputs: BarrierInputs) [fs, process, time, error] -> Result[BarrierLease?, Error] {
  let key = barrier_key(inputs)
  let text = barrier_text(inputs)
  let entry = entry_dir(root, key)
  guard entry.exists()? else {
    return null
  }

  let lease = take_lease(root, key)?
  if live_markers(root, key)? > 0 {
    drop_lease(lease)?
    return null
  }

  if !entry_valid(root, key, text, inputs.memory_mib * 1048576)? {
    drop_lease(lease)?
    let _ = barrier_remove(root, key)?
    return null
  }

  touch_used(root, key)?
  {key: key, dir: entry, lease: lease}
}

## A fresh directory beside the entries, owned by this process, for a builder
## to fill. A crashed builder's directory is swept by the next prune.
export proc barrier_stage(root: Path) [fs, process, time, error] -> Result[BarrierStage, Error] {
  root.mkdir()?
  let owner = own_owner()?
  let dir = fp"{root}/{STAGE_PREFIX}{unique(owner)?}"
  dir.mkdir()?
  {dir: dir, owner: owner}
}

## Throw a staging directory away after a failed build.
export proc barrier_discard(stage: BarrierStage) [fs, error] {
  stage.dir.remove()?
}

## Publish a finished staging directory as the entry for these inputs and
## return a lease on it. If another process published the same key first, the
## staging directory is discarded and the winner's entry is leased instead.
export proc barrier_publish(root: Path, inputs: BarrierInputs, stage: BarrierStage, keep: Int) [fs, process, time, error] -> Result[BarrierLease, Error] {
  let key = barrier_key(inputs)
  for name in SNAPSHOT_FILES {
    guard fp"{stage.dir}/{name}".exists()? else {
      return Err(BarrierError.Failed(f"the staged barrier has no {name}"))
    }

    fp"{stage.dir}/{name}".chmod(0o444)?
  }

  fp"{stage.dir}/inputs.txt".write(barrier_text(inputs), mode: 0o444)
  for name in ["state", "memory", "inputs.txt"] {
    fs.fsync(fp"{stage.dir}/{name}")?
  }

  fs.fsync(stage.dir)?
  let entry = entry_dir(root, key)
  for _ in range(3) {
    let early = take_lease(root, key)?
    match stage.dir.rename(to: entry) {
      Ok(_) => {
        fs.fsync(root)?
        touch_used(root, key)?
        let _ = barrier_prune(root, keep, key)?
        return {key: key, dir: entry, lease: early}
      },
      Err(_) => {
        drop_lease(early)?
        if let held = barrier_lookup(root, inputs)? {
          stage.dir.remove()?
          return held
        }
      },
    }
  }

  stage.dir.remove()?
  Err(BarrierError.Failed(f"barrier {key} could not be published: another process keeps removing it"))
}

## Give a lease back. The entry stays until a prune removes it.
export proc barrier_release(held: BarrierLease) [fs, error] {
  drop_lease(held.lease)?
}

## Keep the newest `keep` entries by last use, never `protect`, and remove the
## rest unless a live process leases them. Also sweeps staging and trash
## directories of dead processes and the bookkeeping of removed entries. Returns
## the number of entries removed.
export proc barrier_prune(root: Path, keep: Int, protect: Str) [fs, process, time, error] -> Result[Int, Error] {
  guard root.exists()? else {
    return 0
  }

  var entries: List[Str] = []
  for child in fs.children(root)? {
    if child.name.starts_with(".") {
      if child.name.starts_with(STAGE_PREFIX) or child.name.starts_with(TRASH_PREFIX) {
        var prefix_len = TRASH_PREFIX.byte_len()
        if child.name.starts_with(STAGE_PREFIX) {
          prefix_len = STAGE_PREFIX.byte_len()
        }
        let owner = child.name.byte_slice(prefix_len, child.name.byte_len()).split("-")
        if owner.len() >= 2 and !owner_alive(f"{owner[0]}-{owner[1]}")? {
          child.path.remove()?
        }
      }
    } else if child.kind == "dir" {
      entries += [child.name]
    }
  }

  var ranked: List[Str] = []
  for key in entries {
    ranked += [f"{last_used(root, key)?} {key}"]
  }

  var removed = 0
  let oldest_first = ranked |> sort()
  for index in range(oldest_first.len()) {
    let key = oldest_first[oldest_first.len() - 1 - index].split(" ")[1]
    if index >= keep and key != protect {
      if barrier_remove(root, key)? {
        removed += 1
      }
    }
  }

  let meta_root = fp"{root}/{META_DIR}"
  if meta_root.exists()? {
    for child in fs.children(meta_root)? {
      guard !entry_dir(root, child.name).exists()? else {
        continue
      }

      if live_leases(root, child.name)? == 0 and live_markers(root, child.name)? == 0 {
        fp"{child.path}/used".remove()?
        match leases_of(root, child.name).remove_dir() {
          Ok(_) | Err(_) => {},
        }
        match child.path.remove_dir() {
          Ok(_) | Err(_) => {},
        }
      }
    }
  }

  removed
}
