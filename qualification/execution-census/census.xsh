##! Boot the published Workstation image under the kernel that traces execs, and compare what ran and what stayed with programs.json.
##!   xsh qualification/execution-census/census.xsh -- [--profile-name qemu-workstation] [--previous REPORT] [--probe] [--minutes 8]
##! It writes report.json and summary.txt to target/laputa/PROFILE/census and fails when the list does not explain the boot.
##! For qemu-workstation-station it also fails when wpa_supplicant, wpa_cli or wpa_passphrase is in the package graph, in the installed files or in the trace.
##! --previous also rejects new native paths or providers against an earlier report.json. --probe runs a program no package owns before the system starts, so the census must fail and name it.
use pm.cli as pm_cli
use pm.generation as pm_generation
use pm.plan_json as pm_plan_json
use system.build
use system.build_store
use system.container_build
use system.execution_census as census
use system.profile
use system.qemu
use system.types
use system.workstation_proof
use vmlib.vm

const DATA = "LAPUTA_CENSUS_DATA "
const END = "LAPUTA_CENSUS_END "
const STATION = "qemu-workstation-station"
const STATION_REPLACES = ["wpa_supplicant", "wpa_cli", "wpa_passphrase"]

type UsbStep = {name: Str, command: Str, arguments: Record}

const tracing = [
  "trace_event=sched:sched_process_exec,sched:sched_process_fork,sched:sched_process_exit",
  "trace_buf_size=16M",
]

proc record_of(console: Str, work: Path, receipt_sha256: Str) -> Result[census.Observed, Error] {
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
  let record = json.read(plain)?.require(census.Observed)?
  census.verify_receipt(record, receipt_sha256)?
  record
}

type Boot = {guest: vm.Guest, failures: List[Str], started: Int, deadline: Int}

proc await_marker(boot: Boot, marker: Str, label: Str) {
  match vm.watch(boot.guest, marker, boot.failures, boot.started, boot.deadline) {
    Ok(ready) => print f"{label}: {ready.elapsed_ms} ms after power-on"
    Err(problem) => fail f"no {marker}: {problem.message}; inspect {boot.guest.console_log}"
  }
}

