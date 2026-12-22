##! The pinned XSH commit's source snapshot, and the link that selects the build directory for it.
use seed.xsh_seed

const XSH_REPOSITORY = "https://github.com/laputa-systems/xsh.git"
const SHA256_HEX = rx"^[0-9a-f]{64}$"

## A prepared XSH source snapshot and the digest of its tree.
export type Prepared = {snapshot: Path, build_inputs_sha256: Str}

proc git(what: Str, argv: List[Str]) -> Result[Str, Error] {
  let out = run.capture --text git @argv
  guard out.status.ok else { fail f"asterinas-xsh: {what}: {out.stderr.trim()}" }
  out.stdout.trim()
}

proc git_ok(argv: List[Str]) -> Result[Bool, Error] {
  let out = run.capture --text git @argv
  out.status.ok
}

pure has_bit(mode: Int, bit: Int) -> Bool {
  mode / bit % 2 == 1
}

pure without_bit(mode: Int, bit: Int) -> Int {
  if has_bit(mode, bit) { mode - bit } else { mode }
}

## The permission bits with every write bit cleared, as `chmod a-w` leaves them.
export pure read_only(mode: Int) -> Int {
  without_bit(without_bit(mode, 0o200), 0o020) |> without_bit(_, 0o002)
}

proc chmod_write(path: Path, writable: Bool) {
  let mode = path.metadata()?.mode % 0o10000
  path.chmod(if writable { if has_bit(mode, 0o200) { mode } else { mode + 0o200 } } else { read_only(mode) })
}

proc set_writable(root: Path, writable: Bool) {
  for entry in fs.walk(root, gitignore: false, hidden: true)? {
    chmod_write(entry.path, writable) when entry.kind != "symlink"
  }

  chmod_write(root, writable)
}

## Remove a directory tree after making its files and directories writable, for read-only staged snapshots and overlays.
export proc remove_stage(stage: Path) {
  if stage.exists() {
    set_writable(stage, true)
    stage.remove()
  }
}

## Point .out/xsh-target at the build directory for one source snapshot, keeping a pre-link directory as a legacy cache.
export proc select_target(repo_root: Path, inputs_sha256: Str) [fs, error] {
  guard SHA256_HEX.matches(inputs_sha256) else {
    fail "asterinas-xsh: the source inputs digest must be 64 lowercase hex digits"
  }
  let cache_root = fp"{repo_root}/.out/asterinas-firecracker/xsh-targets"
  let link = fp"{repo_root}/.out/xsh-target"
  let target = f"asterinas-firecracker/xsh-targets/{inputs_sha256}"
  fp"{cache_root}/{inputs_sha256}".mkdir()

  let linked = link.is_symlink() ?? false

  if link.exists() and ! linked {
    guard link.is_dir() else { fail f"asterinas-xsh: target cache is not a directory: {link}" }
    var number = 0

    while fp"{cache_root}/legacy.{number}".exists() {
      number += 1
    }

    link.rename(to: fp"{cache_root}/legacy.{number}")
  }

  return when linked and f"{link.readlink()?}" == target
  let temporary = fs.temp_sibling(link)?
  defer { temporary.remove() }
  temporary.symlink(to: fp"{target}")
  temporary.rename(to: link, overwrite: true)
}

## Fetch the locked XSH commit into the managed cache, check it out as a read-only snapshot keyed by its tree, and select its target.
export proc prepare(repo_root: Path) [fs, process, env, error] -> Result[Prepared, Error] {
  let commit = seed_commit(repo_root)?
  let repository = xsh_seed.locked_input(repo_root, "XSH_REPOSITORY")?
  guard repository == XSH_REPOSITORY else { fail "asterinas-xsh: XSH repository pin is invalid" }
  let cache_dir = fp"{repo_root}/.cache/asterinas/xsh.git"
  let snapshot_dir = fp"{repo_root}/.out/asterinas-firecracker/xsh-snapshots"
  cache_dir.parent.mkdir()
  snapshot_dir.mkdir()

  if ! cache_dir.exists() {
    let _ = git("could not create the managed XSH source cache", ["init", "--bare", "--quiet", f"{cache_dir}"])?
  }

  guard git_ok(["--git-dir", f"{cache_dir}", "rev-parse", "--git-dir"]) else {
    fail f"asterinas-xsh: managed XSH source cache is not a Git repository: {cache_dir}"
  }

  if ! git_ok(["--git-dir", f"{cache_dir}", "cat-file", "-e", f"{commit}^{{commit}}"]) {
    let _ = git(
      f"could not fetch pinned XSH commit {commit}",
      ["--git-dir", f"{cache_dir}", "fetch", "--quiet", "--no-tags", "--depth=1", repository, commit],
    )?
  }

  let stage = fs.temp_sibling(fp"{snapshot_dir}/snapshot")?
  defer { remove_stage(stage) }
  stage.mkdir()
  let _ = git("could not initialise the snapshot", ["-C", f"{stage}", "init", "--quiet"])?
  let _ = git(
    "could not fetch the snapshot",
    [
      "-C",
      f"{stage}",
      "-c",
      "gc.auto=0",
      "-c",
      "maintenance.auto=false",
      "fetch",
      "--quiet",
      "--no-tags",
      "--depth=1",
      f"file://{cache_dir}",
      commit,
    ],
  )?
  let _ = git(
    "could not check out the snapshot",
    ["-C", f"{stage}", "-c", "advice.detachedHead=false", "checkout", "--quiet", "--detach", commit],
  )?
  let snapshot_tree = git("could not read the snapshot tree", ["-C", f"{stage}", "rev-parse", "HEAD^{tree}"])?
  let build_inputs = hash.sha256(bytes.from_text(f"{snapshot_tree}\n")).hex()
  let snapshot = fp"{snapshot_dir}/{commit}-{build_inputs}"

  if snapshot.exists() {
    let existing_commit = git(
      f"cached XSH snapshot is not a Git checkout: {snapshot}",
      ["-C", f"{snapshot}", "rev-parse", "HEAD"],
    )?
    let existing_tree = git(
      f"cached XSH snapshot is not a Git checkout: {snapshot}",
      ["-C", f"{snapshot}", "rev-parse", "HEAD^{tree}"],
    )?
    let existing_changes = env ({GIT_OPTIONAL_LOCKS: "0"}) {
      git(
        f"could not validate cached XSH snapshot: {snapshot}",
        ["-C", f"{snapshot}", "status", "--porcelain", "--untracked-files=all"],
      )?
    }?
    guard existing_commit == commit and existing_tree == snapshot_tree and existing_changes == "" else {
      fail f"asterinas-xsh: cached XSH snapshot does not match the locked source; remove it and rerun: {snapshot}"
    }
  } else {
    set_writable(stage, false)
    stage.rename(to: snapshot)
  }

  select_target(repo_root, build_inputs)
  Prepared(snapshot:, build_inputs_sha256: build_inputs)
}

proc seed_commit(repo_root: Path) -> Result[Str, Error] {
  xsh_seed.locked_xsh_commit(repo_root)?
}
