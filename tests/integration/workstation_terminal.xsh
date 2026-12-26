##! Terminal drill: boot the built qemu-workstation image, open terminals as a person does, page a manual page and a Git log there, and open a page in the browser whose WebAssembly faults.
##! It checks that no terminal, pager or browser starts a POSIX shell.
##!   xsh tests/integration/workstation_terminal.xsh -- [--memory 4G] [--minutes 10]
##! `make terminal-workstation` builds what it needs: the image, and mandoc, which no profile has. The image stays as it is.
use pm.cli as pm_cli
use system.build
use system.profile
use system.qemu
use system.types
use tests.integration.fixtures.workstation_drill
use vmlib.vm

# The drill changes nothing about its machine.
pure steps(request: List[Str]) -> Result[List[vm.QmpStep], Error] {
  fail f"unexpected request {request.join(" ")}"
}

cli main(memory = "4G", minutes = 10) [fs, process, net, env, time, io, error] {
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let profile_root = fp"{root}/target/laputa/qemu-workstation"
  let work = fp"{profile_root}/terminal"
  work.remove()
  work.mkdir()
  let config = vm.qemu_config(vm.host_target()?)?
  let composed = fp"{work}/composed"
  pm_cli.pm_cli_root_compose({
    input: fp"{root}/.out/world/{config.target.arch}/plan.json", store: fp"{root}/.out/artifacts/{config.target.arch}", runtime_roots: ["mandoc"], output: composed,
  })
  let inputs = workstation_drill.inputs(root, work, fp"{root}/tests/integration/fixtures/workstation_terminal.xsh", [
    {from: fp"{composed}/usr/bin/mandoc", to: "mandoc"},
    {from: fp"{composed}/usr/share/man/man1/mandoc.1", to: "mandoc.1"},
  ])?
  let image = build.outputs(profile_root)
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let outputs = {...build.outputs(work), disk: image.disk, kernel: image.kernel}
  let argv = qemu.qemu_command_argv(config, {...declared, qemu_memory: memory, proof.cmdline_flag: "LAPUTA_WORKSTATION_TERMINAL"}, outputs, types.Test, extra_disk: .ExtraDisk("inputs", inputs))
  let done = workstation_drill.run_drill(config, argv, workstation_drill.setup_words("/dev/vdb"), outputs, minutes, steps)?
  print f"workstation terminal: ok, {done.elapsed_ms} ms after power-on"
}
