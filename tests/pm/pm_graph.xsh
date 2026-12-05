##! Behavior coverage for typed package catalog and dependency graph resolution.
use pm.catalog
use pm.graph
use pm.policy
use pm.types

pure fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/{name}"
}

pure has_edge(edges: List[types.DependencyEdge], from: Str, to: Str, kind: types.DependencyKind) -> Bool {
  for edge in edges {
    return true when edge.from == from and edge.to == to and edge.kind == kind
  }

  false
}

pure fixture_package(
  name: Str,
  deps: List[Str],
  mkdeps_host: List[Str],
  mkdeps_target: List[Str],
  runtime_only_deps: List[Str] = [],
) -> types.Package {
  {
    dir: fp"packages/{name}",
    name,
    ver: "1",
    rel: "1",
    kind: types.Meta,
    deps,
    runtime_only_deps,
    proof_deps: [],
    mkdeps_host,
    mkdeps_target,
    upstream_sources: [],
    filetree: [],
    nostrip: false,
    source_mirror: false,
    architectures: ["aarch64", "x86_64"],
  }
}

proc expect_catalog_rejection(root: Path, expected: Str) {
  match catalog.load(root) {
    Ok(_) => test.fail(f"{expected}: catalog unexpectedly loaded")
    Err(problem) => assert expected in problem.message
  }
}

test test_catalog_loads_packages_in_name_order_with_relative_dirs [fs, env, error] {
  let value = catalog.load(fixture("graph-catalog"))?
  assert catalog.package_names(value) == ["app", "host-tool", "runtime-lib", "target-sdk"]
  assert value.packages[0].dir == "packages/app"
}

test test_catalog_rejects_missing_dependency [fs, env, error] {
  expect_catalog_rejection(fixture("graph-missing"), "app depends on missing missing")
}

test test_catalog_rejects_duplicate_package_name [error] {
  let first = fixture_package("duplicate", [], [], [])
  let second = fixture_package("duplicate", [], [], [])

  match catalog.from_packages(p".", [first, second]) {
    Ok(_) => test.fail("duplicate package catalog unexpectedly loaded")
    Err(problem) => assert "duplicate package duplicate" in problem.message
  }
}

test test_catalog_accepts_selected_remote_dependency_snapshot [error] {
  let app = fixture_package("app", ["remote-lib"], [], [])
  let value = catalog.from_packages(p".", [app], ["remote-lib"])?
  assert value.remote_names == ["remote-lib"]
}

test test_graph_classifies_runtime_and_build_edges [fs, env, error] {
  let value = catalog.load(fixture("graph-catalog"))?
  let edges = graph.edges(value, policy.aarch64_docker())?
  assert has_edge(edges, "app", "runtime-lib", types.Runtime)
  assert has_edge(edges, "app", "host-tool", types.BuildHost)
  assert has_edge(edges, "app", "target-sdk", types.BuildTarget)
}

test test_graph_classifies_each_explicit_bootstrap_seed [fs, env, error] {
  let value = catalog.load(p".")?
  let edges = graph.edges(value, policy.aarch64_docker())?
  assert has_edge(edges, "musl", "llvm-toolchain", types.Bootstrap)
  assert has_edge(edges, "musl", "zlib", types.Bootstrap)
  assert has_edge(edges, "gnu-stubs", "llvm-toolchain", types.Bootstrap)
}

test test_graph_reports_a_useful_cycle_path [fs, env, error] {
  let value = catalog.load(fixture("graph-cycle"))?
  let edges = graph.edges(value, policy.aarch64_docker())?

  match graph.topological_levels(catalog.package_names(value), edges) {
    Ok(_) => test.fail("cycle unexpectedly received levels")
    Err(problem) => assert "alpha -> beta -> gamma -> alpha" in problem.message
  }
}

test test_graph_topological_levels_are_dependency_first [fs, env, error] {
  let value = catalog.load(fixture("graph-catalog"))?
  let edges = graph.edges(value, policy.aarch64_docker())?
  let levels = graph.topological_levels(catalog.package_names(value), edges)?
  assert levels == [["host-tool", "runtime-lib", "target-sdk"], ["app"]]
}

