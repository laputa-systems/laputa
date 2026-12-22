##! Run one Firecracker guest proof and enforce its completion, selection and poweroff contract. Usage: xsh infra/asterinas/run-test-vm.xsh -- FIRECRACKER CONFIG CONSOLE_LOG FIRECRACKER_LOG XSH_TEST_SELECTION MAX_POLLS [maintained|native-xsh]
use cancellable

const USAGE = "usage: run-test-vm.xsh FIRECRACKER CONFIG CONSOLE_LOG FIRECRACKER_LOG XSH_TEST_SELECTION MAX_POLLS [maintained|native-xsh]"
const POSITIVE = rx"^[1-9][0-9]*$"
const NATIVE_ABORT = rx"^xsht: native test thread remains running after .* of cancellation; process shutdown is required[ \t\r\f\v]*$"
const PANIC_TEXTS = ["Kernel panic", "panicked at", "Uncaught panic", "failed to run the init process", "Heap allocation error"]

proc refuse(message: Str, code: Int) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit code
}

pure parse_polls(text: Str) -> Int? {
  guard POSITIVE.matches(text) else { return null }
  if let Ok(value) = text.parse_int() { value } else { null }
}

proc read_or_empty(path: Path) [fs] -> Result[Bytes, Error] {
  if let Ok(value) = path.read_bytes() { value } else { bytes.from_text("") }
}

pure tail_bytes(data: Bytes, count: Int) -> Bytes {
  return bytes.from_text("") when data.is_empty()
  let pieces = data.split(b"\n")
  let ended = pieces[-1].is_empty()
  let lines = if ended { pieces[0..pieces.len() - 1] } else { pieces }
  let kept = if lines.len() > count { lines[lines.len() - count..] } else { lines }
  let parts: List[Bytes] = collect {
    for index in range(kept.len()) {
      yield b"\n" when index > 0
      yield kept[index]
    }
    yield b"\n" when ended
  }
  bytes.concat(parts)
}

pure contains(data: Bytes, needle: Str) -> Bool {
  data.find(bytes.from_text(needle)) != null
}

pure native_abort(data: Bytes) -> Bool {
  for line in data.decode_lossy().split("\n") {
    return true when NATIVE_ABORT.matches(line)
  }
  false
}

proc emit_tail(path: Path, count: Int, title: Str) [fs, io, error] {
  let data = read_or_empty(path)?
  return when data.is_empty()
  io.write_stderr(f"\n--- {title} ---\n")
  io.write_stderr_bytes(tail_bytes(data, count))
}

proc fail(message: Str, console_log: Path, firecracker_log: Path) [fs, io, error] {
  io.write_stderr(f"asterinas-test: {message}\n")
  emit_tail(console_log, 80, "Asterinas guest console")
  emit_tail(firecracker_log, 60, "Firecracker diagnostics")
  io.flush_stderr()
  exit 1
}

