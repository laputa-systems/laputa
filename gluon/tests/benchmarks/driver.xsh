##! Select, preflight and run gluon benchmark workloads.

use libdrm

enum Tier: Str {
    Edit = "Edit",
    Change = "Change",
    Scenario = "Scenario",
    Full = "Full",
}

enum Action { Run, Check, Listing }

type Workload = {name: Str, tier: Tier, area: Str, command: List[Str], purpose: Str}

type Options = {
  tier: Str,
  name: List[Str],
  area: List[Str],
  skip: List[Str],
  dry_run: Bool,
  help: Bool,
  actions: List[Str],
}

type Selection = {action: Action, tier: Tier, names: List[Str], areas: List[Str], skips: List[Str], dry_run: Bool}

type Finished = {summary: Str, ok: Bool}

const USAGE = "usage: driver.xsh [-h] [--tier {Edit,Change,Scenario,Full}] [--name NAME] [--area AREA] [--skip SKIP] [--dry-run] {run,check,list}"

const COMPONENTS = ["engine", "graph", "state", "meson", "ninja"]

pure rank(tier: Tier) -> Int {
  match tier {
    Edit => 0
    Change => 1
    Scenario => 2
    Full => 3
  }
}

pure workloads(xsht: Str) -> List[Workload] {
  let controls = [
    Workload(
      name: "controls",
      tier: Edit,
      area: "harness",
      command: [
        xsht,
        "test",
        "tests/benchmarks",
      ],
      purpose: "selection and preflight controls",
    ),
  ]
  let components = [
    Workload(
      name: component,
      tier: Change,
      area: component,
      command: ["cargo", "bench", "--locked", "-p", component, "--bench", component],
      purpose: "synthetic component measurements",
    )
    for component in COMPONENTS
  ]
  let wider = [
    Workload(
      name: "cli-corpus",
      tier: Scenario,
      area: "cli",
      command: [
        "bash",
        "tests/benchmarks/run.sh",
      ],
      purpose: "setup and incremental corpus",
    ),
    Workload(
      name: "all-components",
      tier: Full,
      area: "components",
      command: [
        "cargo",
        "bench",
        "--locked",
        "--workspace",
      ],
      purpose: "all component benchmarks",
    ),
  ]
  controls + components + wider
}

proc usage_error(message: Str) {
  eprint $USAGE
  eprint f"driver.xsh: error: {message}"
  exit 2
}

pure exclusion(workload: Workload, ceiling: Tier) -> Str {
  let reason = if rank(workload.tier) > rank(ceiling) { "tier ceiling" } else { "selector or skip" }
  f"excluded {workload.name}: {reason}"
}

proc parse_selection(argv: List[Str]) -> Result[Selection?] {
  let parsed = cli.parse(
    argv,
    {
      gnu: {prog: "driver.xsh", status: 2},
      tier: {form: "--tier TIER", default: "Change"},
      name: {form: "--name NAME", repeated: true},
      area: {form: "--area AREA", repeated: true},
      skip: {form: "--skip SKIP", repeated: true},
      dry_run: {form: "--dry-run", default: false},
      help: {form: "-h --help", default: false, stop: true},
      actions: {form: "...ACTION"},
    },
  )?
  let options: Options = parsed
  return null when options.help
  let tier: Tier = match options.tier {
    "Edit" => Edit,
    "Change" => Change,
    "Scenario" => Scenario,
    "Full" => Full,
    else => {
      usage_error(f"argument --tier: invalid choice: '{options.tier}'")
      Change
    },
  }
  if options.actions.len() != 1 { usage_error("exactly one action is required: run, check or list") }
  let action: Action = match options.actions[0] {
    "run" => Run,
    "check" => Check,
    "list" => Listing,
    else => {
      usage_error(f"argument action: invalid choice: '{options.actions[0]}'")
      Listing
    },
  }
  Selection(action:, tier:, names: options.name, areas: options.area, skips: options.skip, dry_run: options.dry_run)
}

