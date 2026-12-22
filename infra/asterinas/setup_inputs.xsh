##! Host helpers shared by the Asterinas fetch and setup scripts: the Cargo input digest and the plain-git kernel checkout.
use cancellable

const FULL_COMMIT = rx"^[0-9a-f]{40}$"

proc refuse(message: Str) [io, error] {
  io.write_stderr(f"{message}\n")
  io.flush_stderr()
  exit 1
}

proc command_code(status: Status) [error] -> Int {
  status.shell_code()?
}

proc git_quiet(argv: List[Str]) [process, io, error] -> Str {
  let out = run.capture --text git @argv
  if out.stderr != "" {
    io.write_stderr(out.stderr)
    io.flush_stderr()
  }
  guard out.status.ok else { exit command_code(out.status) }
  var end = out.stdout.byte_len()
  while end > 0 and out.stdout.byte_slice(end - 1, 1) == "\n" {
    end -= 1
  }
  out.stdout[0..end]
}

proc git_run(argv: List[Str]) [process, io, time, error] -> Int {
  cancellable.run_container("", ["git", @argv])?
}

## The SHA-256 digest of the three Cargo inputs that define the fetched dependency set, independent of the checkout location.
export proc cargo_input_digest(source_dir: Path) [fs, process, env, error] -> Result[Str, Error] {
  guard (source_dir.kind()? ?? "") == "dir" else {
    fail "usage: cargo-input-digest.xsh ASTERINAS_SOURCE_DIR"
  }
  let out = cd (source_dir) {
    run.capture --text sha256sum Cargo.lock osdk/Cargo.lock .cargo/config.toml
  }?
  guard out.status.ok else { fail "cargo-input-digest: could not read the Cargo lock inputs" }
  Ok(hash.sha256(bytes.from_text(out.stdout)).hex())
}

## Check out the Asterinas gitlink with plain git commands, without requiring `git submodule`.
export proc checkout_kernel(repo_root: Path) [fs, process, env, io, time, error] {
  let source_dir = fp"{repo_root}/asterinas"
  let stage = git_quiet(["-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"])
  var pins: List[Str] = []
  for line in stage.split("\n") {
    let words = line.words()
    if words.len() >= 4 and words[words.len() - 1] == "asterinas" {
      pins += [words[1]]
    }
  }
  let pin = pins.join("\n")
  if !FULL_COMMIT.matches(pin) {
    refuse("asterinas-checkout: asterinas is not a gitlink of this repository")
  }
  let config_out = run.capture --text git config --file f"{repo_root}/.gitmodules" --get submodule.asterinas.url
  if config_out.stderr != "" {
    io.write_stderr(config_out.stderr)
    io.flush_stderr()
  }
  if !config_out.status.ok {
    refuse("asterinas-checkout: asterinas has no url in .gitmodules")
  }
  let url = config_out.stdout.trim()

  var cloned = false
  if !fp"{source_dir}/.git".exists()? {
    var empty = true
    if source_dir.exists()? {
      for entry in fs.children(source_dir)? {
        let _ = entry
        empty = false
      }
    }
    if !empty {
      refuse(f"asterinas-checkout: {source_dir} is not a git checkout and is not empty")
    }
    let git_dir = git_quiet(["-C", f"{repo_root}", "rev-parse", "--absolute-git-dir"])
    let module_dir = fp"{git_dir}/modules/asterinas"
    if module_dir.exists()? {
      refuse(f"asterinas-checkout: {module_dir} exists without a checkout; remove it to clone again")
    }
    module_dir.parent().mkdir(parents: true)?
    let status = git_run(["clone", "--no-checkout", "--separate-git-dir", f"{module_dir}", url, f"{source_dir}"])
    exit status unless status == 0
    cloned = true
  }

  let head_out = run.capture --text git -C $source_dir rev-parse HEAD
  let head = if head_out.status.ok { head_out.stdout.trim() } else { "" }
  if cloned or head != pin {
    let has_pin = git_run(["-C", f"{source_dir}", "cat-file", "-e", f"{pin}^{{commit}}"])
    if has_pin != 0 {
      let fetched = git_run(["-C", f"{source_dir}", "fetch", "origin", pin])
      exit fetched unless fetched == 0
    }
    let checked = git_run(["-C", f"{source_dir}", "checkout", "--detach", pin])
    exit checked unless checked == 0
  }
}
