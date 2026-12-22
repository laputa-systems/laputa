##! Run a command on a controlling pseudo-terminal and record its output and exit status. Usage: xsh pty-runner.xsh -- OUTPUT_FILE PID_FILE COMMAND...
proc main() [fs, process, env, io, net, time, error] {
  let argv = args
  let pty = unix.open_pty()?
  let command = process.command_argv(
    argv[2],
    argv[2..],
    stdin: fp"{pty.name}",
    stdout: fp"{pty.name}",
    stderr: fp"{pty.name}",
  )
  let spawned = unix.spawn_with_tty(command, tty: pty.name)?
  fp"{argv[1]}".write(f"{spawned.pid}\n")
  let typed = env.get_or("PTY_INPUT", "")?
  if typed != "" {
    let _ = unix.write_fd(pty.master, bytes.from_text(typed + "\n"))?
  }
  var output = bytes.from_text("")
  var status: Status? = null
  for _ in range(1200) {
    let events = unix.reap_child_events()?.collect()
    for event in events {
      if event.pid == spawned.pid {
        status = event.status
      }
    }
    if "readable" in unix.poll_fd(pty.master, ["readable"], timeout_ms: 0)? {
      let chunk = unix.read_fd(pty.master, 4096)?
      output = bytes.concat([output, chunk])
    }
    break when status != null
    time.sleep(25ms)
  }
  unix.close_fd(pty.replica)?
  unix.close_fd(pty.master)?
  fp"{argv[0]}".write(output)
  if let done = status {
    exit done.shell_code()?
  }
  process.kill(spawned.pid, "KILL")?
  exit 137
}

main()
