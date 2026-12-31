##! The host tools are one published XSH release: infra/asterinas/inputs.lock names the commit, ci/xsh-release.sums holds the release's SHA256SUMS, and ci/xsh-release refuses what does not match. The Buildlib modules come from one pinned archive: ci/vm-module.lock names it, and ci/xsh-release installs vm.xsh, c_build.xsh and confined_task.xsh only when all match.

const fixture_modules: Map[Str] = {"vm.xsh": "export const fixture = 1\n", "c_build.xsh": "export const fixture = 2\n", "confined_task.xsh": "export const fixture = 3\n"}

proc pinned_commit() -> Result[Str, Error] {
  let pins = p"infra/asterinas/inputs.lock".read_lines()? |> where .starts_with("XSH_COMMIT=")
  assert pins.len() == 1, "inputs.lock must pin XSH_COMMIT once"
  pins[0][11..]
}

# XSH adds the macOS archive to a release when a Mac has built it, which can be after the pin.
test test_the_sums_name_the_pinned_release_for_every_linux_host [fs, error] {
  let commit = pinned_commit()?
  let rows = p"ci/xsh-release.sums".read_lines()? |> where . != ""
  let names = [row.words()[1] for row in rows]
  let expected = [f"xsh-release-{commit}-{triple}.tar.xz" for triple in ["aarch64-unknown-linux-musl", "x86_64-unknown-linux-musl"]]
  let have = names |> where . != f"xsh-release-{commit}-aarch64-apple-darwin.tar.xz" |> sort
  let want = expected |> sort
  assert have == want, f"ci/xsh-release.sums names {have.join(" ")}; XSH_COMMIT={commit} needs {want.join(" ")}; run: sh ci/xsh-release pin {commit}"
  for row in rows {
    assert row.words()[0].byte_len() == 64, f"not a SHA-256: {row}"
  }
}

test test_a_download_that_differs_from_the_sums_installs_nothing [fs, process, error] { |ctx|
  let scratch = test.temp_dir(ctx, name: "xsh-release")?
  let bin = fp"{scratch}/bin"
  bin.mkdir()
  fp"{bin}/curl".write("#!/bin/sh\nwhile [ \"$#\" -gt 1 ]; do [ \"$1\" = --output ] && out=$2; shift; done\nprintf tampered > \"$out\"\n", mode: 0o755)
  let destination = fp"{scratch}/host"
  let stdout = fp"{scratch}/stdout"
  let stderr = fp"{scratch}/stderr"
  let command = process.command_argv(
    p"/bin/sh",
    [p"/bin/sh", p"ci/xsh-release", p"fetch", destination],
    p".",
    {PATH: f"{bin}:/usr/bin:/bin"},
    b"",
    stdout,
    stderr,
    timeout: 30s,
  )
  let status = process.run(command)?
  assert ! status.ok
  assert "has SHA-256" in stderr.read_text()?, stderr.read_text()?
  for tool in ["xsh", "xshi", "xsht", "xsh-release.stamp"] {
    assert ! fp"{destination}/{tool}".exists()?, f"{tool} was installed from a download the sums do not match"
  }
}

test test_the_vm_lock_pins_an_https_archive_and_every_module [fs, error] {
  let rows = p"ci/vm-module.lock".read_lines()? |> where . != ""
  let archives = rows |> where .starts_with("archive ") |> collect
  let modules = rows |> where .starts_with("module ") |> collect
  let names = [row.words()[1] for row in modules] |> sort
  assert archives.len() == 1 and names == ["c_build.xsh", "confined_task.xsh", "vm.xsh"], "ci/vm-module.lock needs one archive row and one row each for c_build.xsh, confined_task.xsh and vm.xsh"
  let archive = archives[0].words()
  assert archive.len() == 4 and archive[1].starts_with("https://"), archives[0]
  assert archive[2] as Int > 0, archives[0]
  for digest in [archive[3], modules[0].words()[2], modules[1].words()[2], modules[2].words()[2]] {
    assert digest.byte_len() == 64, f"not a SHA-256: {digest}"
  }
}

type Release = {root: Path, archive: Path}

# A tree holding only the script and a pin, so that its root is the scratch directory.
proc release_tree(ctx: TestContext, name: Str, pin: Str) -> Result[Release, Error] {
  let root = test.temp_dir(ctx, name:)?
  fp"{root}/ci".mkdir()
  fp"{root}/ci/xsh-release".write(p"ci/xsh-release".read_text()?, mode: 0o755)
  fp"{root}/ci/unpack-vm-module.xsh".write(p"ci/unpack-vm-module.xsh".read_text()?)
  fp"{root}/ci/vm-module.lock".write(pin)
  {root, archive: p"tests/system/fixtures/vm-module/buildlib-xsh.zip"}
}

