use infra.declare
use infra.engine
use infra.model
use infra.report
use infra.testing
use infra.workload

proc settings(dir: Path, jobs: Int = 4, policy: engine.FailurePolicy = .Host) -> engine.Settings {
  engine.Settings(jobs:, policy:, lock_path: f"{dir}/.lock-{{host}}")
}

const fake_xinit = r"""
#!/bin/sh
dir=$XINIT_FAKE_DIR
name=$2
state=down
if [ -f "$dir/$name.state" ]; then state=$(cat "$dir/$name.state"); fi
if [ "$1" = status ]; then
  if [ "$state" = running ]; then ready=true; else ready=false; fi
  printf '%s %s pid=1 ready=%s log=append desired=up restarts=0\n' "$name" "$state" "$ready"
  exit 0
fi
printf '%s %s\n' "$1" "$name" >> "$dir/actions.log"
case $1 in
  start|restart) printf 'running\n' > "$dir/$name.state" ;;
  stop) printf 'down\n' > "$dir/$name.state" ;;
  reload) ;;
  *) echo "unexpected action $1" >&2; exit 64 ;;
esac
"""

proc xinit_fixture(dir: Path) [fs, error] {
  let bin = fp"{dir}/bin"
  bin.mkdir()
  fp"{bin}/xinit".write(fake_xinit, mode: 0o755)
  let services = fp"{dir}/services"
  services.mkdir()
  fp"{services}/logger.xsh".write("service\n")
  fp"{dir}/logger.state".write("running\n")
}

proc prepare(hosts: List[workload.Workload]) [fs, env, error] -> Result[workload.Prepared, Error] {
  workload.prepare(hosts)
}

pure on(name: Str, resources: List[model.Resource]) -> workload.Workload {
  workload.Workload(host: testing.local_host(name), resources:)
}

pure logged(id: Str, log: Path, host: Str) -> Result[model.Resource, Error] {
  declare.command(
    id:,
    argv: ["sh", "-c", "echo start $0 $1 >> \"$2\"; sleep 0.4; echo end $0 $1 >> \"$2\"", id, host, f"{log}"],
    always: true,
  )
}

proc lines_of(log: Path) [fs] -> List[Str] {
  (log.read_text() ?? "").lines()
}

pure first_index(lines: List[Str], needle: Str) -> Int {
  for index in range(lines.len()) {
    return index when needle in lines[index]
  }

  -1
}

pure last_index(lines: List[Str], needle: Str) -> Int {
  var found = -1
  for index in range(lines.len()) {
    if needle in lines[index] {
      found = index
    }
  }

  found
}

test every_host_finishes_an_operation_before_any_host_starts_the_next { |ctx|
  let dir = test.temp_dir(ctx)?
  let log = fp"{dir}/log"
  let hosts = ["h1", "h2", "h3"] |> map { |name| on(name, [logged("one", log, name)?, logged("two", log, name)?]) } |> collect()
  let result = engine.apply(prepare(hosts)?, settings(dir, jobs: 3))
  assert report.exit_status(result) == 0
  let lines = lines_of(log)
  assert lines.len() == 12
  let first_two = first_index(lines, " two ")
  let last_one = last_index(lines, " one ")
  assert first_two >= 0 and last_one >= 0
  assert last_one < first_two, f"operation two started before one finished: {lines.join("|")}"
}

test the_job_bound_limits_how_many_hosts_run_at_once { |ctx|
  let dir = test.temp_dir(ctx)?
  let log = fp"{dir}/log"
  let hosts = ["h1", "h2", "h3"] |> map { |name| on(name, [logged("one", log, name)?]) } |> collect()
  let serial = engine.apply(prepare(hosts)?, settings(dir, jobs: 1))
  assert report.exit_status(serial) == 0
  let kinds = lines_of(log) |> map .split(" ")[0] |> collect()
  assert kinds == ["start", "end", "start", "end", "start", "end"]

  let wide = fp"{dir}/wide"
  let wide_hosts = ["h1", "h2", "h3"] |> map { |name| on(name, [logged("one", wide, name)?]) } |> collect()
  let parallel = engine.apply(prepare(wide_hosts)?, settings(dir, jobs: 3))
  assert report.exit_status(parallel) == 0
  let overlapped = lines_of(wide) |> map .split(" ")[0] |> collect()
  assert overlapped[0..3] == ["start", "start", "start"]
}

