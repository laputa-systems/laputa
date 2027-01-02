##! Interrupting the installed repository snapshot drill during its cargo build
##! stops every descendant and preserves the signal in the exit status.

const interrupted_line = "snapshot fixture interrupted; child processes stopped"

const fake_cargo = """
#!/bin/sh
while :; do sleep 1; done &
echo $! > "$FIXTURE_CHILD_PID"
while :; do sleep 1; done
"""

proc running(pid: Int) -> Result[Bool] {
  let stat = fp"/proc/{pid}/stat"
  return false unless stat.exists()
  if let Ok(text) = stat.read_text() {
    text.split(" ")[2] != "Z"
  } else {
    false
  }
}

test test_cargo_interrupt_stops_descendant_and_preserves_signal [fs, process, env, time, error] { |ctx|
  if system.uname()?.sysname != "Linux" {
    test.skip("requires Linux /proc process state")
  }
  let source = ctx.file.parent()
  let root = fp"{ctx.temp_root}/repo-snapshot-interrupt"
  let integration = fp"{root}/tests/integration"
  integration.mkdir()
  fp"{root}/tests/pm/fixtures/trust-server".mkdir()
  for name in ["repo_snapshot_installed.xsh", "maintained_guest.xsh"] {
    fp"{source}/{name}".copy(to: fp"{integration}/{name}")
  }
  let bin = fp"{root}/bin"
  bin.mkdir()
  let cargo = fp"{bin}/cargo"
  cargo.write(fake_cargo, mode: 0o755)
  let inherited_path = e"PATH"?

  for interrupt in [{name: "INT", number: 2}, {name: "TERM", number: 15}] {
    let marker = fp"{root}/child-{interrupt.name}"
    let stderr_file = fp"{root}/stderr-{interrupt.name}"
    env ({PATH: f"{bin}:{inherited_path}", FIXTURE_CHILD_PID: f"{marker}"}) {
      let argv = [
        f"{ctx.xsh_bin}",
        f"{integration}/repo_snapshot_installed.xsh",
      ]
      let drill = spawn process.command_argv(argv[0], argv, stdout: fp"{root}/stdout-{interrupt.name}", stderr: stderr_file)?
      defer drill.cancel(signal: "KILL")

      var child_pid = 0
      for _ in range(500) {
        if marker.exists() {
          let text = marker.read_text()?.trim()
          if text != "" {
            child_pid = text as Int
            break
          }
        }
        time.sleep(20ms)
      }
      assert child_pid != 0, "fake cargo did not start its child"
      process.kill(drill.pid, interrupt.name)

      let done = process.wait_timeout([drill], 10s)?
      let stderr = stderr_file.read_text()?
      assert done != null, f"drill did not exit after SIG{interrupt.name}: {stderr}"
      assert done.status.signaled(), stderr
      assert done.status.signal_number()? == interrupt.number, stderr
      assert interrupted_line in stderr, stderr

      var alive = true
      for _ in range(250) {
        guard running(child_pid) else {
          alive = false
          break
        }
        time.sleep(20ms)
      }
      assert !alive, f"cargo descendant {child_pid} remained alive"
    }
  }
}