proc check_guest_failure(proof: Str, failure_marker: Str, console_log: Path, firecracker_log: Path) [fs, io, error] {
  let data = read_or_empty(console_log)?
  if proof == "native-xsh" and native_abort(data) {
    fail("native test process requires shutdown after failed cancellation", console_log, firecracker_log)
  }
  if contains(data, failure_marker) or contains(data, "LAPUTA_ASTERINAS_TEST_FAILED") {
    fail("guest reported a failed Laputa proof", console_log, firecracker_log)
  }
  for text in PANIC_TEXTS {
    if contains(data, text) {
      fail("Asterinas reported a kernel or init failure", console_log, firecracker_log)
    }
  }
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let argv = args
  if argv.len() != 6 and argv.len() != 7 {
    refuse(USAGE, 2)
  }
  let proof = if argv.len() == 7 { argv[6] } else { "maintained" }
  var success_marker = ""
  var failure_marker = ""
  var selection_marker = ""
  var tests_marker = ""
  if proof == "maintained" {
    success_marker = "LAPUTA_ASTERINAS_TEST_OK"
    failure_marker = "LAPUTA_ASTERINAS_TEST_FAILED"
    selection_marker = "LAPUTA_ASTERINAS_XSH_TEST_START"
    tests_marker = "LAPUTA_ASTERINAS_XSH_TEST_OK"
  } else if proof == "native-xsh" {
    success_marker = "XSH_NATIVE_RESULT pass"
    failure_marker = "XSH_NATIVE_RESULT fail"
    selection_marker = "XSH_NATIVE_START"
    tests_marker = "XSH_NATIVE_CONTEXT uid=1000 gid=1000 jobs=1"
  } else {
    refuse(f"asterinas-test: unknown proof contract: {proof}", 2)
  }

  let firecracker_bin = fp"{argv[0]}"
  let executable = fs.access(firecracker_bin, execute: true) ?? false
  refuse(f"asterinas-test: Firecracker is not executable: {argv[0]}", 1) unless executable

  let max_polls = parse_polls(argv[5]) ?? 0
  refuse(f"asterinas-test: invalid guest completion poll count: {argv[5]}", 2) when max_polls == 0

  let configured_poweroff = env.get_or("LAPUTA_POWEROFF_POLLS", "300")?
  let poweroff_text = if configured_poweroff == "" { "300" } else { configured_poweroff }
  let poweroff_polls = parse_polls(poweroff_text) ?? 0
  refuse(f"asterinas-test: invalid guest poweroff poll count: {poweroff_text}", 2) when poweroff_polls == 0

  let config_path = fp"{argv[1]}"
  let console_log = fp"{argv[2]}"
  let firecracker_log = fp"{argv[3]}"
  let selection = argv[4]

  match console_log.write("") {
    Ok(_) => {},
    Err(error) => refuse(f"asterinas-test: {argv[2]}: {error.message}", 1),
  }
  match firecracker_log.write("") {
    Ok(_) => {},
    Err(error) => refuse(f"asterinas-test: {argv[3]}: {error.message}", 1),
  }

  let vmm_control = env.get_or("LAPUTA_VMM_CONTROL", "")?
  let api_arguments = if vmm_control == "" { ["--no-api"] } else { ["--api-sock", vmm_control] }
  let command = process.command_argv(
    argv[0],
    [argv[0], @api_arguments, "--config-file", f"{config_path}"],
    stdin: p"/dev/null",
    stdout: console_log,
    stderr: firecracker_log,
    same_group: true,
  )
  let child = spawn command?
  defer child.cancel(signal: "TERM", kill_after: 5 * 1s)

  var exited = null
  var complete = false
  for _ in range(max_polls) {
    cancellable.checkpoint()
    if exited == null {
      let finished = process.wait_timeout([child], timeout: 0ms)?
      if finished != null {
        exited = finished.status.shell_code()?
      }
    }
    check_guest_failure(proof, failure_marker, console_log, firecracker_log)
    let data = read_or_empty(console_log)?
    if contains(data, success_marker) {
      complete = true
      break
    }
    if exited != null {
      let vm_status = exited
      fail(f"Firecracker exited with status {vm_status} before the guest completion marker", console_log, firecracker_log)
    }
    time.sleep(200ms)
  }
  fail("timed out waiting for the Laputa guest completion marker", console_log, firecracker_log) unless complete

  if selection != "" {
    cancellable.checkpoint()
    let data = read_or_empty(console_log)?
    for requested in selection.words() {
      if !contains(data, f"{selection_marker} {requested}") {
        fail(f"guest did not start the requested XSH test selection: {requested}", console_log, firecracker_log)
      }
    }
    if !contains(data, tests_marker) {
      fail("guest did not report the selected XSH test module passing", console_log, firecracker_log)
    }
  }

  for _ in range(poweroff_polls) {
    cancellable.checkpoint()
    check_guest_failure(proof, failure_marker, console_log, firecracker_log)
    if exited == null {
      let finished = process.wait_timeout([child], timeout: 0ms)?
      if finished != null {
        exited = finished.status.shell_code()?
      }
    }
    if exited != null {
      check_guest_failure(proof, failure_marker, console_log, firecracker_log)
      let vm_status = exited ?? 0
      if vm_status != 0 {
        fail(f"Firecracker exited with status {vm_status} after the guest completion marker", console_log, firecracker_log)
      }
      exit 0
    }
    time.sleep(200ms)
  }
  fail("the guest did not power off after its completion marker", console_log, firecracker_log)
}

main()