test several_changed_files_coalesce_into_one_trigger { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let counter = fp"{dir}/runs"
  let resources = [
    declare.file(id: "a", at: f"{dir}/a", text: "1\n")?,
    declare.file(id: "b", at: f"{dir}/b", text: "2\n")?,
    declare.command(id: "reload", argv: ["sh", "-c", "echo run >> \"$0\"", f"{counter}"], run_on: ["a", "b"])?,
  ]
  let prepared = prepare([on("h", resources)])?
  let first = engine.apply(prepared, settings(dir))
  assert testing.status_of(first, "h", "reload") == "changed"
  assert lines_of(counter) == ["run"]
  let second = engine.apply(prepared, settings(dir))
  assert testing.status_of(second, "h", "reload") == "skipped"
  assert lines_of(counter) == ["run"]
  fp"{dir}/b".write("changed elsewhere\n")
  let third = engine.apply(prepared, settings(dir))
  assert lines_of(counter) == ["run", "run"]
  assert testing.status_of(third, "h", "b") == "changed"
}

test absent_resources_are_removed_and_never_recursively { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  fp"{dir}/file".write("x")
  fp"{dir}/empty".mkdir()
  fp"{dir}/full".mkdir()
  fp"{dir}/full/keep".write("x")
  fp"{dir}/link".symlink(to: p"file")
  let resources = [
    declare.file(id: "file", at: f"{dir}/file", presence: .Absent)?,
    declare.directory(id: "empty", at: f"{dir}/empty", presence: .Absent)?,
    declare.directory(id: "full", at: f"{dir}/full", presence: .Absent)?,
    declare.symlink(id: "link", at: f"{dir}/link", presence: .Absent)?,
  ]
  let result = engine.apply(prepare([on("h", resources)])?, settings(dir, policy: .Continue))
  assert testing.status_of(result, "h", "file") == "changed"
  assert testing.status_of(result, "h", "empty") == "changed"
  assert testing.status_of(result, "h", "link") == "changed"
  assert testing.status_of(result, "h", "full") == "failed"
  assert fp"{dir}/full/keep".exists()?
  assert ! fp"{dir}/file".exists()?
}

test a_command_that_outlives_its_timeout_has_an_unknown_outcome_and_is_not_retried { |ctx|
  let dir = test.temp_dir(ctx)?
  let counter = fp"{dir}/runs"
  let resources = [
    declare.command(id: "slow", argv: ["sh", "-c", "echo run >> \"$0\"; sleep 5", f"{counter}"], always: true, timeout_seconds: 1)?,
    declare.file(id: "after", at: f"{dir}/after", text: "x", needs: ["slow"])?,
  ]
  let result = engine.apply(prepare([on("h", resources)])?, settings(dir))
  assert testing.status_of(result, "h", "slow") == "unknown"
  assert testing.status_of(result, "h", "after") == "blocked"
  assert lines_of(counter) == ["run"]
  assert report.exit_status(result) == 3
}

test secret_values_never_reach_a_report { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  env ({XINFRA_TEST_SECRET: "hunter2-secret"}) {
    let resources = [
      declare.file(id: "key", at: f"{dir}/key", secret_env: "XINFRA_TEST_SECRET", mode: 0o600)?,
      declare.command(id: "leak", argv: ["sh", "-c", "echo token=$(cat \"$0\") >&2; exit 3", f"{dir}/key"], always: true, needs: ["key"])?,
    ]
    let prepared = prepare([on("h", resources)])?
    let planned = engine.survey(.Plan, prepared, settings(dir))
    let applied = engine.apply(prepared, settings(dir))
    for result in [planned, applied] {
      let text = report.text(result, true)
      let document = report.json_document(result)?
      let lines = report.json_lines(result)?
      for rendered in [text, document, lines] {
        assert "hunter2-secret" not in rendered
      }
    }
    assert testing.status_of(applied, "h", "leak") == "failed"
    assert fp"{dir}/key".read_text()? == "hunter2-secret"
    assert fp"{dir}/key".metadata()?.mode % 4096 == 0o600
  }
}

