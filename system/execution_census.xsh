##! What the execution census makes of a guest's record: which programs ran in each scenario and what started them, what stayed resident, and what the list of known programs does not explain.

use pm.catalog as pm_catalog
use pm.digest as pm_digest
use pm.fingerprint as pm_fingerprint
use pm.generation as pm_generation
use pm.types as pm_types

const TRACE_LINE = rx"^ *(.+)-([0-9]+) +\[[0-9]+\] +[^ ]+ +([0-9]+)\.([0-9]+): ([a-z_]+|0x[0-9a-f]+): (.*)$"
# A kernel without symbols writes the address of the function that marks the trace instead of its name.
const FIELD = rx"""([a-z_0-9]+)=("[^"]*"|[^ ]*)"""
const MARK = "census-scenario "
const XSH = "/usr/bin/xsh"
const OWN_PROGRAM = "/proc/self/exe"
# An XSH process whose script the probe has not reported yet.
const UNNAMED = "?"

## The guest agent. What it starts itself is not part of the system.
export const AGENT = "/usr/lib/laputa/qemu-workstation-census.xsh"

## Why a program may run: the system can't do without it, it separates privileges, a person or an application asked for it, or it should go.
export enum Disposition: Str {
  Core = "core",
  SecurityBoundary = "security-boundary",
  OnDemand = "on-demand",
  RemovalCandidate = "removal-candidate",
}

## What an installed file is to the census. A link is a command that starts another program's file.
export enum FileKind: Str { Executable = "executable", Script = "script", Library = "library", Link = "link" }

## One row of the committed list.
export type Known = {program: Str, package: Str, disposition: Disposition, purpose: Str}

## A process the guest saw at the end of a scenario. Its private memory is what the system gets back when it ends.
export type Resident = {pid: Int, parent: Int, uid: Int, program: Str, argv: Str, threads: Int, pss_kib: Int, private_kib: Int, rss_kib: Int}

## Every process at the end of a scenario.
export type Snapshot = {scenario: Str, kernel_threads: Int, processes: List[Resident]}

## An installed program, library or link, with the package that owns it, or "" for none.
export type Installed = {path: Str, kind: FileKind, package: Str, bytes: Int}

## All regular files of one package.
export type PackageSize = {name: Str, files: Int, bytes: Int}

## What the guest agent sends.
export type Observed = {
  receipt_sha256: Str, trace: Str, lost: Int, snapshots: List[Snapshot],
  files: List[Installed], packages: List[PackageSize], installed_sha256_by_path: Map[Str],
}

## One program in one scenario. `started_by` names what ran in the process or its parent before; `shortest_ms` is null while every instance still runs.
export type Executed = {scenario: Str, program: Str, package: Str, count: Int, started_by: List[Str], shortest_ms: Float?}

## One program's processes at the end of a scenario.
export type Residency = {scenario: Str, program: Str, package: Str, processes: Int, threads: Int, pss_kib: Int, private_kib: Int}

## Kernel threads at the end of a scenario.
export type KernelThreads = {scenario: Str, count: Int}

## The programs and libraries of a package whose native code the component list does not describe.
export type NativeGap = {package: Str, files: Int, bytes: Int}

## The census of one boot.
export type Report = {
  format: Str,
  generation: Str,
  executed: List[Executed],
  resident: List[Residency],
  kernel_threads: List[KernelThreads],
  packages: List[PackageSize],
  native_gaps: List[NativeGap],
  installed: List[Installed],
}

# One exec, and when its process ended.
type Run = {scenario: Str, program: Str, started_by: Str, pid: Int, at_us: Int, ended_us: Int?}

# The program of each process, and which processes belong to the census, when a scenario ended.
type Moment = {program: Map[Str], ours: Map[Bool]}

type Parsed = {runs: List[Run], moments: Map[Moment]}

