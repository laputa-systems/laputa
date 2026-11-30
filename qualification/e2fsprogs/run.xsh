##! Development qualification for the packaged e2fsck against three upstream EA-inode fixtures.
##! Run from the checkout root: `xsh qualification/e2fsprogs/run.xsh -- x86_64`.
use seed.world

const cases = [
  {name: "f_ea_inode_fast_symlink", preen: 0},
  {name: "f_ea_zero_size", preen: 4},
  {name: "f_ea_inode_disconnected", preen: 4},
]

proc run_e2fsck(
  loader: Path,
  e2fsck: Path,
  args: List[Str],
  cwd: Path,
  stdout: Path,
  stderr: Path,
) [process, error] -> Result[Int, Error] {
  let status = process.run(
    process.command_argv(loader, [loader.display(), e2fsck.display(), @args], cwd, stdout:, stderr:),
  )?

  guard status.exited() else {
    return Err(error.failure(f"e2fsck was signaled: {args.join(" ")}"))?
  }

  status.exit_code()
}

pure e2fsck_transcript(stdout: Str, stderr: Str, status: Int) -> Str {
  var lines: List[Str] = []

  for text in [stdout, stderr] {
    for line in text.split("\n") {
      if ! line.starts_with("e2fsck ") {
        lines += [line]
      }
    }
  }

  lines.join("\n").trim() + f"\nExit status is {status}\n"
}

proc decompress(gzip: Path, source: Path, destination: Path, cwd: Path) [process, error] {
  let status = process.run(process.command_argv(gzip, [gzip.display(), "-dc", source.display()], cwd, stdout: destination))?
  guard status.ok else {
    return Err(error.failure(f"gzip failed for {source}"))?
  }
}

proc main(...argv: List[Str]) [fs, net, process, env, time, error] -> Result[Unit, Error] {
  guard argv.len() == 1 else {
    return Err(error.failure("usage: xsh qualification/e2fsprogs/run.xsh -- x86_64"))?
  }

  let arch = argv[0]
  guard arch == "x86_64" else {
    return Err(error.failure("the e2fsprogs recipe is x86_64 only"))?
  }

  let laputa_root = fs.cwd()?
  let gzip = process.which("gzip")?
  world.world_command(laputa_root, world.parse_world_args(["build", "--arch", arch, "--package", "e2fsprogs"])?)

  let gate_dir = fp"{laputa_root}/.out/e2fsprogs-gate/{arch}"
  gate_dir.remove()
  gate_dir.mkdir()
  let plan = fp"{gate_dir}/plan.json"
  let root = fp"{gate_dir}/root"
  let store = world.world_store(laputa_root, arch)
  world.host_pm_plan("", laputa_root, ["e2fsprogs"], f"{arch}-linux-musl", plan)
  world.host_pm_compose("", plan, store, ["e2fsprogs"], root)

  let loader = fp"{root}/usr/lib/ld-musl-{arch}.so.1"
  let e2fsck = fp"{root}/usr/bin/e2fsck"
  let fixtures = fp"{laputa_root}/qualification/e2fsprogs/fixtures"
  let work = fp"{gate_dir}/work"
  work.mkdir()

  for case in cases {
    let name = case.name
    let preen_image = fp"{work}/{name}.preen.img"
    let repair_image = fp"{work}/{name}.repair.img"
    decompress(gzip, fp"{fixtures}/{name}/image.gz", preen_image, work)
    decompress(gzip, fp"{fixtures}/{name}/image.gz", repair_image, work)

    for pass in [1, 2] {
      let preen_result = env ({LD_LIBRARY_PATH: fp"{root}/usr/lib".display()}) {
        run_e2fsck(
          loader,
          e2fsck,
          ["-f", "-p", preen_image.display()],
          work,
          fp"{work}/{name}.preen.{pass}.out",
          fp"{work}/{name}.preen.{pass}.err",
        )
      }
      let preen_status = preen_result?
      let status = preen_status?

      guard status == case.preen else {
        return Err(error.failure(f"{name} preen pass {pass}: status {status}, expected {case.preen}"))?
      }
    }

    var repair_statuses: List[Int] = []
    for pass in [1, 2] {
      let out = fp"{work}/{name}.repair.{pass}.out"
      let err = fp"{work}/{name}.repair.{pass}.err"
      let repair_result = env ({LD_LIBRARY_PATH: fp"{root}/usr/lib".display()}) {
        run_e2fsck(
          loader,
          e2fsck,
          ["-yf", "-N", "test_filesys", repair_image.display()],
          work,
          out,
          err,
        )
      }
      let repair_status = repair_result?
      let status = repair_status?
      repair_statuses += [status]

      let expected = fp"{fixtures}/{name}/expect.{pass}".read_text()?
      let actual = e2fsck_transcript(out.read_text()?, err.read_text()?, status)

      guard actual == expected else {
        return Err(error.failure(f"{name} repair pass {pass} differs from expect.{pass}:\n{actual}"))?
      }
    }

    let first = if case.preen == 0 { 0 } else { 1 }
    guard repair_statuses == [first, 0] else {
      return Err(error.failure(f"{name} repair statuses did not match [{first}, 0]"))?
    }

    print f"e2fsprogs ok: {name} preen={case.preen}"
  }

  Ok()
}
