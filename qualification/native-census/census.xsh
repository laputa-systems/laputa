use elf
use pm.elfdeps
use pm.local
use pm.proof
use system.build_closure

type Component = {name: Str, language: Str, version: Str, origin: Str, markers: List[Str]}
type Unknown = {subject: Str, evidence: Str, settle: Str, settled: Bool?}
type Binary = {package: Str, path: Str, needed: List[Str], runpath: Str, components: List[Component], absent: List[Str], unknown: List[Unknown]}
type Provider = {package: Str, language: Str, retention: Str, role: Str}
type Archive = {file: Str, component: Str}
type PlaySymbols = {binary_buildid_note: Str, archives: List[Archive], max_unattributed_native_bytes: Int}
type Spec = {providers: List[Provider], binaries: List[Binary], play_symbols: PlaySymbols}
type Symbol = {name: Str, size: Int}

pure normalize_symbol(name: Str) -> Str {
  rx"\.(constprop|isra|part|cold|lto_priv|localalias)(\.[0-9]+)*$".replace(name, with: "")
}

pure is_rust_symbol(name: Str) -> Bool {
  name.starts_with("_R") or rx"17h[0-9a-f]{16}E$".matches(name)
}

proc nm_tool() [fs, process, env, error] -> Result[Path, Error] {
  if let Ok(tool) = process.which("nm") {
    return tool
  }
  process.which("llvm-nm")?
}

proc build_id(binary: Path) [fs, process, env, error] -> Result[Str, Error] {
  let readelf = proof.readelf_tool()?
  let notes = run.text $readelf "-n" $binary
  for line in notes.lines() {
    if let [_, id] = rx"Build ID: ([0-9a-f]+)".captures(line) {
      return id
    }
  }
  Err(proof.ProofError.Failed(kind: "native-census", message: f"{binary} has no build ID"))
}

proc defined_symbols(binary: Path, sized: Bool) [fs, process, env, error] -> Result[List[Symbol], Error] {
  let nm = nm_tool()?
  let result = if sized {
    run.capture --text $nm "-S" "--radix=d" "--defined-only" $binary
  } else {
    run.capture --text $nm "--defined-only" $binary
  }
  proof.ensure(result.status.success, "native-census/symbols", f"nm failed on {binary}")
  let listing = result.stdout
  let symbols: List[Symbol] = collect {
    for line in listing.lines() {
      let fields = line.fields()
      if sized and fields.len() == 4 {
        yield {name: normalize_symbol(fields[3]), size: fields[1] as UInt}
      } else if sized == false and fields.len() == 3 {
        yield {name: normalize_symbol(fields[2]), size: 0}
      }
    }
  }
  symbols
}

proc strings_of(file: Path) [fs, error] -> Result[List[Str], Error] {
  file.read_bytes()?.strings(min_len: 6)
}

proc found_markers(strings: List[Str], wanted: List[Str]) -> Map[Bool] {
  var found: Map[Bool] = {}
  for text in strings {
    for marker in wanted {
      if marker not in found and marker in text {
        found[marker] = true
      }
    }
  }
  found
}

pure is_open(item: Unknown) -> Bool {
  (item.settled ?? false) == false
}

