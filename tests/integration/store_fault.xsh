##! Store fault drill: run each writer of durable package and update state in a guest while its
##! disk fails, or lose the power at every point of it, and check what the disk holds afterwards.
const FS_START = 1MiB
const FS_BYTES = 32MiB
const DISK_BYTES = 34MiB
const MARKER_START = 33MiB
const GUESTS = 4
const LARGE_BYTES = 300KiB
const KINDS = ["artifact", "activation", "accepted", "trust"]
const FILESYSTEMS = ["ext4", "xfs"]

type Case = {id: Str, stage: Str, name: Str, kind: Str, filesystem: Str, trees: List[Str], acked: Bool, again: Bool}
type Host = {kernel: Path, xsh: Path, root: Path, work: Path}

# One guest disk; `file` is the QEMU block driver under it.
type Disk = {serial: Str, file: Record, read_only: Bool}

type Guest = {child: ProcessHandle, log: Path}

# A case and the disks its guest needs for it.
type Job = {case: Case, disks: List[Disk]}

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

# A changed copy of the source tree: `find`, which FILE must hold once, becomes `with`. Changes
# of one name go into one copy.
type Change = {name: Str, file: Str, find: Str, with: Str}

# One recorded run of a writer. A run with nothing in `seen_on` must survive every power cut.
# The others miss a flush, and must be caught on the filesystems named.
type Run = {kind: Str, name: Str, trees: List[Str], seen_on: List[Str]}

const STOP = "stopped by the drill"

