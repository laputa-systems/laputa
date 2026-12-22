##! Run a container's docker client so that TERM or INT removes the container, stops the client within a grace period and exits 143 or 130, as `run-cancellable.sh` does.

const DEFAULT_GRACE_SECONDS = 20
const REMOVE_RETRIES = 5

## Capture TERM and INT for the rest of the process. Call it once, before `checkpoint` or `run_container`; `defer` actions of the caller run when a captured signal ends the script.
export proc install() [process, error] -> Result[Unit, Error] {
  unix.signal_setup(["TERM", "INT"])
}

pure exit_code(signal: Str) -> Int {
  if signal == "TERM" { 143 } else { 130 }
}

proc pending() [process, error] -> Result[Int, Error] {
  let signals = unix.take_signals()?
  if signals.is_empty() { 0 } else { exit_code(signals[0]) }
}

## Exit 143 for a captured TERM or 130 for a captured INT; return when neither arrived.
export proc checkpoint() [process, error] -> Result[Unit, Error] {
  let code = pending()?
  exit code when code != 0
}

proc remove_container(container: Str, attempts: Int) [process, time, error] -> Result[Bool, Error] {
  var removed = false
  for attempt in range(if container == "" { 0 } else { attempts }) {
    let out = run.status docker rm -f $container > /dev/null 2> /dev/null
    removed = out.ok
    break when removed
    time.sleep(200ms) when attempt + 1 != attempts
  }
  removed
}

proc client_command(argv: List[Str], nested: Str, stdout: Path, stderr: Path) -> Command {
  if stdout != "" and stderr != "" {
    process.command_argv(argv[0], argv, env: {LAPUTA_CANCEL_GRACE_SECONDS: nested}, stdin: p"/dev/null", stdout:, stderr:)
  } else if stdout != "" {
    process.command_argv(argv[0], argv, env: {LAPUTA_CANCEL_GRACE_SECONDS: nested}, stdin: p"/dev/null", stdout:)
  } else if stderr != "" {
    process.command_argv(argv[0], argv, env: {LAPUTA_CANCEL_GRACE_SECONDS: nested}, stdin: p"/dev/null", stderr:)
  } else {
    process.command_argv(argv[0], argv, env: {LAPUTA_CANCEL_GRACE_SECONDS: nested}, stdin: p"/dev/null")
  }
}

## Run `argv` with its stdin closed and the grace period for nested runners reduced by 3 seconds, wait for it, remove `container` (when not empty) and return its exit status. When `stdout` or `stderr` is not empty the client writes to that path. A captured TERM or INT removes the container, stops the client with TERM, then KILL after `LAPUTA_CANCEL_GRACE_SECONDS` (default 20), and exits 143 or 130.
export proc run_container(container: Str, argv: List[Str], stdout = p"", stderr = p"") [process, env, time, error] -> Result[Int, Error] {
  checkpoint()
  let grace = env.get_or("LAPUTA_CANCEL_GRACE_SECONDS", "20")?.parse_int() ?? DEFAULT_GRACE_SECONDS
  let nested = if grace > 3 { grace - 3 } else { 1 }
  let child = spawn client_command(argv, f"{nested}", stdout, stderr)?
  defer child.cancel(signal: "TERM", kill_after: time.seconds(grace))
  var status = -1
  while status < 0 {
    let waited = process.wait_timeout([child], timeout: 100ms)?
    if waited != null {
      status = waited.status.shell_code()?
    } else {
      let code = pending()?
      if code != 0 {
        let removed = remove_container(container, 1)?
        child.cancel(signal: "TERM", kill_after: time.seconds(grace))
        if !removed {
          let _ = remove_container(container, REMOVE_RETRIES)?
        }
        exit code
      }
    }
  }
  let _ = remove_container(container, 1)?
  status
}
