##! Build pinned libdrm with the reference Meson/Ninja and with gluon, check that
##! both did the same work, and compare gluon's medians against the anchor.

## A rejected anchor or oracle observation, or a benchmark that cannot proceed.
export error LibdrmError = Invalid | Failed

## A timed step of one libdrm build.
export enum Phase: Str {
    Setup = "setup",
    Build = "build",
    Noop = "noop",
    Incremental = "incremental",
}

## The toolchain that ran a step.
export enum Runner: Str { Reference = "ref", Gluon = "gluon" }

## The judgement of one run against the anchor.
export enum Outcome: Str {
    WithinBudget = "within budget",
    Regression = "regression",
    Inconclusive = "inconclusive",
}

## One phase of an accepted anchor: median seconds and fractional tolerance.
export type Metric = {value: Float, tolerance: Float}

## An accepted gluon measurement, keyed by phase name.
export type Anchor = {commit: Str, host: Str, date: Str, metrics: Map[Metric]}

## An outcome and why it was reached.
export type Verdict = {outcome: Outcome, reason: Str}

## Commands Ninja ran in each build step.
export type Counts = {build: Int, noop: Int, incremental: Int}

## What one toolchain did: command counts and the files it built.
export type State = {counts: Counts, outputs: List[Str]}

type Options = {capture_anchor: Bool, tolerance: Str, help: Bool}

type Toolchain = {runner: Runner, meson: Str, ninja: Str}

type Observation = {nanoseconds: Int?, commands: Int}

type Sample = {runner: Runner, phase: Phase, nanoseconds: Int}

## Phases in the order each iteration runs and reports them.
export const PHASES: List[Phase] = [Setup, Build, Noop, Incremental]

const USAGE = "usage: libdrm.xsh [-h] [--capture-anchor] [--tolerance TOLERANCE]"

const ANCHOR_PATH = "tests/benchmarks/libdrm-anchor.json"

const CACHE = p"/home/josh/repos/laputa-systems/laputa/.cache/sources/sha256"

const MESON_OPTIONS = [
  "-Ddefault_library=shared",
  "-Dudev=false",
  "-Dtests=false",
  "-Dinstall-test-programs=false",
  "-Dman-pages=disabled",
  "-Dvalgrind=disabled",
  "-Dcairo-tests=disabled",
  "-Dintel=disabled",
  "-Dradeon=disabled",
  "-Damdgpu=disabled",
  "-Dnouveau=disabled",
  "-Dvmwgfx=disabled",
  "-Domap=disabled",
  "-Dexynos=disabled",
  "-Dfreedreno=disabled",
  "-Dtegra=disabled",
  "-Dvc4=disabled",
  "-Detnaviv=disabled",
]

## Identify the kernel, machine and userland that timings belong to.
export proc host_identity() -> Result[Str, Error] {
  let kernel = system.uname()?
  let userland = match system.os_release() {
    Ok(release) => f"-{release.id}-{release.version_id}",
    Err(is NotFound) => "",
    Err(error) => { return Err(error) },
  }
  f"{kernel.sysname}-{kernel.release}-{kernel.machine}{userland}"
}

## Read `tests/upstream/PINS` below the gluon root.
export proc pins(root: Path) -> Result[Map[Str], Error] {
  var found: Map[Str] = {}
  for line in fp"{root}/tests/upstream/PINS".lines()? {
    continue when line == "" or line.starts_with("#")
    let parts = line.trim().split("=", maxsplit: 1)
    return Err(LibdrmError.Invalid(f"invalid pin line: {line}")) when parts.len() != 2
    found[parts[0]] = parts[1]
  }

  found
}

proc members(value: Any, keys: List[Str], message: Str) -> Result[Map[Any]] {
  if let Ok(found) = value.require(Map[Any]) {
    var names = [key for {key, value: _} in found]
    let expected = keys |> sort
    return Err(LibdrmError.Invalid(message)) when names != expected
    found
  } else {
    Err(LibdrmError.Invalid(message))
  }
}

proc text_member(fields: Map[Any], key: Str) -> Result[Str] {
  if let Ok(text) = fields[key].require(Str) {
    if text == "" { Err(LibdrmError.Invalid("invalid anchor metadata")) } else { Ok(text) }
  } else {
    Err(LibdrmError.Invalid("invalid anchor metadata"))
  }
}

proc finite_member(fields: Map[Any], key: Str) -> Result[Float] {
  let number = match fields[key] {
    whole is Int => whole.float(),
    real is Float => real,
    else => { return Err(LibdrmError.Invalid("invalid anchor value or tolerance")) },
  }
  if number - number != 0.0 { return Err(LibdrmError.Invalid("invalid anchor value or tolerance")) }
  number
}

