##! Behavior coverage for what the execution census concludes from a guest's record.
use pm.fingerprint
use pm.generation
use pm.recipe
use pm.types as pm_types
use system.execution_census as census

test census_only_reports_matching_target_inputs [fs, env, error] {
  let root = fs.cwd()?
  let target = pm_types.X86_64LinuxMusl
  let pkg = recipe.load_package_for_target(root / "packages/xtty", target)?
  let digest = fingerprint.package_build_input(root, pkg, target)?
  let receipt = pm_types.GenerationReceipt(
    format: "test", generation_sha256: "test", build_plan_sha256: "test", root_sha256: "test",
    profile: {name: "test", overlay_sha256: "test", replacements: [], state_format: null},
    target:, runtime_roots: ["xtty"], artifacts: [{package_name: "xtty", package_id: "xtty", artifact_key: "terminal"}],
  )
  let pins = census.source_pins(root, receipt, {terminal: digest})?.get("terminal")?
  assert pins.len() == 1 and pins[0].repository == "laputa-systems/xtty"
  let source = pkg.upstream_sources[0]
  assert pins[0].revision.byte_len() == 40 and pins[0].revision in source.source.display()
  assert pins[0].sha256 == fingerprint.applicable_checksum(source, target)?
  assert pins[0].sha256 != fingerprint.applicable_checksum(source, pm_types.Aarch64LinuxMusl)?
  assert census.source_pins(root, receipt, {terminal: "different"})?.is_empty()
}

# A boot in which PID 1 is first the census agent and then the system's init, a script starts a program that ends within a millisecond, and the agent starts something itself.
const TRACE = """# tracer: nop
          <idle>-0       [000] d..1.     0.500000: sched_process_fork: comm=swapper/0 pid=0 child_comm=swapper/0 child_pid=1
             xsh-1       [000] .....     1.000000: sched_process_exec: filename=/usr/lib/laputa/qemu-workstation-census.xsh pid=1 old_pid=1
             xsh-1       [000] .....     1.000100: tracing_mark_write: census-armed
             xsh-1       [000] .....     1.100000: sched_process_exec: filename=/init pid=1 old_pid=1
             xsh-1       [000] .....     1.100100: xsh: (0x7f0000001000) arg1="--" arg2="/init" arg3=(fault)
             xsh-1       [000] .....     1.200000: sched_process_fork: comm=xsh pid=1 child_comm=xsh child_pid=20
        two words-20     [001] .....     1.200500: sched_process_exec: filename=/bin/xsh pid=20 old_pid=20
             xsh-20      [001] .....     1.200600: xsh: (0x7f0000001000) arg1="/usr/lib/laputa/service.xsh" arg2=(fault) arg3=(fault)
             xsh-20      [001] .....     1.300000: sched_process_fork: comm=xsh pid=20 child_comm=xsh child_pid=21
             xsh-21      [002] .....     1.300100: sched_process_exec: filename=/usr/bin/brief pid=21 old_pid=21
           brief-21      [002] .....     1.300500: sched_process_exit: comm=brief pid=21 prio=120 group_dead=true
             xsh-1       [000] .....     1.500000: sched_process_fork: comm=xsh pid=1 child_comm=xsh child_pid=31
             xsh-31      [000] .....     1.500100: sched_process_exec: filename=/usr/bin/xsh pid=31 old_pid=31
             xsh-31      [000] .....     1.500200: xsh: (0x7f0000001000) arg1="/usr/lib/laputa/qemu-workstation-census.xsh" arg2=(fault) arg3=(fault)
             xsh-31      [000] .....     1.600000: sched_process_fork: comm=xsh pid=31 child_comm=xsh child_pid=32
             xsh-32      [000] .....     1.600100: sched_process_exec: filename=/usr/bin/only-the-census pid=32 old_pid=32
             xsh-31      [000] .....     2.000000: 0xffffffff8142254a: census-scenario idle
             xsh-31      [000] .....     3.000000: tracing_mark_write: census-scenario end
"""

pure resident(pid: Int, parent: Int, program: Str) -> census.Resident {
  {pid, parent, uid: 0, program, argv: program, threads: 2, pss_kib: 100, private_kib: 60, rss_kib: 200}
}

pure observed(trace: Str, lost = 0) -> census.Observed {
  {
    receipt_sha256: "receipt", trace,
    installed_sha256_by_path: {["/usr/bin/brief"]: b"brief".sha256().hex()},
    lost,
    snapshots: [{
      scenario: "idle",
      kernel_threads: 50,
      processes: [resident(1, 0, "/usr/bin/xsh"), resident(20, 1, "/usr/bin/xsh"), resident(31, 1, "/usr/bin/xsh")],
    }],
    files: [
      {path: "/init", kind: .Link, package: "xinit", bytes: 0},
      {path: "/usr/bin/brief", kind: .Executable, package: "tools", bytes: 10},
    ],
    packages: [{name: "tools", files: 1, bytes: 10}],
  }
}

