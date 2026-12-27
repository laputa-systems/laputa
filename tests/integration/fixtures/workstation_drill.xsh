##! The host half of a Workstation drill: the disk that carries the drill into a guest, and a boot that answers what the guest asks for until the drill ends.
use system.build
use system.installed_drill
use system.qemu
use vmlib.vm

const REQUEST = "LAPUTA_DRILL_HOST "
const CAPTURE = "LAPUTA_PROOF_SCREENSHOT "
const DONE = "LAPUTA_DRILL_OK"
const FAILURES = ["LAPUTA_DRILL_FAILED", "Kernel panic", "Oops", "BUG:", "blocked for more than", "general protection"]

## A file of the checkout, and its name in the guest's directory of the drill.
export type Staged = {from: Path, to: Str}

## What a finished drill took since power-on, and the checks it printed.
export type Finished = {elapsed_ms: Int, checks: List[Str]}

## A disk in WORK with DRILL as the program that runs in the guest, what every drill needs, and FILES.
export proc inputs(root: Path, work: Path, drill: Path, files: List[Staged] = []) [fs, process, error] -> Result[Path, Error] {
  let staging = fp"{work}/inputs"
  staging.mkdir()
  let fixtures = fp"{root}/tests/integration/fixtures"
  for file in [
    {from: drill, to: "drill.xsh"},
    {from: fp"{fixtures}/workstation_drill_guest.xsh", to: "drill-guest.xsh"},
    {from: fp"{fixtures}/workstation_drill_setup.xsh", to: "setup.xsh"},
    {from: fp"{fixtures}/workstation_doas.xsh", to: "doas.xsh"},
    {from: fp"{root}/installer/desktop_account.xsh", to: "desktop_account.xsh"},
    {from: fp"{root}/installer/phase.xsh", to: "phase.xsh"},
    {from: fp"{root}/guest/qemu-workstation-input.xsh", to: "qemu-workstation-input.xsh"},
    {from: fp"{root}/guest/qemu-workstation-proof.xsh", to: "qemu-workstation-proof.xsh"},
    @files,
  ] { file.from.copy(to: fp"{staging}/{file.to}") }
  installed_drill.inputs_disk(work, staging)?
}

## The kernel words that put the drill of the disk DEVICE into the root file system before the system's own init starts.
export pure setup_words(device: Str) -> Str {
  f"init=/usr/bin/sh -- -c \"/usr/bin/xsh /usr/lib/xsh/core/mount -t ext4 -o ro {device} /run && /usr/bin/xsh /run/setup.xsh || echo LAPUTA_DRILL'_'FAILED setup; exec /init\""
}

## Boot ARGV with WORDS added to the kernel command line, and serve the guest until its drill ends. STEPS turns the words of a request into what QEMU is told.
export proc run_drill(config: vm.QemuConfig, argv: List[Str], words: Str, outputs: build.ProfileOutputs, minutes: Int, steps: pure(request: List[Str]) -> Result[List[vm.QmpStep], Error]) [fs, process, net, time, error] -> Result[Finished, Error] {
  outputs.qmp_socket.remove()
  let guest = vm.start(config.qemu, qemu.append_kernel_words(argv, f"LAPUTA_GENERATION_ID=current LAPUTA_BOOT_SERIAL=1 {words}"), outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let deadline = started + minutes * 60000000000
  var served = 0
  loop {
    let tick = time.monotonic()? + 300000000
    let seen = vm.watch(guest, DONE, FAILURES, started, if tick < deadline { tick } else { deadline })
    let lines = vm.qemu_log_text(outputs.console_log, outputs.qemu_log)?.replace("\r", with: "").lines()
    match seen {
      Ok(ready) => {
        let checks = [line for line in lines if line.starts_with("LAPUTA_DRILL_CHECK")]
        for line in checks { print $line }
        return Ok(Finished(elapsed_ms: ready.elapsed_ms, checks:))
      }
      Err(vm.VmError.Deadline {phase: _}) => {
        guard tick < deadline else { fail f"the drill took too long; inspect {outputs.console_log}" }
      }
      Err(problem) => {
        for line in lines { print $line when line.starts_with("LAPUTA_DRILL_") }
        fail f"{problem.message}; inspect {outputs.console_log}"
      }
    }
    let requests = [line for line in lines if line.starts_with(REQUEST) or line.starts_with(CAPTURE)]
    while served < requests.len() {
      let line = requests[served]
      if line.starts_with(CAPTURE) {
        qemu.qmp_screenshot(outputs.qmp_socket, qemu.capture_path(outputs, line[CAPTURE.byte_len()..].trim()), 10000)
      } else {
        vm.qmp_run(outputs.qmp_socket, steps(line.words()[2..])?, 20000)
      }
      served += 1
    }
  }
}