# One path for each program, wherever the root's compatibility links let a caller find it.
pure canonical(program: Str) -> Str {
  for prefix in ["/bin/", "/sbin/", "/usr/sbin/"] {
    return f"/usr/bin/{program[prefix.byte_len()..]}" when program.starts_with(prefix)
  }
  if program.starts_with("/lib/") { f"/usr{program}" } else { program }
}

pure fields_of(text: Str) -> Map[Str] {
  var fields: Map[Str] = {}
  for found in FIELD.find(text) {
    let parts = FIELD.captures(found.text)
    fields[parts[1]] = parts[2].replace("\"", with: "")
  }
  fields
}

# The script an XSH process runs is its first argument that is not an option.
pure script_of(fields: Map[Str]) -> Str {
  for name in ["arg1", "arg2", "arg3"] {
    let value = fields.get(name) ?? ""
    return canonical(value) when value.starts_with("/")
  }

  XSH
}

enum SetupExec { Shell, Helper, Agent }

pure setup_exec(one: Run) -> Result[SetupExec, Error] {
  return Ok(.Agent) when one.pid == 1 and one.program == AGENT
  return Ok(.Shell) when one.pid == 1 and one.program == "/usr/bin/sh"
  return Ok(.Helper) when one.program == UNNAMED and one.started_by == "/usr/bin/sh"
  fail f"unexpected proof disk program {one.program}"
}

# Follows every process from the kernel's first exec. The text is in time order.
pure parse(trace: Str) -> Result[Parsed, Error] {
  var program: Map[Str] = {}
  var ours: Map[Bool] = {}
  var latest: Map[Int] = {}
  var unnamed: Map[Bool] = {}
  var runs: List[Run] = []
  var moments: Map[Moment] = {}
  var scenario = "boot"
  var armed = false

  for line in trace.lines() {
    continue when line.starts_with("#") or line.trim() == ""
    let parts = TRACE_LINE.captures(line)
    guard parts.len() == 7 else { fail f"the trace has a line that is no event: {line}" }
    let event = parts[5]
    let text = parts[6]
    let at_us = parts[3] as Int * 1000000 + parts[4] as Int
    let fields = fields_of(text)
    let pid = fields.get("pid") ?? parts[2]

    if text == "census-armed" {
      guard !armed and program.get(parts[2]) == Ok(AGENT) and program.get("1") == Ok(AGENT) else { fail "unexpected census start marker" }
      let setup: List[SetupExec] = [setup_exec(one)? for one in runs]
      let direct: List[SetupExec] = [.Agent]
      let injected: List[SetupExec] = [.Shell, .Helper, .Helper, .Agent]
      guard setup == direct or setup == injected else {
        fail "unexpected execution before the census agent armed its probe"
      }
      runs = []
      latest = {}
      armed = true
      continue
    }

    if event == "sched_process_fork" {
      let child = fields.get("child_pid")?
      program[child] = program.get(pid) ?? "kernel"
      ours[child] = pid != "1" and (ours.get(pid) ?? false)
      latest = latest.remove(child)
    } else if event == "sched_process_exec" {
      let before = program.get(pid) ?? "kernel"
      let file = canonical(fields.get("filename")?)
      let name = if file == XSH { UNNAMED } else if file == OWN_PROGRAM { before } else { file }
      program[pid] = name
      unnamed[pid] = name == UNNAMED
      if ! (ours.get(pid) ?? false) {
        latest[pid] = runs.len()
        runs += [{scenario, program: name, started_by: before, pid: pid as Int, at_us, ended_us: null}]
      }
    } else if event == "xsh" {
      if unnamed.get(pid) ?? false {
        program[pid] = script_of(fields)
        unnamed[pid] = false
        if let Ok(at) = latest.get(pid) { runs[at].program = program.get(pid)? }
      }
      if program.get(pid)? == AGENT and pid != "1" {
        ours[pid] = true
      }
    } else if event == "sched_process_exit" {
      if let Ok(at) = latest.get(pid) { runs[at].ended_us = at_us }
    } else if text.starts_with(MARK) {
      moments[scenario] = {program, ours}
      scenario = text[MARK.byte_len()..].trim()
    }
  }

  guard armed else { fail "missing census start marker" }
  guard scenario == "end" else { fail f"the trace stops in the scenario '{scenario}'" }
  let nameless = [one.pid for one in runs if one.program == UNNAMED]
  guard nameless.is_empty() else { fail f"the trace does not say which script XSH ran in {nameless.len()} processes" }
  {runs: [one for one in runs if one.program != AGENT], moments}
}

