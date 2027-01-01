##! Dependency retirement across the Linux musl package graphs.
use pm.types
use system.build_closure as closure

test test_reverse_edges_include_roles_and_cycles_but_exclude_unused_inputs {
  let edges: List[types.DependencyEdge] = [
    {from: "consumer", to: "library", kind: .Runtime},
    {from: "library", to: "tool", kind: .BuildHost},
    {from: "library", to: "consumer", kind: .Bootstrap},
    {from: "consumer", to: "other", kind: .Proof},
    {from: "tests", to: "library", kind: .Proof},
    {from: "tests", to: "library", kind: .BuildTarget},
    {from: "app", to: "consumer", kind: .RuntimeOnly},
  ]
  let actual = closure.inputs(edges, ["tool", "tool"])
  let expected: List[closure.Dependency] = [
    {consumer: "app", provider: "consumer", kind: "runtime-only"},
    {consumer: "library", provider: "consumer", kind: "bootstrap"},
    {consumer: "consumer", provider: "library", kind: "runtime"},
    {consumer: "tests", provider: "library", kind: "build-target"},
    {consumer: "tests", provider: "library", kind: "proof"},
    {consumer: "library", provider: "tool", kind: "build-host"},
  ]
  assert actual == expected
  assert closure.inputs(edges, ["absent"]).is_empty()
}

test test_allow_removal_and_catch_substitution_or_a_new_architecture {
  let item = closure.Dependency(consumer: "a", provider: "cmake", kind: "build-host")
  let previous: Map[List[closure.Dependency]] = {x: [item]}
  assert closure.additions({x: []}, previous).is_empty()
  assert closure.additions(previous, previous).is_empty()
  assert closure.additions({x: [{...item, consumer: "b"}]}, previous) == ["x b build-host cmake"]
  assert closure.additions({x: [{...item, kind: "proof"}]}, previous) == ["x a proof cmake"]
  assert closure.additions({arm: [item]}, previous) == ["arm a build-host cmake"]
}

test test_cmake_paths_match_the_recorded_graph [fs, env, error] {
  let raw = p"qualification/native-census/cmake.json".read_text()?
  let allowed: Map[List[closure.Dependency]] = json.decode(raw)?.require()?
  let actual = closure.dependencies(["cmake"])?
  let new_edges = closure.additions(actual, allowed)
  assert new_edges.is_empty(), new_edges.join("\n")
  assert actual == allowed, "remove obsolete edges from qualification/native-census/cmake.json"
}
