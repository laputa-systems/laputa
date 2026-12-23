##! Measure presentation in the Workstation: input to frame, frame times, missed frames and CPU time while typing, scrolling, moving, resizing and switching workspaces.
##!   xsh tests/integration/workstation_presentation.xsh -- [--runs 2] [--minutes 6]
##! Every run boots the published qemu-workstation image afresh and discards what the guest writes. The table shows each run and the spread between them,
##! and record.jsonl beside the console log gets one JSON object for each scenario and run, raw samples included. It sets no limit: a slow result still exits 0.
use system.build
use system.profile
use system.qemu
use vmlib.vm

const sample_prefix = "LAPUTA_PRESENTATION "
const idle_prefix = "LAPUTA_PRESENTATION_IDLE "

## What the guest reports for one scenario. Every time is in milliseconds on the guest's boot clock.
export type Samples = {
  scenario: Str,
  single_inputs_ms: List[Float],
  single_frames_ms: List[Int],
  steady_inputs: Int,
  steady_input_ms: Int,
  steady_ms: Float,
  steady_frames_ms: List[Int],
  refresh_ms: Float,
  quiet_ms: Int,
  compositor_cpu_ms: Float,
  clients_cpu_ms: Float,
}

## The median, 95th and 99th percentile of some samples.
export type Spread = {p50: Float, p95: Float, p99: Float}

## One scenario in one run. UNSETTLED inputs came too soon after another frame, or caused none, and have no latency.
export type Row = {
  scenario: Str,
  boot: Int,
  latency_ms: Spread,
  latencies: Int,
  unsettled: Int,
  frames_per_input: Float,
  frame_ms: Spread,
  frames: Int,
  missed: Int,
  compositor_cpu_percent: Float,
  compositor_ms_per_frame: Float,
  clients_cpu_percent: Float,
}

pure percentile(sorted: List[Float], percent: Int) -> Float {
  return 0.0 when sorted.is_empty()
  sorted[(sorted.len() * percent + 99) / 100 - 1]
}

pure spread_of(values: List[Float]) -> Spread {
  let sorted = values |> sort() |> collect
  {p50: percentile(sorted, 50), p95: percentile(sorted, 95), p99: percentile(sorted, 99)}
}

## Reduce one scenario's samples. A steady input is due to change the picture at each input or each refresh, whichever is slower, and a frame is missed for every such period without one.
export pure measured(samples: Samples, boot: Int) -> Row {
  let inputs = samples.single_inputs_ms
  let frames = [time.float() for time in samples.single_frames_ms]
  var latencies = []
  var seen = 0
  for index in range(inputs.len()) {
    let at = inputs[index]
    let next = if index + 1 < inputs.len() { inputs[index + 1] } else { at + 1000.0 }
    let after = [time for time in frames if time >= at and time < next]
    let quiet = [time for time in frames if time < at and time > at - samples.quiet_ms.float()].is_empty()
    seen += after.len()
    latencies += [after[0] - at] when quiet and ! after.is_empty()
  }

  let steady = samples.steady_frames_ms
  let gaps = [steady[index + 1] - steady[index] for index in range(steady.len() - 1)]
  let input_ms = samples.steady_input_ms.float()
  let due = if input_ms > samples.refresh_ms { input_ms } else { samples.refresh_ms }
  var missed = 0
  for gap in gaps {
    missed += (gap.float() / due).round()? - 1 when gap.float() > due
  }
  {
    scenario: samples.scenario,
    boot,
    latency_ms: spread_of(latencies),
    latencies: latencies.len(),
    unsettled: inputs.len() - latencies.len(),
    frames_per_input: seen.float() / inputs.len().float(),
    frame_ms: spread_of([gap.float() for gap in gaps]),
    frames: steady.len(),
    missed,
    compositor_cpu_percent: samples.compositor_cpu_ms * 100.0 / samples.steady_ms,
    compositor_ms_per_frame: if steady.is_empty() { 0.0 } else { samples.compositor_cpu_ms / steady.len().float() },
    clients_cpu_percent: samples.clients_cpu_ms * 100.0 / samples.steady_ms,
  }
}

pure cells(row: Row) -> List[Str] {
  let latency = row.latency_ms
  let frame = row.frame_ms
  [
    f"{latency.p50.format(precision: 1)}/{latency.p95.format(precision: 1)}/{latency.p99.format(precision: 1)}",
    f"{row.unsettled}",
    row.frames_per_input.format(precision: 1),
    f"{frame.p50.format(precision: 0)}/{frame.p95.format(precision: 0)}/{frame.p99.format(precision: 0)}",
    f"{row.frames}",
    f"{row.missed}",
    row.compositor_cpu_percent.format(precision: 1),
    row.compositor_ms_per_frame.format(precision: 2),
    row.clients_cpu_percent.format(precision: 1),
  ]
}

pure range_of(values: List[Float]) -> Str {
  let sorted = values |> sort() |> collect
  (sorted[-1] - sorted[0]).format(precision: 1)
}

## The runs of every scenario as a table, with the range between runs of the figures a reader compares.
export pure report(rows: List[Row]) -> Str {
  var lines = [
    "| scenario | run | input to frame ms p50/p95/p99 | unsettled | frames per input | frame ms p50/p95/p99 | frames | missed | compositor CPU % | compositor ms per frame | clients CPU % |",
    "|---|---|---|---|---|---|---|---|---|---|---|",
  ]
  for name in [row.scenario for row in rows if row.boot == 1] {
    let runs = [row for row in rows if row.scenario == name]
    for row in runs { lines += [f"| {name} | {row.boot} | {cells(row).join(" | ")} |"] }
    if runs.len() > 1 {
      let latency = range_of([row.latency_ms.p50 for row in runs])
      let frame = range_of([row.frame_ms.p50 for row in runs])
      let compositor = range_of([row.compositor_cpu_percent for row in runs])
      lines += [f"| {name} | range | p50 {latency} | | | p50 {frame} | | | {compositor} | | |"]
    }
  }
  lines.join("\n")
}

cli main(runs = 2, minutes = 6) [fs, process, net, env, time, io, error] {
  guard runs > 0 and minutes > 0 else { fail "--runs and --minutes must be positive" }
  let root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let measuring = {
    ...declared,
    proof.cmdline_flag: "LAPUTA_WORKSTATION_PRESENTATION",
    proof.ready_marker: "LAPUTA_PRESENTATION_OK",
    proof.failure_marker: "LAPUTA_PRESENTATION_FAILED",
  }
  let image = build.outputs(fp"{root}/target/laputa/qemu-workstation")
  let config = vm.qemu_config(vm.host_target()?)?
  let outputs = {...build.outputs(fp"{root}/target/laputa/qemu-workstation/presentation"), disk: image.disk, kernel: image.kernel}
  outputs.root.mkdir()
  var rows: List[Row] = []
  var raw = []
  for boot in range(1, runs + 1) {
    let _ = qemu.run_until_ready(config, measuring, outputs, minutes * 60)?
    for line in outputs.console_log.read_text()?.replace("\r", with: "").lines() {
      print f"run {boot}: {line}" when line.starts_with(idle_prefix)
      continue unless line.starts_with(sample_prefix)
      let samples = json.decode(line[sample_prefix.byte_len()..])?.require(Samples)?
      let row = measured(samples, boot)
      rows += [row]
      raw += [json.encode({result: row, samples})?]
    }
  }
  print report(rows)
  let record = fp"{outputs.root}/record.jsonl"
  record.write_lines(raw)
  print f"record: {record}"
}
