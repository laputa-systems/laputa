##! usr drill: on a copy of an installed qemu-workstation disk, the desktop user clones usr, runs its setup and its checks, and runs the setup again, which must change nothing.
##!   xsh tests/integration/usr_guest.xsh -- DISK USR [--memory 4G] [--minutes 10]
##! DISK is what installer-qemu-test leaves for INSTALLER_PROFILE=qemu-workstation, and USR a checkout of usr whose committed HEAD is tested. The guest gets that commit, and the XSH runtime and library that usr pins, on a read-only disk and needs no network.
use system.build
use system.installed_boot
use system.installer_disk
use system.profile
use system.qemu
use vmlib.vm

const inputs_mib = 512

type Pin = {url: Str, size: Int, sha256: Str}

proc runtime_pin(usr: Path) -> Result[Pin, Error] {
  for line in fp"{usr}/bootstrap/xsh-runtime.lock".lines()? {
    let fields = line.split(" ")
    return Pin(url: fields[1], size: fields[2] as Int, sha256: fields[3]) when fields[0] == "x86_64-unknown-linux-musl"
  }
  fail f"{usr} pins no XSH runtime for this architecture"
}

proc library_pin(usr: Path) -> Result[Pin, Error] {
  for line in fp"{usr}/bootstrap/xsh-library.lock".lines()? {
    let fields = line.split(" ")
    return Pin(url: fields[1], size: fields[2] as Int, sha256: fields[3]) when fields[0] in ["archive", "wheel"]
  }
  fail f"{usr} pins no XSH library"
}

proc fetch(pin: Pin, output: Path) {
  run curl "-sSfL" "--proto" "=https" "--proto-redir" "=https" "--max-filesize" f"{pin.size}" "--output" $output $pin.url
  guard hash.sha256(output)?.hex() == pin.sha256 else { fail f"{pin.url} does not have its pinned SHA-256" }
}

proc inputs_disk(root: Path, usr: Path, work: Path) -> Result[Path, Error] {
  let staging = fp"{work}/inputs"
  staging.mkdir()
  defer staging.remove()
  run git "-C" $usr bundle create "--quiet" fp"{staging}/usr.bundle" HEAD
  fetch(runtime_pin(usr)?, fp"{staging}/xsh")
  fetch(library_pin(usr)?, fp"{staging}/library")
  fp"{root}/tests/integration/fixtures/usr_guest.xsh".copy(to: fp"{staging}/drill.xsh")
  let raw = fp"{work}/inputs.ext4"
  run mkfs.ext4 "-q" "-F" "-d" $staging $raw f"{inputs_mib}M"
  let disk = fp"{work}/inputs.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(raw, disk)
  raw.remove()
  disk
}

cli main(installed: Path, usr: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let config = vm.qemu_config(vm.host_target()?)?
  let work = fp"{root}/target/laputa-installer-x86_64-qemu/installed-usr"
  work.remove()
  work.mkdir()
  let disk = fp"{work}/disk.qcow2"
  installer_disk.installer_disk_qcow2_from_raw(path.absolute(installed)?, disk)
  let inputs = inputs_disk(root, path.absolute(usr)?, work)?
  let boot = installed_boot.start_boot(
    {
      config,
      profile: {...declared, qemu_memory: memory},
      kernel_boot: .Firmware(vm.firmware(config)?),
      kernel: build.outputs(fp"{root}/target/laputa/qemu-workstation").kernel,
      work,
      root_words: [],
      timeout_seconds: minutes * 60,
    },
    "usr",
    disk,
    qemu.Qcow2Overlay,
    ["LAPUTA_USER_DRILL=/dev/vdb"],
    .ExtraDisk("inputs", inputs),
  )?
  defer vm.stop(boot.guest)
  let failures = [@qemu.profile_failure_markers(declared), "LAPUTA_STATE_PROOF_FAILED", "LAPUTA_STATE_RESCUE"]
  let elapsed = installed_boot.await_marker(boot, "LAPUTA_USER_DRILL_OK", failures)?
  for line in installed_boot.boot_console(boot)?.lines() {
    print $line when line.starts_with("LAPUTA_USR_")
  }
  print f"usr guest: ok, {elapsed} ms after power-on"
}