pure vm_pin(size: Int, archive: Str, vm: Str, c_build: Str, confined_task: Str) -> Str {
  f"archive https://example.invalid/buildlib-xsh.zip {size} {archive}\nmodule c_build.xsh {c_build}\nmodule confined_task.xsh {confined_task}\nmodule vm.xsh {vm}\n"
}

proc fixture_digest(name: Str) -> Result[Str, Error] {
  bytes.from_text(fixture_modules.get(name)?).sha256().hex()
}

proc matching_pin(archive: Path) -> Result[Str, Error] {
  let bytes_of_archive = archive.read_bytes()?
  vm_pin(bytes_of_archive.len(), bytes_of_archive.sha256().hex(), fixture_digest("vm.xsh")?, fixture_digest("c_build.xsh")?, fixture_digest("confined_task.xsh")?)
}

# Run `sh ci/xsh-release vmlib [ZIP]` in the tree, with a curl that cannot be reached and no unzip.
proc install_vm(tree: Release, zip: Path?) -> Result[Str, Error] {
  let bin = fp"{tree.root}/bin"
  bin.mkdir()
  fp"{bin}/curl".write("#!/bin/sh\necho curl was run >&2\nexit 7\n", mode: 0o755)
  fp"{bin}/unzip".write("#!/bin/sh\necho unzip was run >&2\nexit 7\n", mode: 0o755)
  let stderr = fp"{tree.root}/stderr"
  let tail = if let path = zip { [path.display()] } else { [] }
  let command = process.command_argv(
    p"/bin/sh",
    [p"/bin/sh", fp"{tree.root}/ci/xsh-release", p"vmlib", @tail],
    p".",
    {PATH: f"{bin}:/usr/bin:/bin", XSH: process.which("xsh")?.display()},
    b"",
    fp"{tree.root}/stdout",
    stderr,
    timeout: 30s,
  )
  let status = process.run(command)?
  if status.ok { "" } else { stderr.read_text()? }
}

proc assert_vm_installed(tree: Release, installed: Bool) {
  for {key: name, value: text} in fixture_modules {
    let module = fp"{tree.root}/vmlib/{name}"
    assert module.exists()? == installed, f"vmlib/{name} installed is not {installed}"
    if installed { assert module.read_text()? == text }
  }
  assert fp"{tree.root}/vmlib".glob(".stage*")?.is_empty(), "a staging directory remains in vmlib"
}

test test_a_matching_archive_installs_every_module_and_a_current_install_needs_no_download [fs, process, error] { |ctx|
  let archive = p"tests/system/fixtures/vm-module/buildlib-xsh.zip"
  let tree = release_tree(ctx, "vmlib-match", matching_pin(archive)?)?
  assert install_vm(tree, archive)? == ""
  assert_vm_installed(tree, true)
  assert install_vm(tree, null)? == "", "current modules were fetched again"

  for name in ["vm.xsh", "c_build.xsh", "confined_task.xsh"] {
    fp"{tree.root}/vmlib/{name}".write("export const fixture = 0\n")
    assert "curl was run" in install_vm(tree, null)?, f"a changed {name} counted as current"
    assert install_vm(tree, archive)? == ""
    assert_vm_installed(tree, true)
  }
}

test test_an_archive_that_differs_from_the_pin_installs_nothing [fs, process, error] { |ctx|
  let archive = p"tests/system/fixtures/vm-module/buildlib-xsh.zip"
  let size = archive.read_bytes()?.len()
  let digest = archive.read_bytes()?.sha256().hex()
  let vm = fixture_digest("vm.xsh")?
  let c_build = fixture_digest("c_build.xsh")?
  let confined_task = fixture_digest("confined_task.xsh")?
  let wrong = "0".repeat(64)?
  for case in [
    {name: "size", pin: vm_pin(size + 1, digest, vm, c_build, confined_task), message: "bytes"},
    {name: "archive", pin: vm_pin(size, wrong, vm, c_build, confined_task), message: "has SHA-256"},
    {name: "vm", pin: vm_pin(size, digest, wrong, c_build, confined_task), message: "vm.xsh has SHA-256"},
    {name: "c-build", pin: vm_pin(size, digest, vm, wrong, confined_task), message: "c_build.xsh has SHA-256"},
    {name: "confined-task", pin: vm_pin(size, digest, vm, c_build, wrong), message: "confined_task.xsh has SHA-256"},
  ] {
    let tree = release_tree(ctx, f"vmlib-{case.name}", case.pin)?
    let failure = install_vm(tree, archive)?
    assert case.message in failure, failure
    assert_vm_installed(tree, false)
  }
}