let listed: List[census.Known] = [
  {program: "/init", package: "xinit", disposition: .Core, purpose: "PID 1"},
  {program: "/usr/lib/laputa/service.xsh", package: "", disposition: .Core, purpose: "a service"},
  {program: "/usr/bin/brief", package: "tools", disposition: .OnDemand, purpose: "ends at once"},
]

test census_names_scripts_and_catches_a_program_that_ends_at_once [error] {
  let report = census.report_of(observed(TRACE), "g1", [])?
  assert [f"{one.scenario} {one.program} {one.count} {one.started_by.join(",")}" for one in report.executed] == [
    "boot /init 1 /usr/lib/laputa/qemu-workstation-census.xsh",
    "boot /usr/lib/laputa/service.xsh 1 /init",
    "boot /usr/bin/brief 1 /usr/lib/laputa/service.xsh",
  ]
  assert report.executed[2].shortest_ms == 0.4
  assert report.executed[2].package == "tools"
}

test census_requires_on_demand_file_clients_and_their_exit [error] {
  let base = census.report_of(observed(TRACE), "g1", [])?
  let view = {...base.executed[0], scenario: "files", program: "/usr/bin/view"}
  let see = {...view, scenario: "image", program: "/usr/bin/see"}
  let runs = [view, {...view, scenario: "image"}, see, {...view, scenario: "picker"}]
  let good = {...base, executed: runs, kernel_threads: [{scenario: "files-closed", count: 50}]}
  assert census.file_client_problems(good) == []
  assert census.file_client_problems({...good, executed: [one for one in runs if one != see]}).len() == 1
  assert census.file_client_problems({...good, executed: [@runs, {...view, scenario: "boot"}]}).len() == 1
  assert !census.file_client_problems({...good, executed: [@runs, view]}).is_empty()
  assert census.file_client_problems({...good, resident: [{...base.resident[0], program: see.program}]}).len() == 1
  assert census.file_client_problems({...good, kernel_threads: []}) == ["missing files-closed snapshot"]
}

test census_excludes_only_the_proof_disk_setup_before_the_probe [error] {
  let setup = """             sh-1       [000] .....     0.600000: sched_process_exec: filename=/usr/bin/sh pid=1 old_pid=1
              sh-1       [000] .....     0.650000: sched_process_fork: comm=sh pid=1 child_comm=sh child_pid=75
             xsh-75      [000] .....     0.700000: sched_process_exec: filename=/usr/bin/xsh pid=75 old_pid=75
              sh-1       [000] .....     0.750000: sched_process_fork: comm=sh pid=1 child_comm=sh child_pid=80
             xsh-80      [000] .....     0.800000: sched_process_exec: filename=/usr/bin/xsh pid=80 old_pid=80
"""
  assert census.report_of(observed(setup + TRACE), "g1", [])? == census.report_of(observed(TRACE), "g1", [])?
  let fork = "             xsh-1       [001] .....     1.000050: sched_process_fork: comm=xsh pid=1 child_comm=xsh child_pid=82\n"
  let threaded = TRACE.replace("             xsh-1       [000] .....     1.000100", with: f"{fork}             xsh-82      [000] .....     1.000100")
  assert census.report_of(observed(setup + threaded), "g1", [])? == census.report_of(observed(TRACE), "g1", [])?
  assert census.report_of(observed(setup.replace("/usr/bin/sh", with: "/unexpected") + TRACE), "g1", []) is Err(_)
  assert census.report_of(observed(TRACE.replace("census-armed", with: "unrelated")), "g1", []) is Err(_)
}

test census_names_the_program_that_starts_itself_again [error] {
  let again = "          brief-21      [002] .....     1.300400: sched_process_exec: filename=/proc/self/exe pid=21 old_pid=21\n"
  let report = census.report_of(observed(TRACE.replace("          brief-21 ", with: f"{again}          brief-21 ")), "g1", [])?
  assert [one.count for one in report.executed if one.program == "/usr/bin/brief"] == [2]
}

test census_lists_native_code_no_component_list_describes [error] {
  assert census.report_of(observed(TRACE), "g1", ["tools"])?.native_gaps == []
  assert census.report_of(observed(TRACE), "g1", [])?.native_gaps == [{package: "tools", files: 1, bytes: 10}]
}