test unset_secrets_and_missing_sources_are_refused_before_any_mutation { |ctx|
  let dir = test.temp_dir(ctx)?
  let missing_secret = [declare.file(id: "key", at: f"{dir}/key", secret_env: "XINFRA_TEST_UNSET_VARIABLE")?]
  assert prepare([on("h", missing_secret)]) is Err(_)
  let missing_source = [declare.file(id: "src", at: f"{dir}/src", source: fp"{dir}/nope")?]
  assert prepare([on("h", missing_source)]) is Err(_)
  let duplicate = [declare.file(id: "x", at: f"{dir}/x", text: "1")?, declare.file(id: "x", at: f"{dir}/y", text: "1")?]
  assert prepare([on("h", duplicate)]) is Err(_)
  assert ! fp"{dir}/x".exists()?
}

test hostile_paths_converge_like_any_other { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let odd = f"{dir}/it's a \"dir\"\nwith $(newline) -x"
  let resources = [
    declare.directory(id: "odd", at: odd)?,
    declare.file(id: "file", at: f"{odd}/-leading hyphen \\ file", text: "ok\n", needs: ["odd"])?,
    declare.symlink(id: "link", at: f"{odd}/link; rm -rf ~", target: "-leading hyphen \\ file", needs: ["file"])?,
  ]
  let prepared = prepare([on("h", resources)])?
  let first = engine.apply(prepared, settings(dir))
  for id in ["odd", "file", "link"] {
    assert testing.status_of(first, "h", id) == "changed", id
  }
  let second = engine.apply(prepared, settings(dir))
  for id in ["odd", "file", "link"] {
    assert testing.status_of(second, "h", id) == "unchanged"
  }
  assert fp"{odd}/-leading hyphen \\ file".read_text()? == "ok\n"
}

test apply_recomputes_from_current_facts_not_from_the_plan { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let resources = [declare.file(id: "f", at: f"{dir}/f", text: "same\n")?]
  let prepared = prepare([on("h", resources)])?
  let planned = engine.survey(.Plan, prepared, settings(dir))
  assert testing.status_of(planned, "h", "f") == "drift"
  fp"{dir}/f".write("same\n", mode: 0o644)
  let applied = engine.apply(prepared, settings(dir))
  assert testing.status_of(applied, "h", "f") == "unchanged"
}

test a_plan_marks_resources_that_depend_on_a_planned_change_as_conditional { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let resources = [
    declare.directory(id: "d", at: f"{dir}/d")?,
    declare.file(id: "f", at: f"{dir}/d/f", text: "x", needs: ["d"])?,
  ]
  let planned = engine.survey(.Plan, prepare([on("h", resources)])?, settings(dir))
  guard let entry = testing.entry_of(planned, "h", "f") else {
    assert false, "no entry"
    return
  }

  assert entry.conditional
  guard let root = testing.entry_of(planned, "h", "d") else {
    assert false, "no entry"
    return
  }

  assert ! root.conditional
}

test a_binary_source_file_is_replaced_atomically_and_streamed { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let source = fp"{dir}/source.bin"
  run dd if=/dev/urandom of=$source bs=1M count=20 status=none
  let resources = [declare.file(id: "blob", at: f"{dir}/blob", source:, mode: 0o600)?]
  let prepared = prepare([on("h", resources)])?
  let first = engine.apply(prepared, settings(dir))
  assert testing.status_of(first, "h", "blob") == "changed"
  assert hash.sha256(fp"{dir}/blob")?.hex() == hash.sha256(source)?.hex()
  let second = engine.apply(prepared, settings(dir))
  assert testing.status_of(second, "h", "blob") == "unchanged"
}