pure owner_of(files: List[Installed]) -> Map[Str] {
  {[file.path]: file.package for file in files}
}

pure executed_of(runs: List[Run], owner: Map[Str]) -> List[Executed] {
  var order = []
  var grouped: Map[List[Run]] = {}
  for one in runs {
    let key = f"{one.scenario} {one.program}"
    order += [key] when key not in grouped
    grouped = grouped.push(key, one)
  }

  collect {
    for key in order {
      let group = grouped.get(key) ?? []
      var starters = []
      var shortest = null
      for one in group {
        starters += [one.started_by] when one.started_by not in starters
        if let ended = one.ended_us {
          let lived = ended - one.at_us
          shortest = lived when shortest == null or lived < shortest
        }
      }
      let lived_ms = if let us = shortest { us.float() / 1000.0 } else { null }
      yield {scenario: group[0].scenario, program: group[0].program, package: owner.get(group[0].program) ?? "", count: group.len(), started_by: starters, shortest_ms: lived_ms}
    }
  }
}

pure residency_of(snapshot: Snapshot, moment: Moment, owner: Map[Str]) -> List[Residency] {
  var found: Map[Residency] = {}
  let order: List[Str] = collect {
    for one in snapshot.processes {
      let pid = f"{one.pid}"
      continue when moment.ours.get(pid) ?? false
      let program = moment.program.get(pid) ?? one.program
      yield program when program not in found
      let so_far = found.get(program) ?? {
        scenario: snapshot.scenario,
        program,
        package: owner.get(program) ?? "",
        processes: 0,
        threads: 0,
        pss_kib: 0,
        private_kib: 0,
      }
      found[program] = {
        ...so_far,
        processes: so_far.processes + 1,
        threads: so_far.threads + one.threads,
        pss_kib: so_far.pss_kib + one.pss_kib,
        private_kib: so_far.private_kib + one.private_kib,
      }
    }
  }
  collect { for program in order { yield found[program] } }
}

pure native_gaps_of(files: List[Installed], described: List[Str]) -> List[NativeGap] {
  var found: Map[NativeGap] = {}
  for file in files {
    continue unless (file.kind == .Executable or file.kind == .Library) and file.package not in described
    let so_far = found.get(file.package) ?? {package: file.package, files: 0, bytes: 0}
    found[file.package] = {...so_far, files: so_far.files + 1, bytes: so_far.bytes + file.bytes}
  }
  found.values() |> sort-by 0 - .bytes
}

## The census of one boot of GENERATION. DESCRIBED names the packages the native-code census accounts for. A record that lost events, stops early or leaves an XSH process without its script is an error.
export pure report_of(record: Observed, generation: Str, described: List[Str]) -> Result[Report, Error] {
  guard record.lost == 0 else { fail f"the kernel lost {record.lost} trace events" }
  let parsed = parse(record.trace)?
  let owner = owner_of(record.files)
  let resident: List[Residency] = collect {
    for snapshot in record.snapshots { yield @residency_of(snapshot, parsed.moments.get(snapshot.scenario)?, owner) }
  }
  {
    format: "laputa-execution-census-1",
    generation,
    executed: executed_of(parsed.runs, owner),
    resident,
    kernel_threads: [{scenario: snapshot.scenario, count: snapshot.kernel_threads} for snapshot in record.snapshots],
    packages: record.packages,
    native_gaps: native_gaps_of(record.files, described),
    installed: record.files,
  }
}

