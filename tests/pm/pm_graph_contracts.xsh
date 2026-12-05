##! Isolated typed graph contracts without recipe loading or package execution.
use pm.graph
use pm.types

test graph_levels_deduplicate_selection_and_ignore_external_edges [error] {
  let edges = [
    {from: "app", to: "library", kind: types.Runtime},
    {from: "app", to: "seed", kind: types.Bootstrap},
    {from: "unselected", to: "app", kind: types.Runtime},
    {from: "app", to: "external", kind: types.BuildHost},
  ]
  assert graph.topological_levels(["tool", "app", "library", "app"], edges)? == [["library", "tool"], ["app"]]
  assert graph.topological_levels([], edges)? == []
}

test graph_levels_wait_for_all_edge_kinds_and_order_ready_packages_lexically [error] {
  let edges = [
    {from: "zeta", to: "base", kind: types.BuildHost},
    {from: "alpha", to: "helper", kind: types.BuildTarget},
    {from: "alpha", to: "base", kind: types.Runtime},
    {from: "alpha", to: "base", kind: types.Proof},
    {from: "end", to: "alpha", kind: types.Runtime},
  ]
  let selected = ["zeta", "base", "end", "helper", "alpha"]
  assert graph.topological_levels(selected, edges)? == [["base", "helper"], ["alpha", "zeta"], ["end"]]
}

test graph_cycle_retains_package_error_and_deterministic_path [error] {
  let edges = [
    {from: "beta", to: "alpha", kind: types.Runtime},
    {from: "alpha", to: "beta", kind: types.BuildTarget},
  ]
  match graph.topological_levels(["beta", "alpha"], edges) {
    Ok(_) => test.fail("dependency cycle unexpectedly received levels")
    Err(problem) => assert problem == types.PmError.DependencyCycle("package dependency cycle: alpha -> beta -> alpha")
  }
}

test plan_action_enum_preserves_external_identity_and_reason [error] {
  let built = types.parse_plan_action("build", "recipe changed")?
  let reused = types.parse_plan_action("reuse-remote", "artifact verified")?
  assert types.plan_action_text(built) == "build"
  assert types.plan_action_reason(built) == "recipe changed"
  assert types.plan_action_is_build(built)
  assert types.plan_action_text(reused) == "reuse-remote"
  assert types.plan_action_reason(reused) == "artifact verified"
  assert ! types.plan_action_is_build(reused)
  assert types.parse_plan_action("unknown", "") is Err(_)
}
