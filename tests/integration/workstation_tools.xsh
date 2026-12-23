##! Tools drill: on a copy of an installed qemu-workstation disk, the desktop user runs each interactive tool the profile adds, with no network and no credential.
##!   xsh tests/integration/workstation_tools.xsh -- DISK [--memory 4G] [--minutes 10]
##! DISK is what installer-qemu-test leaves for INSTALLER_PROFILE=qemu-workstation. The guest gets the SSH server of the pinned oxish release beside the drill, which needs that source in the cache (`pm.xsh -- sources fetch oxish-client`).
use system.installed_drill
use tests.integration.fixtures.oxish_release

cli main(installed: Path, memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let drill = installed_drill.new_drill(root, "installed-tools", memory, minutes)?
  let fixtures = fp"{root}/tests/integration/fixtures"
  fp"{fixtures}/workstation_tools.xsh".copy(to: fp"{drill.staging}/drill.xsh")
  fp"{fixtures}/github_api.xsh".copy(to: fp"{drill.staging}/github_api.xsh")
  fp"{root}/tests/pm/fixtures/http_fixture.xsh".copy(to: fp"{drill.staging}/http_fixture.xsh")
  oxish_release.stage_git_over_ssh(root, drill.staging)
  let elapsed = installed_drill.run_drill(drill, installed, "LAPUTA_TOOLS_")?
  print f"workstation tools: ok, {elapsed} ms after power-on"
}
