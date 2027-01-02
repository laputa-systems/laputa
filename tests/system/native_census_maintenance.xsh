use system.build_closure as build_closure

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

test test_maintenance_ratchet_rejects_added_tool_and_accepts_version_bump {
  let baseline = json.read(p"qualification/native-census/maintenance.json")?.require(build_closure.MaintenanceSpec)?
  let manifest = json.read(p"packages/linux/regeneration.json")?.require(build_closure.MaintenanceManifest)?

  let added_packages = collect {
    for pkg in baseline.packages {
      yield if pkg.package == "fontconfig" {
        {...pkg, tools: pkg.tools + [{name: "new-tool", version: "1.0"}]}
      } else {
        pkg
      }
    }
  }
  let added_spec = {...baseline, packages: added_packages}
  let added = build_closure.maintenance_additions(added_spec, baseline, null, null)
  assert "fontconfig tool new-tool" in added
  assert !build_closure.maintenance_ratchet_ok(added_spec, baseline, null, null)

  let bumped_packages = collect {
    for pkg in baseline.packages {
      yield if pkg.package == "fontconfig" {
        let bumped_tools = collect {
          for tool in pkg.tools {
            yield {...tool, version: "9.9.9"}
          }
        }
        let bumped_sources = collect {
          for source in pkg.sources {
            yield source + " 9.9.9"
          }
        }
        {...pkg, tools: bumped_tools, sources: bumped_sources, outputs: ["files/generated/fontconfig-9.9.9-generated.tar.xz"]}
      } else {
        pkg
      }
    }
  }
  let bumped_spec = {...baseline, packages: bumped_packages}
  assert build_closure.maintenance_ratchet_ok(bumped_spec, baseline, null, null)

  let extra_output_packages = collect {
    for pkg in baseline.packages {
      yield if pkg.package == "mesa-aurora" {
        {...pkg, outputs: pkg.outputs + ["files/generated/mesa-aurora-27.0.0-generated-3.tar.xz"]}
      } else {
        pkg
      }
    }
  }
  let extra_output = build_closure.maintenance_additions({...baseline, packages: extra_output_packages}, baseline, null, null)
  assert extra_output == ["mesa-aurora output files/generated/mesa-aurora-generated-3.tar.xz"]

  let expanded_records = collect {
    for record in manifest.generated {
      yield if record.file == "files/generated/timeconst.h" {
        {...record, tools: record.tools + [{name: "new-tool", version: "1.0"}]}
      } else {
        record
      }
    }
  }
  let expanded_manifest = {...manifest, generated: expanded_records}
  let manifest_added = build_closure.maintenance_additions(baseline, baseline, expanded_manifest, manifest)
  assert "linux tool new-tool" in manifest_added
  assert !build_closure.maintenance_ratchet_ok(baseline, baseline, expanded_manifest, manifest)
}
