##! Guest side of the store fault drill, run as the machine's first process. The host writes
##! /plan.json, whose cases name a stage: `write` runs the writer under test, `examine` checks
##! what a disk holds after a restart, and `replay` checks every state a recorded disk could
##! have been left in. A case's disk has the serial number `case-` and the case's id. What is
##! written, and what a store may hold afterwards, is the business of /writers/KIND.xsh.
const SECTOR = 512
const CHUNK = 1MiB
const FS_START = 1MiB
const MOUNT = p"/run/store-disk"
const XFS_TIMER = p"/proc/sys/fs/xfs/xfssyncd_centisecs"
const LOG_MAGIC = 29963231459240050
const FLUSH = 3 # LOG_FLUSH_FLAG | LOG_FUA_FLAG

type Entry = {offset: Int, bytes: Int, flags: Int, data: Int}
type Case = {id: Str, stage: Str, name: Str, kind: Str, filesystem: Str, trees: List[Str], acked: Bool, again: Bool}
type Plan = {disk_bytes: Int, cases: List[Case]}
type Outcome = {code: Int, words: Str}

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

# Nothing but the writer itself may flush, so the filesystems' own timers are put off.
proc mount_store(device: Str, filesystem: Str) [fs, process, error] -> Result[Unit, Error] {
  let options = if filesystem == "ext4" { ["commit=9000"] } else { [] }
  linux.mount(bytes.from_text(device), MOUNT, fstype: filesystem, options: options)?
}

proc writer(kind: Str, tree: Str, verb: Str) [fs, process, error] -> Result[Outcome, Error] {
  let log = p"/run/writer.log"
  let argv = ["/xsh", f"/writers/{kind}.xsh", verb, f"{MOUNT}/store"]
  let status = process.run(
    process.command_argv("/xsh", argv, env: {XSH_MODULE_PATH: f"/trees/{tree}", HOME: "/run"}, stdout: log, stderr: log),
  )?
  {code: status.shell_code()?, words: log.read_text()?.replace("\n", with: " ").trim()}
}

# What a check that passed says comes last, after whatever the code under test prints.
pure last_word(outcome: Outcome) -> Outcome {
  if outcome.code == 0 { {...outcome, words: outcome.words.split(" ")[-1]} } else { outcome }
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

# The case's trees run in turn on the same store; the last one's word is the case's. The states
# before the last one starts are those of a run that was not stopped, so the mark comes after them.
proc record_case(device: Str, case: Case) [fs, process, error] -> Result[Unit, Error] {
  mount_store(f"{device}1", case.filesystem)?
  var done = false
  for tree in case.trees {
    if tree == case.trees[-1] { mark(device, "STRT")? }
    let outcome = writer(case.kind, tree, "write")?
    done = outcome.code == 0
    say(f"WRITE {case.name} {tree} {outcome.code} {outcome.words}")?
  }
  if done { mark(device, "DONE")? }
  linux.umount(MOUNT)?
}

# What is wrong with the mounted store, or nothing. After a writer that reported success it
# must hold the new state, and the writer must be able to run again and settle.
proc problem_with(case: Case, held: Outcome, acked: Bool) [fs, process, error] -> Result[Str, Error] {
  return held.words when held.code != 0
  return "the writer reported success, what it wrote is gone" when acked and held.words != "new"
  return "" unless case.again
  let again = writer(case.kind, "real", "write")?
  return f"cannot write again: {again.words}" when again.code != 0
  let settled = last_word(writer(case.kind, "real", "settled")?)
  return f"after writing again: {settled.words}" when settled.code != 0 or settled.words != "new"
  ""
}

# Mount what the cut left and check it.
proc examine(device: Str, case: Case, label: Str, acked: Bool) [fs, process, error] -> Result[Bool, Error] {
  if let Err(problem) = mount_store(device, case.filesystem) {
    say(f"STATE {label} BAD cannot mount: {problem.message}")?
    return false
  }
  let held = last_word(writer(case.kind, "real", "check")?)
  let problem = problem_with(case, held, acked)?
  linux.umount(MOUNT)?
  let holds = if held.code == 0 { held.words } else { "neither" }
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
proc replay(log: Path, trial: Path, case: Case, disk_bytes: Int) [fs, process, error] -> Result[Unit, Error] {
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
      if ! trial_state(log, durable, trial, [], disk_bytes, f"{case.name}.{index}.durable", true, case)? { bad += 1 }
    }
    pending += [entry]
    continue unless started
    states += 1
    if ! trial_state(log, durable, trial, pending, disk_bytes, f"{case.name}.{index}.all", acked, case)? { bad += 1 }
    continue when pending.len() < 2
    for pick in [1, 2] {
      var kept: List[Entry] = []
      for old in pending {
        seed = (seed * 1103515245 + 12345) % 2147483648
        if seed / 65536 % 2 == 0 { kept += [old] }
      }
      states += 1
      if ! trial_state(log, durable, trial, kept, disk_bytes, f"{case.name}.{index}.pick{pick}", acked, case)? { bad += 1 }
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
  say(f"REPLAY {case.name} {json.encode(result)?}")?
}

proc trial_state(
  log: Path, durable: Path, trial: Path, writes: List[Entry], disk_bytes: Int, label: Str, acked: Bool, case: Case,
) [fs, process, error] -> Result[Bool, Error] {
  copy_range(durable, trial, disk_bytes)?
  for entry in writes { apply(log, trial, entry)? }
  examine(f"{trial}1", case, label, acked)?
}

proc stage(words: List[Str]) [fs, process, error] -> Result[Unit, Error] {
  let found = disks()?
  MOUNT.mkdir()?
  p"/proc/sys/vm/dirty_writeback_centisecs".write("0")?
  if XFS_TIMER.exists() { XFS_TIMER.write("720000")? }
  let plan = json.read(p"/plan.json")?.require(Plan)?
  for case in plan.cases {
    let device = found.get(f"case-{case.id}")?
    match case.stage {
      "write" => record_case(device, case)?
      "examine" => { let _ = examine(f"{device}1", case, case.name, case.acked)? }
      "replay" => replay(fp"{device}", fp"{found.get(f"trial-{case.id}")?}", case, plan.disk_bytes)?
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
