##! Stage a pinned XSH source snapshot and its overlay for one XSH_TEST selection. Usage: xsh infra/asterinas/stage-xsh-test.xsh -- XSH_SNAPSHOT TEST_SELECTION OUTPUT_DIR
use cancellable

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

proc must(argv: List[Str]) [process, io, time, error] {
  let status = cancellable.run_container("", argv)?
  exit status unless status == 0
}

proc remove_stage(stage: Path) [fs, process, error] {
  if (stage.kind()? ?? "") == "dir" {
    let _ = run.status chmod -R u+w $stage
    let _ = run.status rm -rf -- $stage
  }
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
  let resolved = run.capture --text realpath $snapshot_arg
  if !resolved.status.ok {
    if resolved.stderr != "" {
      io.write_stderr(resolved.stderr)
      io.flush_stderr()
    }
    fail(f"could not resolve XSH snapshot: {snapshot_arg}")
  }
  let snapshot = fp"{strip_newlines(resolved.stdout)}"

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
    let resolved_module = run.capture --text realpath $candidate
    if !resolved_module.status.ok {
      if resolved_module.stderr != "" {
        io.write_stderr(resolved_module.stderr)
        io.flush_stderr()
      }
      fail(f"XSH test module does not exist in the pinned checkout: {test_module}")
    }
    let actual = strip_newlines(resolved_module.stdout)
    let expected = f"{snapshot}/{test_module}"
    if actual != expected or (fp"{actual}".kind()? ?? "") != "file" {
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

  let _ = run.status rm -rf -- $stage
  stage.mkdir(parents: true)?
  defer remove_stage(stage)
  must(["cp", "-a", f"{repo_root}/guest/asterinas/viability/overlay/.", f"{stage}/"])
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
  let hash_line = capture_text(["sha256sum", f"{source_archive}"])
  let hash_fields = hash_line.words()
  let test_sha256 = if hash_fields.is_empty() { "" } else { hash_fields[0] }
  must(["tar", "-xf", f"{source_archive}", "-C", f"{source_root}"])
  source_archive.remove()
  (source_root / ".envrc").remove()

  output_dir.mkdir(parents: true)?
  let selection_tmp = fp"{output_dir}/.xsh-test.selection.tmp.{process.current_pid()?}"
  selection_tmp.write(selections.join("\n") + "\n")
  selection_tmp.rename(to: output_dir / "xsh-test.selection", overwrite: true)
  if overlay.exists()? {
    let _ = run.status chmod -R u+w $overlay
    let _ = run.status rm -rf -- $overlay
  }
  stage.rename(to: overlay)
  print $overlay
  print $test_selection
  print $test_sha256
}

main()
