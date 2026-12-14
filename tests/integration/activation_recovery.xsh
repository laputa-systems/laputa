##! Host activation recovery drill: fsync death, ENOSPC, concurrent writers,
##! lost replies and a full filesystem, on the current Linux host with `strace`.
##!   xsh tests/integration/activation_recovery.xsh [--filesystem-full]

const enospc = 28

type Recovery = {status: Status, stderr: Str}
type DrillEnv = {XSH_MODULE_PATH: Str, TMPDIR: Str}
type WriterPair = {operations: List[Str], exactly_one: Bool}

proc repository() -> Result[Path] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

proc scratch_directory() -> Result[Path] {
  let scratch = fp"{repository()?}/.work/tmp"
  scratch.mkdir()
  scratch
}

proc environment() -> Result[DrillEnv] {
  {XSH_MODULE_PATH: f"{repository()?}", TMPDIR: f"{scratch_directory()?}"}
}

proc writer_argv(operation: Str, state: Path) -> Result[List[Str]] {
  let root = repository()?
  let binary = if let Ok(value) = e"LAPUTA_XSH" {
    fp"{value}"
  } else {
    fp"{root}/.out/host/x86_64/xsh"
  }
  [f"{binary}", f"{root}/tests/integration/fixtures/activation-recovery.xsh", "--", operation, f"{state}"]
}

proc attempt(operation: Str, state: Path, prefix: List[Str] = []) -> Result[Recovery] {
  let argv = [@prefix, @writer_argv(operation, state)?]
  let overlay = environment()?
  let result = cd (repository()?) { env (overlay) { run.capture --text --timeout=15s @argv }? }?
  {status: result.status, stderr: result.stderr}
}

proc recovery(operation: Str, state: Path) {
  let result = attempt(operation, state)?
  if !result.status.ok {
    fail result.stderr
  }
}

proc prepare(operation: Str, state: Path) {
  recovery("prepare", state)
  if operation != "b" {
    recovery("b", state)
  }
  if operation == "confirm" {
    recovery("select", state)
  }
}

proc record_bytes(state: Path) -> Result[Bytes] {
  fp"{state}/activation.json".read_bytes()?
}

proc fill(filler: Path) {
  filler.write(b"")
  let fd = unix.open_fd(filler, write: true)?
  defer unix.close_fd(fd)
  let block = bytes.zero(4096)?
  loop {
    match unix.write_fd(fd, block) {
      Ok(_) => {}
      Err(problem) => {
        assert problem.errno == enospc, problem.message
        break
      }
    }
  }
}

proc filesystem_full() {
  with temporary = fs.tempdir_in(scratch_directory()?)? {
    let volume = temporary.host_path()?
    run mount "-t" tmpfs "-o" "size=1m" tmpfs $volume
    defer { run umount $volume }
    for operation in ["b", "select", "confirm", "revoke"] {
      let state = fp"{volume}/{operation}"
      prepare(operation, state)
      let before = record_bytes(state)?
      let filler = fp"{volume}/filler"
      fill(filler)
      assert !attempt(operation, state)?.status.ok, f"{operation} succeeded on a full filesystem"
      assert record_bytes(state)? == before, f"{operation} changed the record on a full filesystem"
      recovery("status", state)
      filler.remove()
      recovery(operation, state)
      recovery("status", state)
      print f"PASS {operation}: full filesystem preserves record and recovers after space is freed"
    }
  }
}

proc fsync_faults(base: Path) {
  for operation in ["b", "select", "confirm", "revoke"] {
    for boundary in [1, 2] {
      for fault in ["signal=SIGKILL", "error=ENOSPC"] {
        let state = fp"{base}/{operation}-{boundary}-{fault}"
        prepare(operation, state)
        let before = record_bytes(state)?
        let result = attempt(
          operation,
          state,
          prefix: ["strace", "--kill-on-exit", "-f", "-qq", "-e", "trace=fsync", "-e", f"inject=fsync:{fault}:when={boundary}"],
        )?
        assert !result.status.ok, f"({operation}, {boundary}, {fault})"
        if fault == "signal=SIGKILL" {
          assert result.status.signaled() and result.status.signal_number()? == 9, result.stderr
        }
        recovery("status", state)
        let after = record_bytes(state)?
        assert after == before == (boundary == 1), f"({operation}, {boundary}, {fault}): record state at the fsync boundary"
        if boundary == 1 {
          recovery(operation, state)
        } else {
          assert !attempt(operation, state)?.status.ok or operation == "select", f"({operation}, {boundary}, {fault}): committed operation was repeated"
        }
        recovery("status", state)
        print f"PASS {operation} fsync {boundary}: {fault}, record and writer recovered"
      }
    }
  }
}

