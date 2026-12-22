##! Check the supported Asterinas host and pinned input identities without changing files. Usage: xsh infra/asterinas/preflight.xsh
use cancellable
use seed.xsh_seed

const FULL_COMMIT = rx"^[0-9a-f]{40}$"
const SHA256 = rx"^[0-9a-f]{64}$"
const IMAGE_DIGEST = rx"^sha256:[0-9a-f]{64}$"
const XSH_REPOSITORY = "https://github.com/laputa-systems/xsh.git"
const ASTERINAS_REPOSITORY = "https://github.com/laputa-systems/asterinas.git"
const TOOLS = ["awk", "cat", "cc", "docker", "find", "git", "make", "readelf", "sha256sum", "sort", "uname"]

proc refuse(message: Str) [io, error] {
  io.write_stderr(f"asterinas-preflight: {message}\n")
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
  let asterinas_commit = lock_value(repo_root, "ASTERINAS_COMMIT")
  let xsh_commit = lock_value(repo_root, "XSH_COMMIT")
  let xsh_repository = lock_value(repo_root, "XSH_REPOSITORY")
  let asterinas_repository = lock_value(repo_root, "ASTERINAS_REPOSITORY")
  let dev_version = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_VERSION")
  let dev_image_digest = lock_value(repo_root, "ASTERINAS_DEV_IMAGE_DIGEST")
  let firecracker_version = lock_value(repo_root, "FIRECRACKER_VERSION")
  let firecracker_sha256 = lock_value(repo_root, "FIRECRACKER_BINARY_SHA256")

  for tool in TOOLS {
    if let Err(_) = process.which(tool) {
      refuse(f"required host command is missing: {tool}")
    }
  }

  let system = capture_text(["uname", "-s"])
  if system != "Linux" {
    refuse("Firecracker requires a Linux host")
  }
  let machine = capture_text(["uname", "-m"])
  if machine != "x86_64" {
    refuse(f"Firecracker requires x86_64, found {machine}")
  }
  let kvm = p"/dev/kvm"
  let kvm_kind = kvm.kind()? ?? ""
  let kvm_readable = run.status test -r /dev/kvm > /dev/null 2> /dev/null
  let kvm_writable = run.status test -w /dev/kvm > /dev/null 2> /dev/null
  if kvm_kind != "char" or !kvm_readable.ok or !kvm_writable.ok {
    refuse("/dev/kvm must be readable and writable by this user")
  }
  let docker_info = cancellable.run_container(
    "",
    ["docker", "info"],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )?
  if docker_info != 0 {
    refuse("Docker is unavailable to this user")
  }

  if !FULL_COMMIT.matches(asterinas_commit) {
    refuse("invalid Asterinas commit pin")
  }
  if !FULL_COMMIT.matches(xsh_commit) {
    refuse("invalid XSH commit pin")
  }
  if xsh_repository != XSH_REPOSITORY {
    refuse("invalid XSH repository pin")
  }
  if asterinas_repository != ASTERINAS_REPOSITORY {
    refuse("invalid Asterinas fork pin")
  }
  if !IMAGE_DIGEST.matches(dev_image_digest) {
    refuse("invalid Asterinas dev image digest")
  }
  if !SHA256.matches(firecracker_sha256) {
    refuse("invalid Firecracker binary digest")
  }

  let asterinas_source = fp"{repo_root}/asterinas"
  let git_probe = run.capture --text git -C $asterinas_source rev-parse --git-dir
  if !git_probe.status.ok {
    refuse("Asterinas submodule is not initialized; run make asterinas-fetch")
  }
  let head = capture_text(["git", "-C", f"{asterinas_source}", "rev-parse", "HEAD"])
  if head != asterinas_commit {
    refuse("Asterinas submodule HEAD differs from the pinned commit; update inputs.lock and the gitlink together")
  }
  let stage = capture_text(["git", "-C", f"{repo_root}", "ls-files", "--stage", "--", "asterinas"])
  var pins: List[Str] = []
  for line in stage.split("\n") {
    let words = line.words()
    if words.len() >= 4 and words[words.len() - 1] == "asterinas" {
      pins += [words[1]]
    }
  }
  if pins.join("\n") != asterinas_commit {
    refuse("Asterinas gitlink differs from inputs.lock; update inputs.lock and the gitlink together")
  }
  let remote = capture_text(["git", "-C", f"{asterinas_source}", "remote", "get-url", "origin"])
  if remote != asterinas_repository and remote != "git@github.com:laputa-systems/asterinas.git" {
    refuse("Asterinas submodule origin differs from the fork pin")
  }
  let changes = capture_text(["git", "-C", f"{asterinas_source}", "status", "--porcelain", "--untracked-files=normal"])
  let local_setting = env.get_or("ASTERINAS_LOCAL", "")?
  let local = if local_setting == "" { "0" } else { local_setting }
  if changes != "" and local != "1" {
    refuse("Asterinas source has local changes; use ASTERINAS_LOCAL=1 for a fingerprinted developer build")
  }
  if local != "0" and local != "1" {
    refuse("ASTERINAS_LOCAL must be 0 or 1")
  }

  let dev_image = f"asterinas/dev:{dev_version}"
  let present = cancellable.run_container(
    "",
    ["docker", "image", "inspect", dev_image],
    stdout: p"/dev/null",
    stderr: p"/dev/null",
  )?
  if present == 0 {
    let digest = capture_text([
      "docker", "image", "inspect", "--format", "{{if .RepoDigests}}{{index .RepoDigests 0}}{{end}}", dev_image,
    ])
    if digest != f"asterinas/dev@{dev_image_digest}" {
      refuse(f"cached Asterinas image has the wrong digest: {digest}")
    }
  } else {
    print "Asterinas dev image is not fetched yet; run make asterinas-fetch."
  }

  let firecracker_bin = fp"{repo_root}/.out/asterinas-firecracker/bin/firecracker"
  if fs.access(firecracker_bin, execute: true) ?? false {
    let line = capture_text(["sha256sum", f"{firecracker_bin}"])
    let fields = line.words()
    let found = if fields.is_empty() { "" } else { fields[0] }
    if found != firecracker_sha256 {
      refuse(f"installed Firecracker binary does not match {firecracker_version}")
    }
  } else {
    print "Firecracker is not fetched yet; run make asterinas-fetch."
  }

  print "Preflight passed: Linux x86_64, KVM, Docker, and pinned input declarations."
}

main()
