##! What an unprivileged user of an installed Developer system does to build its successor. The drill in
##! tests/integration/installed_successor.xsh puts this file on the inputs disk, and guest/qemu-developer-proof.xsh runs
##! it as that user, once per stage and boot. Everything it leaves is in ~/successor, on the state partition.
##!   seed      clone Laputa and XSH, change one line of XSH and build the seed
##!   build     admit the inputs, refuse to build without one of them, and compose the successor
##!   health    the running system is that successor: receipt, runners, the changed line and an ordinary lookup
##!   rebuild   build a C, a Rust, two XSH packages and the kernel again on the successor and get the same bundle
##!   restored  the running system is the one the first build ran on
##!   break     change one line of the baselayout package so that health fails, and compose that

const GIT = "/usr/bin/git"
const ARCH = "x86_64"
const RUST_BIN = "/usr/lib/rust-nightly/bin"
# The flags seed/native_seed.xsh builds the seed with.
const STATIC_MUSL = "-C target-feature=+crt-static -C link-arg=-Wl,-u,sscanf -C link-arg=-Wl,-u,strtol -C link-arg=-Wl,--defsym=__isoc23_sscanf=sscanf -C link-arg=-Wl,--defsym=__isoc23_strtol=strtol"
const RUNNERS = ["xsh", "xshi", "xsht"]
const CHANGED_VERSION = "self-built"
const REBUILT = ["epsh", "laputa-efi-stub", "baselayout", "xsh", "linux"]
const RECIPE_TOOLS = ["cmake", "gluon", "pkgconf", "pkg-config", "m4", "flex", "bison"]
const RUNNER_TESTS = ["test_printf_long_double", "test_seq_arbitrary_precision_and_hex"]
const NEVER_BUILT = "e2fsprogs"
const receipt_path = p"/run/laputa-running-generation.json"
const DESKTOP_PROFILE = "qemu-workstation"
# How the session starts the compositor.
const COMPOSITOR = "tinyland --seat"

type Request = {laputa_url: Str, laputa: Str, xsh_url: Str, xsh: Str, inputs: Str, inputs_sha256: Str, jobs: Int}

# What a stage has to find again after a reboot.
type Recorded = {generation: Str, xsh_head: Str, laputa_head: Str, runners: Map[Str]}

proc say(text: Str) {
  p"/dev/console".write(f"LAPUTA_SUCCESSOR_{text}\n")
}

proc available_kib() -> Result[Int, Error] {
  for line in p"/proc/meminfo".lines()? {
    return line.fields()[1] as Int when line.starts_with("MemAvailable:")
  }

  fail "/proc/meminfo has no MemAvailable"
}

# The successor is built for the profile the running generation has.
proc profile_name() -> Result[Str, Error] {
  json.read(receipt_path)?.require(Record)?.get("profile")?.require(Str)
}

pure base(home: Path) -> Path {
  fp"{home}/successor"
}

proc attempt(home: Path, name: Str, directory: Path, argv: List[Str]) [fs, process, time, error] -> Result[Bool, Error] {
  let log = fp"{base(home)}/logs/{name}.log"
  log.parent.mkdir(parents: true)
  log.remove()
  let environment = {
    HOME: f"{home}",
    TMPDIR: f"{base(home)}/tmp",
    PATH: "/usr/bin",
    LANG: "C",
    TZ: "UTC",
    XSH_MODULE_PATH: f"{base(home)}/laputa",
    CARGO_HTTP_CAINFO: "/etc/ssl/cert.pem",
    GIT_TERMINAL_PROMPT: "0",
    GIT_CONFIG_NOSYSTEM: "1",
  }
  let started = time.monotonic()?
  let child = spawn process.command_argv(argv[0], argv, cwd: directory, env: environment, stdout: log, stderr: log, stdout_append: true, stderr_append: true)?
  defer child.cancel(signal: "TERM", kill_after: 5s)
  var reported = started
  var lowest = available_kib()?
  loop {
    let done = process.wait_timeout([child], timeout: 1s)?
    let now = time.monotonic()?
    let available = available_kib()?
    lowest = available when available < lowest
    if done != null {
      say(f"STEP {name} ok={done.status.ok} elapsed_ms={(now - started) / 1000000} min_available_kib={lowest}")
      return done.status.ok
    }

    if now - reported >= 120000000000 {
      say(f"PROGRESS {name} elapsed_ms={(now - started) / 1000000}")
      reported = now
    }
  }
}

