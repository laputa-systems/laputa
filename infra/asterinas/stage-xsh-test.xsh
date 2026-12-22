##! Stage a pinned XSH source snapshot and its overlay for one XSH_TEST selection. Usage: xsh infra/asterinas/stage-xsh-test.xsh -- XSH_SNAPSHOT TEST_SELECTION OUTPUT_DIR
use cancellable
use setup_inputs
use xsh_source

const USAGE = "usage: stage-xsh-test.xsh XSH_SNAPSHOT TEST_SELECTION OUTPUT_DIR"
const EXACT = rx"^[A-Za-z_][A-Za-z0-9_]*$"
const NATIVE_MODULE = rx"^(tests/xsh/|core/tests/|dev/tests/|showcase/tests/).*\.xsh$"
const OVERLAY_JSON = """{
  "format": "laputa-generation-overlay-1",
  "profile": "asterinas-viability-xsh-test",
  "replacements": [
    "etc/inittab"
  ]
}
"""

proc fail(message: Str) [io, error] {
  io.write_stderr(f"asterinas-test: {message}\n")
  io.flush_stderr()
  exit 2
}

proc main() [fs, process, env, io, time, error] {
  cancellable.install()
  let repo_root = path.absolute(process.script_path()?)?.resolve()?.parent().parent().parent()
  let argv = args
  if argv.len() != 3 {
    fail(USAGE)
  }
  let snapshot_arg = argv[0]
  let requested = argv[1]
  let output_output = argv[2]
  let snapshot_input = fp"{snapshot_arg}"
  let snapshot_kind = snapshot_input.kind(follow_symlinks: true)? ?? ""
  if snapshot_kind != "dir" {
    fail(f"XSH snapshot does not exist: {snapshot_arg}")
  }
  let snapshot = match snapshot_input.resolve() {
    Ok(resolved) => resolved
    Err(_) => {
      fail(f"could not resolve XSH snapshot: {snapshot_arg}")
      p""
    }
  }

  if "\n" in requested {
    fail("XSH_TEST must name at least one selection on one line")
  }
  let selections = requested.words()
  if selections.is_empty() {
    fail("XSH_TEST must name at least one selection on one line")
  }
  if selections.len() > 1 {
    for selection in selections {
      if selection == "all" {
        fail("XSH_TEST all cannot be combined with other selections")
      }
    }
  }
  let test_selection = selections.join(" ")

  let output_dir = fp"{output_output}"
  let stage = fp"{output_dir}/.xsh-test-overlay.tmp.{process.current_pid()?}"
  let overlay = fp"{output_dir}/xsh-test-overlay"

  for selection in selections {
    if selection == "all" {
      continue
    }
    let separator = selection.find("::")
    let test_module = if let index = separator { selection[0..index] } else { selection }
    if !NATIVE_MODULE.matches(test_module) {
      fail("XSH_TEST must be all or select a module from one of the native test roots")
    }
    if let index = separator {
      let exact_name = selection[index + 2..]
      if !EXACT.matches(exact_name) or "::" in exact_name {
        fail("XSH_TEST exact selection must end with one native test name")
      }
    }
    for component in test_module.split("/") {
      if component == "." or component == ".." {
        fail("XSH_TEST must use a normalized relative path")
      }
    }
    let candidate = fp"{snapshot}/{test_module}"
    let resolved_module = match candidate.resolve_lenient() {
      Ok(resolved) => resolved
      Err(_) => {
        fail(f"XSH test module does not exist in the pinned checkout: {test_module}")
        p""
      }
    }
    let actual = f"{resolved_module}"
    let expected = f"{snapshot}/{test_module}"
    if actual != expected or (resolved_module.kind()? ?? "") != "file" {
      fail("XSH_TEST must resolve to a regular file inside a native test root")
    }
  }

  let tests_dir = snapshot / "tests/xsh"
  let spec = snapshot / "docs/SPEC.md"
  let config = snapshot / "xsht-config.ini"
  if (tests_dir.kind(follow_symlinks: true)? ?? "") != "dir"
    or (spec.kind(follow_symlinks: true)? ?? "") != "file"
    or (config.kind(follow_symlinks: true)? ?? "") != "file" {
    fail(f"XSH snapshot is missing native tests or project configuration: {snapshot}")
  }
  if let Err(_) = process.which("tar") {
    fail("tar is required to stage the pinned XSH source archive")
  }

  stage.remove()
  stage.mkdir(parents: true)?
  defer xsh_source.remove_stage(stage)
  let overlay_source = fp"{repo_root}/guest/asterinas/viability/overlay"
  let _ = fs.copy_tree(overlay_source, stage, parents: true, overwrite: true, follow_symlinks: false)?
  fp"{stage}/overlay.json".write(OVERLAY_JSON)

  let source_root = stage / "usr/lib/asterinas/xsh-source"
  source_root.mkdir(parents: true)?
  let source_archive = stage / "xsh-source.tar"
  let archive_status = cancellable.run_container(
    "",
    ["git", "-C", f"{snapshot}", "archive", "--format=tar", "HEAD"],
    stdout: source_archive,
  )?
  exit archive_status unless archive_status == 0
  let test_sha256 = setup_inputs.file_sha256(source_archive)?
  setup_inputs.must(["tar", "-xf", f"{source_archive}", "-C", f"{source_root}"])
  source_archive.remove()
  (source_root / ".envrc").remove()

  output_dir.mkdir(parents: true)?
  let selection_tmp = fp"{output_dir}/.xsh-test.selection.tmp.{process.current_pid()?}"
  selection_tmp.write(selections.join("\n") + "\n")
  selection_tmp.rename(to: output_dir / "xsh-test.selection", overwrite: true)
  xsh_source.remove_stage(overlay)
  stage.rename(to: overlay)
  print $overlay
  print $test_selection
  print $test_sha256
}

main()
