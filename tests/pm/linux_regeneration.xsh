use packages.linux.timeconst

# The independent reference is Linux 7.2.15's timeconst.bc run with GNU bc.
test test_linux_timeconst_matches_upstream_for_kernel_hz_choices {
  let cases = [
    {hz: 100, digest: "68e56a179e83c5655e7c42654fd58721847de4a3ff71ac4883face709cd155a9"},
    {hz: 250, digest: "664c2e5a8ed45eb327f0f1b1ee83249a24f98ee67f3bcb313a4d0bf99202ceed"},
    {hz: 300, digest: "f367732dc75565bd493d6afbb64661311c629daa2bf51e964ea09e7bbb6a7018"},
    {hz: 1000, digest: "96bcb0c7b6fe64d9170a13cc5994f89fca34bbb2a8bcc66237bb820948d9d318"},
  ]

  for case in cases {
    let output = timeconst.linux_timeconst(case.hz)?
    assert bytes.from_text(output).sha256().hex() == case.digest
  }

  assert timeconst.linux_timeconst(250)? == p"packages/linux/files/generated/timeconst.h".read_text()?
  assert timeconst.linux_timeconst(99) is Err(_)
  assert timeconst.linux_timeconst(1001) is Err(_)
}

type TestPinInput = {path: Str, scope: Str, sha256: Str}
type TestPinTool = {name: Str, version: Str}
type TestGeneratedRecord = {
  file: Str,
  generator: Str,
  architectures: List[Str],
  tools: List[TestPinTool],
  inputs: List[TestPinInput],
  command: Str,
  sha256: Str,
}
type TestKernelPin = {version: Str, source_sha256: Str}
type TestManifest = {
  version: Int,
  kernel: TestKernelPin,
  tools: List[TestPinTool],
  command: Str,
  generated: List[TestGeneratedRecord],
}

type CheckResult = {ok: Bool, stderr: Str}

proc run_regeneration_check(manifest: Path, root: Path) [fs, process, env, error] -> CheckResult {
  let runner = process.which("xsh")?
  let manifest_text = manifest.display()
  let root_text = root.display()
  let result = run.capture --text $runner "packages/linux/regenerate.xsh" "--" "check" "--manifest" $manifest_text "--root" $root_text
  {ok: result.status.ok, stderr: result.stderr}
}

test test_linux_regeneration_manifest_check_passes {
  let runner = process.which("xsh")?
  let result = run.capture --text $runner "packages/linux/regenerate.xsh" "--" "check"
  assert result.status.ok, result.stderr
  assert "verified 11 recorded generated files" in result.stdout
}

test test_linux_regeneration_check_rejects_unrecorded_and_changed_files {
  tempdir scratch {
    let root = scratch / "pkg"
    root.mkdir()
    let _ = fs.copy_tree(p"packages/linux/files", root / "files", overwrite: true)?
    let manifest = scratch / "regeneration.json"
    p"packages/linux/regeneration.json".copy(to: manifest, overwrite: true)?
    let original = json.read(manifest)?.require(TestManifest)?

    let missing_record = collect {
      for record in original.generated {
        yield record when record.file != "files/generated/timeconst.h"
      }
    }
    manifest.write(json.encode({...original, generated: missing_record})?)
    let missing_result = run_regeneration_check(manifest, root)?
    assert !missing_result.ok
    assert "generated file has no recorded generator: files/generated/timeconst.h" in missing_result.stderr

    let no_generator = collect {
      for record in original.generated {
        yield if record.file == "files/generated/timeconst.h" { {...record, generator: ""} } else { record }
      }
    }
    manifest.write(json.encode({...original, generated: no_generator})?)
    let generator_result = run_regeneration_check(manifest, root)?
    assert !generator_result.ok
    assert "missing generator" in generator_result.stderr

    p"packages/linux/regeneration.json".copy(to: manifest, overwrite: true)?
    (root / "files/generated/timeconst.h").write("changed\n")?
    let changed_result = run_regeneration_check(manifest, root)?
    assert !changed_result.ok
    assert "bytes differ from manifest" in changed_result.stderr

    p"packages/linux/files/generated/timeconst.h".copy(to: root / "files/generated/timeconst.h", overwrite: true)?
    (root / "files/generated/unrecorded.h").write("extra\n")?
    let extra_result = run_regeneration_check(manifest, root)?
    assert !extra_result.ok
    assert "no recorded generator: files/generated/unrecorded.h" in extra_result.stderr
  }
}

test test_linux_regeneration_verify_fails_on_changed_source_input {
  tempdir scratch {
    let source = scratch / "source"
    source.mkdir()
    (source / "Makefile").write("VERSION = 7\nPATCHLEVEL = 2\nSUBLEVEL = 15\nEXTRAVERSION =\n")?
    (source / "kernel").mkdir()
    (source / "kernel/bounds.c").write("changed bounds input\n")?
    let llvm = scratch / "no-llvm"
    let runner = process.which("xsh")?
    let source_text = source.display()
    let llvm_text = llvm.display()
    let result = run.capture --text $runner "packages/linux/regenerate.xsh" "--" "verify" $source_text $llvm_text
    assert !result.status.ok
    assert "kernel input changed for files/generated/bounds.h: kernel/bounds.c" in result.stderr
  }
}

test test_linux_regeneration_verify_refuses_dirty_source {
  tempdir scratch {
    let source = scratch / "source"
    source.mkdir()
    (source / "Makefile").write("VERSION = 7\nPATCHLEVEL = 2\nSUBLEVEL = 15\nEXTRAVERSION =\n")?
    (source / ".config").write("CONFIG_HZ=250\n")?
    let llvm = scratch / "no-llvm"
    let runner = process.which("xsh")?
    let source_text = source.display()
    let llvm_text = llvm.display()
    let result = run.capture --text $runner "packages/linux/regenerate.xsh" "--" "verify" $source_text $llvm_text
    assert !result.status.ok
    assert "kernel source is not pristine for regeneration: .config exists" in result.stderr
  }
}

test test_linux_generate_stops_when_ported_generator_changes {
  tempdir scratch {
    let source = scratch / "source"
    source.mkdir()
    (source / "Makefile").write("VERSION = 7\nPATCHLEVEL = 2\nSUBLEVEL = 15\nEXTRAVERSION =\n")?
    (source / "kernel/time").mkdir()
    (source / "kernel/time/timeconst.bc").write("changed bc\n")?
    let manifest = scratch / "regeneration.json"
    let original = json.read(p"packages/linux/regeneration.json")?.require(TestManifest)?
    let timeconst_only = collect {
      for record in original.generated {
        yield record when record.file == "files/generated/timeconst.h"
      }
    }
    manifest.write(json.encode({...original, generated: timeconst_only})?)?
    let runner = process.which("xsh")?
    let source_text = source.display()
    let llvm_text = (scratch / "no-llvm").display()
    let manifest_text = manifest.display()
    let result = run.capture --text $runner "packages/linux/regenerate.xsh" "--" "generate" $source_text $llvm_text "--manifest" $manifest_text
    assert !result.status.ok
    assert "ported upstream generator changed for files/generated/timeconst.h: kernel/time/timeconst.bc" in result.stderr
  }
}