proc step(home: Path, name: Str, directory: Path, argv: List[Str]) [fs, process, time, error] -> Result[Unit, Error] {
  return when attempt(home, name, directory, argv)?
  say_log(home, name)
  fail f"step {name} failed"
}

proc say_log(home: Path, name: Str) {
  let lines = fp"{base(home)}/logs/{name}.log".read_text()?.lines()
  let from = if lines.len() > 60 { lines.len() - 60 } else { 0 }
  for line in lines[from..] {
    say(f"LOG {line}")
  }
}

proc git_text(checkout: Path, argv: List[Str]) -> Result[Str, Error] {
  let output = run.text $GIT "-C" $checkout @argv
  output.trim()
}

proc clone(home: Path, name: Str, url: Str, revision: Str) [fs, process, time, error] -> Result[Unit, Error] {
  let checkout = fp"{base(home)}/{name}"
  checkout.mkdir()
  step(home, f"{name}-init", checkout, [GIT, "init", "--quiet"])
  step(home, f"{name}-fetch", checkout, [GIT, "fetch", "--quiet", "--depth", "1", "--no-tags", url, revision])
  step(home, f"{name}-checkout", checkout, [GIT, "checkout", "--quiet", "--detach", "FETCH_HEAD"])
  say(f"CLONE {name} {git_text(checkout, ["rev-parse", "HEAD"])?}")
}

# Change one line of a tracked file and commit it.
proc change_line(home: Path, checkout: Path, relative: Str, before: Str, after: Str) [fs, process, time, error] -> Result[Unit, Error] {
  let file = fp"{checkout}/{relative}"
  let lines = file.read_text()?.split("\n")
  let found = [line for line in lines if line == before]
  guard found.len() == 1 else { fail f"{file} has {found.len()} lines to change, not one" }
  file.write([if line == before { after } else { line } for line in lines].join("\n"))
  step(home, "commit", checkout, [GIT, "-c", "user.name=Laputa", "-c", "user.email=user@localhost", "commit", "--quiet", "--all", "--message", f"change {relative}"])
  let stat = git_text(checkout, ["show", "--numstat", "--format=", "HEAD"])?
  guard stat == f"1\t1\t{relative}" else { fail f"the change is not one line: {stat}" }
  say(f"CHANGED {relative} {git_text(checkout, ["rev-parse", "HEAD"])?}")
}

# The pinned Buildlib modules the PM uses come from the installed buildlib package.
proc install_build_modules(laputa: Path) {
  fp"{laputa}/vmlib".mkdir()
  for line in fp"{laputa}/ci/vm-module.lock".lines()? {
    let fields = line.fields()
    continue unless fields.len() == 3 and fields[0] == "module"
    let source = fp"/usr/lib/buildlib/{fields[1]}"
    guard hash.sha256(source)?.hex() == fields[2] else { fail f"the installed {source} is not the one ci/vm-module.lock pins" }
    let _ = fs.copy_file(source, fp"{laputa}/vmlib/{fields[1]}", overwrite: true)?
  }
}

proc laputa_build(jobs: Int) -> Result[List[Str], Error] {
  ["/usr/bin/xsh", "laputa.xsh", "--", "build", profile_name()?, "--native", "--jobs", f"{jobs}"]
}

proc outputs(home: Path) -> Result[Path, Error] {
  fp"{base(home)}/laputa/target/laputa/{profile_name()?}"
}

pure artifact(home: Path, key: Str) -> Path {
  fp"{base(home)}/laputa/.out/artifacts/{ARCH}/v2/sha256/{key}"
}

proc generation_of(receipt: Path) -> Result[Str, Error] {
  json.read(receipt)?.require(Record)?.get("generation_sha256")?.require(Str)
}