const CHANGES: List[Change] = [
  {
    name: "artifact-stopped",
    file: "pm/confined.xsh",
    find: "  let parent = fp\"{name}\".parent.display()\n",
    with: "  fail \"stopped by the drill\" when name != \"\"\n  let parent = fp\"{name}\".parent.display()\n",
  },
  {name: "artifact-files", file: "pm/confined.xsh", find: "      root.fsync(rel(leaf.path)?)\n", with: ""},
  {
    name: "artifact-parent",
    file: "pm/confined.xsh",
    find: "  publication.fsync(rel(if parent == \"\" { \".\" } else { parent })?)\n",
    with: "",
  },
  {
    name: "image-stopped",
    file: "system/activation.xsh",
    find: "  fs.fsync(images)\n  admission\n",
    with: "  fail \"stopped by the drill\" when receipt.id == \"new\"\n  admission\n",
  },
  {
    name: "policy-stopped",
    file: "system/activation.xsh",
    find: "  sibling.rename(to: target, overwrite: true)\n",
    with: "  sibling.rename(to: target, overwrite: true)\n  fail \"stopped by the drill\" when record.pending == null\n",
  },
  {
    name: "stage-stopped",
    file: "system/activation.xsh",
    find: "  sibling.rename(to: target, overwrite: true)\n",
    with: "  sibling.rename(to: target, overwrite: true)\n  fail \"stopped by the drill\" when record.pending != null\n",
  },
  {
    name: "image-files",
    file: "system/activation.xsh",
    find: "  for item in [p\"kernel\", p\"disk\", p\"receipt.json\"] { fs.fsync(fp\"{bundle}/{item}\") }\n",
    with: "",
  },
  {
    name: "record-parent",
    file: "system/activation.xsh",
    find: "  sibling.rename(to: target, overwrite: true)\n  fs.fsync(state_dir)\n",
    with: "  sibling.rename(to: target, overwrite: true)\n",
  },
  {
    name: "accepted-stopped",
    file: "pm/repo_snapshot.xsh",
    find: "  fs.fsync(paths.accepted)\n",
    with: "  fail \"stopped by the drill\" when verified.generation == \"2\"\n",
  },
  {
    name: "accepted-parent",
    file: "pm/repo_snapshot.xsh",
    find: "  fs.fsync(paths.accepted)\n  fs.fsync(paths.accepted.parent)\n",
    with: "",
  },
  {
    name: "trust-staged-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: paths.journal, overwrite: true)\n",
    with: "  sibling.rename(to: paths.journal, overwrite: true)\n  fail \"stopped by the drill\" when phase == \"staged\"\n",
  },
  {
    name: "trust-committed-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: paths.journal, overwrite: true)\n",
    with: "  sibling.rename(to: paths.journal, overwrite: true)\n  fail \"stopped by the drill\" when phase == \"committed\"\n",
  },
  {
    name: "trust-activated-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: paths.journal, overwrite: true)\n",
    with: "  sibling.rename(to: paths.journal, overwrite: true)\n  fail \"stopped by the drill\" when phase == \"activated\"\n",
  },
  {
    name: "trust-persisted-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: paths.journal, overwrite: true)\n",
    with: "  sibling.rename(to: paths.journal, overwrite: true)\n  fail \"stopped by the drill\" when phase == \"persisted\"\n",
  },
  {name: "trust-commit-stopped", file: "trust/store.xsh", find: "  fs.fsync(paths.generations)\n  fs.fsync(paths.staging)\n", with: ""},
  {
    name: "trust-commit-stopped",
    file: "trust/update.xsh",
    find: "  trust_store.trust_store_write_journal(paths, \"committed\"",
    with: "  fail \"stopped by the drill\" when generation == \"2\"\n  trust_store.trust_store_write_journal(paths, \"committed\"",
  },
  {
    name: "trust-flip-stopped",
    file: "trust/store.xsh",
    find: "  link.rename(to: paths.active, overwrite: true)\n",
    with: "  link.rename(to: paths.active, overwrite: true)\n  fail \"stopped by the drill\" when generation == \"2\"\n",
  },
  {
    name: "trust-accepted-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: target, overwrite: true)\n",
    with: "  sibling.rename(to: target, overwrite: true)\n  fail \"stopped by the drill\" when line == \"2\\n\"\n",
  },
  {
    name: "trust-floor-stopped",
    file: "trust/store.xsh",
    find: "  sibling.rename(to: target, overwrite: true)\n",
    with: "  sibling.rename(to: target, overwrite: true)\n  fail \"stopped by the drill\" when line.starts_with(\"laputa-trust\")\n",
  },
  {
    name: "trust-clear-stopped",
    file: "trust/store.xsh",
    find: "  paths.journal.remove()\n",
    with: "  paths.journal.remove()\n  fail \"stopped by the drill\" when paths.active.exists()\n",
  },
  {
    name: "trust-removal-stopped",
    file: "trust/store.xsh",
    find: "    owner_path.remove()\n",
    with: "    owner_path.remove()\n    fail \"stopped by the drill\" when others != []\n",
  },
  {
    name: "trust-removed-stopped",
    file: "trust/store.xsh",
    find: "  staging_path.remove()\n  fs.fsync(paths.staging)\n",
    with: "  staging_path.remove()\n  fs.fsync(paths.staging)\n  fail \"stopped by the drill\" when token != \"\"\n",
  },
  {
    name: "trust-files",
    file: "trust/store.xsh",
    find: "  fs.fsync(fp\"{staging_path}/{TRUST_BUNDLE_NAME}\")\n",
    with: "",
  },
]

