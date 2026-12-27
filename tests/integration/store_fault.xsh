##! Package store fault drill: publish an artifact in a guest while the disk under the store
##! fails, or lose the power at every point of it, and check what the store holds afterwards.
const FS_START = 1MiB
const FS_BYTES = 16MiB
const DISK_BYTES = 18MiB
const MARKER_START = 17MiB
const PAYLOAD_BYTES = 300KiB

type Case = {stage: Str, name: Str, trees: List[Str], acked: Bool, again: Bool}
type Host = {kernel: Path, xsh: Path, root: Path, work: Path}

# One guest disk; `file` is the QEMU block driver under it.
type Disk = {serial: Str, file: Record, read_only: Bool}

# The guest's word on one recorded disk; the counts run from power-on.
type ReplayResult = {
  states: Int,
  bad: Int,
  acked: Bool,
  first_write: Int,
  last_write: Int,
  first_flush: Int,
  last_flush: Int,
}

# A broken copy of the store: one required step taken out of one function.
type Mutant = {name: Str, find: Str, with: Str}

const MUTANTS: List[Mutant] = [
  {name: "no-file-sync", find: "      root.fsync(rel(leaf.path)?)\n", with: ""},
  {name: "no-parent-sync", find: "  publication.fsync(rel(if parent == \"\" { \".\" } else { parent })?)\n", with: ""},
  {
    name: "stopped-after-rename",
    find: "  let parent = fp\"{name}\".parent.display()\n",
    with: "  fail \"stopped after the rename\" when name != \"\"\n  let parent = fp\"{name}\".parent.display()\n",
  },
]

proc copy_tree(source: Path, target: Path) [fs, error] {
  target.mkdir()
  for entry in fs.children(source)? {
    continue unless entry.name.ends_with(".xsh")
    let _ = fs.copy_file(entry.path, fp"{target}/{entry.name}")?
  }
}

proc guest_trees(root: Path, target: Path) [fs, error] {
  copy_tree(fp"{root}/pm", fp"{target}/real/pm")
  for mutant in MUTANTS {
    let tree = fp"{target}/{mutant.name}/pm"
    copy_tree(fp"{root}/pm", tree)
    let text = fp"{tree}/confined.xsh".read_text()?
    fail f"pm/confined.xsh changed: {mutant.name} no longer applies" unless text.split(mutant.find).len() == 2
    fp"{tree}/confined.xsh".write(text.replace(mutant.find, with: mutant.with))
  }
}

proc artifact_inputs(dir: Path, name: Str) [fs, env, error] {
  dir.mkdir()
  fp"{dir}/payload.tar.gz".write(random.bytes(PAYLOAD_BYTES)?)
  fp"{dir}/metadata.json".write(f"metadata of {name}\n")
  fp"{dir}/proof.json".write(f"proof of {name}\n")
}

proc file_block(path: Path) -> Record {
  {driver: "file", filename: path.display()}
}

pure mbr_entry(start: Int, length: Int) -> Result[Bytes, Error] {
  bytes.concat([
    b"\x00\xfe\xff\xff\x83\xfe\xff\xff",
    bytes.pack_le(start / 512, 4)?,
    bytes.pack_le(length / 512, 4)?,
  ])
}

# A disk with one partition for the store, which holds one artifact already, and one for the
# marks the guest leaves in the write log.
proc base_image(host: Host) [fs, process, env, error] -> Result[Path, Error] {
  let tree = fp"{host.work}/base"
  let publish = fp"{host.root}/tests/integration/fixtures/store-fault-publish.xsh"
  let argv = [host.xsh.display(), publish.display(), f"{tree}/store", f"{host.work}/guest/stage/prior", "prior"]
  let status = process.run(process.command_argv(host.xsh, argv, env: {XSH_MODULE_PATH: host.root.display(), HOME: host.work.display()}))?
  fail "cannot publish the prior artifact" unless status.shell_code()? == 0
  let disk = fp"{host.work}/base.img"
  let part = fp"{host.work}/base-part.img"
  part.write(b"")
  part.truncate(FS_BYTES)
  run --timeout=60s /sbin/mkfs.ext4 -q -F -d $tree $part
  disk.write(b"")
  disk.truncate(DISK_BYTES)
  let table = [mbr_entry(FS_START, FS_BYTES)?, mbr_entry(MARKER_START, DISK_BYTES - MARKER_START)?]
  let _ = bytes.write_at(disk, 446, bytes.concat(table), create: false)?
  let _ = bytes.write_at(disk, 510, b"\x55\xaa", create: false)?
  var at = 0
  while at < FS_BYTES {
    let _ = bytes.write_at(disk, FS_START + at, bytes.read_at(part, at, 1MiB)?, create: false)?
    at += 1MiB
  }
  disk
}