proc runner_digests(directory: Path) -> Result[Map[Str], Error] {
  {name: hash.sha256(fp"{directory}/{name}")?.hex() for name in RUNNERS}
}

proc planned(home: Path, name: Str, field: Str) -> Result[Str, Error] {
  let nodes = json.read(fp"{outputs(home)?}/build-plan.json")?.require(Record)?.get("nodes")?.require(List[Record])?
  for node in nodes {
    return node.get(field)?.require(Str) when node.get("name")?.require(Str)? == name
  }

  fail f"the build plan has no {name}"
}

proc planned_key(home: Path, name: Str) -> Result[Str, Error] {
  planned(home, name, "artifact_key")
}

# A static package enters a root only from a recipe pm/root.xsh lists. The seed is an input of the xsh recipe, so the
# person who changed XSH lists the new one.
proc approve_runner(home: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  let listed = [line for line in fp"{laputa}/pm/root.xsh".read_text()?.split("\n  \"xsh-")[1].lines() if line.trim().starts_with(f"{ARCH}: ")]
  change_line(home, laputa, "pm/root.xsh", listed[0], f"      {ARCH}: \"{planned(home, "xsh", "recipe_sha256")?}\",")
}

proc record(home: Path, name: Str) [fs, process, error] -> Result[Unit, Error] {
  let value = Recorded(
    generation: generation_of(fp"{outputs(home)?}/current/generation.json")?,
    xsh_head: git_text(fp"{base(home)}/xsh", ["rev-parse", "HEAD"])?,
    laputa_head: git_text(fp"{base(home)}/laputa", ["rev-parse", "HEAD"])?,
    runners: runner_digests(fp"{base(home)}/laputa/.out/seed/{ARCH}")?,
  )
  json.write(fp"{base(home)}/{name}.json", value)
  say(f"BUNDLE {name} {value.generation}")
}

proc recorded(home: Path, name: Str) -> Result[Recorded, Error] {
  json.read(fp"{base(home)}/{name}.json")?.require(Recorded)
}

# The build has to stop at an absent input: its view has no network, and nothing on this system stands in for the store.
proc require_missing_input_fails(home: Path, jobs: Int) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  step(home, "plan", laputa, ["/usr/bin/xsh", "laputa.xsh", "--", "plan", profile_name()?, "--native"])
  let present = artifact(home, planned_key(home, NEVER_BUILT)?)
  let absent = fp"{base(home)}/absent"
  present.rename(to: absent)
  let built = attempt(home, "build-without-input", laputa, laputa_build(jobs)?)?
  absent.rename(to: present)
  guard ! built else { fail f"the profile was built without the {NEVER_BUILT} artifact" }
  guard ! fp"{outputs(home)?}/current".exists()? else { fail "a failed build published a bundle" }
  let reason = [line for line in fp"{base(home)}/logs/build-without-input.log".lines()? if "is not in the source cache" in line]
  if reason.is_empty() {
    say_log(home, "build-without-input")
    fail f"the build without {NEVER_BUILT} did not fail for its missing source"
  }

  say(f"MISSING_INPUT refused {reason[0]}")
}

proc seed(home: Path, request: Request) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  let xsh = fp"{base(home)}/xsh"
  clone(home, "laputa", request.laputa_url, request.laputa)
  clone(home, "xsh", request.xsh_url, request.xsh)
  install_build_modules(laputa)
  change_line(home, xsh, "src/version.rs", "        None => format!(\"{program} {version}\"),", f"        None => format!(\"{{program}} {{version}} {CHANGED_VERSION}\"),")
  let options = ["--arch", ARCH, "--xsh-root", f"{xsh}", "--jobs", f"{request.jobs}", "--native"]
  step(home, "seed-fetch", laputa, ["/usr/bin/xsh", "seed/seed.xsh", "--", "fetch", @options])
  step(home, "seed-build", laputa, ["/usr/bin/xsh", "seed/seed.xsh", "--", "build", @options])
}

