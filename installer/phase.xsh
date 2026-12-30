##! Installer console output: text on the serial console, and one JSON line per install phase.

const phase_marker = "LAPUTA_INSTALL_PHASE "

## The serial console the QEMU harness reads, and the one the installed system's login runs on: the PL011 UART on aarch64 virt, the 16550 UART on x86_64 pc. The kernel's /dev/console may be tty0 instead.
export proc phase_serial_console_name() [fs, error] -> Result[Str, Error] {
  return "ttyAMA0" when p"/dev/ttyAMA0".exists()

  "ttyS0"
}

## Write TEXT to the serial console, or to stdout when the console has no device node.
export proc phase_write_text(text: Str) [fs, io, error] {
  let serial = fp"/dev/{phase_serial_console_name()?}"

  if serial.exists() {
    serial.write(text)
  } else {
    io.write_stdout(text)
  }
}

## Put a failure message on the serial console, where the harness and a person watching the console read it. The caller's own error still goes to stderr, so a missing or unwritable console is not a second failure.
export proc phase_report_failure(message: Str) [fs, error] {
  let serial = fp"/dev/{phase_serial_console_name()?}"

  if serial.exists() {
    let written = try {
      serial.write(f"""{message}
""")?
    }

    match written {
      Ok(_) | Err(_) => {}
    }
  }
}

## Write one line to the console.
export proc phase_write_line(line: Str) [fs, io, error] {
  phase_write_text(
    f"""{line}
""",
  )
}

## The install phases. The medium hash runs in the background and the ESP and image writes overlap, so the lines arrive in completion order.
export enum InstallPhase { Partition, Medium, Esp, Image, Grow, Receipt, State, Complete }

## Whether a phase met its contract.
export enum PhaseStatus { Passed, Failed }

## The name an install phase carries in its report line.
export pure phase_name(phase: InstallPhase) -> Str {
  match phase {
    Partition => "partition"
    Medium => "medium"
    Esp => "esp"
    Image => "image"
    Grow => "grow"
    Receipt => "receipt"
    State => "state"
    Complete => "complete"
  }
}

pure phase_status_name(status: PhaseStatus) -> Str {
  match status {
    Passed => "ok"
    Failed => "failed"
  }
}

## Every install phase, in the order an install lists them.
export pure phase_all() -> List[InstallPhase] {
  [.Partition, .Medium, .Esp, .Image, .Grow, .Receipt, .State, .Complete]
}

## The phase a `LAPUTA_INSTALL_PHASE` line names.
export pure phase_from_name(name: Str) -> Result[InstallPhase, Error] {
  for phase in phase_all() {
    return phase when phase_name(phase) == name
  }

  Err(error.failure(f"unknown install phase {name}"))
}

## The measurements one phase reports: the bytes it moved, the SHA-256 it computed, and the digest it expected. A field a phase does not measure is zero or empty, so every line has the same keys.
export type PhaseDetail = {bytes: Int, sha256: Str, expected: Str}

## The `LAPUTA_INSTALL_PHASE {json}` line for one finished phase: its name, status, duration in milliseconds, and its measurements.
export pure phase_line(phase: InstallPhase, status: PhaseStatus, ms: Int, detail: PhaseDetail) -> Result[Str, Error] {
  let body = json.encode({phase: phase_name(phase), status: phase_status_name(status), ms, bytes: detail.bytes, sha256: detail.sha256, expected: detail.expected})?
  f"{phase_marker}{body}"
}

## One parsed `LAPUTA_INSTALL_PHASE` line.
export type PhaseReport = {phase: InstallPhase, ok: Bool, ms: Int, detail: PhaseDetail}

## Whether a console line carries a phase report.
export pure phase_is_report(line: Str) -> Bool {
  phase_marker in line
}

## The phase report in a console line that carries one.
export pure phase_parse(line: Str) -> Result[PhaseReport, Error] {
  let at = line.find(phase_marker)

  guard at != null else {
    return Err(error.failure(f"not a phase report: {line}"))
  }

  # Without a usable /dev/kmsg a report goes straight to the console, where a kernel message can start before its newline. The object is flat, so its first brace ends it.
  let written = line.byte_slice(at + phase_marker.byte_len()).split("}")
  guard written.len() > 1 else {
    return Err(error.failure(f"phase report is cut short: {line}"))
  }

  let body = json.decode(f"{written[0]}}}")?.require(Record)?
  let status: Str = body.get("status")?.require()?

  guard status == phase_status_name(.Passed) or status == phase_status_name(.Failed) else {
    return Err(error.failure(f"unknown install phase status {status}"))
  }

  let reported = PhaseReport(
    phase_from_name(body.get("phase")?.require()?)?,
    status == phase_status_name(.Passed),
    body.get("ms")?.require()?,
    {
      bytes: body.get("bytes")?.require()?,
      sha256: body.get("sha256")?.require()?,
      expected: body.get("expected")?.require()?,
    },
  )

  reported
}

## Print the line for one finished phase. It goes through the kernel log, which puts whole lines on the console, so an ordinary kernel message cannot cut into it. The alert priority passes every console loglevel the installer boots with.
export proc phase_emit(phase: InstallPhase, status: PhaseStatus, ms: Int, detail: PhaseDetail) [fs, io, error] {
  let line = phase_line(phase, status, ms, detail)?
  let kmsg = p"/dev/kmsg"

  if !kmsg.exists() or kmsg.write(f"<1>{line}\n") is Err(_) {
    phase_write_line(line)
  }
}
