##! Guest side of the package store fault drill, run as the machine's first process. The host
##! writes /plan.json, whose cases name a stage: `publish` runs one publication, `examine`
##! checks what a disk holds after a restart, and `replay` checks every state a recorded disk
##! could have been left in. A case disk's serial number is `case-` and the case's name.
use pm.store

const SECTOR = 512
const CHUNK = 1MiB
const FS_START = 1MiB
const MOUNT = p"/run/store-disk"
const PRIOR = "prior"
const NEXT = "next"
const LOG_MAGIC = 29963231459240050
const FLUSH = 3 # LOG_FLUSH_FLAG | LOG_FUA_FLAG

type Entry = {offset: Int, bytes: Int, flags: Int, data: Int}
type Case = {stage: Str, name: Str, trees: List[Str], acked: Bool, again: Bool}
type Plan = {disk_bytes: Int, cases: List[Case]}
type Found = {present: Bool, problem: Str}

pure key_of(name: Str) -> Str {
  bytes.from_text(name).sha256().hex()
}

proc say(line: Str) [fs, error] -> Result[Unit, Error] {
  p"/dev/console".write(f"{line}\n")?
}

proc disks() [fs, error] -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for entry in fs.children(p"/sys/block")? |> sort-by .name {
    let serial = fp"/sys/block/{entry.name}/serial"
    if entry.name.starts_with("vd") and serial.exists() {
      found = {...found, [serial.read_text()?.trim()]: f"/dev/{entry.name}"}
    }
  }
  found
}

proc mount_store(device: Str) [fs, process, error] -> Result[Unit, Error] {
  # Nothing but the transaction itself may flush: no timed journal commit.
  linux.mount(bytes.from_text(device), MOUNT, fstype: "ext4", options: ["commit=9000"])?
}

# Leave a mark in the write log. Only a recorded disk needs it, and the host checks that the
# record holds it, so an injected failure that hits the mark is not the case's failure.
proc mark(device: Str, text: Str) [fs, error] -> Result[Unit, Error] {
  if let Err(problem) = write_mark(device, text) { say(f"MARK {device} {text} {problem.message}")? }
}

proc write_mark(device: Str, text: Str) -> Result[Unit] {
  let _ = bytes.write_at(fp"{device}2", 0, bytes.from_text(text.repeat(SECTOR / 4)?), create: false)?
  fs.fsync(fp"{device}2")?
}

proc publish(tree: Str, label: Str) [fs, process, error] -> Result[Bool, Error] {
  let log = fp"/run/{label}.log"
  let argv = ["/xsh", "/publish.xsh", f"{MOUNT}/store", f"/stage/{NEXT}", NEXT]
  let status = process.run(
    process.command_argv("/xsh", argv, env: {XSH_MODULE_PATH: f"/trees/{tree}", HOME: "/run"}, stdout: log, stderr: log),
  )?
  let code = status.shell_code()?
  let words = log.read_text()?.replace("\n", with: " ").trim()
  say(f"PUBLISH {label} {tree} {code} {words}")?
  code == 0
}

# The case's trees run in turn on the same store; the last one's word is the case's.
proc record_case(device: Str, name: Str, trees: List[Str]) [fs, process, error] -> Result[Unit, Error] {
  mount_store(f"{device}1")?
  mark(device, "STRT")?
  var done = false
  for tree in trees {
    done = publish(tree, name)?
  }
  if done { mark(device, "DONE")? }
  linux.umount(MOUNT)?
}

proc objects(root: Path) [fs, error] -> Result[Path, Error] {
  store.lookup(root, key_of(PRIOR))?.artifact_dir.parent
}

