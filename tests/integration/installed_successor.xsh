##! Installed-successor drill: an installed Developer system builds the system that replaces it, runs it, and comes back.
##! On copies of the disk installer-qemu-test leaves for INSTALLER_PROFILE=PROFILE, an unprivileged user clones
##! Laputa and XSH, changes one line of XSH, builds the seed and the affected packages, and composes a complete profile
##! bundle with the installed tools. laputa-generation activates it. The successor is verified, confirmed, builds
##! packages itself and rolls back. A second successor whose health check fails then falls back by itself.
##!   xsh tests/integration/installed_successor.xsh -- --installed DISK [--profile qemu-developer] [--user probe] [--laputa-ref REF] [--memory 5500M] [--cpus 4] [--jobs 1]
##! PROFILE is qemu-developer, or qemu-workstation with --user laputa; its desktop then has to run after every activation.
##! The guest gets one disk besides its own: the unchanged artifacts of this checkout's store, read-only and listed with
##! their digests. Every boot continues the machine the boot before it left, on an overlay of its disk with a copy of its
##! firmware variables. --keep leaves them in place, and --from LABEL then continues an earlier run at that boot.
use seed.bootstrap_inputs
use seed.xsh_seed
use system.build
use system.docker
use system.installed_boot
use system.installed_generation_proof
use system.installer_disk
use system.profile as system_profile
use system.qemu
use vmlib.vm

const FAILURES = ["LAPUTA_STATE_RESCUE", "LAPUTA_STATE_PROOF_FAILED", "LAPUTA_GENERATION_PROOF_FAILED", "LAPUTA_GENERATION_ERROR", "Kernel panic", "Uncaught panic"]
# The guest prints this after it has synced the disk.
const STAGE_FAILED = "LAPUTA_DEVELOPER_FAILED"

# How a boot of the drill has to end.
enum Ending { Completes, FailsHealth, FallsBack }

type Boot = {label: Str, stages: List[Str], operations: List[Str], ending: Ending}

# What the stage script in the guest is given.
type Request = {laputa_url: Str, laputa: Str, xsh_url: Str, xsh: Str, inputs: Str, inputs_sha256: Str, jobs: Int}

type Drill = {plan: installed_boot.InstalledBootPlan, inputs: Path, user: Str, token: Str}

const BOOTS: List[Boot] = [
  {label: "seed", stages: ["seed"], operations: [], ending: Completes},
  {label: "build", stages: ["build"], operations: ["activate"], ending: Completes},
  {label: "successor", stages: ["health"], operations: ["confirm"], ending: Completes},
  {label: "rebuild", stages: ["health", "rebuild"], operations: ["rollback"], ending: Completes},
  {label: "rolled-back", stages: ["restored", "break"], operations: ["confirm", "activate"], ending: Completes},
  {label: "broken", stages: ["health"], operations: ["confirm"], ending: FailsHealth},
  {label: "fallback", stages: ["restored"], operations: ["status"], ending: FallsBack},
]

proc repository_root() -> Result[Path, Error] {
  path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
}

# The disk the guest reads its declared inputs, the stage script and its parameters from.
proc write_inputs_disk(root: Path, work: Path, profile_name: Str, request: Request) [fs, process, error] -> Result[Path, Error] {
  let staging = fp"{work}/inputs"
  let raw = fp"{work}/inputs.ext4"
  let output = fp"{work}/inputs.qcow2"
  let store = docker.artifact_store_root(root, "x86_64")
  let plan = build.outputs(fp"{root}/target/laputa/{profile_name}").build_plan
  let sha256 = bootstrap_inputs.export_bootstrap_inputs(plan, store, staging, ["xsh"])?
  defer staging.remove()
  let _ = fs.copy_file(fp"{root}/tests/integration/fixtures/successor_guest.xsh", fp"{staging}/successor.xsh")?
  json.write(fp"{staging}/request.json", {...request, inputs_sha256: sha256})
  var size = 0
  for entry in fs.walk(staging)? {
    size += entry.path.metadata()?.size when entry.kind == "file"
  }
  let formatter = process.which("mkfs.ext4") ?? p"/sbin/mkfs.ext4"
  run $formatter "-q" "-F" "-d" $staging $raw f"{size / 1MiB + size / 20MiB + 64}M"
  installer_disk.installer_disk_qcow2_from_raw(raw, output)
  raw.remove()
  print f"installed successor: inputs {sha256} {size} bytes"
  output
}

proc print_markers(console: Str) {
  for line in console.lines() {
    print $line when line.starts_with("LAPUTA_SUCCESSOR_") or line.starts_with("LAPUTA_GENERATION_") or line.starts_with("LAPUTA_STATE_PROOF_")
  }
}

# Continue the machine of the disk BEFORE, its firmware variables included, on the new overlay DISK.
proc continue_machine(before: Path, disk: Path) [fs, process, error] -> Result[Unit, Error] {
  let variables = installed_boot.variable_store(before)
  let store = installed_boot.variable_store(disk)
  disk.remove()
  store.remove()
  vm.overlay(before, disk)
  installer_disk.installer_disk_copy_vars(variables, store) when variables.exists()?
}