# Boot one guest over `disks` and return its console once it reports that the plan is done.
proc boot(host: Host, label: Str, cases: List[Case], disks: List[Disk]) [fs, process, time, error] -> Result[Str, Error] {
  let guest = fp"{host.work}/guest"
  fp"{guest}/plan.json".write(json.encode({disk_bytes: DISK_BYTES, cases: cases})?)
  let image = fp"{host.work}/{label}-root.ext4"
  image.write(b"")
  image.truncate(96MiB)
  run --timeout=60s /sbin/mkfs.ext4 -q -F -d $guest $image
  let machine = if p"/dev/kvm".exists() { ["q35,accel=kvm", "host"] } else { ["q35,accel=tcg", "max"] }
  let words = [
    "root=/dev/vda rootfstype=ext4 rootwait rw devtmpfs.mount=1 init=/xsh console=ttyS0 loglevel=4 panic=-1",
    "XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 HOME=/run XSH_MODULE_PATH=/trees/real -- /entry.xsh",
  ]
  var argv = [
    "qemu-system-x86_64",
    "-M",
    machine[0],
    "-cpu",
    machine[1],
    "-smp",
    "2",
    "-m",
    "1G",
    "-display",
    "none",
    "-vga",
    "none",
    "-nic",
    "none",
    "-serial",
    "stdio",
    "-monitor",
    "none",
    "-no-reboot",
    "-kernel",
    host.kernel.display(),
    "-append",
    words.join(" "),
    "-drive",
    f"if=none,id=root,format=raw,file={image}",
    "-device",
    "virtio-blk-pci,drive=root,addr=02.0",
  ]
  var index = 0
  for disk in disks {
    argv += ["-blockdev", json.encode({driver: "raw", "node-name": f"disk{index}", "read-only": disk.read_only, file: disk.file})?]
    argv += [
      "-device",
      f"virtio-blk-pci,drive=disk{index},serial={disk.serial},multifunction=on,addr={index / 8 + 3}.{index % 8}",
    ]
    index += 1
  }
  let log = fp"{host.work}/{label}.log"
  log.write("")
  let child = spawn process.command_argv(
    "qemu-system-x86_64", argv, stdout: log, stderr: log, stdout_append: true, stderr_append: true, new_session: true,
  )?
  defer child.cancel(signal: "KILL", kill_after: 10s)
  let finished = process.wait_timeout([child], 3600s)?
  let console = log.read_text()?
  fail f"{label} did not finish; inspect {log}" unless finished != null and "STORE_FAULT_DONE" in console
  console
}

proc case_disk(host: Host, name: Str, base: Path) [fs, error] -> Result[Path, Error] {
  let disk = fp"{host.work}/{name}.img"
  let _ = fs.copy_file(base, disk)?
  disk
}

# The lines of a console that start with `word`, without it.
pure lines_of(console: Str, word: Str) -> List[Str] {
  [line.trim()[word.byte_len() + 1..] for line in console.split("\n") if line.starts_with(f"{word} ")]
}

pure published(console: Str, name: Str) -> Bool {
  let runs = [line for line in lines_of(console, "PUBLISH") if line.starts_with(f"{name} ")]
  ! runs.is_empty() and runs[-1].split(" ")[2] == "0"
}

# Power loss: record every write and flush of a publication, then check each state the disk
# could have been left in. Two publications must survive all of them and two broken ones must not.
proc power_loss(host: Host, base: Path) [fs, process, time, io, error] -> Result[ReplayResult, Error] {
  let recorded = [
    {name: "whole", trees: ["real"], survives: true},
    {name: "resumed", trees: ["stopped-after-rename", "real"], survives: true},
    {name: "no-file-sync", trees: ["no-file-sync"], survives: false},
    {name: "no-parent-sync", trees: ["no-parent-sync"], survives: false},
  ]
  var cases: List[Case] = []
  var disks: List[Disk] = []
  for item in recorded {
    let log = fp"{host.work}/{item.name}.log.img"
    log.write(b"")
    cases += [{stage: "publish", name: item.name, trees: item.trees, acked: false, again: false}]
    let file = {driver: "blklogwrites", file: file_block(case_disk(host, item.name, base)?), log: file_block(log)}
    disks += [{serial: f"case-{item.name}", file: file, read_only: false}]
  }
  let first = boot(host, "record", cases, disks)?
  fail f"the interrupted publication did not stop where it should; inspect {host.work}/record.log" unless "stopped after the rename" in first
  cases = []
  disks = []
  for item in recorded {
    fail f"{item.name} was not published; inspect {host.work}/record.log" unless published(first, item.name)
    cases += [{stage: "replay", name: item.name, trees: [], acked: false, again: item.survives}]
    let _ = case_disk(host, f"trial-{item.name}", base)?
    disks += [
      {serial: f"case-{item.name}", file: file_block(fp"{host.work}/{item.name}.log.img"), read_only: true},
      {serial: f"trial-{item.name}", file: file_block(fp"{host.work}/trial-{item.name}.img"), read_only: false},
    ]
  }
  let second = boot(host, "replay", cases, disks)?
  var whole: ReplayResult? = null
  for item in recorded {
    let line = [found for found in lines_of(second, "REPLAY") if found.starts_with(f"{item.name} ")][0]
    let result = json.decode(line[item.name.byte_len() + 1..])?.require(ReplayResult)?
    fail f"{item.name}: the record does not show where the publication ended" unless result.acked
    if item.survives and result.bad != 0 {
      fail f"{item.name}: {result.bad} of {result.states} states after a power cut are wrong; inspect {host.work}/replay.log"
    }
    if ! item.survives and result.bad == 0 {
      fail f"{item.name}: a missing sync went unnoticed in {result.states} states"
    }
    print f"PASS power loss, {item.name}: {result.bad} of {result.states} states are wrong"
    if item.name == "whole" { whole = result }
  }
  guard whole != null else { fail "no result for the whole publication" }
  whole
}