proc census_binary(root: Path, spec: Binary, providers: Map[Str]) [fs, error] {
  let file = fp"{root}/{spec.path}"
  let kind = f"native-census/{spec.package}"
  proof.ensure(file.is_file()?, kind, f"{spec.path} is not installed")
  let info = elf.inspect(file.resolve()?)?
  print f"binary {spec.package}:{spec.path} {fs.stat(file)?.size} bytes"
  let actual = info.needed.join(" ")
  let expected = spec.needed.join(" ")
  proof.ensure(actual == expected, kind, f"NEEDED is [{actual}], expected [{expected}]")
  proof.ensure(info.runpath == spec.runpath and info.rpath == "", kind, f"RUNPATH is {info.runpath} and RPATH is {info.rpath}")
  let resolved = elfdeps.installed_elf_providers(root, fp"{spec.path}", providers)?
  for soname in info.needed {
    continue when soname.starts_with("libc.musl-")
    let owner = resolved.get(soname) ?? ""
    proof.ensure(owner != "", kind, f"{soname} has no provider in the root")
    print f"  shared {soname} <- {owner}"
  }
  var wanted: List[Str] = spec.absent
  for component in spec.components {
    wanted += component.markers
  }
  let found = found_markers(strings_of(file)?, wanted)
  for component in spec.components {
    for marker in component.markers {
      proof.ensure(marker in found, kind, f"{component.name} lost marker {marker}")
    }
    print f"  static {component.name} [{component.language}] {component.version}: {component.origin}"
  }
  for marker in spec.absent {
    proof.ensure(marker not in found, kind, f"unexpected marker {marker}")
  }
  for item in spec.unknown {
    proof.ensure(item.evidence != "" and item.settle != "", kind, f"unknown {item.subject} lacks evidence or a settling step")
    print f"  unknown {item.subject}: {item.evidence}. Settle: {item.settle}"
  }
  let open = spec.unknown |> where is_open(.)
  print f"  closed {spec.unknown.len() - open.len()} of {spec.unknown.len()} attributions; {open.len()} open"
}

## Refuse to expand the checked-in allowance relative to the integration parent.
cli main ratchet(base: Str) {
  let path = p"qualification/native-census/cmake.json"
  let current: Map[List[build_closure.Dependency]] = json.decode(path.read_text()?)?.require()?
  let entry = run.text git ls-tree "--name-only" $base "--" $path
  if entry.trim().is_empty() {
    print "initial CMake baseline"
    return
  }
  let contents = run.text git show f"{base}:{path}"
  let previous: Map[List[build_closure.Dependency]] = json.decode(contents)?.require()?
  let added = build_closure.additions(current, previous)
  guard added.is_empty() else { fail f"new CMake dependency paths\n{added.join("\n")}" }
}

## Trace the PM edges that can bring a selected provider into a build or image.
cli main dependencies(providers: List[Str] = []) {
  let names = if providers.is_empty() { ["cmake"] } else { providers }
  print (json.encode(build_closure.dependencies(names)?)?)
}

cli main census(root: Path, spec: Path = p"qualification/native-census/components.json", plan: Path = p"") {
  let packages = fs.children(fp"{root}/var/lib/xsh-pm/packages")
    |> where .kind == "dir"
    |> sort-by .name
  let table = json.read(spec)?.require(Spec)?
  let providers = elfdeps.collect_installed_path_owners(root)?
  var dependencies: Map[List[Str]] = {}
  var installed: Map[Int] = {}
  var elf_packages: Map[Int] = {}
  var elf_count = 0
  var linked_edges: Set[Str] = set.empty()
  for package in packages {
    let metadata = json.read(fp"{package.path}/metadata.json")?.require(Record)?
    dependencies[package.name] = metadata.get("deps")?.require(List[Str])?
    for rel in local.load_manifest(package.path)? {
      let file_path = fp"{root}/{rel}"
      continue when file_path.is_symlink()
      continue unless file_path.is_file()
      let resolved = file_path.resolve()?.display()
      installed[resolved] = fs.stat(file_path)?.size
      let info = elf.inspect(file_path)?
      continue when info.class == ""
      elf_count += 1
      let library_owners = elfdeps.installed_elf_providers(root, rel, providers)?
      for soname in info.needed {
        let owner = library_owners.get(soname) ?? ""
        linked_edges = linked_edges.add(f"{package.name} {owner}")
      }
      elf_packages[package.name] = (elf_packages.get(package.name) ?? 0) + 1
    }
  }
  var total_bytes = 0
  for size in installed.values() {
    total_bytes += size
  }
  print f"root {root}: {packages.len()} packages, {installed.len()} unique regular files, {total_bytes} bytes, {elf_count} ELF files"
  for package in packages {
    let count = elf_packages.get(package.name) ?? 0
    continue when count == 0
    let matches = table.providers |> where .package == package.name
    proof.ensure(matches.len() == 1, "native-census", f"{package.name} ships {count} ELF files and has {matches.len()} provider entries")
    print f"provider {package.name} [{matches[0].language}] {matches[0].retention}: {count} ELF files, {matches[0].role}"
  }
  for package in packages {
    let count = elf_packages.get(package.name) ?? 0
    continue when count == 0
    for dependency in dependencies[package.name] {
      continue when dependency == "musl" or f"{package.name} {dependency}" in linked_edges
      print f"declared without an ELF edge: {package.name} -> {dependency}"
    }
  }
  for entry in table.providers {
    proof.ensure(entry.package in dependencies, "native-census", f"provider entry {entry.package} is not installed")
  }
  if plan != p"" {
    let nodes = json.read(plan)?.require(Record)?.get("nodes")?.require(List[Record])?
    let not_installed = collect {
      for node in nodes {
        let name = node.get("name")?.require(Str)?
        yield name unless name in dependencies
      }
    }
    let joined = not_installed.join(" ")
    print f"planned but not installed: {not_installed.len()}: {joined}"
  }
  for binary in table.binaries {
    census_binary(root, binary, providers)
  }
  let open_entries = collect {
    for binary in table.binaries {
      for item in binary.unknown {
        yield item when is_open(item)
      }
    }
  }
  for item in open_entries {
    print f"open attribution: {item.subject}"
  }
  print f"native census verified: {table.binaries.len()} binaries; {open_entries.len()} attributions open"
}