test test_runtime_closure_excludes_host_and_target_build_dependencies [fs, env, error] {
  let value = catalog.load(fixture("graph-catalog"))?
  let closure = graph.runtime_closure(value, ["app"])?
  assert closure == ["app", "runtime-lib"]
}

test test_build_closure_includes_runtime_host_and_target_edges [fs, env, error] {
  let value = catalog.load(fixture("graph-catalog"))?
  let closure = graph.build_closure(value, ["app"], policy.aarch64_docker())?
  assert closure == ["app", "host-tool", "runtime-lib", "target-sdk"]
}

test test_edge_kind_changes_the_appropriate_closure [error] {
  let dependency = fixture_package("dependency", [], [], [])
  let runtime_app = fixture_package("app", ["dependency"], [], [])
  let host_app = fixture_package("app", [], ["dependency"], [])
  let runtime_catalog = catalog.from_packages(p".", [runtime_app, dependency])?
  let host_catalog = catalog.from_packages(p".", [host_app, dependency])?
  assert graph.runtime_closure(runtime_catalog, ["app"])? == ["app", "dependency"]
  assert graph.runtime_closure(host_catalog, ["app"])? == ["app"]
  assert graph.build_closure(host_catalog, ["app"], policy.aarch64_docker())? == ["app", "dependency"]
}

test test_graph_resolution_is_repeatable [fs, env, error] {
  let first = catalog.load(fixture("graph-catalog"))?
  let second = catalog.load(fixture("graph-catalog"))?
  let value = policy.aarch64_docker()
  let first_edges = graph.edges(first, value)?
  let second_edges = graph.edges(second, value)?
  let first_levels = graph.topological_levels(catalog.package_names(first), first_edges)?
  let second_levels = graph.topological_levels(catalog.package_names(second), second_edges)?
  assert catalog.package_names(first) == catalog.package_names(second)
  assert first_edges == second_edges
  assert first_levels == second_levels
  assert graph.build_closure(first, ["app"], value)? == graph.build_closure(second, ["app"], value)?
}

test test_runtime_only_edge_selects_closures_without_ordering_builds [error] {
  let runner = fixture_package("runner", [], [], [])
  let service = fixture_package("service", [], [], [], runtime_only_deps: ["runner"])
  let consumer = fixture_package("consumer", [], ["service"], [])
  let value = catalog.from_packages(p".", [runner, service, consumer])?
  let edges = graph.edges(value, policy.aarch64_docker())?
  assert has_edge(edges, "service", "runner", types.RuntimeOnly)
  assert graph.runtime_closure(value, ["service"])? == ["runner", "service"]
  assert graph.build_closure(value, ["consumer"], policy.aarch64_docker())? == ["consumer", "runner", "service"]
  assert graph.topological_levels(["consumer", "runner", "service"], edges)? == [["runner", "service"], ["consumer"]]

  let cyclic_runner = fixture_package("runner", ["service"], [], [])
  let cyclic = catalog.from_packages(p".", [cyclic_runner, service])?
  let cyclic_edges = graph.edges(cyclic, policy.aarch64_docker())?
  assert graph.topological_levels(["runner", "service"], cyclic_edges)? == [["service"], ["runner"]]
}

test test_catalog_rejects_missing_runtime_only_dependency [error] {
  let service = fixture_package("service", [], [], [], runtime_only_deps: ["absent"])

  match catalog.from_packages(p".", [service]) {
    Ok(_) => test.fail("missing runtime-only dependency unexpectedly loaded")
    Err(problem) => assert "service depends on missing absent" in problem.message
  }
}

test test_bootstrap_edge_selects_no_package [error] {
  let tool = fixture_package("tool", [], [], [])
  let replacement = fixture_package("replacement", [], ["tool"], [])
  let app = fixture_package("app", [], ["replacement"], [])
  let value = catalog.from_packages(p".", [tool, replacement, app])?
  let seeded = {
    ...policy.aarch64_docker(),
    bootstrap_seeds: [{package: "app", dependency: "replacement", native_only: false, reason: "seeded"}],
  }
  assert has_edge(graph.edges(value, seeded)?, "app", "replacement", types.Bootstrap)
  assert graph.build_closure(value, ["app"], seeded)? == ["app"]
  assert graph.build_closure(value, ["app"], policy.aarch64_docker())? == ["app", "replacement", "tool"]
}

