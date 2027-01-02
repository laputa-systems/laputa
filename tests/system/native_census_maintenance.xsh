type MaintenanceResult = {ok: Bool, stdout: Str, stderr: Str}

proc run_maintenance_census(root: Path, spec: Path) [fs, process, env, error] -> MaintenanceResult {
  let runner = process.which("xsh")?
  let root_text = root.display()
  let spec_text = spec.display()
  let result = run.capture --text $runner "qualification/native-census/census.xsh" "--" "maintenance" "--root" $root_text "--spec" $spec_text
  {ok: result.status.ok, stdout: result.stdout, stderr: result.stderr}
}

test test_maintenance_census_reports_packages_separately {
  let runner = process.which("xsh")?
  let result = run.capture --text $runner "qualification/native-census/census.xsh" "--" "maintenance"
  assert result.status.ok, result.stderr
  assert "maintenance census verified: 8 packages, separate from build and bootstrap inputs" in result.stdout
  assert "maintenance linux:" in result.stdout
  assert "maintenance mesa:" in result.stdout
  assert "maintenance xkeyboard-config:" in result.stdout
}

test test_maintenance_census_rejects_unrecorded_package_and_generated_file {
  tempdir scratch {
    let root = scratch / "packages"
    root.mkdir()
    let generated = root / "alpha/files/generated"
    generated.mkdir()
    (generated / "a.txt").write("a\n")?
    let spec = scratch / "maintenance.json"
    spec.write("""{"version":1,"packages":[]}""")?
    let unrecorded_package = run_maintenance_census(root, spec)?
    assert !unrecorded_package.ok
    assert "package has generated files with no maintenance input: alpha" in unrecorded_package.stderr

    spec.write(
      """{"version":1,"packages":[{"package":"alpha","generator":"test","tools":[{"name":"xsh","version":"in-tree"}],"sources":["alpha source"],"command":"generate alpha","outputs":["files/generated/a.txt"],"support":[]}]}""",
    )?
    (generated / "b.txt").write("b\n")?
    let unrecorded_file = run_maintenance_census(root, spec)?
    assert !unrecorded_file.ok
    assert "generated file has no maintenance input: alpha files/generated/b.txt" in unrecorded_file.stderr

    (generated / "b.txt").remove()?
    let valid = run_maintenance_census(root, spec)?
    assert valid.ok, valid.stderr
    assert "maintenance census verified: 1 packages" in valid.stdout
  }
}

test test_maintenance_census_rejects_incomplete_record {
  tempdir scratch {
    let root = scratch / "packages"
    let generated = root / "alpha/files/generated"
    generated.mkdir()
    (generated / "a.txt").write("a\n")?
    let spec = scratch / "maintenance.json"
    spec.write(
      """{"version":1,"packages":[{"package":"alpha","generator":"","tools":[{"name":"xsh","version":"in-tree"}],"sources":["alpha source"],"command":"generate alpha","outputs":["files/generated/a.txt"],"support":[]}]}""",
    )?
    let result = run_maintenance_census(root, spec)?
    assert !result.ok
    assert "maintenance record is missing package, generator or command" in result.stderr
  }
}
