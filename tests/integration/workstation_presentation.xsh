##! Measure presentation in the Workstation: input to frame, frame times, missed frames and CPU time while typing, scrolling, moving, resizing and switching workspaces.
##!   xsh tests/integration/workstation_presentation.xsh -- [--runs 2] [--minutes 6]
##! Every run boots the published qemu-workstation image afresh and discards what the guest writes. The table shows each run and the spread between them,
##! and record.jsonl beside the console log gets one JSON object for each scenario and run, raw samples included. It sets no limit: a slow result still exits 0.
use system.build
use system.presentation
use system.profile
use system.qemu
use system.workstation_proof
use vmlib.vm

const sample_prefix = "LAPUTA_PRESENTATION "
const idle_prefix = "LAPUTA_PRESENTATION_IDLE "

cli main(runs = 2, minutes = 6) [fs, process, net, env, time, io, error] {
  guard runs > 0 and minutes > 0 else { fail "--runs and --minutes must be positive" }
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let measuring = {
    ...declared,
    proof.ready_marker: "LAPUTA_PRESENTATION_OK",
    proof.failure_marker: "LAPUTA_PRESENTATION_FAILED",
  }
  let image = build.outputs(fp"{root}/target/laputa/qemu-workstation")
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = {...build.outputs(fp"{root}/target/laputa/qemu-workstation/presentation"), disk: image.disk, kernel: image.kernel}
  outputs.root.mkdir()
  let proof = workstation_proof.proof_disk(declared, root, outputs.root, ["qemu-workstation-presentation.xsh"])?
  var rows: List[presentation.Row] = []
  var raw = []
  for boot in range(1, runs + 1) {
    let _ = qemu.run_until_ready(config, measuring, outputs, minutes * 60, proof_disk: proof)?
    for line in outputs.console_log.read_text()?.replace("\r", with: "").lines() {
      print f"run {boot}: {line}" when line.starts_with(idle_prefix)
      continue unless line.starts_with(sample_prefix)
      let samples = json.decode(line[sample_prefix.byte_len()..])?.require(presentation.Samples)?
      let row = presentation.measured(samples, boot)
      rows += [row]
      raw += [json.encode({result: row, samples})?]
    }
  }
  print presentation.report(rows)
  let record = fp"{outputs.root}/record.jsonl"
  record.write_lines(raw)
  print f"record: {record}"
}
