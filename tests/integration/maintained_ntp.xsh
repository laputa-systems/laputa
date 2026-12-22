##! Maintained clock drill: the built qemu-maintained guest synchronizes through
##! authenticated time, then keeps its clock while offline.
use drill_console
use maintained_guest
use system.build_store

const OK = "LAPUTA_NTP_DRILL_OK"
const DRILL_FAILED = "LAPUTA_NTP_DRILL_FAILED"

type Phase = {name: Str, serial: Int, seconds: Int}

type Disk = {outputs: Path, state_image: Path, darwin: Bool}

proc ntp_argv(disk: Disk) -> Result[List[Str]] {
  var argv = maintained_guest.maintained_guest_boot_argv(false)?
  for index in range(argv.len() - 1) {
    if disk.darwin {
      if argv[index] == "-netdev" { argv[index + 1] = "user,id=net0" }
      if argv[index] == "-qmp" { argv[index + 1] = f"unix:{disk.outputs}/qmp.sock,server=on,wait=off" }
    }

    if argv[index] == "-append" {
      argv[index + 1] = [token for token in argv[index + 1].split(" ") if token != "LAPUTA_MAINTAINED_PROOF_FLAG=1"].join(
        " ",
      )
    }
  }

  if disk.darwin {
    for index in range(argv.len()) {
      if argv[index].starts_with("if=none,id=state,") {
        argv[index] = f"if=none,id=state,format=raw,file={disk.state_image}"
      }
    }
  }

  argv
}

proc await_phase(child: ProcessHandle, console: Path, phase: Phase) {
  let deadline = time.monotonic()? + phase.seconds * 1000000000
  var finished = false
  while time.monotonic()? < deadline {
    let text = drill_console.drill_console_text(console)?
    if DRILL_FAILED in text {
      let report = DRILL_FAILED + text.split(DRILL_FAILED, maxsplit: 1)[1]
      let shown = if report.count_chars() > 400 { report[..400] } else { report }
      fail f"clock drill failed: {shown}"
    }

    if f"{OK} {phase.name}" in text {
      finished = true
      break
    }

    fail f"guest kernel panicked; inspect {console}" when "Kernel panic" in text
    time.sleep(2s)
  }

  fail f"timed out waiting for {phase.name}; inspect {console}" unless finished
  if phase.name == "sync" {
    maintained_guest.maintained_guest_wait_exit(child, 120s)
  }
}

proc boot(disk: Disk, phase: Phase) {
  let console = fp"{disk.outputs}/ntp-{phase.name}.log"
  console.remove()
  let child = maintained_guest.maintained_guest_launch(
    ntp_argv(disk)?,
    console,
    fp"{disk.outputs}/ntp-{phase.name}.qemu.log",
    extra_cmdline: f" LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL={phase.serial} LAPUTA_NTP_DRILL={phase.name}",
  )?
  let verdict = try {
    await_phase(child, console, phase)?
  }
  child.cancel(signal: "KILL", kill_after: 0ms)
  verdict?
  print f"PASS maintained clock: {phase.name}"
  for line in drill_console.drill_console_text(console)?.lines() {
    if line.starts_with("LAPUTA_NTP_DRILL_") {
      print f"  {line}"
    }
  }
}

proc drill() {
  let darwin = system.uname()?.sysname == "Darwin"
  var outputs = maintained_guest.maintained_guest_outputs()?
  if darwin {
    outputs = fp"{maintained_guest.maintained_guest_scratch()?}/maintained-ntp.{process.current_pid()?}-{time.monotonic()?}"
    outputs.mkdir()
  }

  let disk: Disk = Disk(outputs:, state_image: fp"{outputs}/state.ext4", darwin:)
  let lease = build_store.lease_path(fp"{outputs}/current/disk.img")?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  if disk.state_image.exists() {
    disk.state_image.remove()
  }

  maintained_guest.maintained_guest_ensure_state_image(outputs, trust_store: true)
  for phase in [{name: "sync", serial: 1, seconds: 600}, {name: "offline", serial: 2, seconds: 600}] {
    boot(disk, phase)
  }
}

proc main() [fs, process, env, time, error] {
  match try {
    drill()?
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"maintained_ntp: {problem.message}"
      exit 1
    }
  }
}