## What the list does not account for: programs that ran or stayed without a row, rows with another owner, and rows nobody can use.
export pure problems_of(report: Report, known: List[Known]) -> List[Str] {
  let rows: Map[Known] = {[row.program]: row for row in known}
  collect {
    for row in known {
      yield f"{row.program} has no purpose" when row.purpose.trim() == ""
    }
    for one in report.executed {
      if one.program not in rows {
        yield f"{one.scenario}: {one.program} ran {one.count} times, started by {one.started_by.join(", ")}, and is not in the list"
      }
    }
    for one in report.resident {
      yield f"{one.scenario}: {one.program} stayed resident and is not in the list" when one.program not in rows
    }
    let measured: Map[Str] = {
      ...{[one.program]: one.package for one in report.executed},
      ...{[one.program]: one.package for one in report.resident},
    }
    for row in known {
      if let Ok(package) = measured.get(row.program) {
        yield f"{row.program} belongs to '{package}', not '{row.package}'" when package != row.package
      }
    }
  }
}

## Where PROGRAMS, which the system replaced, are still found: among the PACKAGES of the image and of its build, in an installed file, or in a process.
export pure replaced_problems(report: Report, packages: List[Str], programs: List[Str]) -> List[Str] {
  collect {
    for name in packages { yield f"the package {name} is in the graph" when name in programs }
    for file in report.installed {
      yield f"{file.path} is installed" when Path(file.path).name() in programs or file.package in programs
    }
    for one in report.executed { yield f"{one.scenario}: {one.program} ran" when Path(one.program).name() in programs }
    for one in report.resident { yield f"{one.scenario}: {one.program} stayed resident" when Path(one.program).name() in programs }
  }
}

enum FileClient: Str { Browser = "/usr/bin/view", Viewer = "/usr/bin/see" }
enum FileScenario: Str { Files = "files", Image = "image", Picker = "picker", Closed = "files-closed" }

## Each file client must run only on request and exit before the next snapshot.
export pure file_client_problems(report: Report) -> List[Str] {
  let clients: List[FileClient] = [.Browser, .Viewer]
  let closed: FileScenario = .Closed
  collect {
    for program in clients {
      let expected: List[FileScenario] = match program {
        Browser => [.Files, .Image, .Picker],
        Viewer => [.Image],
      }
      let runs = [one for one in report.executed if one.program == f"{program}"]
      for scenario in expected {
        let count = [one.count for one in runs if one.scenario == f"{scenario}"] |> sum
        yield f"{scenario} expected one execution of {program}, got {count}" when count != 1
      }
      let total = [one.count for one in runs] |> sum
      yield f"{program} ran {total} times, expected {expected.len()}" when total > expected.len()
      for one in report.resident {
        yield f"{program} remained resident during {one.scenario}" when one.program == f"{program}"
      }
    }
    yield "missing files-closed snapshot" when f"{closed}" not in [one.scenario for one in report.kernel_threads]
  }
}

## Rows whose program neither ran nor stayed in this boot.
export pure unseen_of(report: Report, known: List[Known]) -> List[Str] {
  let seen = [@[one.program for one in report.executed], @[one.program for one in report.resident]]
  [row.program for row in known if row.program not in seen]
}

pure total_kib(report: Report, scenario: Str) -> Int {
  [one.pss_kib for one in report.resident if one.scenario == scenario] |> sum
}

pure private_total_kib(report: Report, scenario: Str) -> Int {
  [one.private_kib for one in report.resident if one.scenario == scenario] |> sum
}

pure signed(value: Int) -> Str {
  if value > 0 { f"+{value}" } else { f"{value}" }
}