# Failed writes and flushes: one failure, or everything from it on, at each point of a
# publication. Success must mean the artifact is there after a restart.
proc failures(host: Host, base: Path, span: ReplayResult) [fs, process, time, io, error] {
  var cases: List[Case] = []
  var disks: List[Disk] = []
  # The marks around the publication are written and flushed too, so leave theirs out.
  let kinds = [
    {name: "write", event: "write_aio", first: span.first_write + 1, last: span.last_write - 1},
    {name: "flush", event: "flush_to_disk", first: span.first_flush + 2, last: span.last_flush},
  ]
  for kind in kinds {
    for at in range(kind.first, kind.last + 1) {
      for once in [true, false] {
        let name = f"{kind.name}-{at}-{if once { "once" } else { "on" }}"
        let file = {
          driver: "blkdebug",
          image: file_block(case_disk(host, name, base)?),
          "set-state": [{event: kind.event, state: step, new_state: step + 1} for step in range(1, at)],
          "inject-error": [{event: kind.event, state: at, iotype: kind.name, errno: 5, once: once}],
        }
        cases += [{stage: "publish", name: name, trees: ["real"], acked: false, again: false}]
        disks += [{serial: f"case-{name}", file: file, read_only: false}]
      }
    }
  }
  let first = boot(host, "failures", cases, disks)?
  var acked = 0
  var after: List[Case] = []
  for case in cases {
    let ok = published(first, case.name)
    if ok { acked += 1 }
    after += [{...case, stage: "examine", acked: ok, again: true}]
  }
  var plain: List[Disk] = []
  for case in cases {
    plain += [{serial: f"case-{case.name}", file: file_block(fp"{host.work}/{case.name}.img"), read_only: false}]
  }
  let second = boot(host, "restart", after, plain)?
  let good = [line for line in lines_of(second, "STATE") if " GOOD " in line].len()
  fail f"{cases.len() - good} of {cases.len()} stores are wrong after a failed write or flush; inspect {host.work}/restart.log" when good != cases.len()
  fail "no injected failure reached a publication" when acked == cases.len()
  print f"PASS failed writes and flushes: {cases.len()} stores are right, {cases.len() - acked} publications reported the failure"
}

proc drill(argv: List[Str]) [fs, process, env, time, io, error] {
  if argv.len() != 2 {
    eprint "usage: store_fault.xsh KERNEL XSH"
    exit 1
  }

  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let work = fp"{root}/.work/tmp/store-fault-{process.current_pid()?}-{time.monotonic()?}"
  let guest = fp"{work}/guest"
  for name in ["dev", "proc", "sys", "run", "stage"] { fp"{guest}/{name}".mkdir() }
  print f"evidence: {work}"
  let host: Host = Host(kernel: fp"{argv[0]}".resolve()?, xsh: fp"{argv[1]}".resolve()?, root:, work:)
  let _ = fs.copy_file(host.xsh, fp"{guest}/xsh", mode: 0o755)?
  let _ = fs.copy_file(fp"{root}/tests/integration/fixtures/store-fault-guest.xsh", fp"{guest}/entry.xsh")?
  let _ = fs.copy_file(fp"{root}/tests/integration/fixtures/store-fault-publish.xsh", fp"{guest}/publish.xsh")?
  guest_trees(root, fp"{guest}/trees")
  artifact_inputs(fp"{guest}/stage/prior", "prior")
  artifact_inputs(fp"{guest}/stage/next", "next")
  let base = base_image(host)?
  failures(host, base, power_loss(host, base)?)
}

proc main(...argv: List[Str]) [fs, process, env, time, error, io] {
  match try {
    drill(argv)?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"store_fault: {problem.message}"
      exit 1
    }
  }
}
