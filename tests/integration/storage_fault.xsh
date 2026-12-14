##! Storage fault drill: cut power around an atomic replacement in a guest and prove
##! what the recovered ext4 volume holds.

type Guest = {kernel: Path, disk: Path, work: Path}

pure console_has(contents: Bytes, marker: Str) -> Result[Bool, Error] {
  ! regex.find_bytes(marker, contents)?.is_empty()
}

proc image(target: Path, source: Path?) {
  target.write(b"")
  target.truncate(33554432)
  var argv = ["-q", "-F"]
  if source != null {
    argv += ["-d", source.display()]
  }

  run --timeout=30s /sbin/mkfs.ext4 @argv $target
}

proc watch(child: ProcessHandle, log: Path, label: Str, marker: Str) {
  let deadline = time.monotonic()? + 90000000000
  while time.monotonic()? < deadline {
    let contents = log.read_bytes()?
    return when console_has(contents, marker)
    let failed = console_has(contents, "LAPUTA_SELF_HOSTING_FAILED")?
    fail f"{label} failed; inspect {log}" when failed or process.wait_timeout([child], 0ms)? != null
    time.sleep(100ms)
  }

  fail f"{label} timed out; inspect {log}"
}

proc boot(guest: Guest, label: Str, volume: Path, marker: Str, flags: Str) {
  let log = fp"{guest.work}/{label}.log"
  let argv = [
    "qemu-system-x86_64",
    "-M",
    "q35,accel=kvm",
    "-vga",
    "none",
    "-cpu",
    "host",
    "-smp",
    "2",
    "-m",
    "1G",
    "-kernel",
    guest.kernel.display(),
    "-append",
    f"root=PARTUUID=33333333-3333-3333-3333-333333333333 rootfstype=ext4 rootwait rw init=/init earlyprintk=serial console=ttyS0 ignore_loglevel loglevel=8 XSH_LINUX_REAL=1 XSH_UNIX_REAL=1 LAPUTA_SELF_HOSTING_PROOF=1 {flags}",
    "-drive",
    f"if=none,id=root,format=raw,file={guest.disk},snapshot=on",
    "-device",
    "virtio-blk-pci,drive=root",
    "-drive",
    f"if=none,id=inputs,format=raw,file={guest.work}/inputs.ext4,readonly=on",
    "-device",
    "virtio-blk-pci,drive=inputs",
    "-drive",
    f"if=none,id=data,format=raw,file={volume}",
    "-device",
    "virtio-blk-pci,drive=data",
    "-display",
    "none",
    "-serial",
    "stdio",
    "-no-reboot",
  ]
  log.write("")
  let child = spawn process.command_argv(
    "qemu-system-x86_64",
    argv,
    stdout: log,
    stderr: log,
    stdout_append: true,
    stderr_append: true,
    new_session: true,
  )?
  let verdict = try {
    watch(child, log, label, marker)?
  }
  # The kill is the simulated power cut: QEMU must not get a chance to flush.
  child.cancel(signal: "KILL", kill_after: 10s)
  verdict?
}

proc recovered_line(log: Path) -> Result[Str, Error] {
  for line in log.read_bytes()?.lines() {
    return line.utf8()?.trim() when line.starts_with(b"STORAGE_RECOVERED ")
  }

  fail f"no recovery line in {log}"
}

proc drill(argv: List[Str]) [fs, process, time, error, io] {
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  if argv.len() != 2 {
    eprint "usage: storage_fault.xsh KERNEL ROOT_DISK"
    exit 1
  }

  let kernel = fp"{argv[0]}".resolve()?
  let disk = fp"{argv[1]}".resolve()?
  fail f"missing {kernel}" unless kernel.exists()
  fail f"missing {disk}" unless disk.exists()
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let work = fp"{scratch}/storage-fault-{process.current_pid()?}-{time.monotonic()?}"
  work.mkdir()
  print f"evidence: {work}"
  let inputs = fp"{work}/inputs/inputs"
  fp"{inputs}/lib".mkdir()
  let _ = fs.copy_file(fp"{root}/tests/integration/fixtures/storage-fault-guest.xsh", fp"{inputs}/entry.xsh")?
  let _ = fs.copy_file(
    p"/sbin/e2fsck",
    fp"{inputs}/e2fsck",
    mode: fs.stat(p"/sbin/e2fsck", follow_symlinks: true)?.mode.bit_and(4095),
  )?
  for name in ["libext2fs.so.2", "libcom_err.so.2", "libblkid.so.1", "libuuid.so.1", "libe2p.so.2", "libeconf.so.0"] {
    let _ = fs.copy_file(fp"/usr/lib/{name}".resolve()?, fp"{inputs}/lib/{name}")?
  }

  let guest: Guest = Guest(kernel:, disk:, work:)
  let cases = [
    {name: "staged", flag: "LAPUTA_STORAGE_STAGE=1", marker: "STORAGE_STAGED", expected: "old\n"},
    {name: "renamed", flag: "", marker: "STORAGE_RENAMED", expected: "either\n"},
    {name: "synced", flag: "LAPUTA_STORAGE_SYNC=1", marker: "STORAGE_SYNCED", expected: "new\n"},
  ]
  for case in cases {
    fp"{inputs}/expected".write(case.expected)
    image(fp"{work}/inputs.ext4", fp"{work}/inputs")
    let volume = fp"{work}/{case.name}.ext4"
    image(volume, null)
    boot(guest, f"{case.name}-write", volume, case.marker, f"LAPUTA_STORAGE_WRITE=1 {case.flag}")
    boot(guest, f"{case.name}-recover", volume, "STORAGE_RECOVERED ", "")
    print f"PASS {case.name}: {recovered_line(fp"{work}/{case.name}-recover.log")?}"
  }
}

proc main(...argv: List[Str]) [fs, process, time, error, io] {
  match try {
    drill(argv)?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"storage_fault: {problem.message}"
      exit 1
    }
  }
}
