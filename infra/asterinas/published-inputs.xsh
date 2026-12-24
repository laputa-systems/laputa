##! Check that the pinned Asterinas and XSH commits are published and match the lock and the gitlink, and that the built kernel's compiler is the recorded one. Usage: xsh infra/asterinas/published-inputs.xsh
use ktest
use rust_toolchain
use seed.xsh_seed
use setup_inputs

const FULL_COMMIT = rx"^[0-9a-f]{40}$"

proc refuse(message: Str) [io, error] {
  io.write_stderr(f"published-inputs: {message}\n")
  io.flush_stderr()
  exit 1
}

proc run_status(argv: List[Str]) [process, error] -> Int {
  let status = process.run(process.command_argv(argv[0], argv))?
  status.shell_code()?
}

proc lock_value(repo_root: Path, name: Str) [fs, io, error] -> Str {
  match xsh_seed.locked_input(repo_root, name) {
    Ok(value) => value
    Err(problem) => {
      io.write_stderr(f"{problem.message}\n")
      io.flush_stderr()
      exit 1
    }
  }
}

proc fetch_pin(name: Str, repository: Str, commit: Str, work: Path) [fs, process, io, error] {
  if !FULL_COMMIT.matches(commit) {
    refuse(f"{name} pin is not a full commit id: {commit}")
  }
  let cache = fp"{work}/{name}.git"
  let initialized = run_status(["git", "init", "--bare", "--quiet", f"{cache}"])
  exit initialized unless initialized == 0
  let fetched = run_status([
    "git", "--git-dir", f"{cache}", "fetch", "--quiet", "--no-tags", "--depth=1", repository, commit,
  ])
  if fetched != 0 {
    refuse(f"{name} commit {commit} is not published at {repository}")
  }
  let revision = setup_inputs.capture_text(["git", "--git-dir", f"{cache}", "rev-parse", "FETCH_HEAD^{commit}"])
  if revision != commit {
    refuse(f"{name} fetch returned {revision}, the lock pins {commit}")
  }
  let present = run_status(["git", "--git-dir", f"{cache}", "cat-file", "-e", f"{commit}^{{commit}}"])
  if present != 0 {
    refuse(f"{name} commit {commit} is missing after the fetch")
  }
}

proc check_kernel_compiler(bundle: Path) [fs, process, io, error] {
  let kernel = bundle / "kernel.elf"
  if !kernel.exists()? {
    print "published-inputs: no kernel is built, so its compiler was not checked"
    return
  }
  let recorded = json.get(json.read(bundle / "manifest.json")?, ["toolchain", "rustc"])?.require(Str)?
  let comment = setup_inputs.capture_text(["readelf", "-p", ".comment", f"{kernel}"])
  let compilers = rust_toolchain.kernel_compilers(comment)
  if compilers != [recorded] {
    let found = if compilers.is_empty() { "no named rustc" } else { compilers.join(", ") }
    refuse(f"{kernel} was compiled by {found}, but its manifest records {recorded}")
  }
  print f"published-inputs: the built kernel was compiled by the recorded {recorded}"
}

proc main() [fs, process, env, io, error] {
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let asterinas_repository = lock_value(repo_root, "ASTERINAS_REPOSITORY")
  let asterinas_commit = lock_value(repo_root, "ASTERINAS_COMMIT")
  let dev_version = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_VERSION")
  let xsh_repository = lock_value(repo_root, "XSH_REPOSITORY")
  let xsh_commit = lock_value(repo_root, "XSH_COMMIT")

  let tmp = fp"{repo_root}/.work/tmp"
  e"TMPDIR" = f"{tmp}"
  tmp.mkdir(parents: true)?
  let work_root = fs.tempdir_in(tmp)?
  let work = work_root.host_path()?
  defer {
    match work_root.close() {
      Ok(_) => {}
      Err(_) => {}
    }
  }

  let stage = setup_inputs.capture_text(["git", "-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"])
  var pins: List[Str] = []
  for line in stage.split("\n") {
    let words = line.words()
    if words.len() >= 4 and words[0] == "160000" and words[words.len() - 1] == "asterinas" {
      pins += [words[1]]
    }
  }
  let gitlink = pins.join("\n")
  if gitlink != asterinas_commit {
    refuse(f"the Asterinas gitlink {gitlink} differs from the lock {asterinas_commit}")
  }

  fetch_pin("asterinas", asterinas_repository, asterinas_commit, work)
  fetch_pin("xsh", xsh_repository, xsh_commit, work)

  let kernel_image_version = setup_inputs.capture_text([
    "git", "--git-dir", f"{work}/asterinas.git", "show", f"{asterinas_commit}:DOCKER_IMAGE_VERSION",
  ])
  if kernel_image_version != dev_version {
    refuse(f"the published kernel expects dev image {kernel_image_version}, the lock selects {dev_version}")
  }
  let toolchain_file = setup_inputs.capture_text([
    "git", "--git-dir", f"{work}/asterinas.git", "show", f"{asterinas_commit}:rust-toolchain.toml",
  ])
  let sums = setup_inputs.read_or_empty(fp"{repo_root}/infra/asterinas/rust-toolchain.sums")?
  if let Err(problem) = rust_toolchain.pinned_archives(sums, ktest.toolchain(toolchain_file) ?? "") {
    refuse(problem.message)
  }
  let has_dockerfile = run_status([
    "git", "--git-dir", f"{work}/xsh.git", "cat-file", "-e", f"{xsh_commit}:Dockerfile.test",
  ])
  if has_dockerfile != 0 {
    refuse("the published XSH pin has no Dockerfile.test")
  }

  check_kernel_compiler(repo_root / ".out/asterinas-firecracker/current")
  print f"published-inputs: kernel {asterinas_commit} and XSH {xsh_commit} match the lock and the gitlink"
}

main()
