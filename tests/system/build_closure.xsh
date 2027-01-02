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

test test_no_package_is_built_or_proved_with_cmake_or_pkgconf [fs, env, error] {
  let consumers = closure.dependencies(["cmake", "pkgconf"])?
  for target in consumers.keys() {
    assert [edge.consumer for edge in consumers[target]] == [], target
  }
}