test census_leaves_out_its_own_processes [error] {
  let report = census.report_of(observed(TRACE), "g1", [])?
  assert [one.program for one in report.resident] == ["/init", "/usr/lib/laputa/service.xsh"]
  assert report.resident[0].threads == 2
  assert census.problems_of(report, listed) == []
}

test census_names_what_the_list_does_not_explain [error] {
  let report = census.report_of(observed(TRACE), "g1", [])?
  let problems = census.problems_of(report, [row for row in listed if row.program not in ["/usr/bin/brief", "/usr/lib/laputa/service.xsh"]])
  assert problems.len() == 3
  assert "/usr/lib/laputa/service.xsh ran 1 times" in problems[0]
  assert "/usr/bin/brief ran 1 times" in problems[1]
  assert "idle: /usr/lib/laputa/service.xsh stayed resident" in problems[2]
}

test census_finds_a_replaced_program_wherever_it_is_left [error] {
  let report = census.report_of(observed(TRACE), "generation", [])?
  assert census.replaced_problems(report, ["brief-tools"], ["absent"]) == []
  assert census.replaced_problems(report, ["absent"], ["absent"]) == ["the package absent is in the graph"]
  let found = census.replaced_problems(report, [], ["brief"])
  assert "/usr/bin/brief is installed" in found and "boot: /usr/bin/brief ran" in found
}

test census_rejects_a_wrong_owner_and_a_row_without_a_purpose [error] {
  let report = census.report_of(observed(TRACE), "g1", [])?
  let rows = [{...row, package: if row.program == "/usr/bin/brief" { "other" } else { row.package }, purpose: if row.program == "/init" { " " } else { row.purpose }} for row in listed]
  let problems = census.problems_of(report, rows)
  assert problems == ["/init has no purpose", "/usr/bin/brief belongs to 'tools', not 'other'"]
}

test census_fails_on_a_record_it_cannot_trust [error] {
  assert census.report_of(observed(TRACE, lost: 3), "g1", []) is Err(_)
  assert census.report_of(observed(TRACE.replace("census-scenario end", with: "")), "g1", []) is Err(_)
  let nameless = TRACE.replace("arg1=\"/usr/lib/laputa/service.xsh\" arg2=(fault) arg3=(fault)", with: "").replace(": xsh: (0x7f0000001000) \n", with: ": sched_process_exit: pid=999\n")
  assert census.report_of(observed(nameless), "g1", []) is Err(_)
}

test census_reports_what_changed_between_two_boots [error] {
  let before = census.report_of(observed(TRACE), "g1", [])?
  let after = {
    ...before,
    executed: [one for one in before.executed if one.program != "/usr/bin/brief"],
    packages: [{name: "tools", files: 1, bytes: 4}],
  }
  assert census.changes_of(before, before) == []
  assert census.changes_of(before, after) == ["runs boot: /usr/bin/brief 1 -> 0", "installed tools -6 bytes"]
}

test census_binds_native_files_to_the_installed_artifact [fs, error] {
  let table = json.read(p"qualification/native-census/components.json")?
  let providers = json.get(table, ["providers"])?.require(List[census.Provider])?
  let migrations = json.get(table, ["workstation"])?.require(List[census.Migration])?
  let record = observed(TRACE)
  census.verify_receipt(record, "receipt")?
  assert census.verify_receipt(record, "different receipt") is Err(_)
  assert census.verify_receipt({...record, installed_sha256_by_path: {}}, "receipt") is Err(_)
  assert census.verify_receipt({...record, installed_sha256_by_path: {["/init"]: b"link".sha256().hex()}}, "receipt") is Err(_)
  assert census.verify_receipt({...record, installed_sha256_by_path: {["/usr/bin/brief"]: "bad"}}, "receipt") is Err(_)
  assert census.verify_receipt({...record, files: [@record.files, record.files[1]]}, "receipt") is Err(_)
  let files: List[census.Installed] = [
    {path: "/usr/lib/libc.so", kind: .Library, package: "musl", bytes: 15},
    {path: "/usr/bin/brief", kind: .Executable, package: "ghostty-custom", bytes: 10},
    {path: "/usr/bin/new", kind: .Executable, package: "", bytes: 16},
    {path: "/usr/bin/alias", kind: .Link, package: "ghostty-custom", bytes: 0},
    {path: "/usr/lib/buildlib/sdk.xsh", kind: .Script, package: "buildlib", bytes: 42},
  ]
  let report = census.report_of({...record, files}, "g1", [])?
  let artifacts = [
    {package_name: "ghostty-custom", package_id: "ghostty-custom-1", artifact_key: "first"},
    {package_name: "musl", package_id: "musl-2", artifact_key: "second"},
    {package_name: "buildlib", package_id: "buildlib-1", artifact_key: "third"},
  ]
  let rows = census.closure_of(report, artifacts, providers, migrations)?
  assert rows.len() == 5
  assert rows[0].language == null and rows[0].replacement == null
  assert rows[0].repository == "joshuarli/ghostty"
  assert rows[1].path == "/usr/bin/brief" and rows[1].qualification == .ExecutedHere
  assert rows[1].provider == "ghostty-custom" and rows[1].artifact_key == "first"
  assert rows[1].repository == "joshuarli/ghostty" and rows[1].replacement == "XTTY"
  assert rows[2].artifact_key == null and rows[2].provider == null
  assert rows[3].language == "XSH" and rows[3].repository == "laputa-systems/buildlib"
  assert rows[4].language == "C" and rows[4].qualification == .PresentOnly
  assert rows[4].replacement == "Crabc" and rows[4].artifact_key == "second"
  assert census.closure_of(report, [], providers, migrations) is Err(_)
  assert census.closure_of(report, artifacts, providers, [@migrations, @migrations]) is Err(_)
}

