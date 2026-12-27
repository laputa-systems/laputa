##! Install the Workstation at the installer's prompts and prove that the installed desktop starts locked and opens with the password given there.
##!   xsh tests/integration/workstation_installed.xsh -- [--minutes 20]
##! It builds a medium that installs nothing by itself from the published qemu-workstation bundle, answers setup-laputa on the serial console, wrong answers first, and boots the disk it wrote.
##! LAPUTA_REPO_URL names the package mirror, as for installer-qemu-test. The images stay below target/laputa-installer-x86_64-manual.
use installer.host
use installer.payload
use system.build
use system.installed_boot
use system.profile
use system.qemu
use system.workstation_proof
use vmlib.vm

const NAME = "qemu-workstation"
const ARCH = "x86_64"
# What the guest's proof types into the lock.
const PASSWORD = "aB3"
# Room for swap at twice the installer's memory and for the smallest state partition.
const DISK_BYTES = 51539607552
# What the installer's shell prints at the end of its prompt.
const SHELL_READY = "\x1b]133;B"
const PROMPT = "Password for laputa: "
const AGAIN = "Again: "
const ZONE_PROMPT = "[UTC]: "
const failures = ["Kernel panic", "Attempted to kill init", "err: "]

type Console = {guest: vm.Guest, socket: Path, log: Path, deadline: Int}

# Wait until the console has shown TEXT TIMES times, then type ANSWER and Enter, unless it is null.
proc reply(console: Console, text: Str, times: Int, answer: Str?) {
  while true {
    let seen = vm.qemu_log_text(console.log, console.guest.qemu_log)?
    break when seen.split(text).len() > times
    for failure in failures {
      guard failure not in seen else { fail f"the installer failed; inspect {console.log}" }
    }
    guard time.monotonic()? < console.deadline else { fail f"the installer never showed '{text}'; inspect {console.log}" }
    guard process.wait_timeout([console.guest.handle], 200ms)? == null else { fail f"the installer guest ended; inspect {console.log}" }
  }

  if let line = answer { vm.console_send(console.socket, f"{line}\r") }
}

proc install(config: vm.QemuConfig, firmware: qemu.QemuKernelBoot, work: Path, iso: Path, kernel: Path, target: Path, minutes: Int) {
  let socket = build.qmp_socket_path(fp"{work}/installer")
  let log = fp"{work}/installer.log"
  socket.remove()
  log.remove()
  let argv = qemu.qemu_installer_argv(config, firmware, payload.payload_installer_kernel_cmdline(ARCH), "", "512M", kernel, iso, target, qemu.SerialStdio)
  let serial = [index for index in range(argv.len()) if argv[index] == "-serial"][0]
  let guest = vm.start(config.qemu, [@argv[..serial], @vm.console_argv(socket, log)?, @argv[serial + 2..]], fp"{work}/installer-stdout.log", fp"{work}/installer-qemu.log")?
  defer vm.stop(guest)
  let console = Console(guest: {...guest, console_log: log}, socket:, log:, deadline: time.monotonic()? + minutes * 60000000000)
  reply(console, SHELL_READY, 1, "setup-laputa --disk /dev/vdb")
  reply(console, PROMPT, 1, "")
  reply(console, "The password can't be empty.", 1, null)
  reply(console, PROMPT, 2, PASSWORD)
  reply(console, AGAIN, 1, f"{PASSWORD}4")
  reply(console, "The passwords differ.", 1, null)
  reply(console, PROMPT, 3, PASSWORD)
  reply(console, AGAIN, 2, PASSWORD)
  reply(console, ZONE_PROMPT, 1, "Mars/Olympus")
  reply(console, "There is no time zone Mars/Olympus.", 1, null)
  reply(console, ZONE_PROMPT, 2, "Europe/Berlin")
  reply(console, "Laputa install complete.", 1, null)
  guard PASSWORD not in vm.qemu_log_text(log, guest.qemu_log)? else { fail "the installer showed the password" }
  print "workstation installed: the installer asked until both answers were the same and not empty, and showed neither"
}

cli main(minutes = 20) [fs, process, net, env, time, io, error] {
  guard minutes > 0 else { fail "--minutes must be positive" }
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let work = fp"{root}/target/laputa-installer-{ARCH}-manual"
  let iso = fp"{work}/installer.iso"
  let kernel = fp"{work}/installer.vmlinuz"
  let target = fp"{work}/target.img"
  let config = vm.qemu_config(vm.host_target()?)?
  guard config.target.arch == ARCH else { fail f"the Workstation is {ARCH} only" }
  let xsh = host.installer_env_path("XSH_HOST", process.which("xsh")?)?
  work.mkdir()
  let media = host.installer_build_environment(
    purpose: host.installer_manual_build_purpose(),
    xsh:,
    root:,
    work:,
    installer_iso: iso,
    installer_kernel: kernel,
    profile: NAME,
    kernel_source: null,
  )
  env ({LAPUTA_INSTALLER_ARCH: ARCH}) {
    host.installer_run_argv(xsh, ["xsh", fp"{root}/build-installer-image.xsh".display()], root, media)
  }
  target.remove()
  target.write("")
  target.truncate(DISK_BYTES)
  let firmware = qemu.Firmware(vm.firmware(config)?)
  install(config, firmware, work, iso, kernel, target, minutes)

  fp"{work}/installed".remove()
  let declared = profile.load_system_profile(NAME, fp"{root}/profiles")?
  let plan = {
    config,
    profile: declared,
    kernel_boot: firmware,
    kernel: build.outputs(fp"{root}/target/laputa/{NAME}").kernel,
    work,
    root_words: [],
    timeout_seconds: minutes * 60,
    proof_disk: workstation_proof.proof_disk(declared, root, work, ["qemu-workstation-session.xsh", "installed"])?,
  }
  let boot = installed_boot.start_boot(plan, "installed", target, qemu.SnapshotRaw, [])?
  defer vm.stop(boot.guest)
  let _ = installed_boot.await_marker(boot, "LAPUTA_SESSION_OK", ["LAPUTA_SESSION_FAILED", "Kernel panic", "LAPUTA_STATE_RESCUE"])?
  for line in installed_boot.boot_console(boot)?.lines() {
    print $line when line.starts_with("LAPUTA_SESSION_")
  }
}
