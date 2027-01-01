##! Reverse package dependencies across build, bootstrap, proof and runtime inputs.
use pm.catalog
use pm.graph
use pm.policy
use pm.types
use pm.util

## A dependency stays visible when it is both a tool and an installed package.
export type Dependency = {consumer: Str, kind: Str, provider: Str}

## Include every edge on a path to the selected providers, even across bootstrap cycles.
export pure inputs(edges: List[types.DependencyEdge], providers: List[Str]) -> List[Dependency] {
  let incoming = {g.key: g.items for g in edges |> group-by .to}
  var pending = util.pm_sorted_unique_names(providers)
  var seen = {name: true for name in pending}
  var result: List[Dependency] = []
  var i = 0
  while i < pending.len() {
    for edge in incoming.get(pending[i]) ?? [] {
      result += [{consumer: edge.from, kind: types.dependency_kind_text(edge.kind), provider: edge.to}]
      if edge.from not in seen {
        seen[edge.from] = true
        pending += [edge.from]
      }
    }
    i += 1
  }
  result |> sort-by f"{.provider}\t{.consumer}\t{.kind}"
}

## Compare complete edge identities so equal counts cannot hide a new consumer.
export pure additions(
  current: Map[List[Dependency]],
  previous: Map[List[Dependency]],
) -> List[Str] {
  let result: List[Str] = collect {
    for target in current.keys() |> sort {
      let known = previous.get(target) ?? []
      for edge in current.get(target) ?? [] {
        yield f"{target} {edge.consumer} {edge.kind} {edge.provider}" unless edge in known
      }
    }
  }
  result
}

## Resolve recipes with the native policy of each target, regardless of the host.
export proc dependencies(providers: List[Str]) [fs, env, error] -> Result[Map[List[Dependency]], Error] {
  var result: Map[List[Dependency]] = {}
  for build in [policy.x86_64_docker(), policy.aarch64_docker()] {
    let packages = catalog.load_for_target(p".", build.target)?
    result[types.target_text(build.target)] = inputs(graph.edges(packages, build)?, providers)
  }
  result
}
