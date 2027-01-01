##! doas drill: on a copy of a qemu-workstation disk installed with a password, a program of the desktop user tries to get root without that password, and a person at a terminal gets it with the password.
##!   xsh tests/integration/workstation_doas.xsh -- DISK [--memory 4G] [--minutes 10]
##! DISK is the target.img that workstation_installed.xsh leaves. The drill needs no network.
use system.installed_drill
use tests.integration.fixtures.workstation_drill

cli main(installed: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let drill = installed_drill.new_drill(root, "installed-doas", memory, minutes)?
  fp"{root}/tests/integration/fixtures/workstation_doas.xsh".copy(to: fp"{drill.staging}/drill.xsh")
  fp"{root}/guest/installed-state-proof.xsh".copy(to: fp"{drill.staging}/qemu-workstation-state.xsh")
  fp"{root}/guest/workstation-proof-setup.xsh".copy(to: fp"{drill.staging}/proof-setup.xsh")
  fp"{root}/tests/integration/fixtures/installed_doas_setup.xsh".copy(to: fp"{drill.staging}/setup.xsh")
  let elapsed = installed_drill.run_drill(drill, installed, "LAPUTA_DOAS_", setup: workstation_drill.setup_words("/dev/vdb"))?
  print f"workstation doas: ok, {elapsed} ms after power-on"
}