proc is_calendar_date(text: Str) -> Result[Bool] {
  guard regex.compile(r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$")?.matches(text) else { return false }
  let year = text.byte_slice(0, length: 4) as Int
  let month = text.byte_slice(5, length: 2) as Int
  let day = text.byte_slice(8, length: 2) as Int
  return false when year < 1 or month < 1 or month > 12 or day < 1
  let leap = year % 4 == 0 and (year % 100 != 0 or year % 400 == 0)
  let lengths = [31, if leap { 29 } else { 28 }, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31]
  day <= lengths[month - 1]
}

## Parse an anchor file, rejecting any missing, extra or out-of-range field.
export proc load_anchor(file: Path) -> Result[Anchor, Error] {
  let fields = members(json.read(file)?, ["commit", "host", "date", "metrics"], "invalid anchor metadata")?
  let commit = text_member(fields, "commit")?
  let host = text_member(fields, "host")?
  let date = text_member(fields, "date")?
  if ! is_calendar_date(date) { return Err(LibdrmError.Invalid(f"invalid anchor date: {date}")) }
  if ! regex.compile(r"^[0-9a-f]{40}$")?.matches(commit) { return Err(LibdrmError.Invalid("invalid anchor commit")) }
  let phase_names = [f"{phase}" for phase in PHASES]
  let entries = members(fields["metrics"], phase_names, "invalid anchor metrics")?
  var metrics: Map[Metric] = {}
  for name in phase_names {
    let metric = members(entries[name], ["value", "tolerance"], "invalid anchor value or tolerance")?
    let value = finite_member(metric, "value")?
    let tolerance = finite_member(metric, "tolerance")?
    if value <= 0.0 or tolerance < 0.0 { return Err(LibdrmError.Invalid("invalid anchor value or tolerance")) }
    metrics[name] = Metric(value:, tolerance:)
  }

  Anchor(commit:, host:, date:, metrics:)
}

## Judge medians in seconds, keyed by phase, against an accepted anchor.
export pure verdict(anchor: Anchor?, values: Map[Float], qualified: Bool, host: Str) -> Verdict {
  guard qualified else { return Verdict(Inconclusive, "perf-gate-ready reported busy or overlap") }
  return Verdict(Inconclusive, "anchor missing") when anchor == null
  return Verdict(Inconclusive, "anchor host differs") when anchor.host != host
  let regressions: List[Str] = collect {
    for phase in PHASES {
      let name = f"{phase}"
      let budget = anchor.metrics[name]
      yield name when values[name] > budget.value * (1.0 + budget.tolerance)
    }
  }
  if regressions.is_empty() {
    Verdict(WithinBudget, "all metrics within tolerance")
  } else {
    Verdict(Regression, regressions.join(", "))
  }
}

## Require equal command counts, real work, an idle no-op and equal output sets.
export proc check_oracle(reference: State, candidate: State) -> Result[Unit, Error] {
  let comparisons = [
    {phase: "build", expected: reference.counts.build, actual: candidate.counts.build},
    {phase: "noop", expected: reference.counts.noop, actual: candidate.counts.noop},
    {phase: "incremental", expected: reference.counts.incremental, actual: candidate.counts.incremental},
  ]
  for comparison in comparisons {
    guard comparison.expected == comparison.actual else {
      return Err(
        LibdrmError.Invalid(f"{comparison.phase} command count mismatch: {comparison.expected} != {comparison.actual}"),
      )
    }
  }

  if reference.counts.noop != 0 or reference.counts.build == 0 or reference.counts.incremental == 0 {
    return Err(LibdrmError.Invalid("unexpected command count"))
  }

  let library = rx"^libdrm\.so\.[0-9]+\.[0-9]+\.[0-9]+$"
  let built = reference.outputs |> any { |output| library.matches(fp"{output}".name()) }
  if ! built or reference.outputs != candidate.outputs {
    return Err(
      LibdrmError.Invalid(f"build outputs differ: {reference.outputs.join(", ")} != {candidate.outputs.join(", ")}"),
    )
  }
}

proc reference_tool(name: Str, expected: Str, candidate: Path) -> Result[Str] {
  let missing = f"missing distinct reference {name}"
  let program = if let Ok(found) = process.which(name) {
    found
  } else {
    return Err(LibdrmError.Failed(missing))
  }
  let built = candidate.read_bytes() ?? { return Err(LibdrmError.Failed(.message)) }
  if program.resolve()? == candidate.resolve()? or program.read_bytes()? == built {
    return Err(LibdrmError.Failed(missing))
  }

  let version = run.text $program "--version"
  if version.trim() != expected {
    return Err(LibdrmError.Failed(f"reference {name} version does not match {expected}"))
  }

  program.display()
}

proc source_archive(pin: Map[Str], work: Path) -> Result[Path] {
  let expected = pin.get("LIBDRM_SHA256")?
  let cached = fp"{CACHE}/{expected}"
  let tarball = fp"{work}/libdrm.tar.xz"
  if cached.is_file() ?? false {
    cached.copy(to: tarball, overwrite: true)
  } else {
    let _ = net.download({url: pin.get("LIBDRM_URL")?, dest: tarball, overwrite: true, fail_status: true})?
  }

  let digest = hash.sha256(tarball)?.hex()
  if digest != expected { return Err(LibdrmError.Invalid(f"libdrm SHA256 mismatch: {digest}")) }
  print f"libdrm SHA256 verified: {digest}"
  io.flush_stdout()
  tarball
}

proc gate(flags: List[Str]) -> Result[Bool] {
  let attempt = try run.capture --bytes perf-gate-ready @flags
  let out = attempt ?? { return Err(LibdrmError.Failed(f"perf-gate-ready: {.message}")) }
  out.status.ok
}

proc run_step(root: Path, command: List[Str]) -> Result[Observation] {
  let ready = gate([])?
  let start = time.monotonic()?
  let program = command[0]
  let arguments = command[1..]
  let out = cd (root) {
    env ({NINJA_STATUS: "[%f/%t] "}) {
      run.capture --text $program @arguments
    }?
  }?
  let finish = time.monotonic()?
  let after = gate(["-1"])?
  if ! out.status.ok {
    return Err(LibdrmError.Failed(f"{shlex.join(command)}: exit {out.status.shell_code()?}\n{out.stdout}{out.stderr}"))
  }

  let edge = rx"^\[[0-9]+/[0-9]+\]"
  let commands = [line for line in out.stdout.lines() + out.stderr.lines() if edge.matches(line)].len()
  let nanoseconds: Int? = if ready and after { finish - start } else { null }
  Observation(nanoseconds:, commands:)
}

proc build_outputs(build: Path) -> Result[List[Str]] {
  let library = rx"^libdrm\.so\.[0-9]+\.[0-9]+\.[0-9]+$"
  var found: List[Str] = [
    entry.path.relative_to(build).display()
    for entry in fs.walk(build, gitignore: false, hidden: true)?
    if (entry.name.ends_with(".o") or library.matches(entry.name)) and (entry.path.is_file() ?? false)
  ]
  found |> sort
}

pure in_seconds(nanoseconds: Int) -> Float {
  nanoseconds.float() / 1000000000.0
}

pure median_seconds(sorted_nanoseconds: List[Int]) -> Float {
  let middle = sorted_nanoseconds.len() / 2
  if sorted_nanoseconds.len() % 2 == 1 {
    in_seconds(sorted_nanoseconds[middle])
  } else {
    (in_seconds(sorted_nanoseconds[middle - 1]) + in_seconds(sorted_nanoseconds[middle])) / 2.0
  }
}

pure render_values(values: Map[Float]) -> Str {
  let parts = [f"'{phase}': {values[f"{phase}"]}" for phase in PHASES if f"{phase}" in values]
  "{" + parts.join(", ") + "}"
}

proc committed_anchor(root: Path) -> Result[Anchor?] {
  let file = fp"{root}/{ANCHOR_PATH}"
  return null unless file.exists()
  let committed = cd (root) { run.capture --bytes git show f"HEAD:{ANCHOR_PATH}" }?
  return null when ! committed.status.ok or committed.stdout != file.read_bytes()?
  load_anchor(file) ?? { return Err(LibdrmError.Invalid(f"{file}: {.message}")) }
}

proc benchmark(root: Path, capture_anchor: Bool, tolerance: Float) -> Result[Outcome] {
  let work = fp"{root}/.work/tmp/libdrm-bench"
  let pin = pins(root)?
  let gluon_meson = fp"{root}/target/release/meson"
  let gluon_ninja = fp"{root}/target/release/ninja"
  let reference_meson = reference_tool("meson", pin.get("MESON_VERSION")?, gluon_meson)?
  let reference_ninja = reference_tool("ninja", pin.get("NINJA_VERSION")?, gluon_ninja)?
  let tools = [
    Toolchain(runner: Reference, meson: reference_meson, ninja: reference_ninja),
    Toolchain(runner: Gluon, meson: gluon_meson.display(), ninja: gluon_ninja.display()),
  ]
  work.mkdir()
  let tarball = source_archive(pin, work)?
  let version = pin.get("LIBDRM_VERSION")?
  var qualified = true
  var last_counts: Counts = Counts(build: 0, noop: 0, incremental: 0)
  let samples: List[Sample] = collect {
    for iteration in range(3) {
      let order = if iteration % 2 == 0 { tools } else { [tools[1], tools[0]] }
      for tool in order {
        let directory = fp"{work}/{tool.runner}"
        directory.remove()
        directory.mkdir()
        archive.extract(tarball, directory, .Tar)
      }

      var counts: Map[Int] = {}
      for phase in PHASES {
        for tool in order {
          let directory = fp"{work}/{tool.runner}"
          let source = fp"{directory}/libdrm-{version}"
          let build = fp"{directory}/build"
          var command = [tool.ninja, "-C", build.display()]
          if phase == Setup {
            command = [tool.meson, "setup", build.display(), source.display(), @MESON_OPTIONS]
          } else if phase == Incremental {
            fp"{source}/xf86drm.c".touch(create: false)
          }

          let observed = run_step(root, command)?
          var shown = "discarded"
          if let nanoseconds = observed.nanoseconds {
            shown = f"{in_seconds(nanoseconds)}"
            yield Sample(runner: tool.runner, phase:, nanoseconds:)
          } else {
            qualified = false
          }

          counts[f"{tool.runner} {phase}"] = observed.commands
          print f"{iteration + 1} {tool.runner} {phase}: seconds={shown} commands={observed.commands}"
          io.flush_stdout()
        }
      }

      var states: Map[State] = {}
      for tool in order {
        let tallied = Counts(
          build: counts[f"{tool.runner} build"],
          noop: counts[f"{tool.runner} noop"],
          incremental: counts[f"{tool.runner} incremental"],
        )
        states[f"{tool.runner}"] = State(tallied, build_outputs(fp"{work}/{tool.runner}/build")?)
      }

      let expected = states["ref"]
      check_oracle(expected, states["gluon"])
      last_counts = expected.counts
      print f"oracle: matched outputs={expected.outputs.len()} counts={{'build': {last_counts.build}, 'noop': {last_counts.noop}, 'incremental': {last_counts.incremental}}}"
      io.flush_stdout()
    }
  }
  var gluon_medians: Map[Float] = {}
  for tool in tools {
    var medians: Map[Float] = {}
    for phase in PHASES {
      let values = [sample.nanoseconds for sample in samples if sample.runner == tool.runner and sample.phase == phase]
        |> sort
      if ! values.is_empty() { medians[f"{phase}"] = median_seconds(values) }
    }

    print f"{tool.runner} medians seconds: {render_values(medians)}"
    io.flush_stdout()
    if tool.runner == Gluon { gluon_medians = medians }
  }

  let host = host_identity()?
  if capture_anchor {
    guard qualified else { return Err(LibdrmError.Failed("cannot capture anchor: perf gate deferred")) }
    let changes = cd (root) { run.text git status "--porcelain" }?
    if changes != "" { return Err(LibdrmError.Failed("cannot capture anchor from dirty worktree")) }
    let commit = cd (root) { run.text git rev-parse HEAD }?
    var metrics: Map[Metric] = {[f"{phase}"]: Metric(value: gluon_medians[f"{phase}"], tolerance:) for phase in PHASES}
    let captured = Anchor(commit: commit.trim(), host:, date: time.format(time.now() * 1000000, "%Y-%m-%d")?, metrics:)
    fp"{root}/{ANCHOR_PATH}".write_atomic(json.encode(captured, pretty: true)? + "\n")
  }

  let judged = verdict(committed_anchor(root)?, gluon_medians, qualified, host)
  print f"verdict: {judged.outcome}: {judged.reason}"
  judged.outcome
}

proc usage_error(message: Str) {
  eprint $USAGE
  eprint f"libdrm.xsh: error: {message}"
  exit 2
}

proc main(...argv: List[Str]) {
  let parsed = cli.parse(
    argv,
    {
      gnu: {prog: "libdrm.xsh", status: 2},
      capture_anchor: {form: "--capture-anchor", default: false},
      tolerance: {form: "--tolerance TOLERANCE", default: "0.1"},
      help: {form: "-h --help", default: false, stop: true},
    },
  )?
  let options: Options = parsed
  if options.help {
    print $USAGE
    return
  }

  let tolerance = if let Ok(number) = options.tolerance.parse_float() {
    number
  } else {
    usage_error(f"argument --tolerance: invalid float value: '{options.tolerance}'")
    0.0
  }
  if tolerance - tolerance != 0.0 or tolerance < 0.0 { usage_error("tolerance must be finite and nonnegative") }
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  match benchmark(root, options.capture_anchor, tolerance) {
    Ok(outcome) => if outcome == Regression { exit 1 }
    Err(error) => {
      eprint f"libdrm benchmark: {error.message}"
      exit 1
    }
  }
}
