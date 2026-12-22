##! Remove all checkout build outputs, fetched caches, and Asterinas container images. Usage: xsh infra/asterinas/clean.xsh
use cancellable
use seed.xsh_seed

const IMAGE_TAG = rx"^xsh-test:[0-9a-f]{16}$"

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

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let version = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_VERSION")
  let made = cancellable.run_container("", ["make", "-C", f"{repo_root}", "distclean"])?
  exit made unless made == 0
  let listed = run.capture --text docker image ls --format "{{.Repository}}:{{.Tag}}" xsh-test
  if listed.stderr != "" {
    io.write_stderr(listed.stderr)
    io.flush_stderr()
  }
  var images: List[Str] = []
  for image in listed.stdout.split("\n") {
    if IMAGE_TAG.matches(image) {
      images += [image]
    }
  }
  images += [f"asterinas/dev:{version}"]
  for image in images {
    let present = cancellable.run_container(
      "",
      ["docker", "image", "inspect", image],
      stdout: p"/dev/null",
      stderr: p"/dev/null",
    )?
    if present == 0 {
      let removed = cancellable.run_container("", ["docker", "image", "rm", "--force", image])?
      exit removed unless removed == 0
    }
  }
}

main()