cli main symbols(stripped: Path, unstripped: Path, spec: Path = p"qualification/native-census/components.json", archive_dirs: List[Path] = []) {
  let table = json.read(spec)?.require(Spec)?.play_symbols
  let kind = "native-census/symbols"
  proof.ensure(build_id(stripped)? == build_id(unstripped)?, kind, "the stripped and unstripped binaries differ")
  var owner: Map[Str] = {}
  for item in table.archives {
    var location = p""
    for directory in archive_dirs {
      let candidate = fp"{directory}/{item.file}"
      if location == p"" and candidate.exists() {
        location = candidate
      }
    }
    proof.ensure(location != p"", kind, f"{item.file} is in none of the archive directories")
    for symbol in defined_symbols(location, false)? {
      owner[symbol.name] = owner.get(symbol.name) ?? item.component
    }
  }
  var attributed: Map[Int] = {}
  var counts: Map[Int] = {}
  var rust = 0
  var unattributed = 0
  for symbol in defined_symbols(unstripped, true)? {
    let component = owner.get(symbol.name) ?? ""
    if component != "" {
      attributed[component] = (attributed.get(component) ?? 0) + symbol.size
      counts[component] = (counts.get(component) ?? 0) + 1
    } else if is_rust_symbol(symbol.name) {
      rust += symbol.size
    } else {
      unattributed += symbol.size
    }
  }
  var native = 0
  for component in attributed.keys() |> sort {
    print f"component {component}: {counts[component]} symbols, {attributed[component]} bytes"
    native += attributed[component]
  }
  print f"rust: {rust} bytes"
  print f"unattributed non-Rust: {unattributed} bytes"
  proof.ensure(native > 0, kind, "no symbol matched an archive")
  proof.ensure(unattributed <= table.max_unattributed_native_bytes, kind, f"{unattributed} unattributed native bytes exceed {table.max_unattributed_native_bytes}")
  print f"statically linked native symbols: {native} bytes"
}