proc build(home: Path, request: Request) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  step(home, "inputs", laputa, ["/usr/bin/xsh", "seed/inputs.xsh", "--", "admit", ARCH, request.inputs, request.inputs_sha256])
  require_missing_input_fails(home, request.jobs)
  approve_runner(home)
  step(home, "build", laputa, laputa_build(request.jobs)?)
  json.write(fp"{base(home)}/original-runners.json", runner_digests(p"/usr/bin")?)
  record(home, "successor")
}

proc lookup_works() -> Result[Unit, Error] {
  let me = unix.id()?.euid
  let found = run.capture --text /usr/bin/getent passwd f"{me}"
  guard found.status.ok and f":{me}:" in found.stdout else { fail f"getent does not find user {me}" }
}

# A person at the desk has a session only while the compositor runs.
proc desktop_works() [fs, process, time, error] -> Result[Unit, Error] {
  return when profile_name()? != DESKTOP_PROFILE
  for _ in range(120) {
    for entry in process.list()? {
      if entry.argv.starts_with(COMPOSITOR) {
        say(f"DESKTOP pid={entry.pid} uid={entry.uid}")
        return
      }
    }
    time.sleep(500ms)
  }

  fail "the desktop did not start"
}

proc health(home: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let expected = recorded(home, "successor")?
  let version = (run.text /usr/bin/xsh "--version").trim()
  guard version.ends_with(f" {CHANGED_VERSION}") else { fail f"the running XSH prints {version}" }
  lookup_works()
  desktop_works()
  guard generation_of(receipt_path)? == expected.generation else { fail "the running receipt is not the successor's" }
  guard runner_digests(p"/usr/bin")? == expected.runners else { fail "the installed runners are not the ones built" }
  kept(home, expected)
  say(f"HEALTHY {expected.generation} {version}")
}

proc kept(home: Path, expected: Recorded) [fs, process, error] -> Result[Unit, Error] {
  for name in ["laputa", "xsh"] {
    let checkout = fp"{base(home)}/{name}"
    let head = git_text(checkout, ["rev-parse", "HEAD"])?
    guard head == (if name == "xsh" { expected.xsh_head } else { expected.laputa_head }) else { fail f"{checkout} is at {head}" }
    guard git_text(checkout, ["status", "--porcelain"])? == "" else { fail f"{checkout} changed" }
  }
}

proc restored(home: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let version = (run.text /usr/bin/xsh "--version").trim()
  guard ! version.ends_with(CHANGED_VERSION) else { fail f"the running XSH still prints {version}" }
  let original = json.read(fp"{base(home)}/original-runners.json")?.require(Map[Str])?
  guard runner_digests(p"/usr/bin")? == original else { fail "the installed runners are not the original ones" }
  lookup_works()
  desktop_works()
  let latest = if fp"{base(home)}/broken.json".exists()? { "broken" } else { "successor" }
  kept(home, recorded(home, latest)?)
  say(f"RESTORED {generation_of(receipt_path)?} {version}")
}

# The runner digest the executor recorded for an artifact it built.
proc executor_of(home: Path, name: Str) -> Result[Str, Error] {
  let metadata = json.read(fp"{artifact(home, planned_key(home, name)?)}/metadata.json")?.require(Record)?
  metadata.get("executor")?.require(Record)?.get("xsh_sha256")?.require(Str)
}

# XSH's own development driver, built with the dev profile and offline, has to run on an 8 MiB stack.
proc run_dev_driver(home: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let target = fp"{base(home)}/dev-target"
  let limit = process.rlimit("stack")?
  process.set_rlimit("stack", soft: 8MiB, hard: limit.hard)
  step(home, "dev-driver", fp"{base(home)}/xsh", [
    "/usr/bin/env",
    f"PATH={RUST_BIN}:/usr/bin",
    f"CARGO_HOME={base(home)}/laputa/.cache/cargo",
    f"CARGO_TARGET_DIR={target}",
    "CARGO_BUILD_TARGET=x86_64-unknown-linux-musl",
    "CARGO_BUILD_JOBS=1",
    "CARGO_NET_OFFLINE=true",
    "CC=/usr/bin/clang",
    f"CARGO_TARGET_X86_64_UNKNOWN_LINUX_MUSL_RUSTFLAGS={STATIC_MUSL}",
    f"{RUST_BIN}/cargo",
    "dev",
    "--help",
  ])
  target.remove()
}