# What a store holds after a cut: the prior artifact must be whole, and the new one whole or absent.
proc inspect(root: Path) [fs, error] -> Result[Found, Error] {
  match store.verify_artifact(root, key_of(PRIOR)) {
    Ok(_) => {}
    Err(problem) => return {present: false, problem: f"prior artifact: {problem.message}"}
  }
  let next = fp"{objects(root)?}/{key_of(NEXT)}"
  return {present: false, problem: ""} unless next.exists(follow_symlinks: false)
  match store.verify_artifact(root, key_of(NEXT)) {
    Ok(_) => {present: true, problem: ""}
    Err(problem) => {present: true, problem: f"new artifact: {problem.message}"}
  }
}

proc staging_left(root: Path) [fs, error] -> Result[Int, Error] {
  let tmp = fp"{objects(root)?.parent}/tmp"
  return 0 unless tmp.exists()
  let left = collect { for entry in fs.children(tmp)? { yield entry.name } }
  left.len()
}

# Mount what the cut left, check it, then publish again and check that too.
proc examine(device: Str, label: Str, acked: Bool, again: Bool) [fs, process, error] -> Result[Bool, Error] {
  match try { mount_store(device)? } {
    Ok(_) => {}
    Err(problem) => {
      say(f"STATE {label} BAD cannot mount: {problem.message}")?
      return false
    }
  }
  let root = fp"{MOUNT}/store"
  let found = inspect(root)?
  var problem = found.problem
  if problem == "" and acked and ! found.present { problem = "publication reported success, artifact is gone" }
  if problem == "" and again {
    if ! publish("real", f"{label}-again")? {
      problem = "cannot publish again"
    } else {
      let after = inspect(root)?
      problem = if after.problem != "" { after.problem } else if ! after.present { "second publication left nothing" } else { "" }
      let left = staging_left(root)?
      if problem == "" and left != 0 { problem = f"{left} staging directories were not reclaimed" }
    }
  }
  linux.umount(MOUNT)?
  let holds = if found.present { "new" } else { "prior-only" }
  say(f"STATE {label} {if problem == "" { "GOOD" } else { "BAD" }} acked={acked} holds={holds} {problem}")?
  problem == ""
}

proc copy_range(source: Path, target: Path, length: Int) [fs, error] -> Result[Unit, Error] {
  var at = 0
  while at < length {
    let block = bytes.read_at(source, at, CHUNK)?
    let _ = bytes.write_at(target, at, block, create: true)?
    at += CHUNK
  }
}

proc apply(log: Path, target: Path, entry: Entry) [fs, error] -> Result[Unit, Error] {
  var at = 0
  while at < entry.bytes {
    let want = if entry.bytes - at < CHUNK { entry.bytes - at } else { CHUNK }
    let _ = bytes.write_at(target, entry.offset + at, bytes.read_at(log, entry.data + at, want)?, create: false)?
    at += want
  }
}

# Read the log QEMU's blklogwrites driver wrote, which is dm-log-writes' format.
proc read_log(log: Path) [fs, error] -> Result[List[Entry], Error] {
  let head = bytes.read_at(log, 0, SECTOR)?
  fail f"{log} is not a write log" unless bytes.unpack_le(head[0..8], 8)? == LOG_MAGIC
  let count = bytes.unpack_le(head[16..24], 8)?
  fail "write log has another sector size" unless bytes.unpack_le(head[24..28], 4)? == SECTOR
  var entries: List[Entry] = []
  var at = SECTOR
  while entries.len() < count {
    let raw = bytes.read_at(log, at, 32)?
    let length = bytes.unpack_le(raw[8..16], 8)? * SECTOR
    let entry: Entry = {
      offset: bytes.unpack_le(raw[0..8], 8)? * SECTOR,
      bytes: length,
      flags: bytes.unpack_le(raw[16..24], 8)?,
      data: at + SECTOR,
    }
    entries += [entry]
    at += SECTOR + length
  }
  entries
}