type MaintenanceTool = {name: Str, version: Str}
type MaintenancePackage = {
  package: Str,
  generator: Str,
  tools: List[MaintenanceTool],
  sources: List[Str],
  command: Str,
  outputs: List[Str],
  support: List[Str],
  manifest: Str?,
}
type MaintenanceSpec = {version: Int, packages: List[MaintenancePackage]}
type MaintenanceEntry = {
  package: Str,
  generator: Str,
  tools: List[MaintenanceTool],
  sources: List[Str],
  command: Str,
  outputs: List[Str],
}
type LinuxInput = {path: Str, scope: Str, sha256: Str}
type LinuxRecord = {
  file: Str,
  generator: Str,
  architectures: List[Str],
  tools: List[MaintenanceTool],
  inputs: List[LinuxInput],
  command: Str,
  sha256: Str,
}
type LinuxKernel = {version: Str, source_sha256: Str}
type LinuxManifest = {version: Int, kernel: LinuxKernel, tools: List[MaintenanceTool], command: Str, generated: List[LinuxRecord]}

proc maintenance_generated_files(package_root: Path) [fs, error] -> Result[List[Str], Error] {
  let generated = path.absolute(fp"{package_root}/files/generated")?
  var files: List[Str] = []
  if generated.exists()? {
    for entry in fs.walk(generated, gitignore: false)? {
      if entry.kind == "file" {
        let relative = entry.path.strip_prefix(generated)?.display()
        files += [f"files/generated/{relative}"]
      }
    }
  }
  Ok(files)
}

proc maintenance_linux_outputs(package_root: Path, manifest_name: Str, package_name: Str) [fs, error] -> Result[List[Str], Error] {
  let manifest_path = fp"{package_root}/{manifest_name}"
  guard manifest_path.exists()? else {
    return Err(error.failure(f"missing maintenance manifest for {package_name}: {manifest_path.display()}"))
  }
  let manifest = json.read(manifest_path)?.require(LinuxManifest)?
  guard manifest.generated.len() > 0 else {
    return Err(error.failure(f"maintenance manifest for {package_name} has no generated records"))
  }
  var outputs: List[Str] = []
  for record in manifest.generated {
    guard record.file != "" and record.generator != "" and record.command != "" and record.sha256 != "" else {
      return Err(error.failure(f"maintenance manifest record for {package_name} is incomplete"))
    }
    guard record.tools.len() > 0 and record.inputs.len() > 0 else {
      return Err(error.failure(f"maintenance manifest record {record.file} lacks tools or inputs"))
    }
    outputs += [record.file]
  }
  Ok(outputs)
}

