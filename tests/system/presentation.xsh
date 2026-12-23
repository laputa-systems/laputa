##! Behavior coverage for the arithmetic of the Workstation presentation measurement.
use system.presentation

const quiet = presentation.Samples(
  scenario: "typing",
  single_inputs_ms: [100.0, 300.0, 500.0, 700.0],
  single_frames_ms: [110, 120, 330, 480, 505],
  steady_inputs: 5,
  steady_input_ms: 8,
  steady_ms: 1000.0,
  steady_frames_ms: [1000, 1013, 1027, 1067, 1080],
  refresh_ms: 13.333,
  quiet_ms: 40,
  compositor_cpu_ms: 50.0,
  clients_cpu_ms: 200.0,
)

test test_latency_counts_only_inputs_on_a_still_desktop [error] {
  let row = presentation.measured(quiet, 1)
  assert row.latencies == 2
  assert row.unsettled == 2
  assert row.latency_ms.p50 == 10.0
  assert row.latency_ms.p99 == 30.0
  assert row.frames_per_input == 1.25
}

test test_a_period_without_a_frame_is_missed [error] {
  let row = presentation.measured(quiet, 1)
  assert row.missed == 2
  assert row.frame_ms.p50 == 13.0
  assert row.frame_ms.p99 == 40.0
}

test test_no_frame_is_due_before_the_next_input [error] {
  let row = presentation.measured({...quiet, steady_input_ms: 40}, 1)
  assert row.missed == 0
}

test test_cpu_time_is_a_share_of_the_steady_time [error] {
  let row = presentation.measured(quiet, 1)
  assert row.compositor_cpu_percent == 5.0
  assert row.compositor_ms_per_frame == 10.0
  assert row.clients_cpu_percent == 20.0
}

test test_the_report_ends_each_scenario_with_the_range_between_runs [error] {
  let rows = [presentation.measured(quiet, 1), presentation.measured({...quiet, compositor_cpu_ms: 60.0}, 2)]
  assert presentation.report(rows).lines()[-1] == "| typing | range | p50 0.0 | | | p50 0.0 | | | 1.0 | 2.00 | |"
}