## What changed since an earlier report: programs and counts by scenario, resident processes and memory, and package sizes.
export pure changes_of(before: Report, after: Report) -> List[Str] {
  let ran_before = {[f"{one.scenario}: {one.program}"]: one.count for one in before.executed}
  let ran_after = {[f"{one.scenario}: {one.program}"]: one.count for one in after.executed}
  let stayed_before: Map[Residency] = {[f"{one.scenario}: {one.program}"]: one for one in before.resident}
  let stayed_after: Map[Residency] = {[f"{one.scenario}: {one.program}"]: one for one in after.resident}
  let size_before = {[one.name]: one.bytes for one in before.packages}
  let size_after = {[one.name]: one.bytes for one in after.packages}
  collect {
    for name in [@ran_before.keys(), @[name for name in ran_after.keys() if name not in ran_before]] {
      let was = ran_before.get(name) ?? 0
      let now = ran_after.get(name) ?? 0
      yield f"runs {name} {was} -> {now}" when was != now
    }
    for name in [@stayed_before.keys(), @[name for name in stayed_after.keys() if name not in stayed_before]] {
      let was = stayed_before.get(name)
      let now = stayed_after.get(name)
      let processes = [if let Ok(one) = was { one.processes } else { 0 }, if let Ok(one) = now { one.processes } else { 0 }]
      yield f"resident {name} {processes[0]} -> {processes[1]} processes" when processes[0] != processes[1]
    }
    for scenario in [one.scenario for one in after.kernel_threads] {
      let change = total_kib(after, scenario) - total_kib(before, scenario)
      let alone = private_total_kib(after, scenario) - private_total_kib(before, scenario)
      yield f"resident {scenario}: {signed(change)} KiB in all, {signed(alone)} KiB private" when change != 0 or alone != 0
    }
    for name in [@size_before.keys(), @[name for name in size_after.keys() if name not in size_before]] {
      let change = (size_after.get(name) ?? 0) - (size_before.get(name) ?? 0)
      yield f"installed {if name == "" { "(no package)" } else { name }} {signed(change)} bytes" when change != 0
    }
  }
}

pure installed_count(report: Report, kind: FileKind) -> Int {
  [file.path for file in report.installed if file.kind == kind].len()
}

pure mebibytes(bytes: Int) -> Str {
  let tenths = bytes * 10 / 1048576
  f"{tenths / 10}.{tenths % 10}"
}

pure named(package: Str) -> Str {
  if package == "" { "(no package)" } else { package }
}

## The report as text to read: totals, the largest packages, what stays, and what ran.
export pure summary_of(report: Report, known: List[Known]) -> Str {
  let disposition = {[row.program]: f"{row.disposition}" for row in known}
  let kinds = f"{installed_count(report, .Executable)} executables, {installed_count(report, .Script)} scripts, {installed_count(report, .Library)} shared libraries"
  let largest = report.packages |> sort-by 0 - .bytes
  let lines: List[Str] = collect {
    yield f"generation {report.generation}"
    yield f"installed: {report.packages.len()} owners, {mebibytes([one.bytes for one in report.packages] |> sum)} MiB, {kinds}"
    for one in largest[..15] { yield f"  {mebibytes(one.bytes)} MiB  {named(one.name)}" }
    yield f"native code without a component list: {report.native_gaps.len()} packages, {mebibytes([one.bytes for one in report.native_gaps] |> sum)} MiB"
    for one in report.native_gaps { yield f"  {mebibytes(one.bytes)} MiB  files={one.files}  {named(one.package)}" }
    for threads in report.kernel_threads {
      let here = [one for one in report.resident if one.scenario == threads.scenario]
      yield ""
      yield f"resident, {threads.scenario}: {[one.processes for one in here] |> sum} processes, {[one.threads for one in here] |> sum} threads, {total_kib(report, threads.scenario)} KiB PSS, {private_total_kib(report, threads.scenario)} KiB private, {threads.count} kernel threads"
      for one in here |> sort-by 0 - .pss_kib {
        yield f"  {one.pss_kib} KiB  private={one.private_kib} processes={one.processes} threads={one.threads}  {one.program} [{named(one.package)}, {disposition.get(one.program) ?? "NOT LISTED"}]"
      }
    }
    var scenario = ""
    for one in report.executed {
      if one.scenario != scenario {
        scenario = one.scenario
        yield ""
        yield f"executed, {scenario}: {[other.count for other in report.executed if other.scenario == scenario] |> sum} runs"
      }
      yield f"  {one.count}  {one.program} [{named(one.package)}, {disposition.get(one.program) ?? "NOT LISTED"}] from {one.started_by.join(", ")}"
    }
  }
  f"{lines.join("\n")}\n"
}

