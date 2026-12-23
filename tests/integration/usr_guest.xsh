##! usr drill: on a copy of an installed qemu-workstation disk, the desktop user clones usr, runs its setup and its checks, and runs the setup again, which must change nothing.
##!   xsh tests/integration/usr_guest.xsh -- DISK USR [--memory 4G] [--minutes 10]
##! DISK is what installer-qemu-test leaves for INSTALLER_PROFILE=qemu-workstation, and USR a checkout of usr whose committed HEAD is tested. The guest gets that commit, and the XSH runtime and library that usr pins, on a read-only disk and needs no network.
use system.installed_drill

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

cli main(installed: Path, usr: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let drill = installed_drill.new_drill(root, "installed-usr", memory, minutes)?
  let checkout = path.absolute(usr)?
  run git "-C" $checkout bundle create "--quiet" fp"{drill.staging}/usr.bundle" HEAD
  fetch(runtime_pin(checkout)?, fp"{drill.staging}/xsh")
  fetch(library_pin(checkout)?, fp"{drill.staging}/library")
  fp"{root}/tests/integration/fixtures/usr_guest.xsh".copy(to: fp"{drill.staging}/drill.xsh")
  let elapsed = installed_drill.run_drill(drill, installed, "LAPUTA_USR_")?
  print f"usr guest: ok, {elapsed} ms after power-on"
}
