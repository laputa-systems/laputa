##! Check that the pinned Asterinas and XSH commits are published and match the lock and the gitlink. Usage: xsh infra/asterinas/published-inputs.xsh
use seed.xsh_seed

const FULL_COMMIT = rx"^[0-9a-f]{40}$"

proc refuse(message: Str) [io, error] {
  io.write_stderr(f"published-inputs: {message}\n")
  io.flush_stderr()
  exit 1
}

pure strip_newlines(text: Str) -> Str {
  var end = text.byte_len()
  while end > 0 and text.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  text[0..end]
}

proc capture_text(argv: List[Str]) [process, io, error] -> Str {
  let out = run.capture --text @argv
  if out.stderr != "" {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }
  if !out.status.ok {
    exit out.status.shell_code()?
  }
  strip_newlines(out.stdout)
}

proc run_status(argv: List[Str]) [process, error] -> Int {
  let status = process.run(process.command_argv(argv[0], argv))?
  status.shell_code()?
}

proc lock_value(repo_root: Path, name: Str) [fs, io, error] -> Str {
  match xsh_seed.locked_input(repo_root, name) {
    Ok(value) => value,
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
  let revision = capture_text(["git", "--git-dir", f"{cache}", "rev-parse", "FETCH_HEAD^{commit}"])
  if revision != commit {
    refuse(f"{name} fetch returned {revision}, the lock pins {commit}")
  }
  let present = run_status(["git", "--git-dir", f"{cache}", "cat-file", "-e", f"{commit}^{{commit}}"])
  if present != 0 {
    refuse(f"{name} commit {commit} is missing after the fetch")
  }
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
  let work = fp"{capture_text(["mktemp", "-d", f"{tmp}/published-inputs.XXXXXXXX"])}"
  defer { work.remove() }

  let stage = capture_text(["git", "-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"])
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

  let kernel_image_version = capture_text([
    "git", "--git-dir", f"{work}/asterinas.git", "show", f"{asterinas_commit}:DOCKER_IMAGE_VERSION",
  ])
  if kernel_image_version != dev_version {
    refuse(f"the published kernel expects dev image {kernel_image_version}, the lock selects {dev_version}")
  }
  let has_dockerfile = run_status([
    "git", "--git-dir", f"{work}/xsh.git", "cat-file", "-e", f"{xsh_commit}:Dockerfile.test",
  ])
  if has_dockerfile != 0 {
    refuse("the published XSH pin has no Dockerfile.test")
  }

  print f"published-inputs: kernel {asterinas_commit} and XSH {xsh_commit} match the lock and the gitlink"
}

main()