proc start_writer(base: Path, operation: Str, state: Path, name: Str) -> Result[ProcessHandle] {
  let argv = writer_argv(operation, state)?
  let writer = spawn process.command_argv(
    argv[0],
    argv,
    cwd: repository()?,
    env: environment()?,
    stdout: fp"{base}/{name}.stdout",
    stderr: fp"{base}/{name}.stderr",
  )?
  writer
}

proc succeeded(writer: ProcessHandle) -> Result[Bool] {
  let done = process.wait_timeout([writer], 15s)?
  if done == null {
    writer.cancel(signal: "KILL")
    fail "a concurrent writer did not finish"
  }
  done.status.ok
}

proc concurrent_writers(base: Path) {
  let pairs: List[WriterPair] = [
    {operations: ["b", "c"], exactly_one: true},
    {operations: ["b", "collect"], exactly_one: false},
  ]
  for {operations, exactly_one} in pairs {
    let state = fp"{base}/{operations.join("-")}"
    recovery("prepare", state)
    let first = start_writer(base, operations[0], state, "writer-0")?
    let second = start_writer(base, operations[1], state, "writer-1")?
    var successes = 0
    if succeeded(first) {
      successes += 1
    }
    if succeeded(second) {
      successes += 1
    }
    if exactly_one {
      assert successes == 1, f"{successes} writers committed"
    } else {
      assert successes >= 1, "no writer committed"
    }
    recovery("status", state)
    print f"PASS concurrent ('{operations[0]}', '{operations[1]}'): retained images satisfy the record"
  }
}

# A child inherits descriptor 1, so the writer starts with a pipe that already has no reader.
proc start_disconnected(base: Path, operation: Str, state: Path) -> Result[ProcessHandle] {
  let fifo = fp"{base}/lost-{operation}.pipe"
  fs.mkfifo(fifo, 0o600)
  let reader = unix.open_fd(fifo, nonblock: true)?
  let sink = unix.open_fd(fifo, write: true)?
  unix.close_fd(reader)
  defer unix.close_fd(sink)
  let argv = writer_argv(operation, state)?
  let command = process.command_argv(argv[0], argv, cwd: repository()?, env: environment()?, stderr: fp"{base}/lost-{operation}.stderr")
  let saved = unix.duplicate_fd(1, min_fd: 10)?
  defer unix.close_fd(saved)
  unix.dup_fd(sink, 1)
  let started = spawn command
  unix.dup_fd(saved, 1)
  let writer = started?
  writer
}

proc disconnected_replies(base: Path) {
  for operation in ["b", "select", "confirm", "revoke"] {
    let reference = fp"{base}/disconnect-{operation}-reference"
    let lost = fp"{base}/disconnect-{operation}-lost"
    prepare(operation, reference)
    prepare(operation, lost)
    recovery(operation, reference)
    let writer = start_disconnected(base, operation, lost)?
    if process.wait_timeout([writer], 15s)? == null {
      writer.cancel(signal: "KILL")
      fail f"the disconnected {operation} writer did not finish"
    }
    assert record_bytes(reference)? == record_bytes(lost)?, f"{operation}: the disconnected writer left a different record"
    recovery("status", lost)
    print f"PASS {operation}: disconnected reply reconciles to the committed record"
  }
}

proc drill(raw: List[Str]) {
  if "--filesystem-full" in raw {
    filesystem_full()
    return
  }
  with temporary = fs.tempdir_in(scratch_directory()?)? {
    let base = temporary.host_path()?
    fsync_faults(base)
    concurrent_writers(base)
    disconnected_replies(base)
  }
  let interpreter = p"/proc/self/exe".readlink()?
  let script = path.absolute(process.script_path()?)?
  let overlay = environment()?
  cd (repository()?) {
    env (overlay) {
      run --timeout=30s unshare "-Urnm" $interpreter $script "--" "--filesystem-full"
    }?
  }
}

proc main(...argv: List[Str]) {
  if let Err(problem) = try { drill(argv)? } {
    eprint $problem.message
    exit 1
  }
}