const RUNS: List[Run] = [
  {kind: "artifact", name: "whole", trees: ["real"], seen_on: []},
  {kind: "artifact", name: "resumed", trees: ["artifact-stopped", "real"], seen_on: []},
  {kind: "artifact", name: "no-file-flush", trees: ["artifact-files"], seen_on: ["ext4", "xfs"]},
  {kind: "artifact", name: "no-parent-flush", trees: ["artifact-parent"], seen_on: ["ext4", "xfs"]},
  {kind: "activation", name: "whole", trees: ["real"], seen_on: []},
  {kind: "activation", name: "resumed-image", trees: ["image-stopped", "real"], seen_on: []},
  {kind: "activation", name: "resumed-policy", trees: ["policy-stopped", "real"], seen_on: []},
  {kind: "activation", name: "resumed-stage", trees: ["stage-stopped", "real"], seen_on: []},
  {kind: "activation", name: "no-image-flush", trees: ["image-files"], seen_on: ["ext4"]},
  {kind: "activation", name: "no-parent-flush", trees: ["record-parent"], seen_on: ["ext4", "xfs"]},
  {kind: "accepted", name: "whole", trees: ["real"], seen_on: []},
  {kind: "accepted", name: "resumed", trees: ["accepted-stopped", "real"], seen_on: []},
  {kind: "accepted", name: "no-parent-flush", trees: ["accepted-parent"], seen_on: ["ext4", "xfs"]},
  {kind: "trust", name: "whole", trees: ["real"], seen_on: []},
  {kind: "trust", name: "stopped-staged", trees: ["trust-staged-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-commit", trees: ["trust-commit-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-committed", trees: ["trust-committed-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-flip", trees: ["trust-flip-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-activated", trees: ["trust-activated-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-accepted", trees: ["trust-accepted-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-floor", trees: ["trust-floor-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-persisted", trees: ["trust-persisted-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-clear", trees: ["trust-clear-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-removal", trees: ["trust-staged-stopped", "trust-removal-stopped", "real"], seen_on: []},
  {kind: "trust", name: "stopped-removed", trees: ["trust-staged-stopped", "trust-removed-stopped", "real"], seen_on: []},
  {kind: "trust", name: "no-bundle-flush", trees: ["trust-files"], seen_on: ["ext4", "xfs"]},
]

proc copy_tree(root: Path, target: Path) [fs, error] {
  for name in ["pm", "system", "installer", "trust"] {
    fp"{target}/{name}".mkdir()
    for entry in fs.children(fp"{root}/{name}")? {
      continue unless entry.name.ends_with(".xsh")
      let _ = fs.copy_file(entry.path, fp"{target}/{name}/{entry.name}")?
    }
  }
}

proc guest_trees(root: Path, target: Path) [fs, error] {
  copy_tree(root, fp"{target}/real")
  for change in CHANGES {
    copy_tree(root, fp"{target}/{change.name}") unless fp"{target}/{change.name}".exists()
    let file = fp"{target}/{change.name}/{change.file}"
    let text = file.read_text()?
    fail f"{change.file} changed: {change.name} no longer applies" unless text.split(change.find).len() == 2
    file.write(text.replace(change.find, with: change.with))
  }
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

# The lines of an mkfs.xfs prototype for everything under `dir`.
proc prototype(dir: Path) [fs, error] -> Result[List[Str], Error] {
  var lines: List[Str] = []
  for entry in fs.children(dir)? |> sort-by .name {
    if entry.kind == "dir" {
      lines += [f"{entry.name} d--755 0 0", @prototype(entry.path)?, "$"]
    } else if entry.kind == "symlink" {
      lines += [f"{entry.name} l--777 0 0 {entry.path.readlink()?}"]
    } else {
      lines += [f"{entry.name} ---644 0 0 {entry.path}"]
    }
  }
  lines
}

# A disk with one partition for the store, seeded by the writer, and one for the marks the
# guest leaves in the write log. mkfs.xfs calls a filesystem this small unsupported.
proc base_image(host: Host, kind: Str, filesystem: Str) [fs, process, env, error] -> Result[Path, Error] {
  let tree = fp"{host.work}/{kind}-{filesystem}-seed"
  let stage = fp"{host.work}/guest/stage"
  let argv = [host.xsh.display(), f"{host.work}/guest/writers/{kind}.xsh", "seed", f"{tree}/store", stage.display()]
  let status = process.run(process.command_argv(host.xsh, argv, env: {XSH_MODULE_PATH: host.root.display(), HOME: host.work.display()}))?
  fail f"cannot make the {kind} store" unless status.shell_code()? == 0
  let disk = fp"{host.work}/{kind}-{filesystem}-base.img"
  let part = fp"{host.work}/{kind}-{filesystem}-part.img"
  part.write(b"")
  part.truncate(FS_BYTES)
  if filesystem == "xfs" {
    let proto = fp"{host.work}/{kind}-prototype"
    proto.write(["/", "0 0", "d--755 0 0", @prototype(tree)?, "$", ""].join("\n"))
    run --timeout=60s mkfs.xfs --unsupported -q -f -p $proto $part
  } else {
    run --timeout=60s mkfs.ext4 -q -F -d $tree $part
  }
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

# Start one guest over `disks`.
proc start(host: Host, label: Str, cases: List[Case], disks: List[Disk]) [fs, process, error] -> Result[Guest, Error] {
  let guest = fp"{host.work}/guest"
  fp"{guest}/plan.json".write(json.encode({disk_bytes: DISK_BYTES, cases: cases})?)
  let image = fp"{host.work}/{label}-root.ext4"
  image.write(b"")
  image.truncate(192MiB)
  run --timeout=60s /sbin/mkfs.ext4 -q -F -d $guest $image
  # Without a limit, the emulator's code cache takes another gigabyte per guest.
  let machine = if p"/dev/kvm".exists() { ["kvm", "host"] } else { ["tcg,tb-size=256", "max"] }
  let words = [
    "root=/dev/vda rootfstype=ext4 rootwait rw devtmpfs.mount=1 init=/xsh console=ttyS0 loglevel=4 panic=-1",
    "XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 HOME=/run XSH_MODULE_PATH=/trees/real -- /entry.xsh",
  ]
  var argv = [
    "qemu-system-x86_64",
    "-M",
    "q35",
    "-accel",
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
  {child: child, log: log}
}

# The guest's console once it reports that its plan is done.
proc finish(guest: Guest) [fs, process, time, error] -> Result[Str, Error] {
  let finished = process.wait_timeout([guest.child], 3600s)?
  guest.child.cancel(signal: "KILL", kill_after: 10s) when finished == null
  let console = guest.log.read_text()?
  fail f"a guest did not finish; inspect {guest.log}" unless finished != null and "STORE_FAULT_DONE" in console
  console
}

proc boot(host: Host, label: Str, cases: List[Case], disks: List[Disk]) [fs, process, time, error] -> Result[Str, Error] {
  finish(start(host, label, cases, disks)?)?
}

# Run the cases, each with its own disks, on a few guests at once: checking them takes nearly
# all of the time, and one guest has too few slots for the disks of a long run.
proc boot_shared(host: Host, label: Str, jobs: List[Job]) [fs, process, time, error] -> Result[Str, Error] {
  var guests: List[Guest] = []
  let each = (jobs.len() + GUESTS - 1) / GUESTS
  var left = jobs
  while ! left.is_empty() {
    let share = left[..if left.len() < each { left.len() } else { each }]
    left = left[share.len()..]
    guests += [start(host, f"{label}-{guests.len()}", [job.case for job in share], [disk for job in share for disk in job.disks])?]
  }
  [finish(guest)? for guest in guests].join("\n")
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

pure succeeded(console: Str, name: Str) -> Bool {
  let runs = [line for line in lines_of(console, "WRITE") if line.starts_with(f"{name} ")]
  ! runs.is_empty() and runs[-1].split(" ")[2] == "0"
}

# Power loss: record every write and flush of each run, then check each state the disk could
# have been left in. Returns the span of the whole run for `failures`, unless ONLY names another.
proc power_loss(host: Host, kind: Str, filesystem: Str, only: Str?, base: Path) [fs, process, time, io, error] -> Result[ReplayResult?, Error] {
  let place = f"{kind}-{filesystem}"
  let runs = [item for item in RUNS if item.kind == kind and (only == null or item.name == only)]
  fail f"{kind} has no run {only ?? ""}" when runs.is_empty()
  var cases: List[Case] = []
  var disks: List[Disk] = []
  for item in runs {
    let name = f"{place}-{item.name}"
    let log = fp"{host.work}/{name}.log.img"
    log.write(b"")
    let survives = item.seen_on.is_empty()
    cases += [{id: f"{cases.len()}", stage: "write", name: name, kind: kind, filesystem: filesystem, trees: item.trees, acked: false, again: survives}]
    let file = {driver: "blklogwrites", file: file_block(case_disk(host, name, base)?), log: file_block(log)}
    disks += [{serial: f"case-{disks.len()}", file: file, read_only: false}]
  }
  let first = boot(host, f"{place}-record", cases, disks)?
  var jobs: List[Job] = []
  for case in cases {
    fail f"{case.name} did not finish; inspect {host.work}/{place}-record.log" unless succeeded(first, case.name)
    let stops = [line for line in lines_of(first, "WRITE") if line.starts_with(f"{case.name} ") and STOP in line].len()
    fail f"{case.name} did not stop where it should; inspect {host.work}/{place}-record.log" unless stops == case.trees.len() - 1
    let _ = case_disk(host, f"{case.name}-trial", base)?
    jobs += [
      {
        case: {...case, stage: "replay"},
        disks: [
          {serial: f"case-{case.id}", file: file_block(fp"{host.work}/{case.name}.log.img"), read_only: true},
          {serial: f"trial-{case.id}", file: file_block(fp"{host.work}/{case.name}-trial.img"), read_only: false},
        ],
      },
    ]
  }
  let second = boot_shared(host, f"{place}-replay", jobs)?
  var whole: ReplayResult? = null
  var wrong = 0
  for item in runs {
    let name = f"{place}-{item.name}"
    let line = [found for found in lines_of(second, "REPLAY") if found.starts_with(f"{name} ")][0]
    let result = json.decode(line[name.byte_len() + 1..])?.require(ReplayResult)?
    fail f"{name}: the record does not show where the run ended" unless result.acked
    let expected = if item.seen_on.is_empty() { result.bad == 0 } else { result.bad != 0 or filesystem not in item.seen_on }
    if ! expected { wrong += 1 }
    let unseen = if ! item.seen_on.is_empty() and result.bad == 0 { f", so {filesystem} does not show this missing flush" } else { "" }
    print f"{if expected { "PASS" } else { "FAIL" }} power loss, {name}: {result.bad} of {result.states} states are wrong{unseen}"
    if item.name == "whole" { whole = result }
  }
  fail f"{wrong} runs on {place} are not as expected; inspect {host.work}/{place}-replay-*.log" when wrong != 0
  whole
}

# Failed writes and flushes: one failure, or everything from it on, at each point of a run.
# Success must mean that what was written is there after a restart.
proc failures(host: Host, kind: Str, filesystem: Str, base: Path, span: ReplayResult) [fs, process, time, io, error] {
  let place = f"{kind}-{filesystem}"
  var jobs: List[Job] = []
  # The marks around the run are written and flushed too, so leave theirs out.
  let faults = [
    {name: "write", event: "write_aio", first: span.first_write + 1, last: span.last_write - 1},
    {name: "flush", event: "flush_to_disk", first: span.first_flush + 2, last: span.last_flush},
  ]
  for fault in faults {
    for at in range(fault.first, fault.last + 1) {
      for once in [true, false] {
        let name = f"{place}-{fault.name}-{at}-{if once { "once" } else { "on" }}"
        let file = {
          driver: "blkdebug",
          image: file_block(case_disk(host, name, base)?),
          "set-state": [{event: fault.event, state: step, new_state: step + 1} for step in range(1, at)],
          "inject-error": [{event: fault.event, state: at, iotype: fault.name, errno: 5, once: once}],
        }
        let id = f"{jobs.len()}"
        jobs += [
          {
            case: {id: id, stage: "write", name: name, kind: kind, filesystem: filesystem, trees: ["real"], acked: false, again: true},
            disks: [{serial: f"case-{id}", file: file, read_only: false}],
          },
        ]
      }
    }
  }
  let first = boot_shared(host, f"{place}-failures", jobs)?
  var reported = 0
  var after: List[Job] = []
  for job in jobs {
    let case = job.case
    let acked = succeeded(first, case.name)
    if ! acked { reported += 1 }
    after += [
      {
        case: {...case, stage: "examine", acked: acked},
        disks: [{serial: f"case-{case.id}", file: file_block(fp"{host.work}/{case.name}.img"), read_only: false}],
      },
    ]
  }
  let second = boot_shared(host, f"{place}-restart", after)?
  let good = [line for line in lines_of(second, "STATE") if " GOOD " in line].len()
  fail f"{jobs.len() - good} of {jobs.len()} disks are wrong after a failed write or flush; inspect {host.work}/{place}-restart-*.log" when good != jobs.len()
  fail f"no injected failure reached a {kind} writer" when reported == 0
  print f"PASS failed writes and flushes, {place}: {jobs.len()} disks are right, {reported} runs reported the failure"
}

proc drill(argv: List[Str]) [fs, process, env, time, io, error] {
  let places = [f"{kind}-{filesystem}" for kind in KINDS for filesystem in FILESYSTEMS]
  if argv.len() < 2 or [place for place in argv[2..] if place.split("/")[0] not in places].len() != 0 {
    eprint f"usage: store_fault.xsh KERNEL XSH [{places.join("|")}][/RUN]..."
    exit 1
  }

  let root = process.script_path()?.resolve()?.parent().parent().parent()
  let work = fp"{root}/.work/tmp/store-fault-{process.current_pid()?}-{time.monotonic()?}"
  let guest = fp"{work}/guest"
  for name in ["dev", "proc", "sys", "run", "stage/old", "stage/new", "writers"] { fp"{guest}/{name}".mkdir() }
  print f"evidence: {work}"
  let host: Host = Host(kernel: fp"{argv[0]}".resolve()?, xsh: fp"{argv[1]}".resolve()?, root:, work:)
  let fixtures = fp"{root}/tests/integration/fixtures"
  let _ = fs.copy_file(host.xsh, fp"{guest}/xsh", mode: 0o755)?
  let _ = fs.copy_file(fp"{fixtures}/store-fault-guest.xsh", fp"{guest}/entry.xsh")?
  for kind in KINDS {
    let _ = fs.copy_file(fp"{fixtures}/store-fault-{kind}.xsh", fp"{guest}/writers/{kind}.xsh")?
  }
  guest_trees(root, fp"{guest}/trees")
  for name in ["old", "new"] {
    fp"{guest}/stage/{name}/large".write(random.bytes(LARGE_BYTES)?)
    fp"{guest}/stage/{name}/small".write(f"{name}\n")
  }

  # The certificate store takes only what a real signature covers, so it gets the test releases.
  let releases = fp"{root}/tests/pm/fixtures/trust-update"
  let trust = fp"{guest}/stage/trust"
  fp"{trust}/release".mkdir()
  for name in ["metadata", "metadata.sig", "ca-certificates.crt", "trust-policy"] {
    let _ = fs.copy_file(fp"{releases}/release-b/{name}", fp"{trust}/release/{name}")?
  }
  let _ = fs.copy_file(fp"{root}/packages/ca-certificates/files/cacert.pem", fp"{trust}/seed-bundle")?
  let _ = fs.copy_file(fp"{root}/packages/ca-certificates/files/trust-policy", fp"{trust}/seed-policy")?
  fp"{trust}/key".write(fp"{releases}/keys/signing-key.public.base64".read_text()?.trim().base64_decode()?)

  for place in if argv.len() > 2 { argv[2..] } else { places } {
    let parts = place.split("/")
    let words = parts[0].split("-")
    let base = base_image(host, words[0], words[1])?
    let whole = power_loss(host, words[0], words[1], if parts.len() > 1 { parts[1] } else { null }, base)?
    if let span = whole { failures(host, words[0], words[1], base, span) }
  }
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
