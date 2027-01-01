use system.installed_drill
use tests.integration.fixtures.workstation_drill

cli main(installed: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let work = fp"{root}/.work/tmp/installed-seat"
  work.remove()
  let staging = fp"{work}/inputs"
  staging.mkdir()
  let drill = installed_drill.InstalledDrill(root:, work:, staging:, memory:, minutes:)
  fp"{root}/qualification/execution-census/seat_setup.xsh".copy(to: fp"{staging}/setup.xsh")
  fp"{root}/qualification/execution-census/seat_guest.xsh".copy(to: fp"{staging}/seat_guest.xsh")
  let elapsed = installed_drill.run_drill(drill, installed, "LAPUTA_SEAT_DRILL", setup: workstation_drill.setup_words("/dev/vdb"))?
  print f"installed seat drill: ok, {elapsed} ms after power-on"
}