## Package implementations from the native census and Workstation-specific migration targets.
export type Provider = {package: Str, language: Str}

## A pinned upstream input can be one of several in the same package.
export type SourcePin = {repository: Str, revision: Str, sha256: Str}

## Only attribute sources from the same recipe and target as the installed artifact.
export proc source_pins(
  root: Path, receipt: pm_types.GenerationReceipt, recipes: Map[Str],
) [fs, env, error] -> Result[Map[Str, List[SourcePin]], Error] {
  let catalog = pm_catalog.load_for_target(root, receipt.target)?
  let packages = {[one.name]: one for one in catalog.packages}
  let arch = pm_types.pm_target_arch(receipt.target)
  var result: Map[Str, List[SourcePin]] = {}
  for artifact in receipt.artifacts {
    guard let pkg = packages.get(artifact.package_name) else { continue }
    let pins: List[SourcePin] = collect {
      for source in pkg.upstream_sources {
        continue unless arch in source.architectures or "all" in source.architectures
        if let [_, repository, revision] = rx"^https://github\.com/([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+)/(?:releases/download/release-|archive/)([0-9a-f]{40})(?:/|\.tar\.gz(?: |$))".captures(source.source.display()) {
          yield {repository, revision, sha256: pm_fingerprint.applicable_checksum(source, receipt.target)?}
        }
      }
    }
    continue when pins.is_empty()
    let input = {...pkg, dir: catalog.root / pkg.dir}
    let digest = pm_fingerprint.package_build_input(catalog.root, input, receipt.target)?
    if digest == recipes.get(artifact.artifact_key)? {
      result = result.set(artifact.artifact_key, pins)
    }
  }
  result
}

## Workstation provider and intended successor, where known.
export type Migration = {
  package: Str, language: Str?, repository: Str?, replacement: Str?, retired_native_paths: List[Str]?,
}

## The strongest evidence the census alone can provide for a file.
export enum Evidence: Str { PresentOnly = "installed", ExecutedHere = "observed" }

## A PM key identifies an artifact, not a revision inferred from the current checkout.
export type ClosureEntry = {
  path: Str, kind: FileKind, provider: Str?, package_id: Str?, artifact_key: Str?,
  language: Str?, repository: Str?, replacement: Str?, qualification: Evidence,
}

## Preserve the guest inventory, but distinguish staged proof scripts from shipped programs.
export pure proof_paths(helpers: Map[Str], installed: Map[Str], files: List[ClosureEntry]) -> Result[List[Str], Error] {
  let scripts = {[file.path]: true for file in files if file.kind == .Script and file.provider == null and file.repository == null}
  for path in helpers.keys() {
    fail f"unexpected proof helper {path}" unless path in scripts and installed.get(path)? == helpers[path]
  }
  helpers.keys() |> sort |> collect()
}