test test_packages_buildable_without_drops_every_dependent_of_an_excluded_package [error] {
  let kernel = fixture_package("kernel", [], [], [])
  let builder = fixture_package("builder", [], [], [])
  let headers = fixture_package("headers", [], ["kernel"], [])
  let library = fixture_package("library", [], ["builder"], [])
  let runner = fixture_package("runner", [], [], [])
  let service = fixture_package("service", [], [], [], runtime_only_deps: ["headers"])
  let tool = fixture_package("tool", ["library"], [], [], runtime_only_deps: ["runner"])
  let checker = {...fixture_package("checker", [], [], []), proof_deps: ["kernel"]}
  let value = catalog.from_packages(p".", [kernel, builder, headers, library, runner, service, tool, checker])?
  let selected = graph.packages_buildable_without(value, ["kernel"], policy.aarch64_docker())?
  assert selected == ["builder", "library", "runner", "tool"]
  assert graph.packages_buildable_without(value, ["kernel", "builder"], policy.aarch64_docker())? == ["runner"]
  let seeded = {
    ...policy.aarch64_docker(),
    bootstrap_seeds: [{package: "headers", dependency: "kernel", native_only: false, reason: "seeded"}],
  }
  assert graph.packages_buildable_without(value, ["kernel", "kernel"], seeded)? == [
    "builder", "headers", "library", "runner", "service", "tool",
  ]

  match graph.packages_buildable_without(value, ["absent"], policy.aarch64_docker()) {
    Ok(_) => test.fail("an unknown excluded package was accepted")
    Err(problem) => assert "excluded package absent is not in the catalog" in problem.message
  }
}

test test_packages_buildable_without_reports_the_first_unavailable_transitive_dependency [error] {
  let app = fixture_package("app", ["tool"], [], [])
  let tool = fixture_package("tool", ["missing-z", "missing-a"], [], [])
  let seed = fixture_package("seed", [], [], [])
  let value = types.PackageCatalog(root: p".", packages: [app, tool, seed], remote_names: [])
  let expected = types.PmError.MissingDependency("graph root missing-a is unavailable")
  assert graph.packages_buildable_without(value, ["seed"], policy.aarch64_docker()) == Err(expected)
  let remote = {...value, remote_names: ["missing-z", "missing-a"]}
  assert graph.packages_buildable_without(remote, ["seed"], policy.aarch64_docker())? == ["app", "tool"]
}

test test_packages_buildable_without_removes_runtime_only_cycles_reaching_an_excluded_package [error] {
  let left = fixture_package("left", [], [], [], runtime_only_deps: ["right"])
  let right = fixture_package("right", [], [], [], runtime_only_deps: ["left"])
  let consumer = fixture_package("consumer", ["right"], [], [])
  let independent = fixture_package("independent", [], [], [])
  let value = catalog.from_packages(p".", [left, right, consumer, independent])?
  assert graph.packages_buildable_without(value, ["left"], policy.aarch64_docker())? == ["independent"]
}

test test_proof_edges_select_and_order_tools_without_becoming_payload_or_runtime_inputs [error] {
  let tool = fixture_package("proof-tool", [], [], [])
  let base = fixture_package("payload", [], [], [])
  let payload = {...base, proof_deps: ["proof-tool"]}
  let value = catalog.from_packages(p".", [payload, tool])?
  assert graph.runtime_closure(value, ["payload"])? == ["payload"]
  assert graph.build_closure(value, ["payload"], policy.aarch64_docker())? == ["payload", "proof-tool"]
  let edges = graph.edges(value, policy.aarch64_docker())?
  assert edges.len() == 1
  assert graph.edge_orders_execution(edges[0].kind)
  assert ! graph.edge_orders_builds(edges[0].kind)
  assert graph.topological_levels(["payload", "proof-tool"], edges)? == [["proof-tool"], ["payload"]]
  match catalog.from_packages(p".", [payload]) {
    Ok(_) => test.fail("missing proof tool unexpectedly loaded")
    Err(problem) => assert "payload depends on missing proof-tool" in problem.message
  }
}
