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

## A tool used only to regenerate checked-in artifacts.
export type MaintenanceTool = {name: Str, version: Str}

## One package's checked-in generator inputs and outputs.
export type MaintenancePackage = {
  package: Str,
  generator: Str,
  tools: List[MaintenanceTool],
  sources: List[Str],
  command: Str,
  outputs: List[Str],
  support: List[Str],
  manifest: Str?,
}

## The maintenance census baseline.
export type MaintenanceSpec = {version: Int, packages: List[MaintenancePackage]}

## A pinned input in a per-file regeneration manifest.
export type MaintenanceManifestInput = {path: Str, scope: Str, sha256: Str}

## One generated file in a per-file regeneration manifest.
export type MaintenanceManifestRecord = {
  file: Str,
  generator: Str,
  architectures: List[Str],
  tools: List[MaintenanceTool],
  inputs: List[MaintenanceManifestInput],
  command: Str,
  sha256: Str,
}

## The pinned kernel source of a per-file regeneration manifest.
export type MaintenanceKernel = {version: Str, source_sha256: Str}

## A per-file regeneration manifest referenced by a maintenance record.
export type MaintenanceManifest = {
  version: Int,
  kernel: MaintenanceKernel,
  tools: List[MaintenanceTool],
  command: Str,
  generated: List[MaintenanceManifestRecord],
}

## Find the package-relative path of the added per-file manifest, if any.
export pure maintenance_manifest_rel(spec: MaintenanceSpec) -> Str? {
  for record in spec.packages {
    if let name = record.manifest {
      return f"{record.package}/{name}"
    }
  }
  null
}

const OUTPUT_VERSION_RE = rx"-[0-9]+([.][0-9]+)+"

# Output path without the version in its file name, so a pin bump keeps its identity.
pure output_identity(path: Str) -> Str {
  OUTPUT_VERSION_RE.replace(path, with: "")
}

## Maintenance input identities compare package, tool name and output without versions.
export pure maintenance_identities(spec: MaintenanceSpec, manifest: MaintenanceManifest?) -> List[Str] {
  var raw: List[Str] = []
  for record in spec.packages {
    raw += [f"{record.package} package"]
    for tool in record.tools {
      raw += [f"{record.package} tool {tool.name}"]
    }
    for output in record.outputs {
      raw += [f"{record.package} output {output_identity(output)}"]
    }
    if record.manifest != null {
      if let loaded = manifest {
        for tool in loaded.tools {
          raw += [f"{record.package} tool {tool.name}"]
        }
        for item in loaded.generated {
          raw += [f"{record.package} generator {item.generator}"]
          for tool in item.tools {
            raw += [f"{record.package} tool {tool.name}"]
          }
          raw += [f"{record.package} output {output_identity(item.file)}"]
        }
      }
    }
  }
  var unique: List[Str] = []
  for item in raw {
    if item not in unique {
      unique += [item]
    }
  }
  unique
}

## List maintenance inputs added relative to a previous baseline.
export pure maintenance_additions(
  current: MaintenanceSpec,
  previous: MaintenanceSpec,
  current_manifest: MaintenanceManifest?,
  previous_manifest: MaintenanceManifest?,
) -> List[Str] {
  let before = maintenance_identities(previous, previous_manifest)
  let after = maintenance_identities(current, current_manifest)
  let added: List[Str] = collect {
    for item in after {
      yield item unless item in before
    }
  }
  added
}

## True when no maintenance input was added relative to a previous baseline.
export pure maintenance_ratchet_ok(
  current: MaintenanceSpec,
  previous: MaintenanceSpec,
  current_manifest: MaintenanceManifest?,
  previous_manifest: MaintenanceManifest?,
) -> Bool {
  maintenance_additions(current, previous, current_manifest, previous_manifest).is_empty()
}