test owed_runs_are_recorded_where_a_reboot_keeps_them {
  assert engine.owed_path("/run/xinfra.lock", "h") == "/var/lib/xinfra.lock.owed"
  assert engine.owed_path("/run/deploy/{host}.lock", "h") == "/var/lib/h.lock.owed"
  assert engine.owed_path("/var/tmp/{host}.lock", "h") == "/var/tmp/h.lock.owed"
}

test an_owed_restart_and_triggered_command_survive_a_failed_apply { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  xinit_fixture(dir)
  let conf = fp"{dir}/conf"
  let marker = fp"{dir}/ready"
  let notified = fp"{dir}/notify.log"
  let search = e"PATH"?
  env ({PATH: f"{dir}/bin:{search}", XINIT_SERVICE_DIR: f"{dir}/services", XINIT_FAKE_DIR: f"{dir}"}) {
    let resources = [
      declare.file(id: "conf", at: f"{conf}", text: "one\n")?,
      declare.command(id: "gate", argv: ["sh", "-c", "test -e \"$0\"", f"{marker}"], always: true)?,
      declare.xinit_service(id: "restart", name: "logger", running: true, restart_on: ["conf"])?,
      declare.command(id: "notify", argv: ["sh", "-c", "echo run >> \"$0\"", f"{notified}"], run_on: ["conf"])?,
    ]
    let prepared = prepare([on("h", resources)])?
    let first = engine.apply(prepared, settings(dir))
    assert testing.status_of(first, "h", "conf") == "changed"
    assert testing.status_of(first, "h", "gate") == "failed"
    assert testing.status_of(first, "h", "restart") == "blocked"
    assert testing.status_of(first, "h", "notify") == "blocked"
    assert report.exit_status(first) == 3
    assert lines_of(fp"{dir}/actions.log") == []
    assert ! notified.exists()?
    assert fp"{dir}/.lock-h.owed".exists()?

    let planned = engine.survey(.Plan, prepared, settings(dir))
    assert testing.status_of(planned, "h", "restart") == "drift"
    assert testing.status_of(planned, "h", "notify") == "drift"
    guard let restart_plan = testing.entry_of(planned, "h", "restart") else {
      assert false, "no restart plan"
      return
    }

    assert restart_plan.changes.len() == 1
    assert restart_plan.changes[0].field == "notify"
    assert restart_plan.changes[0].from == "owed"
    assert restart_plan.changes[0].to == "restart"
    guard let notify_plan = testing.entry_of(planned, "h", "notify") else {
      assert false, "no notify plan"
      return
    }

    assert notify_plan.act == "run"
    assert notify_plan.changes.len() == 1
    assert notify_plan.changes[0].field == "trigger"
    assert notify_plan.changes[0].from == "owed"
    assert notify_plan.changes[0].to == "changed"
    let checked = engine.survey(.Check, prepared, settings(dir))
    assert report.exit_status(checked) == 1
    assert testing.status_of(checked, "h", "restart") == "drift"
    assert testing.status_of(checked, "h", "notify") == "drift"

    marker.write("fixed\n")
    let second = engine.apply(prepared, settings(dir))
    assert testing.status_of(second, "h", "conf") == "unchanged"
    assert testing.status_of(second, "h", "gate") == "changed"
    assert testing.status_of(second, "h", "restart") == "changed"
    assert testing.status_of(second, "h", "notify") == "changed"
    assert report.exit_status(second) == 0
    assert lines_of(fp"{dir}/actions.log") == ["restart logger"]
    assert lines_of(notified) == ["run"]
    assert ! fp"{dir}/.lock-h.owed".exists()?

    let third = engine.apply(prepared, settings(dir))
    assert testing.status_of(third, "h", "conf") == "unchanged"
    assert testing.status_of(third, "h", "gate") == "changed"
    assert testing.status_of(third, "h", "restart") == "unchanged"
    assert testing.status_of(third, "h", "notify") == "skipped"
    assert report.exit_status(third) == 0
    assert lines_of(fp"{dir}/actions.log") == ["restart logger"]
    assert lines_of(notified) == ["run"]
    assert ! fp"{dir}/.lock-h.owed".exists()?
  }
}

