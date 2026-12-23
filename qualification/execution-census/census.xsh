##! Boot the published Workstation image under the kernel that traces execs, and compare what ran and what stayed with programs.json.
##!   xsh qualification/execution-census/census.xsh -- [--previous REPORT] [--probe] [--minutes 8]
##! It writes report.json and summary.txt to target/laputa/qemu-workstation/census and fails when the list does not explain the boot.
##! --previous prints what changed since an earlier report.json. --probe runs a program no package owns before the system starts, so the census must fail and name it.
use pm.cli as pm_cli
use system.build
use system.execution_census as census
use system.profile
use system.qemu
use system.types
use vmlib.vm

const DATA = "LAPUTA_CENSUS_DATA "
const END = "LAPUTA_CENSUS_END "

let tracing = [
  f"init={census.AGENT}",
  "trace_event=sched:sched_process_exec,sched:sched_process_fork,sched:sched_process_exit",
  "trace_buf_size=16M",
]

proc record_of(console: Str, work: Path) -> Result[census.Observed, Error] {
  var pieces = []
  var ending = []
  for line in console.replace("\r", with: "").lines() {
    if line.starts_with(DATA) {
      let words = line.words()
      guard words.len() == 3 and words[1] == f"{pieces.len()}" else { fail f"piece {pieces.len()} of the record is damaged; run the census again" }
      pieces += [words[2]]
    }
    ending = line.words() when line.starts_with(END)
  }
  guard ending.len() == 3 and ending[1] == f"{pieces.len()}" else { fail "the guest's record is incomplete" }
  let data = pieces.join("").base64_decode()?
  guard data.sha256().hex() == ending[2] else { fail "the guest's record is damaged; run the census again" }
  let packed = fp"{work}/record.json.gz"
  let plain = fp"{work}/record.json"
  packed.write(data)
  compression.transform(source: packed, destination: plain, format: "gzip", decode: true, overwrite: true)
  json.read(plain)?.require()?
}

# The packages whose native components are listed for the native-code census.
proc described_packages(root: Path) -> Result[List[Str], Error] {
  let table = json.read(fp"{root}/qualification/native-census/components.json")?
  collect {
    for one in json.get(table, ["providers"])?.require(List[Record])? { yield json.get(one, ["package"])?.require(Str)? }
  }
}

# The kernel the image ships has no trace events, so the census boots the same release built with them.
proc traced_kernel(root: Path, arch: Str, work: Path) -> Result[Path, Error] {
  let composed = fp"{work}/kernel"
  composed.remove()
  pm_cli.pm_cli_root_compose({
    input: fp"{root}/.out/world/{arch}/plan.json", store: fp"{root}/.out/artifacts/{arch}", runtime_roots: ["linux-exec-trace"], output: composed,
  })
  fp"{composed}/boot/vmlinuz"
}

cli main(minutes = 8, probe = false, previous = "") [fs, process, net, env, time, io, error] {
  guard minutes > 0 else { fail "--minutes must be positive" }
  let here = path.absolute(process.script_path()?)?.resolve()?.parent()
  let root = here.parent().parent()
  let known = json.read(fp"{here}/programs.json")?.require(List[census.Known])?
  let earlier = if previous == "" { null } else { json.read(fp"{previous}")?.require(census.Report)? }
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  let counted = {
    ...declared,
    proof.cmdline_flag: "LAPUTA_WORKSTATION_CENSUS",
    proof.ready_marker: "LAPUTA_CENSUS_OK",
    proof.failure_marker: "LAPUTA_CENSUS_FAILED",
  }
  let config = vm.qemu_config(vm.host_target()?)?
  let image = build.outputs(fp"{root}/target/laputa/qemu-workstation")
  let work = fp"{root}/target/laputa/qemu-workstation/census"
  work.mkdir()
  let outputs = {...build.outputs(work), disk: image.disk, kernel: traced_kernel(root, config.target.arch, work)?}
  let words = if probe { [@tracing, "LAPUTA_CENSUS_PROBE=1"] } else { tracing }
  let _ = qemu.run_until_ready(config, counted, outputs, minutes * 60, extra_words: words)?
  let generation = image.disk.resolve()?.parent.name
  let report = census.report_of(record_of(outputs.console_log.read_text()?, work)?, generation, described_packages(root)?)?
  json.write(fp"{work}/report.json", report)
  let summary = census.summary_of(report, known)
  fp"{work}/summary.txt".write(summary)
  print $summary

  for program in census.unseen_of(report, known) { print f"listed but not seen in this boot: {program}" }
  if let before = earlier {
    for change in census.changes_of(before, report) { print f"changed: {change}" }
  }
  let problems = census.problems_of(report, known)
  for problem in problems { print f"CENSUS PROBLEM {problem}" }
  guard problems.is_empty() else { fail f"the execution census found {problems.len()} problems; {here}/programs.json must account for every program" }
  print f"execution census: ok, {known.len()} programs listed; {work}/report.json"
}