proc maintenance_entries(root: Path, spec: Path) [fs, error] -> Result[List[MaintenanceEntry], Error] {
  let parsed = json.read(spec)?.require(MaintenanceSpec)?
  guard parsed.version == 1 else {
    return Err(error.failure(f"unsupported maintenance census version {parsed.version}"))
  }
  var seen_packages: List[Str] = []
  var entries: List[MaintenanceEntry] = []
  for record in parsed.packages {
    guard record.package != "" and record.generator != "" and record.command != "" else {
      return Err(error.failure("maintenance record is missing package, generator or command"))
    }
    guard record.package not in seen_packages else {
      return Err(error.failure(f"duplicate maintenance record for {record.package}"))
    }
    seen_packages += [record.package]
    guard record.tools.len() > 0 and record.sources.len() > 0 else {
      return Err(error.failure(f"maintenance record for {record.package} lacks tools or sources"))
    }
    for tool in record.tools {
      guard tool.name != "" and tool.version != "" else {
        return Err(error.failure(f"maintenance record for {record.package} has an empty tool"))
      }
    }
    for source in record.sources {
      guard source != "" else {
        return Err(error.failure(f"maintenance record for {record.package} has an empty source"))
      }
    }
    let package_root = fp"{root}/{record.package}"
    guard package_root.exists()? else {
      return Err(error.failure(f"maintenance record names missing package {record.package}"))
    }
    var outputs = record.outputs
    if let manifest_name = record.manifest {
      guard manifest_name != "" else {
        return Err(error.failure(f"maintenance record for {record.package} has an empty manifest path"))
      }
      outputs += maintenance_linux_outputs(package_root, manifest_name, record.package)?
    }
    guard outputs.len() > 0 else {
      return Err(error.failure(f"maintenance record for {record.package} names no generated outputs"))
    }
    var unique_outputs: List[Str] = []
    for output in outputs {
      guard output != "" else {
        return Err(error.failure(f"maintenance record for {record.package} has an empty output"))
      }
      guard output not in unique_outputs else {
        return Err(error.failure(f"maintenance record for {record.package} repeats output {output}"))
      }
      unique_outputs += [output]
      let output_path = fp"{package_root}/{output}"
      guard output_path.exists()? else {
        return Err(error.failure(f"maintenance output for {record.package} is missing: {output}"))
      }
    }
    var unique_support: List[Str] = []
    for support in record.support {
      guard support != "" and support not in unique_support else {
        return Err(error.failure(f"maintenance record for {record.package} has invalid support entry {support}"))
      }
      unique_support += [support]
      let support_path = fp"{package_root}/{support}"
      guard support_path.exists()? else {
        return Err(error.failure(f"maintenance support file for {record.package} is missing: {support}"))
      }
    }
    for file in maintenance_generated_files(package_root)? {
      if file not in unique_outputs and file not in unique_support {
        return Err(error.failure(f"generated file has no maintenance input: {record.package} {file}"))
      }
    }
    entries += [{
      package: record.package,
      generator: record.generator,
      tools: record.tools,
      sources: record.sources,
      command: record.command,
      outputs: unique_outputs,
    }]
  }
  for entry in fs.children(root)? {
    if entry.kind == "dir" {
      let generated = fp"{root}/{entry.name}/files/generated"
      if generated.exists()? and entry.name not in seen_packages {
        return Err(error.failure(f"package has generated files with no maintenance input: {entry.name}"))
      }
    }
  }
  Ok(entries)
}

pure maintenance_identities(spec: MaintenanceSpec) -> List[Str] {
  var result: List[Str] = []
  for record in spec.packages {
    result += [f"{record.package} package"]
    for tool in record.tools {
      result += [f"{record.package} tool {tool.name} {tool.version}"]
    }
    for source in record.sources {
      result += [f"{record.package} source {source}"]
    }
    for output in record.outputs {
      result += [f"{record.package} output {output}"]
    }
  }
  result
}

pure maintenance_additions(current: MaintenanceSpec, previous: MaintenanceSpec) -> List[Str] {
  let before = maintenance_identities(previous)
  let after = maintenance_identities(current)
  var added: List[Str] = []
  for item in after {
    if item not in before {
      added += [item]
    }
  }
  added
}

cli main maintenance(root: Path = p"packages", spec: Path = p"qualification/native-census/maintenance.json") [fs, env, error] {
  let entries = maintenance_entries(root, spec)?
  for entry in entries {
    print f"maintenance {entry.package}: {entry.generator}"
    for tool in entry.tools {
      print f"  tool {tool.name} {tool.version}"
    }
    for source in entry.sources {
      print f"  source {source}"
    }
    for output in entry.outputs {
      print f"  output {output}"
    }
    print f"  command {entry.command}"
  }
  print f"maintenance census verified: {entries.len()} packages, separate from build and bootstrap inputs"
}

cli main maintenance_ratchet(base: Str, spec: Path = p"qualification/native-census/maintenance.json") [fs, process, env, error] {
  let entry = run.text git ls-tree "--name-only" $base "--" $spec
  if entry.trim().is_empty() {
    print "initial maintenance baseline"
    return
  }
  let previous_text = run.text git show f"{base}:{spec}"
  let previous = json.decode(previous_text)?.require(MaintenanceSpec)?
  let current = json.read(spec)?.require(MaintenanceSpec)?
  let added = maintenance_additions(current, previous)
  let joined = added.join("\n")
  proof.ensure(added.is_empty(), "native-census/maintenance", f"new maintenance inputs\n{joined}")
  print f"maintenance ratchet verified: no additions relative to {base}"
}