# The installed system has none of the kernel's build tools, so they can only come from the build root of its recipe.
proc require_no_recipe_tools() [fs, error] -> Result[Unit, Error] {
  let installed = [name for name in RECIPE_TOOLS if fp"/usr/bin/{name}".exists()?]
  guard installed.is_empty() else { fail f"the installed system has the recipe tools {installed.join(" ")}" }
}

proc rebuild(home: Path, request: Request) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  let first = fp"{base(home)}/first-output"
  let aside = fp"{base(home)}/first-artifacts"
  require_no_recipe_tools()
  aside.mkdir()
  for name in REBUILT {
    artifact(home, planned_key(home, name)?).rename(to: fp"{aside}/{name}")
  }
  step(home, "sources", laputa, ["/usr/bin/xsh", "pm.xsh", "--", "sources", "fetch", @REBUILT])
  outputs(home)?.rename(to: first)
  step(home, "rebuild", laputa, laputa_build(request.jobs)?)
  let runner = hash.sha256(p"/usr/bin/xsh")?.hex()
  for name in REBUILT {
    guard executor_of(home, name)? == runner else { fail f"{name} was not built by the successor's runner" }
    let again = hash.sha256(fp"{artifact(home, planned_key(home, name)?)}/payload.tar.gz")?.hex()
    guard again == hash.sha256(fp"{aside}/{name}/payload.tar.gz")?.hex() else { fail f"{name} has another payload when it is built again" }
    say(f"REBUILT {name} {again}")
  }
  for name in RUNNER_TESTS {
    step(home, name, fp"{base(home)}/xsh", ["/usr/bin/xsht", "test", name, "--jobs", "1"])
    let summary = [line for line in fp"{base(home)}/logs/{name}.log".lines()? if line.starts_with("test result: ok.")]
    guard summary.len() == 1 and " 0 passed" not in summary[0] else { fail f"the successor's xsht ran no {name} test" }
  }

  run_dev_driver(home)
  let sums: List[Str] = fp"{first}/current/SHA256SUMS".read_text()?.split("\n")
  let changed = [line for line in fp"{outputs(home)?}/current/SHA256SUMS".read_text()?.split("\n") if line not in sums]
  guard changed.is_empty() else { fail f"the bundle differs when it is built again: {changed.join(" ")}" }
  first.remove()
  aside.remove()
}

proc break_successor(home: Path, request: Request) [fs, process, time, error] -> Result[Unit, Error] {
  let laputa = fp"{base(home)}/laputa"
  change_line(home, laputa, "packages/baselayout/files/rootfs/usr/bin/getent", "    let line = raw.trim()", "    let line = \"\"")
  step(home, "build-broken", laputa, laputa_build(request.jobs)?)
  record(home, "broken")
}

proc run_stage(stage: Str, home: Path, request: Path) [fs, process, time, error] -> Result[Unit, Error] {
  let value = json.read(request)?.require(Request)?
  fp"{base(home)}/tmp".mkdir(parents: true)
  match stage {
    "seed" => seed(home, value)
    "build" => build(home, value)
    "health" => health(home)
    "rebuild" => rebuild(home, value)
    "restored" => restored(home)
    "break" => break_successor(home, value)
    else => fail f"unknown stage {stage}"
  }
  fs.sync()
  let space = fs.statvfs(home)?
  say(f"SPACE {stage} used_mib={(space.blocks - space.blocks_free) * space.fragment_size / 1MiB} available_mib={space.blocks_available * space.fragment_size / 1MiB}")
}

proc main(stage: Str, home: Path, request: Path) [fs, process, time, error] {
  if let Err(problem) = run_stage(stage, home, request) {
    say(f"FAILED {stage}: {problem.message}")
    exit 1
  }
}