# Boots the image and plugs a virtual USB sound card in and out when the guest asks for it. The disk is a snapshot, so the image stays as it is.
proc record_boot(config: vm.QemuConfig, counted: types.SystemProfile, outputs: build.ProfileOutputs, words: List[Str], proof: qemu.ProofDisk?, minutes: Int) {
  let argv = qemu.append_kernel_words(
    [
      @qemu.qemu_command_argv(config, counted, outputs, types.Test),
      "-audiodev", "none,id=usb0",
      "-device", "qemu-xhci,id=xhci",
    ],
    ["LAPUTA_GENERATION_ID=current", "LAPUTA_BOOT_SERIAL=1", @words].join(" "),
  ) |> qemu.with_proof_disk(_, config.target, proof)
  outputs.qmp_socket.remove()
  let guest = vm.start(config.qemu, argv, outputs.console_log, outputs.qemu_log)?
  defer vm.stop(guest)
  let started = time.monotonic()?
  let boot = {guest, failures: qemu.profile_failure_markers(counted), started, deadline: started + minutes * 60000000000}
  let steps: List[UsbStep] = [
    {name: "usb-insert", command: "device_add", arguments: {driver: "usb-audio", id: "headset", bus: "xhci.0", audiodev: "usb0"}},
    {name: "usb-remove", command: "device_del", arguments: {id: "headset"}},
  ]
  await_marker(boot, "as init process", "the kernel started the first program")
  for scenario in ["idle", "browser", "browser-close"] {
    await_marker(boot, f"LAPUTA_CENSUS_SCENARIO {scenario}", scenario)
  }
  for step in steps {
    await_marker(boot, f"LAPUTA_CENSUS_SCENARIO {step.name}", step.name)
    vm.qmp_run(outputs.qmp_socket, [.QmpExecute(step.command, json.encode(step.arguments)?, vm.QmpMutation)], 20000)
  }
  await_marker(boot, counted.proof.ready_marker, "end")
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

cli main(minutes = 8, probe = false, previous = "", profile_name: Str = "qemu-workstation") [fs, process, net, env, time, io, error] {
  guard minutes > 0 else { fail "--minutes must be positive" }
  let here = path.absolute(process.script_path()?)?.resolve()?.parent()
  let root = here.parent().parent()
  let known = json.read(fp"{here}/programs.json")?.require(List[census.Known])?
  let earlier = if previous == "" { null } else { json.read(fp"{previous}")?.require(census.Report)? }
  let declared = profile.load_system_profile(profile_name, fp"{root}/profiles")?
  let counted = {
    ...declared,
    proof.ready_marker: "LAPUTA_CENSUS_OK",
    proof.failure_marker: "LAPUTA_CENSUS_FAILED",
  }
  let config = vm.qemu_config(vm.host_target()?)?
  let image = build.outputs(fp"{root}/target/laputa/{profile_name}")
  let work = fp"{root}/target/laputa/{profile_name}/census"
  work.mkdir()
  let words = if probe { [@tracing, "LAPUTA_CENSUS_PROBE=1"] } else { tracing }
  guard let held = build_store.lease_path(image.disk)? else { fail "the census requires a published image" }
  defer { let _ = build_store.release_build(held) }
  let bundle = held.dir
  let outputs = {...build.outputs(work), disk: fp"{bundle}/disk.img", kernel: traced_kernel(root, config.target.arch, work)?}
  let agent = fp"{census.AGENT}"
  let prepared = workstation_proof.prepare(declared, root, work, [agent.name])?
  let proof = prepared.disk
  record_boot(config, counted, outputs, words, if let disk = proof { {...disk, init: census.AGENT} } else { null }, minutes)
  let receipt_file = fp"{bundle}/generation.json"
  let receipt = pm_generation.read_generation_receipt_file(receipt_file)?
  guard receipt.profile.name == declared.name else { fail "unexpected generation profile" }
  let plan = pm_plan_json.read(fp"{bundle}/build-plan.json")?
  let recipes = pm_generation.runtime_recipes(plan, receipt)?
  let table = json.read(fp"{root}/qualification/native-census/components.json")?
  let providers = json.get(table, ["providers"])?.require(List[census.Provider])?
  let observed = record_of(outputs.console_log.read_text()?, work, hash.sha256(receipt_file)?.hex())?
  let report = census.report_of(observed, bundle.name, [one.package for one in providers])?
  let migrations = json.get(table, ["workstation"])?.require(List[census.Migration])?
  var files = census.closure_of(report, receipt.artifacts, providers, migrations)?
  tempdir stage {
    let overlay = container_build.container_prepare_overlay(root, declared, stage)?
    files = census.overlay_files(overlay, receipt.profile.overlay_sha256, observed.installed_sha256_by_path, files)?
  }
  json.write(fp"{work}/closure.json", {
    format: "laputa-workstation-closure-1", image: bundle.name, generation: receipt.generation_sha256,
    overlay: receipt.profile.overlay_sha256, build_plan_sha256: plan.plan_sha256,
    installed_sha256_by_path: observed.installed_sha256_by_path,
    proof_paths: census.proof_paths(prepared.helpers, observed.installed_sha256_by_path, files)?,
    recipe_sha256_by_artifact: recipes, github_inputs_by_artifact: census.source_pins(root, receipt, recipes)?, files,
  })
  json.write(fp"{work}/report.json", report)
  let summary = census.summary_of(report, known)
  fp"{work}/summary.txt".write(summary)
  print $summary

  for program in census.unseen_of(report, known) { print f"listed but not seen in this boot: {program}" }
  if let before = earlier {
    for change in census.changes_of(before, report) { print f"changed: {change}" }
  }
  let additions = if let before = earlier { census.native_additions(before, report) } else { [] }
  let graph = [@[node.name for node in plan.nodes], @[one.package_name for one in receipt.artifacts]]
  let replaced = if profile_name == STATION { census.replaced_problems(report, graph, STATION_REPLACES) } else { [] }
  print f"wpa_supplicant, wpa_cli and wpa_passphrase: {replaced.len()} found among {graph.len()} packages, {report.installed.len()} installed files and {report.executed.len()} executions" when profile_name == STATION
  let problems = [@additions, @replaced, @census.problems_of(report, known), @census.file_client_problems(report)]
  for problem in problems { print f"CENSUS PROBLEM {problem}" }
  guard problems.is_empty() else { fail f"the execution census found {problems.len()} problems" }
  print f"execution census: ok, {known.len()} programs listed; {work}/report.json"
}