# Rebuild every state the disk could have been left in and examine each. A completed flush
# makes the writes before it durable; of the writes since, a power cut may keep any subset.
# For every write this tries all of them, and two repeatable random picks.
proc replay(log: Path, trial: Path, name: Str, disk_bytes: Int, again: Bool) [fs, process, error] -> Result[Unit, Error] {
  let durable = p"/run/durable.img"
  copy_range(trial, durable, disk_bytes)?
  let marker = FS_START + disk_bytes - 2MiB
  var pending: List[Entry] = []
  var started = false
  var acked = false
  var states = 0
  var bad = 0
  var seed = 1
  var index = 0
  var writes = 0
  var flushes = 0
  var from = {writes: 0, flushes: 0}
  var to = {writes: 0, flushes: 0}
  for entry in read_log(log)? {
    index += 1
    fail f"write log entry {index} has flags {entry.flags}" when entry.flags > FLUSH
    if entry.flags.bit_and(FLUSH) != 0 {
      for old in pending { apply(log, durable, old)? }
      pending = []
      flushes += 1
    }
    continue when entry.bytes == 0
    writes += 1
    let word = if entry.offset == marker { bytes.read_at(log, entry.data, 4)?.utf8()? } else { "" }
    if word == "STRT" {
      started = true
      from = {writes: writes, flushes: flushes}
    }
    if word == "DONE" {
      # The caller has been told of success: from here on the artifact must survive anything.
      acked = true
      to = {writes: writes, flushes: flushes}
      states += 1
      if ! trial_state(log, durable, trial, [], disk_bytes, f"{name}.{index}.durable", true, again)? { bad += 1 }
    }
    pending += [entry]
    continue unless started
    states += 1
    if ! trial_state(log, durable, trial, pending, disk_bytes, f"{name}.{index}.all", acked, again)? { bad += 1 }
    continue when pending.len() < 2
    for pick in [1, 2] {
      var kept: List[Entry] = []
      for old in pending {
        seed = (seed * 1103515245 + 12345) % 2147483648
        if seed / 65536 % 2 == 0 { kept += [old] }
      }
      states += 1
      if ! trial_state(log, durable, trial, kept, disk_bytes, f"{name}.{index}.pick{pick}", acked, again)? { bad += 1 }
    }
  }
  # The writes and flushes of the transaction, counted from power-on, for the fault pass.
  let result = {
    states: states,
    bad: bad,
    acked: acked,
    first_write: from.writes,
    last_write: to.writes,
    first_flush: from.flushes,
    last_flush: to.flushes,
  }
  say(f"REPLAY {name} {json.encode(result)?}")?
}

proc trial_state(
  log: Path, durable: Path, trial: Path, writes: List[Entry], disk_bytes: Int, label: Str, acked: Bool, again: Bool,
) [fs, process, error] -> Result[Bool, Error] {
  copy_range(durable, trial, disk_bytes)?
  for entry in writes { apply(log, trial, entry)? }
  examine(f"{trial}1", label, acked, again)?
}

proc stage(words: List[Str]) [fs, process, error] -> Result[Unit, Error] {
  let found = disks()?
  MOUNT.mkdir()?
  p"/proc/sys/vm/dirty_writeback_centisecs".write("0")?
  let plan = json.read(p"/plan.json")?.require(Plan)?
  for case in plan.cases {
    let device = found.get(f"case-{case.name}")?
    match case.stage {
      "publish" => record_case(device, case.name, case.trees)?
      "examine" => { let _ = examine(f"{device}1", case.name, case.acked, case.again)? }
      "replay" => replay(fp"{device}", fp"{found.get(f"trial-{case.name}")?}", case.name, plan.disk_bytes, case.again)?
      else => fail f"unknown stage {case.stage}"
    }
  }
}

proc main(...words: List[Str]) [fs, process, error] {
  linux.mount(b"proc", p"/proc", fstype: "proc")?
  linux.mount(b"sysfs", p"/sys", fstype: "sysfs")?
  linux.mount(b"tmpfs", p"/run", fstype: "tmpfs")?
  match try { stage(words)? } {
    Ok(_) => say("STORE_FAULT_DONE")?
    Err(problem) => say(f"STORE_FAULT_FAILED {problem.message}")?
  }
  linux.reboot()?
}

main(@args)?