# Boot DISK once and return the generation that ran.
proc run_boot(drill: Drill, disk: Path, boot: Boot) [fs, process, net, time, error] -> Result[Str, Error] {
  let state = if boot.label == BOOTS[0].label { "WRITE" } else { "CHECK" }
  let words = [
    f"LAPUTA_DEVELOPER_USER={drill.user}",
    f"LAPUTA_SUCCESSOR={boot.stages.join(",")}",
    f"LAPUTA_SUCCESSOR_THEN={boot.operations.join(",")}",
    f"LAPUTA_STATE_PROOF_{state}={drill.token}",
    "LAPUTA_GENERATION_PROOF=report",
  ]
  let running = installed_boot.start_boot(drill.plan, boot.label, disk, qemu.Qcow2Overlay, words, qemu.ExtraDisk("inputs", drill.inputs))?
  defer vm.stop(running.guest)
  let elapsed = match boot.ending {
    FailsHealth => {
      let _ = installed_boot.await_marker(running, f"LAPUTA_STATE_PROOF_FOUND {drill.token}", FAILURES)?
      installed_boot.await_marker(running, f"{STAGE_FAILED} successor stage health failed", [@FAILURES, "LAPUTA_SUCCESSOR_OK"])?
    }
    Completes | FallsBack => {
      let kept = if state == "WRITE" { "WRITTEN" } else { "FOUND" }
      let _ = installed_boot.await_marker(running, f"LAPUTA_STATE_PROOF_{kept} {drill.token}", [@FAILURES, STAGE_FAILED])?
      installed_boot.await_marker(running, "LAPUTA_SUCCESSOR_OK", [@FAILURES, STAGE_FAILED])?
    }
  }
  if vm.wait_exit(running.guest, running.deadline) is Err(_) {
    return Err(installed_boot.fail_boot(running, "the guest did not shut down"))
  }

  let console = installed_boot.boot_console(running)?
  print f"installed successor: boot {boot.label} {elapsed} ms"
  print_markers(console)
  let generation = installed_generation_proof.running_generation(console)?.generation
  let fell_back = f"LAPUTA_GENERATION_FELL_BACK {generation}" in console
  guard fell_back == (boot.ending == FallsBack) else { fail f"boot {boot.label} ran {generation}, and early boot {if fell_back { "fell" } else { "did not fall" }} back to it" }
  generation
}

proc require_sequence(ran: Map[Str]) {
  let original = ran["build"]
  let successor = ran["successor"]
  let broken = ran["broken"]
  guard successor != original and broken != original and broken != successor else { fail "a successor did not run as another generation" }
  let expected: Map[Str] = {
    seed: original,
    build: original,
    successor,
    rebuild: successor,
    "rolled-back": original,
    broken,
    fallback: original,
  }
  guard ran == expected else { fail f"the disk ran other generations than expected: {json.encode(ran)?}" }
}

cli main(
  installed = "",
  profile = "qemu-developer",
  laputa_ref = "",
  xsh_rev = "",
  laputa_url = "https://github.com/laputa-systems/laputa",
  xsh_url = "https://github.com/laputa-systems/xsh",
  user = "probe",
  memory = "5500M",
  cpus = 4,
  jobs = 1,
  minutes = 240,
  from = "seed",
  keep = false,
) [fs, process, net, env, time, error] {
  let root = repository_root()?
  let work = fp"{root}/target/laputa-installer-x86_64-qemu/installed-successor"
  let base = fp"{work}/installed.qcow2"
  let progress = fp"{work}/progress.json"
  let config = vm.qemu_config(vm.host_target()?)?
  let declared = system_profile.load_system_profile(profile, fp"{root}/profiles")?
  let plan = {
    config,
    # The desktop's own proof would run beside the drill. No program answers to this flag.
    profile: {...declared, qemu_memory: memory, qemu_smp: cpus, proof: {...declared.proof, cmdline_flag: "LAPUTA_NO_PROFILE_PROOF"}},
    kernel_boot: qemu.Firmware(vm.firmware(config)?),
    kernel: build.outputs(fp"{root}/target/laputa/{profile}").kernel,
    work,
    root_words: [],
    timeout_seconds: minutes * 60,
    proof_disk: null,
  }
  var token = random.bytes(8)?.hex()
  var ran: Map[Str] = {}
  if from == BOOTS[0].label {
    guard installed != "" else { fail "--installed DISK is required" }
    work.remove()
    work.mkdir(parents: true)
    installer_disk.installer_disk_qcow2_from_raw(path.absolute(fp"{installed}")?, base)
  } else {
    let earlier = json.read(progress)?.require(Record)?
    token = earlier.get("token")?.require(Str)?
    ran = earlier.get("ran")?.require(Map[Str])?
  }

  let first = [index for index in range(BOOTS.len()) if BOOTS[index].label == from]
  guard first.len() == 1 else { fail f"no boot is labelled {from}" }
  let inputs = write_inputs_disk(root, work, profile, {
    laputa_url,
    laputa: if laputa_ref == "" { (run.text git "-C" $root rev-parse HEAD).trim() } else { xsh_seed.developer_revision(laputa_ref)? },
    xsh_url,
    xsh: if xsh_rev == "" { xsh_seed.locked_xsh_commit(root)? } else { xsh_seed.developer_revision(xsh_rev)? },
    inputs: "/run/laputa-inputs",
    inputs_sha256: "",
    jobs,
  })?
  let drill = Drill(plan:, inputs:, user:, token:)
  var before = if first[0] == 0 { base } else { fp"{work}/{BOOTS[first[0] - 1].label}.qcow2" }
  for boot in BOOTS[first[0]..] {
    let disk = fp"{work}/{boot.label}.qcow2"
    continue_machine(before, disk)
    ran[boot.label] = run_boot(drill, disk, boot)?
    json.write(progress, {token, ran})
    before = disk
  }

  require_sequence(ran)
  work.remove() unless keep
  print "installed successor: ok"
}
