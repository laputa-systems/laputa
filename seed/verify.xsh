#!/bin/xsh
##! `make verify`: the whole host proof from `make clean`, one step at a time, with a timing report.

type Step = {name: Str, argv: List[Str]}

type Timed = {name: Str, seconds: Int, ok: Bool}

pure make_step(name: Str, make_args: List[Str]) -> Step {
  {name, argv: ["make", @make_args]}
}

pure steps(arch: Str) -> List[Step] {
  [
    make_step("host-xsh", ["host-xsh"]),
    make_step("fetch", ["fetch", f"ARCH={arch}"]),
    make_step("seed", ["seed", f"ARCH={arch}"]),
    make_step("build", ["build", f"ARCH={arch}"]),
    make_step("publish", ["publish", f"ARCH={arch}"]),
    make_step("root", ["root", f"ARCH={arch}", "PKGS=baselayout xsh xinit musl"]),
    make_step("installer-image", ["installer-image", f"ARCH={arch}"]),
    make_step("installer-qemu-test", ["installer-qemu-test", f"ARCH={arch}"]),
    make_step("profile-build", ["profile-build"]),
    make_step("profile-test", ["profile-test"]),
    make_step("check", ["check"]),
    make_step("test", ["test"]),
    make_step("trust-fixture-test", ["trust-fixture-test"]),
    make_step("build-noop", ["build", f"ARCH={arch}"]),
  ]
}

proc run_step(root: Path, logs: Path, step: Step) [fs, process, time, error] -> Result[Timed] {
  let make = process.which("make")?
  let log = fp"{logs}/{step.name}.log"
  let started_ns = time.monotonic()?
  let status = process.run(
    process.command_argv(make, step.argv, root, stdout: log, stderr: log, stdout_append: true, stderr_append: true),
  )?
  let finished_ns = time.monotonic()?
  let elapsed_ns = finished_ns - started_ns
  let timed = {name: step.name, seconds: elapsed_ns / 1000000000, ok: status.ok}
  print f"verify {step.name}: {if timed.ok { "ok" } else { "FAILED" }} {timed.seconds}s"
  timed
}

proc write_report(logs: Path, arch: Str, timed: List[Timed]) [fs, error] {
  var lines = [f"# make verify ({arch})", "", "| Step | Seconds | Result |", "|---|---|---|"]

  for entry in timed {
    lines += [f"| `{entry.name}` | {entry.seconds} | {if entry.ok { "ok" } else { "FAILED" }} |"]
  }

  fp"{logs}/report.md".write_lines(lines)
}

proc main(arch: Str) [fs, process, env, time, error] {
  let root = fs.cwd()?
  let make = process.which("make")?

  let started_ns = time.monotonic()?
  let cleaned = process.run(process.command_argv(make, ["make", "clean"], root))?
  fail "make clean failed" unless cleaned.ok

  let finished_ns = time.monotonic()?
  let elapsed_ns = finished_ns - started_ns
  var timed: List[Timed] = [{name: "clean", seconds: elapsed_ns / 1000000000, ok: true}]
  let logs = fp"{root}/.out/verify"
  logs.mkdir()

  for step in steps(arch) {
    let result = run_step(root, logs, step)?
    timed += [result]
    write_report(logs, arch, timed)

    if ! result.ok {
      fail f"{step.name} failed; see .out/verify/{step.name}.log"
    }


  }

  print (fp"{logs}/report.md".read_text()?)
}