test a_full_disk_does_not_forget_the_runs_still_owed { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let ready = fp"{dir}/ready"
  let room = fp"{dir}/room"
  let ran = fp"{dir}/ran.log"
  let bin = fp"{dir}/bin"
  bin.mkdir()
  # On a full disk cat reports the failed write. BusyBox awk loses what it writes to a file and still exits with 0.
  fp"{bin}/cat".write("""#!/bin/sh
[ -e "$ROOM" ] || [ $# -gt 0 ] || { echo 'cat: write error: No space left on device' >&2; exit 1; }
exec /usr/bin/cat "$@"
""", mode: 0o755)
  fp"{bin}/awk".write("""#!/bin/sh
[ -e "$ROOM" ] || [ ! -f /proc/self/fd/1 ] || exit 0
exec /usr/bin/awk "$@"
""", mode: 0o755)
  let search = e"PATH"?
  env ({PATH: f"{bin}:{search}", ROOM: f"{room}"}) {
    let resources = [
      declare.file(id: "conf", at: f"{dir}/conf", text: "one\n")?,
      declare.command(id: "gate", argv: ["test", "-e", f"{ready}"], always: true)?,
      declare.command(id: "web", argv: ["sh", "-c", "echo web >> \"$0\"", f"{ran}"], run_on: ["conf"])?,
      declare.command(id: "cache", argv: ["sh", "-c", "test -e \"$1\" && echo cache >> \"$0\"", f"{ran}", f"{room}"], run_on: ["conf"])?,
      declare.command(id: "net", argv: ["sh", "-c", "echo net >> \"$0\"", f"{ran}"], run_on: ["conf"])?,
    ]
    let prepared = prepare([on("h", resources)])?
    room.write("")
    let interrupted = engine.apply(prepared, settings(dir))
    assert testing.status_of(interrupted, "h", "gate") == "failed"

    ready.write("")
    room.remove()
    let full = engine.apply(prepared, settings(dir))
    assert report.exit_status(full) == 3
    assert lines_of(ran) == ["web"]
    let told = testing.entry_of(full, "h", "web")?.detail ?? ""
    assert "No space left on device" in told, told
    assert "still owed and run again on the next apply: web, cache, net" in told, told

    room.write("")
    let checked = engine.survey(.Check, prepared, settings(dir))
    assert testing.status_of(checked, "h", "cache") == "drift"
    assert testing.status_of(checked, "h", "net") == "drift"
    let repaired = engine.apply(prepared, settings(dir))
    assert report.exit_status(repaired) == 0
    assert lines_of(ran)[-2..] == ["cache", "net"]
    assert ! fp"{dir}/.lock-h.owed".exists()?
  }
}

test the_abort_policy_stops_every_host_after_a_failure { |ctx|
  testing.require_linux_target()
  let dir = test.temp_dir(ctx)?
  let failing = [declare.file(id: "one", at: f"{dir}/nope/x", text: "x")?, declare.file(id: "two", at: f"{dir}/two-bad", text: "x")?]
  let fine = [declare.file(id: "one", at: f"{dir}/one-good", text: "x")?, declare.file(id: "two", at: f"{dir}/two-good", text: "x")?]
  let hosts = [on("bad", failing), on("good", fine)]
  let result = engine.apply(prepare(hosts)?, settings(dir, policy: .Abort))
  assert testing.status_of(result, "bad", "one") == "failed"
  assert testing.status_of(result, "good", "one") == "changed"
  assert testing.status_of(result, "good", "two") == "blocked"
  assert ! fp"{dir}/two-good".exists()?
}