test census_requires_both_overlay_and_guest_bytes [fs, error] { |ctx|
  let overlay = test.temp_dir(ctx, name: "overlay")?
  let script = overlay / "command"
  script.write("hello")
  let digest = generation.overlay_digest(overlay)?
  let row: census.ClosureEntry = {
    path: "/command", kind: .Script, provider: null, package_id: null, artifact_key: null,
    repository: null, language: null, replacement: null, qualification: .PresentOnly,
  }
  let measured = {["/command"]: hash.sha256(script)?.hex()}
  let owned: census.ClosureEntry = {...row, provider: "package"}
  let link: census.ClosureEntry = {...row, kind: .Link}
  let files = census.overlay_files(overlay, digest, measured, [row, owned, link])?
  assert files[0] == {...row, repository: "laputa-systems/laputa"}
  assert files[1] == owned and files[2] == link
  assert census.proof_paths(measured, measured, [row])? == ["/command"]
  assert census.proof_paths({}, measured, [row])?.is_empty()
  assert census.proof_paths(measured, {}, [row]) is Err(_)
  assert census.proof_paths(measured, {["/command"]: "wrong"}, [row]) is Err(_)
  for other in files {
    assert census.proof_paths(measured, measured, [other]) is Err(_)
  }
  assert census.overlay_files(overlay, digest, {["/command"]: b"changed".sha256().hex()}, [row])? == [row]
  (overlay / "other").write("unrelated")
  assert census.overlay_files(overlay, digest, measured, [row])? == [row]
}

test census_rejects_retired_native_paths_without_execution_or_a_previous_boot [error] {
  let report = census.report_of(observed(TRACE), "g1", [])?
  let file = census.Installed(path: "/usr/bin/unused", kind: .Executable, package: "", bytes: 21)
  let former = census.Migration(
    package: "old-tool", language: "Rust", repository: null, replacement: "XSH",
    retired_native_paths: [file.path],
  )
  let unobserved = {...report, installed: [file]}
  assert census.closure_of(unobserved, [], [], [former]) is Err(_)
  let artifacts = [{package_name: "other", package_id: "other-1", artifact_key: "new"}]
  let renamed: census.Installed = {...file, package: "other", kind: .Library}
  assert census.closure_of({...report, installed: [renamed]}, artifacts, [], [former]) is Err(_)
  let planned: census.Migration = {...former, retired_native_paths: null}
  assert census.closure_of(unobserved, [], [], [planned])?.len() == 1
  let allowed: List[census.FileKind] = [.Script, .Link]
  for kind in allowed {
    assert census.closure_of({...report, installed: [{...file, kind}]}, [], [], [former])?.len() == 1
  }
  for invalid in [["usr/bin/unused"], ["/"], ["/usr/../bin/unused"], [file.path, file.path]] {
    assert census.closure_of({...report, installed: []}, [], [], [{...former, retired_native_paths: invalid}]) is Err(_)
  }
}

test census_native_closure_rejects_swaps_even_at_equal_count [error] {
  let base = census.report_of(observed(TRACE), "g1", [])?
  let tool = base.installed[1]
  let empty = {...base, installed: []}
  assert census.native_additions(base, base) == []
  assert census.native_additions(base, empty) == []
  assert census.native_additions(empty, base) == ["new native /usr/bin/brief from tools"]
  assert census.native_additions(base, {...base, installed: [{...tool, package: "other"}]}) == ["new native /usr/bin/brief from other"]
  assert census.native_additions(base, {...base, installed: [{...tool, kind: .Library}]}) == ["new native /usr/bin/brief from tools"]
}