proc run_workload(root: Path, workload: Workload, run_dir: Path, scratch: Path) -> Result[Finished] {
  let log = fp"{run_dir}/{workload.name}.log"
  log.write("")
  let start = time.monotonic()?
  let plan = process.command_argv(
    workload.command[0],
    workload.command,
    cwd: root,
    env: {PYTHONDONTWRITEBYTECODE: "1", TMPDIR: scratch},
    stdout: log,
    stderr: log,
    stdout_append: true,
    stderr_append: true,
  )
  let status = process.run(plan)?
  let seconds = (time.monotonic()? - start).float() / 1000000000.0
  let code = if status.signaled() { 0 - status.signal_number()? } else { status.exit_code()? }
  {
    summary: f"{workload.name}: exit={code} duration={seconds.format(precision: 2)}s log={workload.name}.log",
    ok: status.ok,
  }
}

proc drive(root: Path, selection: Selection) -> Result[Int] {
  let all = workloads(env.get_or("XSHT", "xsht")?)
  if selection.action == Listing {
    for workload in all {
      print f"{workload.name}: {workload.tier} area={workload.area} {workload.purpose}; {shlex.join(workload.command)}"
    }

    return 0
  }

  let names = [workload.name for workload in all]
  let areas = [workload.area for workload in all]
  let checks = [
    {label: "name", values: selection.names, valid: names},
    {label: "skip", values: selection.skips, valid: names},
    {label: "area", values: selection.areas, valid: areas},
  ]
  for check in checks {
    for value in check.values {
      if value not in check.valid { usage_error(f"unknown {check.label}: {value}") }
    }
  }

  let chosen = [
    workload
    for workload in all
    if rank(workload.tier) <= rank(selection.tier) and (selection.names.is_empty() or workload.name in selection.names) and (selection.areas.is_empty() or workload.area in selection.areas) and workload.name not in selection.skips
  ]
  if chosen.is_empty() { usage_error("selection matches no workloads") }
  let chosen_names = [workload.name for workload in chosen]
  let excluded = [exclusion(workload, selection.tier) for workload in all if workload.name not in chosen_names]
  for line in excluded { print $line }
  if selection.dry_run {
    for workload in chosen {
      print f"{workload.name}: {shlex.join(workload.command)}"
    }

    return 0
  }

  var errors = []
  for workload in chosen {
    if let Err(_) = process.which(workload.command[0]) {
      errors += [f"{workload.name}: missing {workload.command[0]}; install it and retry"]
    }
  }

  let disk = fs.statvfs(root)?
  if disk.blocks_available * disk.fragment_size < 1073741824 {
    errors += ["selected workloads: less than 1 GiB free; free disk space and retry"]
  }

  if ! errors.is_empty() {
    eprint errors.join("\n")
    return 1
  }

  print "preflight: selected tools available; cargo rebuilds its own artifacts; host timing validity and leftover processes are not checked"
  return 0 when selection.action == Check
  if "all-components" in chosen_names and selection.tier != Full { usage_error("Full requires explicit --tier Full") }
  let run_dir = fp"""{root}/.work/bench/{time.format(time.now() * 1000000, "%Y%m%d-%H%M%S-%6N")?}"""
  run_dir.mkdir()
  let scratch = fp"{root}/.work/tmp"
  scratch.mkdir()
  let commit = cd (root) { run.text git rev-parse HEAD }?
  let changes = cd (root) { run.bytes git status "--porcelain" }?
  let dirty = if changes.is_empty() { "False" } else { "True" }
  var summary = [
    f"host: {libdrm.host_identity()?}",
    f"commit: {commit.trim()}",
    f"dirty: {dirty}",
    "timing: inconclusive; no qualified pre/post host gate; completion is not a performance verdict",
  ]
  summary += excluded
  var failed = false
  for workload in chosen {
    let outcome = run_workload(root, workload, run_dir, scratch)?
    summary += [outcome.summary]
    if ! outcome.ok { failed = true }
  }

  fp"{run_dir}/summary.txt".write_lines(summary)
  print summary.join("\n")
  print f"run directory: {run_dir}"
  if failed { 1 } else { 0 }
}

proc main(...argv: List[Str]) {
  if let selection = parse_selection(argv)? {
    let root = process.script_path()?.resolve()?.parent().parent().parent()
    exit drive(root, selection)?
  } else {
    print $USAGE
  }
}