## Attribute unpackaged files only when the complete overlay and individual guest bytes match.
export proc overlay_files(
  overlay: Path, expected: Str, installed: Map[Str], files: List[ClosureEntry],
) [fs, error] -> Result[List[ClosureEntry], Error] {
  return Ok(files) unless pm_generation.overlay_digest(overlay)? == expected
  var matched: Map[Bool] = {}
  for entry in fs.walk(overlay, hidden: true, gitignore: false) {
    continue unless entry.kind == "file"
    let path = "/" + entry.path.strip_prefix(overlay)?.display()
    if let Ok(digest) = installed.get(path) {
      matched[path] = hash.sha256(entry.path)?.hex() == digest
    }
  }
  collect {
    for file in files {
      if file.provider == null and file.kind != .Link and (matched.get(file.path) ?? false) {
        yield {...file, repository: "laputa-systems/laputa"}
      } else {
        yield file
      }
    }
  }
}

## Project every guest file, including unowned files and programs absent from the trace.
export pure closure_of(
  report: Report, artifacts: List[pm_types.GenerationArtifact], providers: List[Provider], migrations: List[Migration],
) -> Result[List[ClosureEntry], Error] {
  let packages = {[one.package_name]: one for one in artifacts}
  let languages = {[one.package]: one.language for one in providers}
  let targets = {[one.package]: one for one in migrations}
  var retired: Set[Path] = set.empty()
  for migration in migrations {
    for raw in migration.retired_native_paths ?? [] {
      let path = fp"{raw}"
      guard raw.starts_with("/") and path != p"/" and path.normalize().bytes() == path.bytes() and path not in retired else {
        fail f"invalid or duplicate retired native path: {raw}"
      }
      retired = retired.add(path)
    }
  }
  guard packages.len() == artifacts.len() and languages.len() == providers.len() and targets.len() == migrations.len() else {
    fail "duplicate package in generation or native census"
  }
  let ran = {[one.program]: one.package for one in report.executed}
  var rows: List[ClosureEntry] = []
  for file in report.installed |> sort-by .path {
    let name = file.package
    guard name == "" or name in packages else { fail f"{file.path}: {name} absent from generation" }
    let native = file.kind == .Executable or file.kind == .Library
    guard !native or fp"{file.path}" not in retired else { fail f"{file.path}: retired native file from {name}" }
    let target = targets.get(name)
    let language = if file.kind == .Script and file.path.ends_with(".xsh") { "XSH" } else if native {
      if let Ok(value) = languages.get(name) { value } else if let Ok(one) = target { one.language } else { null }
    } else { null }
    rows += [{
      path: file.path, kind: file.kind, provider: if name == "" { null } else { name },
      package_id: if let Ok(pkg) = packages.get(name) { pkg.package_id } else { null },
      artifact_key: if let Ok(pkg) = packages.get(name) { pkg.artifact_key } else { null },
      language,
      repository: if let Ok(one) = target { one.repository } else { null },
      replacement: if native and name in targets { targets.get(name)?.replacement } else { null },
      qualification: if file.path in ran and ran.get(file.path)? == name { .ExecutedHere } else { .PresentOnly },
    }]
  }
  rows
}

## Require the receipt that the guest actually read from the selected image.
export pure verify_receipt(record: Observed, expected: Str) -> Result[Unit, Error] {
  guard record.receipt_sha256 == expected else { fail "guest and image generation receipts differ" }
  let paths = [file.path for file in record.files if file.kind != .Link]
  let distinct = {[path]: true for path in paths}
  guard paths.len() == record.installed_sha256_by_path.len() and paths.len() == distinct.len() else {
    fail "guest file digests do not cover the installed files exactly once"
  }
  for path in paths {
    guard pm_digest.digest_is_sha256(record.installed_sha256_by_path.get(path)?) else { fail f"invalid installed digest for {path}" }
  }
}

## A retired native path must stay absent, even if another program disappeared too.
export pure native_additions(before: Report, after: Report) -> List[Str] {
  let previous = {[one.path]: one for one in before.installed}
  collect {
    for file in after.installed {
      continue unless file.kind == .Executable or file.kind == .Library
      if let Ok(old) = previous.get(file.path) {
        continue when old.kind == file.kind and old.package == file.package
      }
      yield f"new native {file.path} from {file.package}"
    }
  }
}
