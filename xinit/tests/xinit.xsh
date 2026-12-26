type XinitRun = {success: Bool, stdout: Str, stderr: Str}

pure xinit_script() -> Path {
  p"xinit/xinit.xsh"
}

# Native Unix and Linux fakes do not propagate into externally executed XSH binaries.
type HookEnv = {XINIT_TEST_XSH: Str, XINIT_TEST_SCRIPT: Str}

## Where a scanner under test finds the interpreter and the xinit script that run its hooks.
pure hook_env(ctx: TestContext) -> HookEnv {
  {XINIT_TEST_XSH: ctx.xsh_bin.display(), XINIT_TEST_SCRIPT: xinit_script().display()}
}

proc run_xinit(ctx: TestContext, args: List[Str], vars: Record) [fs, process, error] -> Result[XinitRun] {
  let result = test.run_xsh(ctx, xinit_script().read_text()?, [], args, vars, name: "xinit.xsh")?
  {success: result.success, stdout: result.stdout, stderr: result.stderr}
}

proc xinit_text(ctx: TestContext, args: List[Str], vars: Record) -> Result[Str] {
  let result = run_xinit(ctx, args, vars)?
  assert result.success, f"xinit {args.join(" ")} failed: {result.stderr}"
  result.stdout
}

proc write_demo_service(path_value: Path, command: Str, restart_mode: Str, log_none: Bool, cpu_max: Int) [fs, error] {
  var extra = ""

  if log_none {
    extra = f"""{extra}  logging: "off",
"""
  }

  if cpu_max > 0 {
    extra = f"""{extra}  resources: {{cpu_max: {cpu_max}}},
"""
  }

  path_value.write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "demo",
  kind: "longrun",
  command: {command},
  restart: {{mode: "{restart_mode}", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000}},
  targets: ["boot"],
{extra}}}
""")
}

proc write_named_service(path_value: Path, name: Str, command: Str, targets: List[Str], deps: Str, extra = "") {
  path_value.write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "{name}",
  kind: "longrun",
  command: {command},
  restart: {{mode: "never", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000}},
  targets: {json.encode(targets)?},
  dependencies: {{{deps}}},
{extra}}}
""")
}

proc assert_failed_with(result: XinitRun, expected: Str) {
  assert ! result.success, "expected command to fail"
  assert expected in result.stderr
}

test test_inittab_parsing_and_lifecycle [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "inittab")?
  let valid = fp"{root}/valid.inittab"
  let unsupported = fp"{root}/unsupported.inittab"
  let shell_syntax = fp"{root}/shell-syntax.inittab"

  valid.write("""# comment

::sysinit:/bin/echo "boot: ok"
::wait:/bin/echo "wait: ok"
::once:/bin/echo "once: ok"
::restart:/bin/echo restart
::shutdown:/bin/echo "down: ok"
ttyS0::respawn:/bin/echo "login: ttyS0"
ttyS1::poweroff:/bin/echo "login: ttyS1"
""")

  unsupported.write("""::bogus:/bin/echo nope
""")

  shell_syntax.write("""::sysinit:/bin/echo ok && /bin/echo no
""")

  test.unix_fake(ctx, {signal: "TERM"})
  test.linux_fake(ctx, {})
  let output = xinit_text(
    ctx,
    [valid.display()],
    {XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?

  assert output == """boot: ok
wait: ok
down: ok
"""

  test.unix_fake(ctx, {})
  let unsupported_status = run_xinit(
    ctx,
    [unsupported.display()],
    {XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert_failed_with(unsupported_status, "unsupported action 'bogus'")
  let shell_status = run_xinit(
    ctx,
    [shell_syntax.display()],
    {XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert_failed_with(shell_status, "shell syntax")
}

test test_wait_once_respawn_and_poweroff [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "lifecycle")?
  let inittab = fp"{root}/inittab"
  let unix_log = fp"{root}/unix.jsonl"
  let linux_log = fp"{root}/linux.jsonl"

  inittab.write("""::sysinit:/bin/echo boot
::wait:/bin/echo wait
::once:/usr/bin/once-service
::respawn:/usr/bin/respawn-service
""")

  test.unix_fake(ctx, {log: unix_log, event_kind: "child", pid: 1001})
  test.linux_fake(ctx, {})
  let output = xinit_text(
    ctx,
    [inittab.display(), "--launch-limit", "1", "--respawn-delay-ms", "1"],
    {
      XINIT_TEST_EXIT_WHEN_IDLE: "1",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert output == """boot
wait
"""

  let unix_log_text = unix_log.read_text()?
  assert "once-service" in unix_log_text
  assert "respawn-service" in unix_log_text
  for line in unix_log_text.lines() {
    if "once-service" in line { assert "\"new_session\":\"false\"" in line, line }
    if "respawn-service" in line { assert "\"new_session\":\"true\"" in line, line }
  }
  let poweroff_inittab = fp"{root}/poweroff.inittab"

  poweroff_inittab.write("""::sysinit:/bin/echo boot
ttyAMA0::poweroff:/bin/xshi --no-config
""")

  test.unix_fake(ctx, {event_kind: "child", pid: 1000})
  test.linux_fake(ctx, {log: linux_log})
  let poweroff_output = xinit_text(
    ctx,
    [poweroff_inittab.display()],
    {XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?

  assert poweroff_output == """boot
"""

  assert "\"op\":\"poweroff\"" in linux_log.read_text()?
}

test test_fast_shutdown_uses_owned_process_groups [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "fast-shutdown")?
  let inittab = fp"{root}/inittab"
  let unix_log = fp"{root}/unix.jsonl"
  let linux_log = fp"{root}/linux.jsonl"

  inittab.write("""::sysinit:/bin/echo boot
::shutdown:/bin/echo down
::respawn:/usr/bin/daemon
ttyAMA0::poweroff:/bin/xshi --no-config
""")

  test.unix_fake(ctx, {log: unix_log, event_kind: "child", pid: 1001})
  test.linux_fake(ctx, {log: linux_log})
  let output = xinit_text(
    ctx,
    [inittab.display()],
    {XINIT_TEST_FAST_SHUTDOWN: "1", XINIT_TEST_SKIP_FINAL_CLEANUP: "1", XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?

  assert output == """boot
down
"""

  let unix_log_text = unix_log.read_text()?
  assert "\"op\":\"pid1_shutdown\"" in unix_log_text
  assert "\"groups\":\"1000\"" in unix_log_text
  assert "\"term_timeout_ms\":\"0\"" in unix_log_text
  let linux_log_text = linux_log.read_text()?
  assert "\"op\":\"kill_all\"" not in linux_log_text
  assert "\"op\":\"poweroff\"" in linux_log_text
}

test test_service_start_status_stop_and_check [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "service")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  write_demo_service(fp"{service_dir}/demo.xsh", "process.command_argv(\"service\", [\"service\"])", "never", false, 0)
  test.unix_fake(ctx, {log: unix_log})
  let started = xinit_text(
    ctx,
    ["start", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert started == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""

  let state = fp"{run_dir}/demo.json".read_text()?
  assert "\"state\":\"running\"" in state
  assert "\"log\":\"append\"" in state
  assert "log_pid" not in state
  let log_text = unix_log.read_text()?
  assert "spawn_process_group" in log_text
  assert "log_path" in log_text
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""

  test.unix_fake(ctx, {log: unix_log})
  let stopped = xinit_text(
    ctx,
    ["stop", "demo"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?

  assert stopped == """demo down pid=0 ready=false log=append desired=down restarts=0
"""

  let checked = xinit_text(ctx, ["check", f"{service_dir}/demo.xsh"], {})?

  assert checked == """valid 1 service(s): demo
"""
}

test test_check_reports_errors [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "check-errors")?
  let bad = fp"{root}/bad.xsh"
  let missing = fp"{root}/missing.xsh"

  bad.write("""##! Service fixture whose module body fails to check.

pure bad(xs: List[Str]) -> List[Str] {
  xs = ["service"]
  return xs
}

## The service declaration.
export let service = {
  name: "bad",
  command: process.command_argv("service", bad([])),
}
""")

  let bad_status = run_xinit(ctx, ["check", bad.display()], {})?
  assert_failed_with(bad_status, "module-load")
  assert "failed to check" in bad_status.stderr
  let missing_status = run_xinit(ctx, ["check", missing.display()], {})?
  assert_failed_with(missing_status, "xinit-service")
  assert "failed to read service file" in missing_status.stderr
  assert missing.display() in missing_status.stderr
  let old_status = run_xinit(ctx, ["validate", "demo"], {})?
  assert_failed_with(old_status, "xinit-control")
  assert "usage: xinit" in old_status.stderr
}

test test_dependency_planning_boot_list_graph_and_stop_refusal [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "deps")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  write_named_service(
    fp"{service_dir}/logger.xsh",
    "logger",
    "process.command_argv(\"logger\", [\"logger\"])",
    ["boot"],
    "",
  )

  write_named_service(
    fp"{service_dir}/firewall.xsh",
    "firewall",
    "process.command_argv(\"firewall\", [\"firewall\"])",
    ["boot"],
    "before: [\"net\"]",
  )

  write_named_service(
    fp"{service_dir}/net.xsh",
    "net",
    "process.command_argv(\"net\", [\"net\"])",
    ["boot"],
    "need: [\"logger\"], after: [\"firewall\"]",
  )

  write_named_service(
    fp"{service_dir}/app.xsh",
    "app",
    "process.command_argv(\"app\", [\"app\"])",
    ["boot"],
    "need: [\"net\"], uses: [\"logger\"]",
  )

  let graph = xinit_text(ctx, ["graph", "app"], {XINIT_SERVICE_DIR: service_dir.display()})?
  assert "logger: deps=" in graph
  assert "firewall: deps=" in graph
  assert "net: deps=logger,firewall" in graph
  assert "app: deps=net,logger" in graph
  test.unix_fake(ctx, {log: unix_log})
  let boot = xinit_text(
    ctx,
    ["boot"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert "app running" in boot
  assert fp"{run_dir}/logger.json".exists()?
  assert fp"{run_dir}/firewall.json".exists()?
  assert fp"{run_dir}/net.json".exists()?
  assert fp"{run_dir}/app.json".exists()?
  test.unix_fake(ctx, {})
  let listed = xinit_text(
    ctx,
    ["list"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert "app longrun targets=boot state=running ready=true" in listed
  assert "net longrun targets=boot state=running ready=true" in listed
  let stop_net = run_xinit(
    ctx,
    ["stop", "net"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert_failed_with(stop_net, "running dependents: app")
}

test test_ready_and_status_hooks [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "ready")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  fp"{service_dir}/demo.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "demo",
  kind: "longrun",
  command: process.command_argv("demo", ["demo"]),
  restart: {mode: "never"},
}

## The `ready` lifecycle hook.
export proc ready() [fs, process, env, time, error] -> Result[Bool, Error] {
  return true
}

## The `status` lifecycle hook.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  return "detail=ok"
}
""",
  )

  test.unix_fake(ctx, {})
  let started = xinit_text(
    ctx,
    ["start", "demo"],
    {
      ...hook_env(ctx),
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert started == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""

  let status = xinit_text(
    ctx,
    ["status", "demo"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?

  assert status == """demo running pid=1000 ready=true log=append desired=up restarts=0 detail=ok
"""
}

test test_append_logs_and_log_none [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "logs")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  write_demo_service(
    fp"{service_dir}/demo.xsh",
    "process.command_argv(\"/bin/sh\", [\"sh\", \"-c\", \"echo service-out; printf service-err >&2\"])",
    "never",
    false,
    0,
  )

  let started = xinit_text(
    ctx,
    ["start", "demo"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_LOG_ROOT: log_root.display()},
  )?
  assert "demo running" in started
  let current = fp"{log_root}/demo/current"
  wait until "service-out" in current.read_text()? and "service-err" in current.read_text()? within 5s every 20ms
  let records = current.read_lines()? |> sort
  assert records.len() == 2
  assert records |> any { rx"^[-0-9]{10}T[:0-9]{8}\.[0-9]{3}Z out F service-out$".matches(.) }
  assert records |> any { rx"^[-0-9]{10}T[:0-9]{8}\.[0-9]{3}Z err P service-err$".matches(.) }
  assert current.metadata()?.mode % 0o1000 == 0o600
  let logs = xinit_text(ctx, ["logs", "demo"], {XINIT_LOG_ROOT: log_root.display()})?
  assert logs == "service-out\nservice-err\n"
  let last = xinit_text(ctx, ["logs", "-t", "-n", "1", "demo"], {XINIT_LOG_ROOT: log_root.display()})?
  assert rx"^[^ ]+Z err service-err\n$".matches(last), last
  assert xinit_text(ctx, ["logs", "--since", "1h", "demo"], {XINIT_LOG_ROOT: log_root.display()})? == logs
  let none_service_dir = fp"{root}/none-services"
  let none_run_dir = fp"{root}/none-run"
  let none_log_root = fp"{root}/none-logs"
  none_service_dir.mkdir()

  write_demo_service(
    fp"{none_service_dir}/demo.xsh",
    "process.command_argv(\"/bin/true\", [\"true\"])",
    "never",
    true,
    0,
  )

  test.unix_fake(ctx, {})
  let none_started = xinit_text(
    ctx,
    ["start", "demo"],
    {
      XINIT_SERVICE_DIR: none_service_dir.display(),
      XINIT_RUN_DIR: none_run_dir.display(),
      XINIT_LOG_ROOT: none_log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert none_started == """demo running pid=1000 ready=true log=none desired=up restarts=0
"""

  assert ! fp"{none_log_root}/demo/current".exists()?
}

test test_log_records_keep_every_byte_and_rotate_whole [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "records")?
  let source = xinit_policy_source()? + """
let time = "2026-01-02T03:04:05.678Z"
let empty = LogStream(name: "out", fd: 0, pending: b"")
let first = log_records(empty, b"one\\n\\ntw", time, false)
assert first.records == [b"2026-01-02T03:04:05.678Z out F one\\n", b"2026-01-02T03:04:05.678Z out F \\n"]
assert first.channel.pending == b"tw"
let second = log_records(first.channel, b"o\\xff\\n", time, false)
assert second.records == [b"2026-01-02T03:04:05.678Z out F two\\xff\\n"]
assert parse_log_line(bytes.concat([log_record(time, "out", false, b""), b"\\xe2\\x82"])).channel == "out"
assert parse_log_line(b"2026-01-02T03:04:05.678Z said F so").time == ""
assert log_records(first.channel, b"", time, true).records == [b"2026-01-02T03:04:05.678Z out P tw\\n"]
let long = bytes.from_text("x".repeat(log_line_bytes + 5)?)
let pieces = log_records(empty, bytes.concat([long, b"\\n"]), time, false).records
assert [piece.len() for piece in pieces] == [32 + log_line_bytes, 32 + 5]
assert [parse_log_line(piece[..piece.len() - 1]).partial for piece in pieces] == [true, false]

let none = LogDrops(records: 0, bytes: 0, reason: "")
let current = log_path("demo")?
current.parent.mkdir()
let records = [log_record(time, "out", false, bytes.from_text(f"line-{i}")) for i in range(7)]
assert store_records("demo", records, time, none, 3 * records[0].len(), 5) == none
assert rotated_log_path(current, 2)?.read_bytes()? == bytes.concat(records[0..3])
assert rotated_log_path(current, 1)?.read_bytes()? == bytes.concat(records[3..6])
assert current.read_bytes()? == records[6]
assert store_records("demo", records, time, none, 1, 2) == none
assert current.read_bytes()? == records[6] and ! rotated_log_path(current, 6)?.exists()?

current.parent.remove()
current.parent.write("a file where the directory belongs")
let lost = store_records("demo", records, time, none, 0, 0)
assert lost.records == 7 and lost.bytes == 7 * records[0].len()
current.parent.remove()
assert store_records("demo", records[0..1], time, lost, 0, 0) == none
let kept = log_lines(current.read_bytes()?)
assert kept.len() == 2 and kept[0].channel == "xinit" and kept[1].body == b"line-0"
assert kept[0].body.utf8()?.starts_with(f"dropped 7 records, {lost.bytes} bytes: ")

current.write("written before records had a header\\n")
adopt_log("demo", 3)
assert ! current.exists()? and rotated_log_path(current, 1)?.read_text()? == "written before records had a header\\n"
current.write(bytes.concat([records[0], b"2026-01-02T03:04:05.678Z out F cut"]))
adopt_log("demo", 3)
assert current.read_bytes()?.ends_with(b"cut\\n")
"""
  let result = test.run_xsh(ctx, source, env: {XINIT_LOG_ROOT: fp"{root}/logs", XINIT_RUN_DIR: fp"{root}/run"}, name: "log-records.xsh")?
  assert result.success, result.stderr
}

test test_a_log_stays_complete_across_rotation_and_a_killed_logger [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "log-complete")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()
  let resume = fp"{root}/resume"
  let script = f"i=0; while [ $i -lt 400 ]; do echo out-$i; echo err-$i >&2; i=$((i+1)); [ $i -ne 200 ] || while [ ! -e '{resume}' ]; do sleep 0.02; done; done; sleep 60"

  fp"{service_dir}/chatty.xsh".write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "chatty",
  kind: "longrun",
  command: process.command_argv("sh", ["sh", "-c", {json.encode(script)?}]),
  log: {{mode: "append", max_size: 4000, keep: 40}},
  restart: {{mode: "never"}},
}}
""")

  let control = {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_LOG_ROOT: log_root.display(), XINIT_TEST_ALLOW_NON_PID1: "1"}
  let program = [ctx.xsh_bin.display(), "--", xinit_script().display()]
  let scan = spawn process.command_argv(ctx.xsh_bin, program + ["scan", "chatty"], env: control)?
  let current = fp"{log_root}/chatty/current"
  wait until current.exists()? and current.metadata()?.size > 0 within 20s every 20ms
  let followed = fp"{root}/followed"
  let _follow = spawn process.command_argv(ctx.xsh_bin, program + ["logs", "-f", "chatty"], env: control, stdout: followed)?

  wait until "err-199" in xinit_text(ctx, ["logs", "-n", "4", "chatty"], control)? within 30s every 100ms
  let lock = fp"{run_dir}/log/chatty.lock"
  let first = lock.read_text()?.trim().parse_int()?
  process.kill(first, signal: "KILL")
  resume.write("")
  wait until lock.read_text()?.trim() != f"{first}" within 20s every 20ms

  let expected = [f"out-{i}" for i in range(400)]
  let errors = [f"err-{i}" for i in range(400)]
  wait until "err-399" in xinit_text(ctx, ["logs", "-n", "4", "chatty"], control)? within 30s every 200ms
  let lines = xinit_text(ctx, ["logs", "chatty"], control)?.lines()
  assert [line for line in lines if line.starts_with("out-")] == expected
  assert [line for line in lines if line.starts_with("err-")] == errors
  assert fp"{current}.2".exists()?
  wait until followed.read_text()?.lines().len() >= 800 within 10s every 50ms
  assert followed.read_text()?.lines() == lines
  scan.cancel()
}

test test_status_compat_cgroup_and_log_open_failure [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "status")?
  let run_dir = fp"{root}/run"
  run_dir.mkdir()

  fp"{run_dir}/demo.json".write(
    "{\"name\":\"demo\",\"desired\":\"up\",\"state\":\"running\",\"pid\":1000,\"log_pid\":1001,\"restarts\":0}",
  )

  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""

  let service_dir = fp"{root}/services"
  let cgroup_run_dir = fp"{root}/cgroup-run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  write_demo_service(
    fp"{service_dir}/demo.xsh",
    "process.command_argv(\"service\", [\"service\"])",
    "never",
    false,
    80,
  )

  let cgroup = xinit_text(
    ctx,
    ["start", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: cgroup_run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert cgroup == """demo running pid=1000 ready=true log=append desired=up restarts=0 cgroup=dry-run:/xinit/demo
"""

  assert "\"cgroup_path\":\"dry-run:/xinit/demo\"" in fp"{cgroup_run_dir}/demo.json".read_text()?
  let blocker = fp"{root}/not-a-dir"
  let failed_run = fp"{root}/failed-run"
  blocker.write("file")
  let failed = run_xinit(
    ctx,
    ["start", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: failed_run.display(),
      XINIT_LOG_ROOT: blocker.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert_failed_with(failed, "xinit-log")
  assert ! fp"{root}/failed-run/demo.json".exists()?
}

test test_idempotent_start_and_supervise_restart [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "restart")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  write_demo_service(fp"{service_dir}/demo.xsh", "process.command_argv(\"service\", [\"service\"])", "never", false, 0)

  for _ in [0, 1] {
    test.unix_fake(ctx, {log: unix_log})
    let output = xinit_text(
      ctx,
      ["start", "demo"],
      {
        XINIT_SERVICE_DIR: service_dir.display(),
        XINIT_RUN_DIR: run_dir.display(),
        XINIT_LOG_ROOT: log_root.display(),
        XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
      },
    )?

    assert output == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""
  }

  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
  let supervise_service_dir = fp"{root}/supervise-services"
  let supervise_run_dir = fp"{root}/supervise-run"
  let supervise_log_root = fp"{root}/supervise-logs"
  let supervise_unix_log = fp"{root}/supervise-unix.jsonl"
  supervise_service_dir.mkdir()

  write_demo_service(
    fp"{supervise_service_dir}/demo.xsh",
    "process.command_argv(\"service\", [\"service\"])",
    "always",
    false,
    0,
  )

  test.unix_fake(ctx, {log: supervise_unix_log, event_kind: "child", pid: 1000, status_code: 1})
  let supervise = xinit_text(
    ctx,
    ["supervise", "demo"],
    {
      XINIT_SERVICE_DIR: supervise_service_dir.display(),
      XINIT_RUN_DIR: supervise_run_dir.display(),
      XINIT_LOG_ROOT: supervise_log_root.display(),
      XINIT_TEST_MAX_EVENTS: "1",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert supervise == ""
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: supervise_run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo running pid=1001 ready=true log=append desired=up restarts=1
"""

  assert supervise_unix_log.read_text()?.split("spawn_process_group").len() == 3
}

test test_status_reconciles_stale_pid [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "liveness")?
  let run_dir = fp"{root}/run"
  run_dir.mkdir()

  let self_pid = process.current_pid()?

  fp"{run_dir}/alive.json".write(
    f"{{\"name\":\"alive\",\"desired\":\"up\",\"state\":\"running\",\"pid\":{self_pid},\"restarts\":0}}",
  )

  let alive = xinit_text(ctx, ["status", "alive"], {XINIT_RUN_DIR: run_dir.display()})?

  assert alive == f"""alive running pid={self_pid} ready=true log=append desired=up restarts=0
"""

  fp"{run_dir}/gone.json".write(
    "{\"name\":\"gone\",\"desired\":\"up\",\"state\":\"running\",\"pid\":2147480000,\"restarts\":2}",
  )

  let gone = xinit_text(ctx, ["status", "gone"], {XINIT_RUN_DIR: run_dir.display()})?

  assert gone == """gone dead pid=0 ready=false log=append desired=up restarts=2
"""
}

test test_status_detects_recycled_pid [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "identity")?
  let run_dir = fp"{root}/run"
  run_dir.mkdir()

  let self_pid = process.current_pid()?
  var self_start = 0

  for entry in process.list()? {
    if entry.pid == self_pid {
      self_start = entry.start_time_ms
    }
  }

  fp"{run_dir}/ours.json".write(
    f"{{\"name\":\"ours\",\"desired\":\"up\",\"state\":\"running\",\"pid\":{self_pid},\"start_time_ms\":{self_start},\"restarts\":0}}",
  )

  let ours = xinit_text(ctx, ["status", "ours"], {XINIT_RUN_DIR: run_dir.display()})?

  assert ours == f"""ours running pid={self_pid} ready=true log=append desired=up restarts=0
"""

  fp"{run_dir}/recycled.json".write(
    f"{{\"name\":\"recycled\",\"desired\":\"up\",\"state\":\"running\",\"pid\":{self_pid},\"start_time_ms\":1,\"restarts\":0}}",
  )

  let recycled = xinit_text(ctx, ["status", "recycled"], {XINIT_RUN_DIR: run_dir.display()})?

  assert recycled == """recycled dead pid=0 ready=false log=append desired=up restarts=0
"""
}

test test_supervise_defers_restart_with_backoff [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "backoff")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  fp"{service_dir}/demo.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "demo",
  kind: "longrun",
  command: process.command_argv("service", ["service"]),
  restart: {mode: "always", delay_ms: 30000, max_delay_ms: 30000, stable_after_ms: 100000},
}
""",
  )

  test.unix_fake(ctx, {log: unix_log, event_kind: "child", pid: 1000, status_code: 1})
  let supervise = xinit_text(
    ctx,
    ["supervise", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "1",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert supervise == ""
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo dead pid=0 ready=false log=append desired=up restarts=0
"""

  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
}

test test_scan_respawns_one_unit_independently [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "scan")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  fp"{service_dir}/logger.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "logger",
  kind: "longrun",
  command: process.command_argv("logger", ["logger"]),
  targets: ["boot"],
  restart: {mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  fp"{service_dir}/worker.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "worker",
  kind: "longrun",
  command: process.command_argv("worker", ["worker"]),
  targets: ["boot"],
  restart: {mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  test.unix_fake(ctx, {log: unix_log, event_kind: "child", pid: 1001, status_code: 1})
  let scan = xinit_text(
    ctx,
    ["scan", "boot"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "1",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert scan == ""
  test.unix_fake(ctx, {})
  let logger_status = xinit_text(ctx, ["status", "logger"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert logger_status == """logger running pid=1000 ready=true log=append desired=up restarts=0
"""

  let worker_status = xinit_text(ctx, ["status", "worker"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert worker_status == """worker running pid=1002 ready=true log=append desired=up restarts=1
"""

  assert unix_log.read_text()?.split("spawn_process_group").len() == 4
}

test test_scan_gates_start_on_dependency_readiness [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "gate")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  fp"{service_dir}/logger.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "logger",
  kind: "longrun",
  command: process.command_argv("logger", ["logger"]),
  readiness: "notify",
  ready_timeout_ms: 100000,
  restart: {mode: "never"},
}
""",
  )

  fp"{service_dir}/app.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "app",
  kind: "longrun",
  command: process.command_argv("app", ["app"]),
  dependencies: {need: ["logger"]},
  restart: {mode: "never"},
}
""",
  )

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll", ready: 0})
  let scan = xinit_text(
    ctx,
    ["scan", "app"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "3",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert scan == ""
  test.unix_fake(ctx, {})
  let logger_status = xinit_text(ctx, ["status", "logger"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert logger_status == """logger starting pid=1000 ready=false log=append desired=up restarts=0
"""

  let app_status = xinit_text(ctx, ["status", "app"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert app_status == """app down pid=0 ready=false log=append desired=down restarts=0
"""

  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
}

test test_scan_honors_inbox_down_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "inbox")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  fp"{run_dir}/inbox".mkdir()

  fp"{service_dir}/logger.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "logger",
  kind: "longrun",
  command: process.command_argv("logger", ["logger"]),
  restart: {mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  fp"{service_dir}/app.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "app",
  kind: "longrun",
  command: process.command_argv("app", ["app"]),
  dependencies: {need: ["logger"]},
  restart: {mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  fp"{run_dir}/inbox/app".write("down")
  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let scan = xinit_text(
    ctx,
    ["scan", "app"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "1",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert "xinit-control accepted service=app uid=" in scan
  assert "verb=down" in scan
  test.unix_fake(ctx, {})
  let logger_status = xinit_text(ctx, ["status", "logger"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert logger_status == """logger running pid=1000 ready=true log=append desired=up restarts=0
"""

  let app_status = xinit_text(ctx, ["status", "app"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert app_status == """app down pid=0 ready=false log=append desired=down restarts=0
"""

  assert ! fp"{run_dir}/inbox/app".exists()?
  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
}

test test_control_authorization_allows_root_and_group_members_only [fs, process, error] { |ctx|
  let source = xinit_script().read_text()? + """
print control_permitted(0, 1000, [], 124)
print control_permitted(1001, 1001, [10, 124], 124)
print control_permitted(1001, 1001, [10, 1000], 124)
print control_permitted(65534, 65534, [], 124)
exit 0
"""
  let result = test.run_xsh(ctx, source, name: "xinit-control-policy.xsh")?

  assert result.success, result.stderr
  assert result.stdout == "true\ntrue\nfalse\nfalse\n", result.stdout
}

test test_control_client_queues_a_mode_0770_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-queue")?
  let run_dir = fp"{root}/run"
  let service_dir = fp"{root}/services"
  let inbox = fp"{run_dir}/inbox"
  service_dir.mkdir()
  inbox.mkdir()
  inbox.chmod(0o770)
  fp"{run_dir}/scanner.json".write(json.encode({pid: process.current_pid()?})?)
  let result = xinit_text(
    ctx,
    ["stop", "app"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1"},
  )?

  assert result == "app down queued\n", result
  let queued = fp"{inbox}/app"
  let info = queued.metadata()?

  assert queued.read_text()? == "down"
  assert info.mode.bit_and(0o7777) == 0o770
  assert info.uid == applet.current_euid()
}

test test_control_client_wakes_the_scanner_through_its_fifo [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-wake")?
  let run_dir = fp"{root}/run"
  let source = xinit_policy_source()? + """
unix.pid1_setup(["HUP", "TERM", "INT"], subreaper: true, allow_non_pid1: true)
prepare_control_inbox()
let path_value = scanner_wake_path()?
defer path_value.remove()
let fd = prepare_scanner_wake()?
defer unix.close_fd(fd)
let info = path_value.metadata()?
assert info.mode.bit_and(0o7777) == 0o660
assert info.uid == applet.current_euid()
assert info.gid == control_group_gid()?
write_scanner_marker()
request_desired("app", "down")
assert unix.read_fd(fd, 4096)? == b"w"
drain_scanner_wake(fd)
assert unix.poll_fd(fd, ["readable"], 0)?.is_empty()
assert fp"{inbox_dir()?}/app".read_text()? == "down"
"""
  let result = test.run_xsh(ctx, source, env: {
    XINIT_RUN_DIR: run_dir, XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "control-wake.xsh")?

  assert result.success, result.stderr
  assert result.stdout == "app down queued\n"
  assert ! fp"{run_dir}/wake".exists()?
}

test test_scan_refuses_a_planted_fifo_control_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-fifo")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  let inbox = fp"{run_dir}/inbox"
  service_dir.mkdir()

  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  inbox.mkdir()
  inbox.chmod(0o770)
  fs.mkfifo(fp"{inbox}/app", 0o770)
  test.timeout(ctx, 20s)

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let result = run_xinit(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 1))?
  test.unix_fake(ctx, {})

  assert result.success, result.stderr
  assert "xinit-control-refused" in result.stderr
  assert "reason=not-a-single-regular-file" in result.stderr
  assert ! fp"{inbox}/app".exists()?
}

test test_scan_refuses_a_planted_symlink_control_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-symlink")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  let inbox = fp"{run_dir}/inbox"
  let outside = fp"{root}/outside"
  service_dir.mkdir()

  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  inbox.mkdir()
  inbox.chmod(0o770)
  outside.write("down")
  fp"{inbox}/app".symlink(to: outside)
  test.timeout(ctx, 20s)

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let result = run_xinit(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 1))?
  test.unix_fake(ctx, {})

  assert result.success, result.stderr
  assert "xinit-control-refused" in result.stderr
  assert "reason=not-a-single-regular-file" in result.stderr
  assert ! fp"{inbox}/app".exists()?
  assert outside.read_text()? == "down"
}

test test_control_verbs_reject_invalid_text [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
for verb in ["up", "down", "restart", "reload"] {
  assert parse_control_verb(bytes.from_text(verb))? == verb
}
assert parse_control_verb(b" down\\n")? == "down"
assert parse_control_verb(b"unknown") is Err(_)
assert parse_control_verb(b"down\\xff") is Err(_)
"""
  let result = test.run_xsh(ctx, source, name: "control-verbs.xsh")?
  assert result.success, result.stderr
}

test test_control_read_keeps_the_opened_request_after_replacement [fs, process, error] { |ctx|
  test.timeout(ctx, 20s)
  for replacement in ["symlink", "fifo"] {
    let root = test.temp_dir(ctx, name: f"control-swap-{replacement}")?
    let inbox = fp"{root}/inbox"
    inbox.mkdir()
    fp"{inbox}/app".write("down")
    fp"{root}/outside".write("restart")
    let hook = "proc authorize_control(uid: Int) {"
    let source = xinit_policy_source()?
    assert source.split(hook).len() == 2
    let changed = source.replace(hook, with: hook + """
  let queued = fp"{env.path("XINIT_RUN_DIR")?}/inbox/app"
  queued.remove()
  if env.get("XINIT_REPLACEMENT")? == "fifo" {
    fs.mkfifo(queued, 0o600)
  } else {
    queued.symlink(to: fp"{env.path("XINIT_RUN_DIR")?}/outside")
  }
""") + "\nlet units: List[ServiceUnit] = []\nlet drained = drain_inbox(units)?\nassert drained.is_empty()\n"
    let result = test.run_xsh(ctx, changed, env: {
      XINIT_RUN_DIR: root,
      XINIT_REPLACEMENT: replacement,
      XINIT_TEST_ALLOW_NON_PID1: "1",
    }, name: f"control-swap-{replacement}.xsh")?
    assert result.success, result.stderr
    assert "verb=down" in result.stdout, result.stdout
    assert ! ("verb=restart" in result.stdout), result.stdout
    assert fp"{root}/outside".read_text()? == "restart"
    assert fp"{inbox}/app".exists()?
  }
}

test test_control_read_refuses_hard_linked_requests [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-hardlink")?
  let inbox = fp"{root}/inbox"
  inbox.mkdir()
  fp"{inbox}/app".write("down")
  fs.link(fp"{inbox}/app", fp"{root}/alias")
  let result = test.run_xsh(ctx, xinit_policy_source()? + "\nlet units: List[ServiceUnit] = []\nlet drained = drain_inbox(units)?\nassert drained.is_empty()\n", env: {
    XINIT_RUN_DIR: root, XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "control-hardlink.xsh")?
  assert result.success, result.stderr
  assert "reason=not-a-single-regular-file" in result.stderr
  assert ! ("accepted" in result.stdout)
  assert ! fp"{inbox}/app".exists()?
  assert fp"{root}/alias".read_text()? == "down"
}

test test_prepare_control_inbox_creates_private_then_widens [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-create")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  let inbox = fp"{run_dir}/inbox"
  service_dir.mkdir()

  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  assert ! inbox.exists()?

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let result = run_xinit(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 1))?
  test.unix_fake(ctx, {})

  assert result.success, result.stderr
  let info = inbox.metadata()?

  assert info.kind == "dir"
  assert info.mode.bit_and(0o7777) == 0o770
  let expected_gid = if applet.current_euid() == 0 { group.lookup("xinit-admin")?.gid } else { run_dir.metadata()?.gid }
  assert info.gid == expected_gid
  assert info.uid == applet.current_euid()
}

test test_pid_live_prefers_identity_and_treats_signal_permission_as_alive [fs, process, error] { |ctx|
  let source = xinit_script().read_text()? + """
print pid_live(0, 0, true)
print pid_live(0, 0, false)
print pid_live(124, 124, false)
print pid_live(124, 1, false)
print pid_live(124, 1, true)
print pid_live(0, 124, true)
print signal_alive(1)
print signal_alive(2147480000)
exit 0
"""
  let result = test.run_xsh(ctx, source, name: "xinit-liveness-policy.xsh")?

  assert result.success, result.stderr
  assert result.stdout == "true\nfalse\ntrue\nfalse\nfalse\ntrue\ntrue\nfalse\n", result.stdout
}

test test_scan_refuses_an_oversized_control_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-refused")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  let inbox = fp"{run_dir}/inbox"
  service_dir.mkdir()

  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  inbox.mkdir()
  inbox.chmod(0o770)
  fp"{inbox}/app".write("down" + ([" "] |> repeat(80).join("")), mode: 0o770)

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let result = run_xinit(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 1))?
  test.unix_fake(ctx, {})

  assert result.success, result.stderr
  assert "xinit-control-refused" in result.stderr
  assert "uid=" in result.stderr
  assert "reason=oversized" in result.stderr
  assert ! fp"{inbox}/app".exists()?
}

test test_scan_notify_readiness_reaches_running [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "notify-ready")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  fp"{service_dir}/demo.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "demo",
  kind: "longrun",
  command: process.command_argv("demo", ["demo"]),
  readiness: "notify",
  restart: {mode: "never", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let scan = xinit_text(
    ctx,
    ["scan", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "2",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert scan == ""
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo running pid=1000 ready=true log=append desired=up restarts=0
"""

  let log_text = unix_log.read_text()?
  assert "\"op\":\"notify_ready\"" in log_text
  assert "\"op\":\"notify_close\"" in log_text
}

test test_scan_notify_readiness_times_out [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "notify-timeout")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  fp"{service_dir}/demo.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "demo",
  kind: "longrun",
  command: process.command_argv("demo", ["demo"]),
  readiness: "notify",
  ready_timeout_ms: 0,
  restart: {mode: "never", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}
""",
  )

  test.unix_fake(ctx, {event_kind: "poll", ready: 0})
  let scan = xinit_text(
    ctx,
    ["scan", "demo"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_MAX_EVENTS: "2",
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert scan == ""
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?

  assert status == """demo running pid=1000 ready=false log=append desired=up restarts=0
"""
}

test test_start_tolerates_optional_uses_failure [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "uses-optional")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  fp"{service_dir}/flaky.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "flaky",
  kind: "oneshot",
  command: process.command_argv("/bin/false", ["false"]),
}
""",
  )

  fp"{service_dir}/app.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "app",
  kind: "longrun",
  command: process.command_argv("app", ["app"]),
  dependencies: {uses: ["flaky"]},
  restart: {mode: "never"},
}
""",
  )

  test.unix_fake(ctx, {})
  let started = xinit_text(
    ctx,
    ["start", "app"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?

  assert started == """app running pid=1000 ready=true log=append desired=up restarts=0
"""

  fp"{service_dir}/needy.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "needy",
  kind: "longrun",
  command: process.command_argv("needy", ["needy"]),
  dependencies: {need: ["flaky"]},
  restart: {mode: "never"},
}
""",
  )

  let needy_status = run_xinit(
    ctx,
    ["start", "needy"],
    {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: log_root.display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    },
  )?
  assert_failed_with(needy_status, "flaky: start failed")
}

test test_reload_runs_hook_then_falls_back_to_sighup [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "reload")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let unix_log = fp"{root}/unix.jsonl"
  let touched = fp"{root}/reloaded"
  service_dir.mkdir()
  run_dir.mkdir()

  fp"{service_dir}/hooked.xsh".write(
    f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "hooked",
  kind: "longrun",
  command: process.command_argv("hooked", ["hooked"]),
  restart: {{mode: "never"}},
}}

## The `reload` lifecycle hook.
export proc reload() [fs, process, env, error] -> Result[Unit, Error] {{
  Path({json.encode(touched.display())?}).write("reloaded")?
}}
""",
  )

  fp"{run_dir}/hooked.json".write(
    "{\"name\":\"hooked\",\"desired\":\"up\",\"state\":\"running\",\"pid\":1000,\"restarts\":0}",
  )

  test.unix_fake(ctx, {log: unix_log})
  let hooked = xinit_text(
    ctx,
    ["reload", "hooked"],
    {...hook_env(ctx), XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert "hooked running" in hooked

  assert touched.read_text()? == "reloaded"
  assert ! unix_log.exists()?

  let plain_log = fp"{root}/plain.jsonl"

  fp"{service_dir}/plain.xsh".write(
    """##! Service fixture.

## The service declaration.
export let service = {
  name: "plain",
  kind: "longrun",
  command: process.command_argv("plain", ["plain"]),
  restart: {mode: "never"},
}
""",
  )

  fp"{run_dir}/plain.json".write(
    "{\"name\":\"plain\",\"desired\":\"up\",\"state\":\"running\",\"pid\":1000,\"restarts\":0}",
  )

  test.unix_fake(ctx, {log: plain_log})
  let _ = xinit_text(
    ctx,
    ["reload", "plain"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  let plain_text = plain_log.read_text()?
  assert "\"op\":\"kill_process_group\"" in plain_text
  assert "\"signal\":\"HUP\"" in plain_text
}


proc crash_replay_service(root: Path) {
  let service_dir = fp"{root}/services"
  service_dir.mkdir()
  fp"{service_dir}/demo.xsh".write(f"""##! Replay a leader exit while its group still owns descendants.

## The scanner owns this foreground service group.
export let service = {{
  name: "demo",
  command: process.command_argv("demo", ["demo"]),
  logging: "off",
  restart: {{mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000}},
}}

## Runs between teardown and the replacement instance, as a process that the replay supplies.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {{ }}
""")
}

proc run_crash_replay(ctx: TestContext, root: Path, script: Str) [fs, process, error] -> Result[XinitRun] {
  let unix_log = fp"{root}/unix.jsonl"
  let replay = fp"{root}/crash-replay.txt"
  crash_replay_service(root)
  replay.write(p"xinit/tests/fixtures/crash-replay.txt".read_text()?)
  test.unix_fake(ctx, {log: unix_log, replay: replay})
  let result = test.run_xsh(ctx, script, [], ["supervise", "demo"], {
    XINIT_SERVICE_DIR: fp"{root}/services",
    XINIT_RUN_DIR: fp"{root}/run",
    XINIT_TEST_MAX_EVENTS: "2",
    XINIT_TEST_XSH: "hook-runner",
    XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
  }, name: "xinit.xsh")?
  {success: result.success, stdout: result.stdout, stderr: result.stderr}
}

test test_crashed_leader_group_cleanup_precedes_finish_and_respawn [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "crash-group-replay")?
  let result = run_crash_replay(ctx, root, xinit_script().read_text()?)?
  assert result.success, result.stderr
  assert result.stdout == ""
  test.unix_fake(ctx, {})
  let status = xinit_text(ctx, ["status", "demo"], {
    XINIT_RUN_DIR: fp"{root}/run".display(),
    XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
  })?
  assert "running pid=1002" in status
  assert "restarts=1" in status
}

test test_crash_replay_rejects_cleanup_that_skips_the_leader_group [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "crash-group-broken")?
  let source = xinit_script().read_text()?
  let correct = "begin_ending(exited, started_groups([unit.pid, unit.hook.pid])"
  let broken = "begin_ending(exited, started_groups([unit.hook.pid])"
  assert source.split(correct).len() == 2, "the mutation must match exactly once"
  let result = run_crash_replay(ctx, root, source.replace(correct, with: broken))?
  assert ! result.success
  assert "unix-fake-replay" in result.stderr, result.stderr
  assert "replay line 6" in result.stderr, result.stderr
}

test test_service_configuration_rejects_invalid_fields_before_application [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "strict-services")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()
  test.unix_fake(ctx, {})
  let cases = [
    {fields: "typo: true,", field: "typo"},
    {fields: "restart: {delai_ms: 1},", field: "restart.delai_ms"},
    {fields: "dependencies: {needs: []},", field: "dependencies.needs"},
    {fields: "log: {mode: \"append\", max_sise: 1},", field: "log.max_sise"},
    {fields: "resources: {memory: 1},", field: "resources.memory"},
    {fields: "logging: \"off\", log: {mode: \"append\"},", field: "logging"},
    {fields: "kind: \"daemon\",", field: "kind"},
    {fields: "restart: {mode: \"sometimes\"},", field: "restart.mode"},
    {fields: "restart: {delay_ms: -1},", field: "restart.delay_ms"},
    {fields: "restart: {delay_ms: 20, max_delay_ms: 10},", field: "restart.max_delay_ms"},
    {fields: "restart: {stable_after_ms: -1},", field: "restart.stable_after_ms"},
    {fields: "logging: \"quiet\",", field: "logging"},
    {fields: "log: {mode: \"append\", keep: -1},", field: "log.keep"},
    {fields: "log: {mode: \"append\", max_size: -1},", field: "log.max_size"},
    {fields: "resources: {cpu_max: -1},", field: "resources.cpu_max"},
    {fields: "readiness: \"socket\",", field: "readiness"},
    {fields: "stop_scope: \"session\",", field: "stop_scope"},
    {fields: "kind: \"oneshot\", readiness: \"notify\",", field: "readiness"},
    {fields: "ready_timeout_ms: -1,", field: "ready_timeout_ms"},
    {fields: "stop_timeout_ms: -1,", field: "stop_timeout_ms"},
    {fields: "targets: [\"../outside\"],", field: "targets"},
    {fields: "dependencies: {need: [\"demo\"]},", field: "dependencies.need"},
    {fields: "dependencies: {need: [\"net\", \"net\"]},", field: "dependencies.need"},
    {fields: "dependencies: {need: [\"net\"], uses: [\"net\"]},", field: "dependencies.uses"},
    {fields: "restart: null,", field: "restart"},
    {fields: "restart: {delay_ms: null},", field: "restart.delay_ms"},
    {fields: "dependencies: {need: [1]},", field: "dependencies.need"},
    {fields: "logging: null,", field: "logging"},
    {fields: "targets: null,", field: "targets"},
    {fields: "run_as: \"nobody\",", field: "run_as"},
    {fields: "run_as: {},", field: "run_as.user"},
    {fields: "run_as: {user: \"\"},", field: "run_as.user"},
    {fields: "run_as: {user: \"nobody\", group: \"\"},", field: "run_as.group"},
    {fields: "run_as: {user: \"nobody\", uid: 1},", field: "run_as.uid"},
    {fields: "run_as: {user: \"nobody\", supplementary_groups: 1},", field: "run_as.supplementary_groups"},
    {fields: "confine: [\"/usr\"],", field: "confine"},
    {fields: "confine: {read: [\"usr\"]},", field: "confine.read"},
    {fields: "confine: {write: \"/run\"},", field: "confine.write"},
    {fields: "confine: {network: 1},", field: "confine.network"},
    {fields: "confine: {exec: []},", field: "confine.exec"},
  ]
  for item in cases {
    let fixture = fp"{service_dir}/demo.xsh"
    fixture.write(f"""##! Invalid service declaration.

## Configuration must fail before application.
export let service = {{
  name: "demo",
  command: process.command_argv("service", ["service"]),
  {item.fields}
}}
""")
    let result = run_xinit(ctx, ["start", "demo"], {
      XINIT_SERVICE_DIR: service_dir.display(),
      XINIT_RUN_DIR: run_dir.display(),
      XINIT_LOG_ROOT: fp"{root}/logs".display(),
      XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
    })?
    assert ! result.success, item.fields
    assert item.field in result.stderr, result.stderr
    assert fixture.display() in result.stderr, result.stderr
    assert ! run_dir.exists()?, item.fields
  }
  for declaration in [
    "name: \"../outside\", command: process.command_argv(\"service\", [\"service\"])",
    "name: null, command: process.command_argv(\"service\", [\"service\"])",
    "command: process.command_argv(\"service\", [\"service\"])",
    "name: \"demo\", command: null",
    "name: \"demo\"",
  ] {
    let fixture = fp"{service_dir}/demo.xsh"
    fixture.write(f"""##! Invalid required field.

## Configuration must fail before application.
export let service = {{{declaration}}}
""")
    let result = run_xinit(ctx, ["check", fixture.display()], {})?
    assert ! result.success, declaration
    assert fixture.display() in result.stderr, result.stderr
    assert ! run_dir.exists()?
  }
}

test test_run_as_and_confine_conflict_with_start_and_an_unknown_account_fails [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "run-as")?
  let service_dir = fp"{root}/services"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  let vars = {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: fp"{root}/run".display(),
    XINIT_LOG_ROOT: fp"{root}/logs".display(),
    XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1",
  }
  let fixture = fp"{service_dir}/demo.xsh"
  for {field, value} in [{field: "run_as", value: "{user: \"nobody\"}"}, {field: "confine", value: "{}"}] {
    fixture.write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "demo",
  command: process.command_argv("demo", ["demo"]),
  {field}: {value},
}}

## Replaces the command.
export proc start() [fs, process, env, error] -> Result[Unit, Error] {{}}
""")
    assert_failed_with(run_xinit(ctx, ["check"], vars)?, f"field `{field}`: conflicts with a start() hook")
  }

  test.unix_fake(ctx, {log: unix_log})
  write_named_service(fixture, "demo", "process.command_argv(\"demo\", [\"demo\"])", ["boot"], "", extra: "  run_as: {user: \"no-such-account\"},\n")
  assert_failed_with(run_xinit(ctx, ["start", "demo"], vars)?, "demo: run_as.user 'no-such-account'")
  assert ! unix_log.exists()?
}

test test_check_detects_cycles_and_duplicate_service_names [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "strict-graph")?
  let service_dir = fp"{root}/services"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/a.xsh", "a", "process.command_argv(\"a\", [\"a\"])", ["boot"], "need: [\"b\"]")
  write_named_service(fp"{service_dir}/b.xsh", "b", "process.command_argv(\"b\", [\"b\"])", ["boot"], "need: [\"a\"]")
  let cycle = run_xinit(ctx, ["check"], {XINIT_SERVICE_DIR: service_dir.display()})?
  assert_failed_with(cycle, "dependency cycle")
  write_named_service(fp"{service_dir}/a.xsh", "same", "process.command_argv(\"a\", [\"a\"])", ["boot"], "")
  write_named_service(fp"{service_dir}/b.xsh", "same", "process.command_argv(\"b\", [\"b\"])", ["boot"], "")
  let duplicate = run_xinit(ctx, ["check"], {XINIT_SERVICE_DIR: service_dir.display()})?
  assert_failed_with(duplicate, "duplicate service name")
}

type PlannedServiceIdentity = {name: Str}
type InspectedService = {name: Str, source: Str, command: Str, kind: Str, ready_timeout_ms: Int, stop_timeout_ms: Int}

test test_inspect_and_start_plan_are_redacted_and_do_not_apply_services [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "inspect-plan")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/base.xsh", "base", "process.command_argv(\"base\", [\"base\", \"secret-token\"])", ["boot"], "")
  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "need: [\"base\"]")
  let vars = {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display()}
  test.unix_fake(ctx, {log: unix_log})
  let inspected = xinit_text(ctx, ["inspect", "base"], vars)?
  assert "secret-token" not in inspected
  let config = json.decode(inspected)?.require(InspectedService)?
  assert config.command == "redacted"
  assert config.source == fp"{service_dir}/base.xsh".display()
  assert config.kind == "longrun"
  assert config.ready_timeout_ms == 5000
  assert config.stop_timeout_ms == 200
  let plan = xinit_text(ctx, ["start-plan", "app"], vars)?
  let names = json.decode(plan)?.require(List[PlannedServiceIdentity])?
  assert [item.name for item in names] == ["base", "app"]
  assert "secret-token" not in plan
  assert ! run_dir.exists()?
  assert ! unix_log.exists()?
}

test test_inittab_policy_is_typed_and_does_not_read_legacy_test_overrides [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "inittab-policy")?
  let inittab = fp"{root}/inittab"
  let unix_log = fp"{root}/unix.jsonl"
  inittab.write("::respawn:/usr/bin/daemon\n")
  let fake_child_pid = 1000
  test.unix_fake(ctx, {log: unix_log, event_kind: "child", pid: fake_child_pid})
  let result = run_xinit(ctx, [inittab.display(), "--launch-limit", "1", "--respawn-delay-ms", "0"], {
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_FAKE_PIDS: "1",
    XINIT_TEST_EXIT_WHEN_IDLE: "1",
    XSH_INIT_TEST_MAX_RESPAWNS: "invalid",
    XSH_INIT_TEST_RESPAWN_DELAY_MS: "invalid",
  })?
  assert result.success, result.stderr
  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
  for invalid in ["--launch-limit", "--respawn-delay-ms"] {
    let rejected = run_xinit(ctx, [inittab.display(), invalid, "-1"], {XINIT_TEST_ALLOW_NON_PID1: "1"})?
    assert ! rejected.success
    assert invalid.replace("--", with: "").replace("-", with: "_") in rejected.stderr
  }
}

test test_fake_pid_and_event_flags_require_explicit_test_control [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "test-control")?
  let run_dir = fp"{root}/run"
  run_dir.mkdir()
  fp"{run_dir}/gone.json".write("{\"name\":\"gone\",\"state\":\"running\",\"desired\":\"up\",\"pid\":2147480000}")
  let result = test.run_xsh(ctx, xinit_script().read_text()?, [], ["status", "gone"], {
    XINIT_RUN_DIR: run_dir,
    XSH_UNIX_DRY_RUN: "1",
    XINIT_TEST_FAKE_PIDS: "1",
    XINIT_TEST_MAX_EVENTS: "0",
    XINIT_TEST_ALLOW_NON_PID1: "0",
  }, name: "xinit.xsh")?
  assert result.success, result.stderr
  assert "gone dead pid=0" in result.stdout
}

test test_legacy_non_pid1_switch_does_not_bypass_pid1_requirement [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "legacy-non-pid1")?
  let inittab = fp"{root}/inittab"
  inittab.write("")
  let result = test.run_xsh(ctx, xinit_script().read_text()?, [], [inittab.display()], {
    XSH_INIT_TEST_ALLOW_NON_PID1: "1",
    XSH_INIT_TEST_EXIT_WHEN_IDLE: "1",
    XINIT_TEST_ALLOW_NON_PID1: "0",
  }, name: "xinit.xsh")?
  assert ! result.success
  assert "pid1-required" in result.stderr
}

proc xinit_policy_source() -> Result[Str] {
  let source = xinit_script().read_text()?
  let entry = "proc main(...argv: List[Str])"
  assert source.split(entry).len() == 2
  source.replace(entry, with: "proc xinit_cli(...argv: List[Str])") + """
proc await_hooks(units: List[ServiceUnit]) -> Result[List[ServiceUnit]] {
  var out = units
  while true {
    let waiting = [unit for unit in out if unit.hook.pid > 0 or unit.ending.deadline > 0]
    return out when waiting.is_empty()
    let children = unix.wait_pid1_event(timeout: time.millis(next_wait_ms(waiting, elapsed_now_ms()?)))?.children
    out = [advance_ending(unit, elapsed_now_ms()?)? for unit in reconcile_child_exits(out, children, elapsed_now_ms()?)?]
  }
}
"""
}

test test_status_file_is_never_seen_half_written [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "status-atomic")?
  let writer = fp"{root}/writer.xsh"
  writer.write(xinit_policy_source()? + """
let padding = collect { for _ in range(20000) { yield "0123456789abcdef" } }.join("")
for round in range(300) {
  write_status({name: "svc", desired: "up", state: "running", pid: round + 1, supervisor_pid: 1, log: padding, restarts: 0, ready: true, cgroup_path: "", start_time_ms: 0})
}
fp"{env_value("XINIT_RUN_DIR", "")}/done".write("")
""")
  let launched = process.spawn(process.command_argv(ctx.xsh_bin, [ctx.xsh_bin, writer], env: {XINIT_RUN_DIR: root}))?
  let status = fp"{root}/svc.json"
  let done = fp"{root}/done"
  let deadline = time.monotonic()? + 60000000000
  var complete = 0
  var torn = 0
  while ! done.exists() {
    assert time.monotonic()? < deadline, "the status writer did not finish"
    if status.exists() {
      match json.read(status) {
        Ok(_) => complete += 1
        Err(_) => torn += 1
      }
    }
  }
  assert torn == 0, f"{torn} reads saw a half-written status file ({complete} complete)"
  assert complete > 0
}

test test_restart_delay_caps_before_multiplication [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
for item in [
  {used: 0, cap: 0, expected: 0},
  {used: 100, cap: 0, expected: 200},
  {used: 100, cap: 800, expected: 200},
  {used: 400, cap: 800, expected: 800},
  {used: 500, cap: 800, expected: 800},
  {used: 800, cap: 800, expected: 800},
  {used: 4611686018427387904, cap: 9223372036854775807, expected: 9223372036854775807},
] {
  assert escalate_delay(item.used, item.cap) == item.expected
}
"""
  let result = test.run_xsh(ctx, source, name: "restart-cap.xsh")?
  assert result.success, result.stderr
  let overflow = test.run_xsh(ctx, xinit_policy_source()? + "\nprint escalate_delay(9223372036854775807, 0)\n", name: "uncapped-overflow.xsh")?
  assert ! overflow.success
  assert "integer-overflow" in overflow.stderr
}

test test_pure_restart_policy_uses_explicit_observations [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
let service = service_from_record(p"policy.xsh", {
  name: "app",
  command: process.command_argv("unused", ["unused"]),
  restart: {mode: "always", delay_ms: 100, max_delay_ms: 800, stable_after_ms: 1000},
})?
for item in [
  {observed: 10999, expected: 400},
  {observed: 11000, expected: 100},
  {observed: 11001, expected: 100},
  {observed: 9999, expected: 400},
  {observed: 0, expected: 400},
] {
  assert restart_delay(service, 400, 10000, item.observed) == item.expected
}
let immediate = {...service, delay_ms: 0, stable_after_ms: 0}
assert restart_delay(immediate, 400, 10000, 10000) == 0
assert restart_delay(immediate, 400, 10000, 9999) == 400
let timed = {...unit_init(service), next_ms: 1000}
for item in [
  {observed: 900, due: 100, spawn: false},
  {observed: 999, due: 1, spawn: false},
  {observed: 1000, due: 0, spawn: true},
  {observed: 1001, due: 0, spawn: true},
] {
  assert remaining_ms(timed.next_ms, item.observed) == item.due
  assert spawn_due(0, item.observed, 1000) == item.spawn
  assert ! spawn_due(42, item.observed, 1000)
}
let base = unit_init({...service, name: "base"})
let dependent = {...service, need: ["base"]}
let optional = {...service, uses: ["base"]}
let ordered = {...service, after: ["base"]}
for item in [
  {state: "pending", ready: false, required: false, tolerated: false},
  {state: "starting", ready: false, required: false, tolerated: false},
  {state: "dead", ready: false, required: false, tolerated: false},
  {state: "running", ready: true, required: true, tolerated: true},
  {state: "running", ready: false, required: false, tolerated: true},
  {state: "stopped", ready: false, required: false, tolerated: true},
  {state: "failed", ready: false, required: false, tolerated: true},
] {
  let observed = [{...base, state: item.state, ready: item.ready}]
  assert gate_satisfied(observed, dependent) == item.required
  assert gate_satisfied(observed, optional) == item.tolerated
  assert gate_satisfied(observed, ordered) == item.tolerated
  assert unit_blocked(observed, unit_init(dependent)) == ! item.required
  assert ! unit_blocked(observed, {...unit_init(dependent), state: "dead"})
}
assert gate_satisfied([], dependent)
assert service_from_record(p"invalid-policy.xsh", {
  name: "invalid",
  command: process.command_argv("unused", ["unused"]),
  restart: {delay_ms: -1},
}) is Err(_)
"""
  let result = test.run_xsh(ctx, source, name: "restart-observations.xsh")?
  assert result.success, result.stderr
}

test test_restart_wanted_orders_mode_before_exit_status [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
for item in [
  {mode: "always", clean: true, expected: true},
  {mode: "always", clean: false, expected: true},
  {mode: "on_failure", clean: true, expected: false},
  {mode: "on_failure", clean: false, expected: true},
  {mode: "never", clean: true, expected: false},
  {mode: "never", clean: false, expected: false},
] {
  assert restart_wanted(item.mode, item.clean) == item.expected
}
"""
  let result = test.run_xsh(ctx, source, name: "restart-wanted.xsh")?
  assert result.success, result.stderr
  let body = "pure restart_wanted(restart_mode: Str, clean_exit: Bool) -> Bool {"
  let invalid = xinit_policy_source()?.replace(body, with: f"{body}\n  let _ = fp\"/etc/hostname\".read_text()")
  let rejected = test.run_xsh(ctx, invalid, name: "invalid-fs-policy.xsh")?
  assert ! rejected.success
  assert "check.pure-effect" in rejected.stderr
}

test test_restart_policy_rejects_hidden_clock_effects [fs, process, error] { |ctx|
  let source = xinit_policy_source()?
  let body = "pure restart_delay(service: Service, current_delay: Int, started_at: Int, now: Int) -> Int {"
  assert source.split(body).len() == 2
  let invalid = source.replace(body, with: f"{body}\n  let _ = time.now()")
  let result = test.run_xsh(ctx, invalid, name: "invalid-clock-policy.xsh")?
  assert ! result.success
  assert "check.pure-effect" in result.stderr
}

test test_elapsed_clock_converts_nanoseconds_and_samples_monotonic_origin [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
for item in [
  {ns: 0, ms: 0},
  {ns: 999999, ms: 0},
  {ns: 1000000, ms: 1},
  {ns: 1999999, ms: 1},
  {ns: 1000000000, ms: 1000},
  {ns: 9223372036854775807, ms: 9223372036854},
] {
  assert clock_millis(item.ns.require(UInt)?) == item.ms
}
let before = time.monotonic()?
let sample = elapsed_now_ms()?
let after = time.monotonic()?
assert sample >= before / 1000000
assert sample <= after / 1000000
"""
  let result = test.run_xsh(ctx, source, name: "elapsed-clock.xsh")?
  assert result.success, result.stderr
}

test test_readiness_and_restart_budgets_use_elapsed_milliseconds [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "elapsed-budgets")?
  let run_dir = fp"{root}/run"
  let source = xinit_policy_source()? + """
let service = service_from_record(p"elapsed-service.xsh", {
  name: "demo",
  command: process.command_argv("unused", ["unused"]),
  readiness: "notify",
  ready_timeout_ms: 1000,
  restart: {mode: "always", delay_ms: 500},
})?
let starting = {...unit_init(service), state: "starting", pid: 1000, started_at: 1000}
for item in [
  {ns: 1000000000, state: "starting"},
  {ns: 1999999999, state: "starting"},
  {ns: 2000000000, state: "running"},
] {
  let observed = clock_millis(item.ns.require(UInt)?)
  let next = advance_readiness(starting, observed)?
  assert next.state == item.state
  assert ! next.ready
}
let dead = {...unit_init(service), state: "dead", next_ms: 1500}
for item in [
  {ns: 1000000000, wait_ms: 500},
  {ns: 1250000000, wait_ms: 250},
  {ns: 1500000000, wait_ms: 0},
  {ns: 2500000000, wait_ms: 0},
] {
  assert unit_wait_ms([dead], dead, clock_millis(item.ns.require(UInt)?)) == item.wait_ms
}
let restarting = {...unit_init({...service, name: "restarting"}), state: "stopping", pid: 1000, settled: "pending"}
let shutting = request_shutdown([restarting], 0)?[0]
assert shutting.settled == "stopped" and shutting.desired == "down", "a restart under way outlived the shutdown request"
let fresh = unit_init(service)
assert fresh.next_ms == 0
assert fresh.started_at == 0
assert spawn_due(fresh.pid, 0, fresh.next_ms)
"""
  let result = test.run_xsh(ctx, source, env: {XINIT_RUN_DIR: run_dir}, name: "elapsed-budgets.xsh")?
  assert result.success, result.stderr
  assert "\"state\":\"running\"" in fp"{run_dir}/demo.json".read_text()?
}

test test_scan_does_not_run_stop_or_finish_for_unstarted_dependents [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "unstarted-cleanup")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let stopped = fp"{root}/app-stopped"
  let finished = fp"{root}/app-finished"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/base.xsh", "base", "process.command_argv(\"base\", [\"base\"])", ["boot"], "", "readiness: \"notify\", ready_timeout_ms: 100000, logging: \"off\",")
  let app = fp"{service_dir}/app.xsh"
  write_named_service(app, "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "need: [\"base\"]", "logging: \"off\",")
  app.write(app.read_text()? + f"""
## Stop applies only to an instance that was started.
export proc stop() [fs, process, env, time, error] -> Result[Unit, Error] {{
  Path({json.encode(stopped.display())?}).write("stopped")?
}}

## Finish applies only to an instance that was started.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {{
  Path({json.encode(finished.display())?}).write("finished")?
}}
""")
  test.unix_fake(ctx, {log: unix_log, signal: "TERM", ready: 0})
  let output = xinit_text(ctx, ["scan", "app"], {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_FAKE_PIDS: "1",
  })?
  assert output == ""
  assert ! stopped.exists()?
  assert ! finished.exists()?
  assert unix_log.read_text()?.split("spawn_process_group").len() == 2
}

proc scan_env(service_dir: Path, run_dir: Path, log_root: Path, events: Int) -> Record {
  {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_LOG_ROOT: log_root.display(),
    XINIT_TEST_MAX_EVENTS: f"{events}",
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_FAKE_PIDS: "1",
  }
}


test test_a_ready_hook_that_never_answers_times_out_to_running_not_ready [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "hook-timeout")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  fp"{service_dir}/never.xsh".write("""##! A service whose readiness hook never answers true.

## The service declaration.
export let service = {
  name: "never",
  kind: "longrun",
  command: process.command_argv("never", ["never"]),
  ready_timeout_ms: 0,
  restart: {mode: "never", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000},
}

## Always false.
export proc ready() [fs, process, env, time, error] -> Result[Bool, Error] {
  false
}
""")

  test.unix_fake(ctx, {event_kind: "poll"})
  let scan = xinit_text(ctx, ["scan", "never"], scan_env(service_dir, run_dir, log_root, 3))?
  assert scan == ""
  let status = xinit_text(ctx, ["status", "never"], {XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"})?
  assert "never running" in status and "ready=false" in status, status
}

test test_a_failing_status_hook_degrades_to_status_error_and_the_command_succeeds [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "status-error")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()

  fp"{service_dir}/demo.xsh".write("""##! A service whose status hook cannot read its state.

## The service declaration.
export let service = {
  name: "demo",
  kind: "longrun",
  command: process.command_argv("demo", ["demo"]),
  restart: {mode: "never"},
}

## Fails the way a missing state file does.
export proc status() [fs, process, env, error] -> Result[Str, Error] {
  Err(error.failure("state file missing\\nsecond line"))
}
""")

  test.unix_fake(ctx, {})
  let status = xinit_text(
    ctx,
    ["status", "demo"],
    {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"},
  )?
  assert status.ends_with(" status-error=state file missing second line\n"), status
  assert status.lines().len() == 1
}

test test_a_logger_service_file_resolves_before_the_facility_name_and_gates_need [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "logger-gate")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()

  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "need: [\"logger\"]")

  let alone = xinit_text(ctx, ["start-plan", "app"], {XINIT_SERVICE_DIR: service_dir.display()})?
  assert "\"name\":\"logger\"" not in alone and "\"name\":\"app\"" in alone, alone

  write_named_service(
    fp"{service_dir}/logger.xsh",
    "logger",
    "process.command_argv(\"logger\", [\"logger\"])",
    ["boot"],
    "",
    extra: "  readiness: \"notify\",\n",
  )
  let planned = xinit_text(ctx, ["start-plan", "app"], {XINIT_SERVICE_DIR: service_dir.display()})?
  let logger_at = planned.find("\"name\":\"logger\"") ?? -1
  let app_at = planned.find("\"name\":\"app\"") ?? -1
  assert logger_at >= 0 and app_at > logger_at, planned

  test.unix_fake(ctx, {log: unix_log, event_kind: "poll", ready: 0})
  let scan = xinit_text(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 3))?
  assert scan == ""
  let spawned = unix_log.read_text()?.split("\"op\":\"spawn_process_group").len() - 1
  assert spawned == 1, f"{spawned} services started while the logger had not reported readiness"
  assert "starting" in fp"{run_dir}/logger.json".read_text()? or "running" in fp"{run_dir}/logger.json".read_text()?
  assert ! fp"{run_dir}/app.json".exists()? or "pending" in fp"{run_dir}/app.json".read_text()?
}

test test_prompt_scanner_shutdown_reaps_before_the_outer_deadline [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "prompt-scanner-shutdown")?
  let services = fp"{root}/services"
  services.mkdir()
  let marker = fp"{root}/daemon-ready"
  let daemon = fp"{root}/daemon.xsh"
  daemon.write("""unix.signal_setup(["TERM"])
Path(args[0]).write(f"{process.current_pid()?}")
while unix.take_signals()?.is_empty() {
  time.sleep(10ms)
}
""")
  let runner = process.which("xsh")?
  fp"{services}/prompt.xsh".write(f"""##! A foreground daemon with a two-second maximum stop allowance.

## The scanner owns the daemon process group.
export let service = {{
  name: "prompt",
  command: process.command_argv(Path({json.encode(runner.display())?}), ["xsh", Path({json.encode(daemon.display())?}), Path({json.encode(marker.display())?})]),
  stop_timeout_ms: 2000,
  restart: {{mode: "always"}},
  logging: "off",
}}
""")
  let driver = """unix.pid1_setup([], subreaper: true, allow_non_pid1: true)
let scanner = unix.spawn_process_group_log(process.command_argv(Path(args[0]), ["xsh", Path(args[1]), "--", "supervise", "prompt"], env: {
  XINIT_SERVICE_DIR: args[2], XINIT_RUN_DIR: args[3], XINIT_LOG_ROOT: args[4],
  XINIT_TEST_ALLOW_NON_PID1: "1",
}), Path(args[5]))?
var groups = [scanner.pid]
defer {
  let cleanup = unix.shutdown_process_groups(groups, 0ms, 1s)?
  assert cleanup.remaining.is_empty()
}
let marker = Path(args[6])
var tries = 0
while ! marker.exists()? and tries < 300 {
  time.sleep(10ms)
  tries += 1
}
assert marker.exists()?, Path(args[5]).read_text()?
let daemon = marker.read_text()?.parse_int()?
groups += [daemon]
let before = time.monotonic()?
let cleanup = unix.shutdown_process_groups([scanner.pid], 2s, 100ms)?
assert cleanup.remaining.is_empty()
var scanner_finished = false
for child in cleanup.reaped {
  if child.pid == scanner.pid {
    scanner_finished = child.status.exited_with(0)
  }
}
assert scanner_finished, "scanner must reap its service and return before the outer KILL deadline"
assert process.kill(daemon, signal: "0") is Err(_), "scanner left its service live or unreaped"
assert marker.read_text()? == f"{daemon}", "shutdown started a replacement service"
assert time.monotonic()? - before < 1000000000, "prompt shutdown consumed the service grace allowance"
print "scanner-reaped"
"""
  let result = test.run_xsh(ctx, driver, [], [
    runner.display(), path.absolute(xinit_script())?.display(), services.display(), fp"{root}/run".display(),
    fp"{root}/logs".display(), fp"{root}/scanner.log".display(), marker.display(),
  ], {}, name: "prompt-scanner-shutdown.xsh")?
  assert result.success, result.stderr
  assert result.stdout == "scanner-reaped\n"
}

test test_stopping_a_unit_reconciles_a_sibling_exit_reaped_during_cleanup [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "stop-sibling-reap")?
  let services = fp"{root}/services"
  services.mkdir()
  let worker = fp"{root}/worker.xsh"
  worker.write("""let root = Path(args[0])
let name = args[1]
unix.signal_setup(["TERM"])
fp"{root}/{name}-ready".write(f"{process.current_pid()?}")
if name == "first" {
  while unix.take_signals()?.is_empty() { time.sleep(10ms) }
  fp"{root}/stop-entered".write("ready")
  let sibling = fp"{root}/sibling-ready".read_text()?.parse_int()?
  while process.kill(sibling, signal: "0") is Ok(_) { time.sleep(10ms) }
} else {
  while ! fp"{root}/stop-entered".exists()? { time.sleep(10ms) }
  exit 17
}
""")
  let runner = process.which("xsh")?
  for name in ["first", "sibling"] {
    fp"{services}/{name}.xsh".write(f"""##! A foreground service for cross-unit child-status reconciliation.

## The scanner owns the foreground group.
export let service = {{
  name: "{name}",
  command: process.command_argv(Path({json.encode(runner.display())?}), ["xsh", Path({json.encode(worker.display())?}), Path({json.encode(root.display())?}), "{name}"]),
  stop_timeout_ms: 2000,
  restart: {{mode: "never"}},
  logging: "off",
}}

## Finish records exactly one observed service exit.
export proc finish() [fs, process, env, error] -> Result[Unit, Error] {{
  let marker = Path({json.encode(fp"{root}/{name}-finished".display())?})
  let previous = if marker.exists()? {{ marker.read_text()?.parse_int()? }} else {{ 0 }}
  marker.write(f"{{previous + 1}}")?
}}
""")
  }
  let script = xinit_policy_source()? + """
unix.pid1_setup([], subreaper: true, allow_non_pid1: true)
let root = Path(args[0])
var units = [unit_init(load_service(name)?) for name in ["first", "sibling"]]
units = reconcile_all(units, elapsed_now_ms()?)?
let groups = [unit.pid for unit in units]
defer {
  let cleanup = unix.shutdown_process_groups(groups, 0ms, 1s)?
  assert cleanup.remaining.is_empty()
}
var tries = 0
while (! fp"{root}/first-ready".exists()? or ! fp"{root}/sibling-ready".exists()?) and tries < 300 {
  time.sleep(10ms)
  tries += 1
}
assert fp"{root}/first-ready".exists()? and fp"{root}/sibling-ready".exists()?
units = await_hooks(apply_request(units, "first", "down")?)?
assert all_units_stopped(units), "the sibling exit consumed by group cleanup was lost"
assert fp"{root}/first-finished".read_text()? == "1"
assert fp"{root}/sibling-finished".read_text()? == "1"
units = await_hooks(advance_shutdown(request_shutdown(units, elapsed_now_ms()?)?, elapsed_now_ms()?)?)?
assert all_units_stopped(units)
assert fp"{root}/first-finished".read_text()? == "1"
assert fp"{root}/sibling-finished".read_text()? == "1"
print "sibling-reconciled"
"""
  let result = test.run_xsh(ctx, script, [], [root.display()], {
    ...hook_env(ctx),
    XINIT_SERVICE_DIR: services, XINIT_RUN_DIR: fp"{root}/run",
    XINIT_LOG_ROOT: fp"{root}/logs", XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "stop-sibling-reap.xsh")?
  assert result.success, result.stderr
  assert result.stdout == "sibling-reconciled\n"
}

test test_a_service_that_ignores_term_is_killed_after_the_stop_timeout [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "stubborn")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()
  let marker = fp"{root}/running"

  fp"{service_dir}/stubborn.xsh".write(f"""##! A service that ignores TERM.

## The service declaration.
export let service = {{
  name: "stubborn",
  kind: "longrun",
  command: process.command_argv("sh", ["sh", "-c", "trap '' TERM; printf up > '{marker}'; while :; do sleep 0.1; done"]),
  stop_timeout_ms: 300,
  restart: {{mode: "never", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 1000}},
}}
""")

  let control = {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_LOG_ROOT: log_root.display(), XINIT_TEST_ALLOW_NON_PID1: "1"}
  let started = xinit_text(ctx, ["start", "stubborn"], control)?
  let pid = rx"pid=([0-9]+)".captures(started)[1] as Int
  var tries = 0
  while ! marker.exists() and tries < 200 {
    time.sleep(25ms)
    tries += 1
  }
  assert marker.exists()?
  let before = time.monotonic()?
  let stopped = xinit_text(ctx, ["stop", "stubborn"], control)?
  let elapsed_ms = (time.monotonic()? - before) / 1000000
  assert "stubborn down" in stopped, stopped
  assert elapsed_ms >= 250 and elapsed_ms < 5000, f"stop took {elapsed_ms} ms"
  var alive = true
  var waits = 0
  while alive and waits < 100 {
    alive = if let Ok(stat) = fp"/proc/{pid}/stat".read_text() {
      ! stat.split(") ")[-1].starts_with("Z")
    } else {
      false
    }
    waits += 1
    time.sleep(20ms)
  }
  assert ! alive, "the TERM-ignoring service survived the stop"
}

test test_a_crashing_service_is_respawned_with_real_processes [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "real-crash")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  service_dir.mkdir()

  fp"{service_dir}/crasher.xsh".write("""##! A service that exits at once, so the scanner has to respawn it.

## The service declaration.
export let service = {
  name: "crasher",
  kind: "longrun",
  command: process.command_argv("sh", ["sh", "-c", "echo started; exit 7"]),
  restart: {mode: "always", delay_ms: 0, max_delay_ms: 0, stable_after_ms: 100000},
}
""")

  let scan = xinit_text(ctx, ["scan", "crasher"], {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_LOG_ROOT: log_root.display(),
    XINIT_TEST_MAX_EVENTS: "4",
    XINIT_TEST_ALLOW_NON_PID1: "1",
  })?
  assert scan == ""
  let saved = fp"{run_dir}/crasher.json".read_text()?
  let restarts = rx"\x22restarts\x22:([0-9]+)".captures(saved)[1] as Int
  assert restarts >= 1, saved
  wait until fp"{log_root}/crasher/current".read_lines()?.len() >= 2 within 5s every 20ms
}

test test_control_requests_parse_owner_qualifiers [fs, process, error] { |ctx|
  let source = xinit_policy_source()? + """
let plain = parse_control_request(b"down")?
assert plain.verb == "down" and plain.owner == "" and plain.if_owner == ""
let owned = parse_control_request(b"down owner=bk-1.a_B")?
assert owned.verb == "down" and owned.owner == "bk-1.a_B" and owned.if_owner == ""
let released = parse_control_request(b" up if-owner=bk-1\\n")?
assert released.verb == "up" and released.owner == "" and released.if_owner == "bk-1"
for refused in [b"up owner=x", b"down if-owner=x", b"restart owner=x", b"reload if-owner=x", b"down owner=", b"down owner=a/b", b"up if-owner=a b", b"down owner=x extra", b"down extra=x", b"up if-owner=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"] {
  assert parse_control_request(refused) is Err(_)
}
assert parse_control_request(b"down owner=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa") is Ok(_)
assert 12 + 32 <= control_request_limit and 11 + 32 <= control_request_limit
"""
  let result = test.run_xsh(ctx, source, name: "control-qualifiers.xsh")?
  assert result.success, result.stderr
}

test test_stale_owned_release_does_not_override_an_operator_command [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-owner")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  let source = xinit_policy_source()? + """
prepare_control_inbox()
let inbox = inbox_dir()?
var units = [unit_init(load_service("app")?)]

proc post(text: Str) {
  fp"{inbox}/app".write(text, mode: 0o770)
}

proc owner_of() -> Result[Str] {
  read_control_owner("app")?
}

post("down owner=bk1")
units = drain_inbox(units)?
assert units[0].desired == "down" and units[0].state == "stopped"
assert owner_of()? == "bk1"

# An operator stop after acquisition supersedes the attempt's ownership.
post("down")
units = drain_inbox(units)?
assert owner_of()? == ""
assert units[0].desired == "down"

# The attempt's stale release must not start the service the operator stopped.
post("up if-owner=bk1")
units = drain_inbox(units)?
assert units[0].desired == "down" and units[0].state == "stopped", units[0].state
assert ! fp"{inbox}/app".exists()?

# A release that still owns the stop restores it, clears ownership, and is idempotent.
post("down owner=bk2")
units = drain_inbox(units)?
assert owner_of()? == "bk2"
post("up if-owner=bk2")
units = drain_inbox(units)?
assert units[0].desired == "up" and units[0].state == "pending"
assert owner_of()? == ""
let settled = units
post("up if-owner=bk2")
units = drain_inbox(units)?
assert units == settled

# Reload does not change who owns the stop.
post("down owner=bk3")
units = drain_inbox(units)?
post("reload")
units = drain_inbox(units)?
assert owner_of()? == "bk3"
assert units[0].desired == "down"

# An operator start after acquisition also wins over the stale release.
post("up")
units = drain_inbox(units)?
assert owner_of()? == ""
post("up if-owner=bk3")
units = drain_inbox(units)?
assert units[0].desired == "up"
"""
  let result = test.run_xsh(ctx, source, env: {
    XINIT_SERVICE_DIR: service_dir,
    XINIT_RUN_DIR: run_dir,
    XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "control-owner.xsh")?
  assert result.success, result.stderr
  assert result.stderr.count_lines() == 3, result.stderr
  assert "xinit-control-skipped: service=app" in result.stderr
  assert "reason=owner-mismatch" in result.stderr
  assert result.stdout.count_lines() == 7, result.stdout
}

test test_inbox_replacement_survives_owned_release [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-overlap")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  let hook = "proc authorize_control(uid: Int) {"
  let source = xinit_policy_source()?
  assert source.split(hook).len() == 2
  let changed = source.replace(hook, with: hook + """
  let replacement = fp"{env.path("XINIT_RUN_DIR")?}/replacement"
  if replacement.exists()? {
    replacement.rename(to: fp"{env.path("XINIT_RUN_DIR")?}/inbox/app", overwrite: true)
  }
""") + """
prepare_control_inbox()
let queued = fp"{inbox_dir()?}/app"
var units = [unit_init(load_service("app")?)]
queued.write("down owner=bk1")
units = drain_inbox(units)?
assert read_control_owner("app")? == "bk1"
queued.write("up if-owner=bk1")
fp"{run_dir()?}/replacement".write("down")
units = drain_inbox(units)?
assert queued.exists()?, "operator stop was deleted"
assert queued.read_text()? == "down"
units = drain_inbox(units)?
assert units[0].desired == "down" and units[0].state == "stopped"
assert read_control_owner("app")? == ""
"""
  let result = test.run_xsh(ctx, changed, env: {
    XINIT_SERVICE_DIR: service_dir, XINIT_RUN_DIR: run_dir, XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "control-overlap.xsh")?
  assert result.success, result.stderr
}

test test_inbox_retained_claim_precedes_new_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-recovery")?
  let services = fp"{root}/services"
  let runtime = fp"{root}/run"
  services.mkdir()
  write_named_service(fp"{services}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  let source = xinit_policy_source()? + """
prepare_control_inbox()
let claims = fp"{run_dir()?}/inbox-processing"
claims.mkdir()
claims.chmod(0o700)
fp"{claims}/app".write("up")
fp"{inbox_dir()?}/app".write("down")
let units = drain_inbox([unit_init(load_service("app")?)])?
assert units[0].desired == "down" and units[0].state == "stopped"
assert ! fp"{claims}/app".exists()?
assert ! fp"{inbox_dir()?}/app".exists()?
"""
  let result = test.run_xsh(ctx, source, env: {XINIT_SERVICE_DIR: services, XINIT_RUN_DIR: runtime, XINIT_TEST_ALLOW_NON_PID1: "1"}, name: "control-recovery.xsh")?
  assert result.success, result.stderr
  assert "verb=up" in result.stdout.lines()[0] and "verb=down" in result.stdout.lines()[1], result.stdout
}

test test_inbox_retains_claimed_directory_when_new_request_arrives [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-directory")?
  let hook = "  let observed = processing.read_regular(leaf, max_bytes: control_request_limit)"
  let original = xinit_policy_source()?
  assert original.split(hook).len() == 2
  let source = original.replace(hook, with: """
  let replacement = fp"{run_dir()?}/replacement"
  if replacement.exists()? { replacement.rename(to: fp"{inbox_dir()?}/app", overwrite: true) }
""" + hook) + """
prepare_control_inbox()
fp"{inbox_dir()?}/app".mkdir()
fp"{inbox_dir()?}/app/keep".write("keep")
fp"{run_dir()?}/replacement".write("down")
let units: List[ServiceUnit] = []
let drained = drain_inbox(units)?
assert drained.is_empty()
let drained_again = drain_inbox(drained)?
assert drained_again.is_empty()
let retained = fs.walk(fp"{run_dir()?}/inbox-processing", hidden: true)?
  |> where .kind == "file" and .path.name() == "keep"
  |> collect
assert retained.len() == 1
assert retained[0].path.read_text()? == "keep"
assert ! fp"{inbox_dir()?}/app".exists()?
assert ! fp"{run_dir()?}/inbox-processing/app".exists()?
"""
  let result = test.run_xsh(ctx, source, env: {XINIT_RUN_DIR: root, XINIT_TEST_ALLOW_NON_PID1: "1"}, name: "control-directory.xsh")?
  assert result.success, result.stderr
  assert "reason=not-a-single-regular-file" in result.stderr
  assert "service=app" in result.stdout and "verb=down" in result.stdout
}

test test_inbox_quarantines_a_maximum_length_directory_without_losing_its_replacement [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-long-directory")?
  let source = xinit_policy_source()? + """
prepare_control_inbox()
let name = ["a" for _ in range(255)].join("")
let claims = fp"{run_dir()?}/inbox-processing"
claims.mkdir()
claims.chmod(0o700)
fp"{claims}/{name}".mkdir()
fp"{claims}/{name}/keep".write("keep")
fp"{inbox_dir()?}/{name}".write("down")
let units: List[ServiceUnit] = []
let drained = drain_inbox(units)?
assert drained.is_empty()
assert ! fp"{inbox_dir()?}/{name}".exists()?
assert ! fp"{claims}/{name}".exists()?
let retained = fs.walk(claims, hidden: true)? |> where .kind == "file" |> collect
assert retained.len() == 1 and retained[0].path.read_text()? == "keep"
"""
  let result = test.run_xsh(ctx, source, env: {XINIT_RUN_DIR: root, XINIT_TEST_ALLOW_NON_PID1: "1"}, name: "control-long-directory.xsh")?
  assert result.success, result.stderr
}

test test_owned_requests_never_replace_a_pending_operator_request [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-pending")?
  let run_dir = fp"{root}/run"
  let source = xinit_policy_source()? + """
prepare_control_inbox()
let queued = fp"{inbox_dir()?}/app"

queued.write("down", mode: 0o770)
match request_desired("app", "up", "if-owner=bk1") {
  Ok(_) => { assert false, "an owned release replaced a pending operator request" }
  Err(failure) => { assert "another control request is pending" in failure.message, failure.message }
}
assert queued.read_text()? == "down"

queued.remove()
request_desired("app", "down", "owner=bk1")?
assert queued.read_text()? == "down owner=bk1"
request_desired("app", "up")?
assert queued.read_text()? == "up"
"""
  let result = test.run_xsh(ctx, source, env: {
    XINIT_RUN_DIR: run_dir, XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "control-pending.xsh")?
  assert result.success, result.stderr
}

test test_owner_qualifiers_need_a_scanner_and_a_stop_or_start [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-qualifier-cli")?
  let run_dir = fp"{root}/run"
  let service_dir = fp"{root}/services"
  let inbox = fp"{run_dir}/inbox"
  service_dir.mkdir()
  inbox.mkdir()
  inbox.chmod(0o770)
  let vars = {XINIT_SERVICE_DIR: service_dir.display(), XINIT_RUN_DIR: run_dir.display(), XINIT_TEST_ALLOW_NON_PID1: "1"}

  assert_failed_with(run_xinit(ctx, ["stop", "--owner", "bk1", "app"], vars)?, "needs a running scanner")
  assert ! fp"{inbox}/app".exists()?

  fp"{run_dir}/scanner.json".write(json.encode({pid: process.current_pid()?})?)
  assert xinit_text(ctx, ["stop", "--owner", "bk1", "app"], vars)? == "app down queued\n"
  assert fp"{inbox}/app".read_text()? == "down owner=bk1"
  fp"{inbox}/app".remove()
  assert xinit_text(ctx, ["start", "--if-owner", "bk1", "app"], vars)? == "app up queued\n"
  assert fp"{inbox}/app".read_text()? == "up if-owner=bk1"
  assert_failed_with(run_xinit(ctx, ["stop", "--owner", "bad token", "app"], vars)?, "malformed owner token")
  assert_failed_with(run_xinit(ctx, ["restart", "--owner", "bk1", "app"], vars)?, "")
}

test test_scan_applies_an_owned_stop_and_clears_ownership_on_start [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "control-scan-owner")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let log_root = fp"{root}/logs"
  let unix_log = fp"{root}/unix.jsonl"
  service_dir.mkdir()
  fp"{run_dir}/inbox".mkdir()
  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"app\", [\"app\"])", ["boot"], "")
  fp"{run_dir}/app.control".write("stale")
  fp"{run_dir}/inbox/app".write("down owner=bk1")
  test.unix_fake(ctx, {log: unix_log, event_kind: "poll"})
  let scan = xinit_text(ctx, ["scan", "app"], scan_env(service_dir, run_dir, log_root, 1))?
  test.unix_fake(ctx, {})

  assert "verb=down" in scan
  assert fp"{run_dir}/app.control".read_text()? == "bk1"
  assert xinit_text(ctx, ["status", "app"], scan_env(service_dir, run_dir, log_root, 1))? == "app down pid=0 ready=false log=append desired=down restarts=0\n"
}


test test_session_sweep_terminates_groups_no_record_names_and_spares_other_sessions [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "session-sweep")?
  let runner = process.which("xsh")?
  let leader_script = fp"{root}/leader.xsh"
  leader_script.write(r"""let marker = Path(args[0])
let helper = unix.spawn_process_group(process.command_argv("sleep", ["sleep", "300"]))?
marker.write_atomic(f"{helper.pid}")?
while true { time.sleep(500ms) }
""")
  let marker_literal = json.encode(fp"{root}/helper".display())?
  let runner_literal = json.encode(runner.display())?
  let leader_literal = json.encode(leader_script.display())?
  let source = xinit_policy_source()? + f"""
unix.pid1_setup([], subreaper: true, allow_non_pid1: true)
let marker = Path({marker_literal})
let leader = unix.spawn_process_group(process.command_argv(Path({runner_literal}), ["xsh", {leader_literal}, marker.display()]), new_session: true)?
let outsider = unix.spawn_process_group(process.command_argv("sleep", ["sleep", "300"]))?
var tries = 0
while ! marker.exists()? and tries < 500 {{
  time.sleep(10ms)
  tries += 1
}}
let helper = marker.read_text()?.parse_int()?
assert helper != leader.pid
assert helper in live_session_groups(leader.pid)?
process.kill(leader.pid, signal: "KILL")?
var leader_reaped = false
var waits = 0
while ! leader_reaped and waits < 100 {{
  let event = unix.wait_pid1_event(timeout: 100ms)?
  if event.kind == "children" {{
    for child in event.children {{
      if child.pid == leader.pid {{ leader_reaped = true }}
    }}
  }}
  waits += 1
}}
assert leader_reaped
var helper_reaped = false
for exit in sweep_session(leader.pid)? {{
  if exit.pid == helper {{ helper_reaped = true }}
}}
var drains = 0
while ! helper_reaped and drains < 50 {{
  let event = unix.wait_pid1_event(timeout: 100ms)?
  if event.kind == "children" {{
    for child in event.children {{
      if child.pid == helper {{ helper_reaped = true }}
    }}
  }}
  drains += 1
}}
assert helper_reaped
assert live_session_groups(leader.pid)?.is_empty()
assert process.kill(outsider.pid, signal: "0") is Ok(_)
let _ = unix.shutdown_process_groups([outsider.pid], 0ms, 1s)?
assert sweep_session(leader.pid)?.is_empty()
"""
  let result = test.run_xsh(ctx, source, [], [], {XINIT_RUN_DIR: root}, name: "session-sweep.xsh")?
  assert result.success, result.stderr
}

test test_fake_pids_never_sweep_a_session [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "fake-pids-sweep")?
  let source = xinit_policy_source()? + """
unix.pid1_setup([], subreaper: true, allow_non_pid1: true)
let witness = unix.spawn_process_group(process.command_argv("sleep", ["sleep", "300"]), new_session: true)?
assert witness.pid in live_session_groups(witness.pid)?
let swept = sweep_session(witness.pid)?
let alive = witness.pid in live_session_groups(witness.pid)?
let _ = unix.shutdown_process_groups([witness.pid], 0ms, 1s)?
assert swept.is_empty()
assert alive, "a fake-pid sweep killed a session it does not own"
"""
  let result = test.run_xsh(ctx, source, [], [], {XINIT_RUN_DIR: root, XINIT_TEST_ALLOW_NON_PID1: "1", XINIT_TEST_FAKE_PIDS: "1"}, name: "fake-pids-sweep.xsh")?
  assert result.success, result.stderr
}

test test_direct_start_cleans_group_when_readiness_errors [fs, process, time, error] { |ctx|
  let root = test.temp_dir(ctx, name: "direct-ready-error")?
  let services = fp"{root}/services"
  services.mkdir()
  let marker = fp"{root}/worker-pid"
  let gate = fp"{root}/gate"
  let worker = fp"{root}/worker.xsh"
  worker.write("""Path(args[0]).write(f"{process.current_pid()?}")
while true { time.sleep(100ms) }
""")
  fp"{services}/demo.xsh".write(f"""##! Readiness failure fixture.

## Service declaration.
export let service = {{
  name: "demo",
  command: process.command_argv(Path({json.encode(ctx.xsh_bin.display())?}), ["xsh", Path({json.encode(worker.display())?}), Path({json.encode(marker.display())?})]),
  logging: "off",
  stop_timeout_ms: 200,
}}

## Readiness hook.
export proc ready() [fs, process, env, time, error] -> Result[Bool, Error] {{
  let marker = Path({json.encode(marker.display())?})
  var tries = 0
  while ! marker.exists()? and tries < 300 {{
    time.sleep(10ms)
    tries += 1
  }}
  assert marker.exists()?
  exit 3 unless Path({json.encode(gate.display())?}).exists()
  true
}}
""")
  let source = xinit_policy_source()? + """
let marker = Path(args[0])
let gate = Path(args[1])
var groups: List[Int] = []
defer {
  if marker.exists()? { groups += [marker.read_text()?.parse_int()?] }
  let _ = unix.shutdown_process_groups(groups, 0ms, 1s)?
}
let failed = start_one_service("demo")
assert failed is Err(_), "readiness must fail after spawn"
if let Err(failure) = failed { assert marker.exists()?, f"service never spawned: {failure.message}" }
let first = marker.read_text()?.parse_int()?
groups += [first]
assert process.kill_group(first, "0") is Err(_), "failed start left its process group alive"
marker.remove()
gate.write("ready")
let restarted = start_one_service("demo")?
groups += [restarted.pid]
assert restarted.pid > 0 and restarted.pid != first
assert marker.read_text()?.parse_int()? == restarted.pid
let again = start_one_service("demo")?
assert again.pid == restarted.pid, "restart created a second instance"
assert process.kill_group(first, "0") is Err(_), "original process group survived restart"
print "direct-start-cleanup-ok"
"""
  let result = test.run_xsh(ctx, source, [], [marker.display(), gate.display()], {
    ...hook_env(ctx),
    XINIT_SERVICE_DIR: services, XINIT_RUN_DIR: fp"{root}/run", XINIT_LOG_ROOT: fp"{root}/logs",
    XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "direct-ready-error.xsh")?
  assert result.success, result.stderr
  assert result.stdout == "direct-start-cleanup-ok\n"
}

test test_xinit_accepts_the_run_directory_it_creates_under_a_group_writable_umask [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "umask-run")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()
  write_named_service(fp"{service_dir}/app.xsh", "app", "process.command_argv(\"true\", [\"true\"])", ["boot"], "")
  let xsh = ctx.xsh_bin
  let script = xinit_script()
  var stderr = ""
  env ({
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_LOG_ROOT: fp"{root}/logs".display(),
    XINIT_TEST_MAX_EVENTS: "1",
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_FAKE_PIDS: "1",
  }) {
    let result = run.capture --text sh -c "umask 002; exec \"$@\"" sh $xsh $script scan app
    stderr = result.stderr
  }
  assert ! ("group or world writable" in stderr), stderr
  let mode = run_dir.metadata()?.mode
  assert mode.bit_and(0o022) == 0, f"run directory mode {mode}"
}

test test_dhcp_vm_guests_load_under_plain_xsh [fs, process, error] { |ctx|
  let fixtures = [entry.path for entry in fs.children(p"xinit/tests/fixtures")? if rx"^dhcp_.*_guest\.xsh$".matches(entry.name)]
  assert fixtures.len() == 3

  for fixture in fixtures {
    let source = fixture.read_text()?
    let parts = source.split("\nproc main() {\n")
    assert parts.len() == 2 and parts[1].ends_with("\nmain()?\n"), f"{fixture} has another entry point"
    let without_entry = f"{parts[0]}\nproc never_called() {{\n{parts[1].byte_slice(0, parts[1].byte_len() - 9)}\n"
    let loaded = test.run_xsh(ctx, without_entry, [], [], {}, name: fixture.name())?
    assert loaded.success, f"{fixture}: {loaded.stderr}"
  }
}

proc write_oneshot(service_dir: Path, name: Str, command: Str, extra: Str) {
  fp"{service_dir}/{name}.xsh".write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "{name}",
  kind: "oneshot",
  command: process.command_argv("{command}", ["{command}"]),
  targets: ["boot"],
{extra}}}
""")
}

test test_a_failing_oneshot_blocks_only_the_units_that_need_it [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "failing-oneshot")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  service_dir.mkdir()
  write_oneshot(service_dir, "broken", "false", "")
  write_oneshot(service_dir, "absent", "/nonexistent/program", "")
  write_named_service(fp"{service_dir}/healthy.xsh", "healthy", "process.command_argv(\"sleep\", [\"sleep\", \"30\"])", ["boot"], "after: [\"broken\"]")
  write_named_service(fp"{service_dir}/needy.xsh", "needy", "process.command_argv(\"sleep\", [\"sleep\", \"30\"])", ["boot"], "need: [\"broken\"]")
  let source = xinit_policy_source()? + """
prepare_control_inbox()
var units = [unit_init(load_service(name)?) for name in ["broken", "absent", "healthy", "needy"]]
units = reconcile_all(units, elapsed_now_ms()?)?
units = await_hooks(units)?
units = reconcile_all(units, elapsed_now_ms()?)?
defer { let _ = unix.shutdown_process_groups([unit.pid for unit in units if unit.pid > 0], 0ms, 1s) }
let healthy = units[2].pid
assert healthy > 0 and units[2].state == "running", units[2].state
assert units[0].state == "failed" and units[0].desired == "up" and units[0].restarts == 0
assert units[1].state == "failed"
assert units[3].state == "pending" and units[3].pid == 0
assert next_wait_ms(units, elapsed_now_ms()?) == 3600000
units = reconcile_all(units, elapsed_now_ms()? + 100000)?
assert units[2].pid == healthy and units[0].restarts == 0
assert read_status("broken")?.state == "failed"
fp"{inbox_dir()?}/broken".write("up", mode: 0o770)
units = drain_inbox(units)?
assert units[0].state == "pending"
"""
  let result = test.run_xsh(ctx, source, env: {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_LOG_ROOT: fp"{root}/logs".display(),
    XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "failing-oneshot.xsh")?
  assert result.success, result.stderr
  assert "xinit-start-failed: service=broken broken: start failed" in result.stderr, result.stderr
  assert "xinit-start-failed: service=absent" in result.stderr, result.stderr
}

test test_a_failed_oneshot_that_asks_for_a_retry_backs_off_and_recovers [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "retried-oneshot")?
  let service_dir = fp"{root}/services"
  let run_dir = fp"{root}/run"
  let marker = fp"{root}/ready"
  service_dir.mkdir()
  fp"{service_dir}/flaky.xsh".write(f"""##! Service fixture.

## The service declaration.
export let service = {{
  name: "flaky",
  kind: "oneshot",
  command: process.command_argv("test", ["test", "-e", {json.encode(marker.display())?}]),
  restart: {{mode: "on_failure", delay_ms: 5000, max_delay_ms: 60000}},
}}
""")
  let source = xinit_policy_source()? + f"""
proc attempt(unit: ServiceUnit, now: Int) -> Result[ServiceUnit] {{
  await_hooks([reconcile_one(unit, [unit], now)?])?[0]
}}
let started = elapsed_now_ms()?
var unit = unit_init(load_service("flaky")?)
unit = attempt(unit, started)?
assert unit.state == "failed" and unit.next_ms >= started + 5000 and unit.current_delay == 10000
assert next_wait_ms([unit], unit.next_ms - 40) == 40
unit = attempt(unit, unit.next_ms - 1)?
assert unit.restarts == 0
unit = attempt(unit, unit.next_ms)?
assert unit.state == "failed" and unit.restarts == 1 and unit.current_delay == 20000
Path({json.encode(marker.display())?}).write("")
unit = attempt(unit, unit.next_ms)?
assert unit.state == "running" and unit.ready and unit.restarts == 2
"""
  let result = test.run_xsh(ctx, source, env: {
    XINIT_SERVICE_DIR: service_dir.display(),
    XINIT_RUN_DIR: run_dir.display(),
    XINIT_TEST_ALLOW_NON_PID1: "1",
  }, name: "retried-oneshot.xsh")?
  assert result.success, result.stderr
}

const containment_driver = """
let runner = Path(args[0])
let xinit = args[1]
let root = Path(args[2])
let run_dir = fp"{root}/run"
let services = fp"{root}/services"
let log = fp"{root}/scanner.log"
let cgroups = env.get_or("XINIT_CGROUP_ROOT", "")?
let settings = {
  XINIT_CGROUP_ROOT: cgroups,
  XINIT_SERVICE_DIR: services.display(), XINIT_RUN_DIR: run_dir.display(),
  XINIT_LOG_ROOT: fp"{root}/logs".display(), XINIT_TEST_ALLOW_NON_PID1: "1",
}

type Saved = {state: Str, desired: Str, pid: Int, ready: Bool}

proc unit(name: Str) -> Result[Saved] {
  json.read(fp"{run_dir}/{name}.json")?.require(Saved)?
}

proc in_state(name: Str, state: Str, previous: Int) -> Bool {
  if let Ok(found) = unit(name) { found.state == state and found.pid != previous } else { false }
}

proc await_state(name: Str, state: Str, previous = -1) -> Result[Saved] {
  match try { wait until in_state(name, state, previous) within 10s every 10ms } {
    Ok(_) => unit(name)?
    Err(_) => fail f"{name} never became {state}: {log.read_text()?}"
  }
}

proc await_log(text: Str) {
  if try { wait until text in log.read_text()? within 10s every 10ms } is Err(_) {
    fail f"no '{text}' in: {log.read_text()?}"
  }
}

proc request(verb: Str, name: Str) {
  let status = process.run(process.command_argv(runner, ["xsh", xinit, "--", verb, name], env: settings, stdout: p"/dev/null"))?
  assert status.ok, f"xinit {verb} {name} failed"
}

proc started() -> List[Int] {
  var pids: List[Int] = []
  for module in services.glob("*.xsh") ?? [] {
    if let Ok(found) = unit(module.basename().replace(".xsh", with: "")) { pids += [found.pid] }
  }
  [pid for pid in pids if pid > 0]
}

unix.pid1_setup([], subreaper: true, allow_non_pid1: true)
let scanner = unix.spawn_process_group_log(process.command_argv(runner, ["xsh", xinit, "--", "scan", "boot"], env: settings), log)?
var groups = [scanner.pid]
defer { let _ = unix.shutdown_process_groups(groups.extend(started()), 0ms, 1s) }
var healthy = await_state("healthy", "running")?
assert healthy.pid > 0
groups += [healthy.pid]
STEPS
assert unit("healthy")? == healthy, "the healthy unit was disturbed"
assert process.kill(healthy.pid, signal: "0") is Ok(_)
let stopped = unix.shutdown_process_groups([scanner.pid], 5s, 100ms)?
assert stopped.remaining.is_empty()
let exits = [child.status.exited_with(0) for child in stopped.reaped if child.pid == scanner.pid]
assert exits == [true], f"the scanner did not finish cleanly: {log.read_text()?}"
for group in groups {
  assert process.kill_group(group, "0") is Err(_), f"process group {group} survived the scanner"
}
"""

proc check_containment(ctx: TestContext, name: Str, modules: Map[Str], steps: Str, healthy_deps = "", cgroups: Path? = null) {
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name:)?
  fp"{root}/services".mkdir()
  write_named_service(fp"{root}/services/healthy.xsh", "healthy", "process.command_argv(\"sleep\", [\"sleep\", \"600\"])", ["boot"], healthy_deps)

  for {key, value} in modules {
    fp"{root}/services/{key}.xsh".write(value)
  }

  let result = test.run_xsh(
    ctx,
    containment_driver.replace("STEPS", with: steps),
    [],
    [ctx.xsh_bin.display(), path.absolute(xinit_script())?.display(), root.display()],
    if cgroups == null { {} } else { {XINIT_CGROUP_ROOT: cgroups.display()} },
    name: f"{name}.xsh",
  )?
  assert result.success, result.stderr
}

pure unit_with_failing_hook(hook: Str, effects: Str) -> Str {
  f"""##! A healthy command with one failing hook.

## The service declaration.
export let service = {{
  name: "broken",
  command: process.command_argv("sleep", ["sleep", "600"]),
  targets: ["boot"],
  restart: {{mode: "always", delay_ms: 600000, max_delay_ms: 600000}},
}}

## The hook under test.
export proc {hook}() [{effects}] -> Result[Unit, Error] {{
  Err(error.failure("hook refused"))
}}
"""
}

test test_a_module_that_does_not_load_fails_alone_and_starts_once_it_is_repaired [fs, process, error] { |ctx|
  check_containment(ctx, "contain-load", {broken: "##! A module that names an unknown binding.\n\n## The service declaration.\nexport let service = {name: missing_name}\n"}, """
let failed = await_state("broken", "failed")?
assert failed.desired == "up" and failed.pid == 0
await_log("xinit-load-failed: service=broken ")
fp"{services}/broken.xsh".write(fp"{services}/healthy.xsh".read_text()?.replace("healthy", with: "broken"))
request("start", "broken")
groups += [await_state("broken", "running")?.pid]
""")
}

pure unit_with_dependencies(name: Str, deps: Str, targets = "\"boot\"") -> Str {
  f"""##! A command with the dependencies under test.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv("sleep", ["sleep", "600"]),
  targets: [{targets}],
  dependencies: {{{deps}}},
}}
"""
}

test test_a_service_with_an_unknown_dependency_fails_alone_until_it_is_repaired [fs, process, error] { |ctx|
  check_containment(
    ctx,
    "contain-unknown",
    {
      broken: unit_with_dependencies("broken", "need: [\"nope\"]"),
      partner: unit_with_dependencies("partner", "need: [\"nope\"]", targets: "\"other\""),
    },
    """
let failed = await_state("broken", "failed")?
assert failed.desired == "up" and failed.pid == 0
await_log("xinit-load-failed: service=broken ")
await_log("unknown dependency 'nope'")
request("start", "broken")
assert await_state("broken", "failed")?.pid == 0
assert unit("partner") is Err(_), "a service of another target was scanned"
fp"{services}/broken.xsh".write(fp"{services}/broken.xsh".read_text()?.replace("nope", with: "dns"))
request("start", "broken")
groups += [await_state("broken", "running")?.pid]
""",
    healthy_deps: "after: [\"broken\"]",
  )
}

test test_a_dependency_cycle_fails_its_members_and_no_service_behind_it [fs, process, error] { |ctx|
  check_containment(
    ctx,
    "contain-cycle",
    {
      broken: unit_with_dependencies("broken", "after: [\"partner\"]"),
      partner: unit_with_dependencies("partner", "after: [\"broken\"]"),
    },
    """
for name in ["broken", "partner"] {
  let failed = await_state(name, "failed")?
  assert failed.desired == "up" and failed.pid == 0
  await_log(f"xinit-load-failed: service={name} ")
}
await_log("dependency cycle between broken, partner")
fp"{services}/partner.xsh".write(fp"{services}/partner.xsh".read_text()?.replace("after:", with: "before:"))
for name in ["partner", "broken"] {
  request("start", name)
  groups += [await_state(name, "running")?.pid]
}
""",
    healthy_deps: "after: [\"broken\"]",
  )
}

pure unit_with_hook(name: Str, hook: Str, returns: Str, body: Str, fields: Str) -> Str {
  let time_effect = if hook in ["stop", "ready"] { "time, " } else { "" }
  f"""##! A command with the hook under test.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv("sleep", ["sleep", "600"]),
  targets: ["boot"],
  restart: {{mode: "always", delay_ms: 600000, max_delay_ms: 600000}},
  {fields},
}}

## The hook under test.
export proc {hook}() [fs, process, env, {time_effect}error] -> Result[{returns}, Error] {{
  {body}
}}
"""
}

pure units_with_broken_hook(hook: Str, returns: Str, fields: Str) -> Map[Str] {
  {
    hangs: unit_with_hook("hangs", hook, returns, "let _ = process.run(process.command_argv(\"sh\", [\"sh\", \"-c\", \"echo $$ >$XINIT_LOG_ROOT/../hangs.pid; exec sleep 600\"]))?\n  fail \"unreachable\"", fields),
    exits: unit_with_hook("exits", hook, returns, "exit 3", fields),
    indexes: unit_with_hook("indexes", hook, returns, "let none: List[Int] = []\n  let _ = none[1]\n  fail \"unreachable\"", fields),
  }
}

const stop_steps = """
proc recovers_at_once(name: Str, before: Saved) -> Result[Saved] {
  let asked = time.monotonic()?
  let after = await_state(name, "running", before.pid)?
  let waited_ms = (time.monotonic()? - asked) / 1000000
  assert waited_ms < 1500, f"{name} was running again after {waited_ms} ms"
  after
}

proc restarts_at_once(name: Str, before: Saved) -> Result[Saved] {
  request("restart", name)
  recovers_at_once(name, before)?
}

proc xinit_status(name: Str) -> Result[Str] {
  env (settings) { run.text $runner $xinit -- status $name }
}
"""

const broken_hook_steps = stop_steps + """
let names = ["exits", "hangs", "indexes"]

proc await_reports(hook: Str) {
  await_log(f"xinit-{hook}-failed: service=exits the {hook} hook ended with status 3")
  await_log(f"xinit-{hook}-failed: service=indexes the {hook} hook ended with status ")
  await_log(f"xinit-{hook}-failed: service=hangs the {hook} hook did not end within 3000 ms")
  let hung = fp"{services}/../hangs.pid".read_text()?.trim() as Int
  wait until process.kill(hung, signal: "0") is Err(_) within 10s every 10ms
}
"""

test test_a_finish_hook_that_hangs_or_crashes_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-finish-crash", units_with_broken_hook("finish", "Unit", "hook_timeout_ms: 3000"), broken_hook_steps + """
for name in names { process.kill(await_state(name, "running")?.pid, signal: "KILL") }
let _ = await_state("hangs", "finishing")?
healthy = restarts_at_once("healthy", healthy)?
groups += [healthy.pid]
await_reports("finish")
for name in names { assert await_state(name, "failed")?.pid == 0 }
""")
}

test test_a_stop_hook_that_hangs_or_crashes_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-stop-crash", units_with_broken_hook("stop", "Unit", "hook_timeout_ms: 3000"), broken_hook_steps + """
let running = [await_state(name, "running")?.pid for name in names]
for name in names { request("stop", name) }
let _ = await_state("hangs", "stopping")?
healthy = restarts_at_once("healthy", healthy)?
groups += [healthy.pid]
await_reports("stop")
for name in names { assert await_state(name, "failed")?.desired == "down" }
for pid in running { assert process.kill_group(pid, "0") is Err(_), "a stopped unit left its process group" }
""")
}

test test_a_reload_hook_that_hangs_or_crashes_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-reload-crash", units_with_broken_hook("reload", "Unit", "hook_timeout_ms: 3000"), broken_hook_steps + """
let running = [await_state(name, "running")? for name in names]
groups += [found.pid for found in running]
for name in names { request("reload", name) }
healthy = restarts_at_once("healthy", healthy)?
groups += [healthy.pid]
await_reports("reload")
assert [unit(name)? for name in names] == running, "a failed reload disturbed its unit"
""")
}

test test_a_ready_hook_that_hangs_or_crashes_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-ready-crash", units_with_broken_hook("ready", "Bool", "ready_timeout_ms: 3000"), broken_hook_steps + """
let _ = await_state("hangs", "starting")?
healthy = restarts_at_once("healthy", healthy)?
groups += [healthy.pid]
await_log("xinit-ready-failed: service=exits the ready hook ended with status 3")
for name in names {
  let found = await_state(name, "running")?
  groups += [found.pid]
  assert ! found.ready
  await_log(f"xinit-readiness-timeout: service={name} timeout_ms=3000")
}
""")
}

test test_a_start_hook_that_hangs_or_crashes_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-start-crash", units_with_broken_hook("start", "Unit", "kind: \"oneshot\""), broken_hook_steps + """
let _ = await_state("hangs", "starting")?
healthy = restarts_at_once("healthy", healthy)?
groups += [healthy.pid]
await_log("xinit-start-failed: service=exits the start hook ended with status 3")
for name in ["exits", "indexes"] { assert await_state(name, "failed")?.desired == "up" }
request("stop", "hangs")
let _ = await_state("hangs", "down")?
""")
}

pure stubborn_unit(name: Str, script: Str, fields: Str) -> Str {
  f"""##! A command that ignores TERM once it has written its marker.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv("/bin/sh", ["sh", "-c", {json.encode(script) ?? ""}]),
  targets: ["boot"],
  {fields}
}}
"""
}

test test_a_service_that_ignores_term_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-stubborn", {
    stubborn: stubborn_unit("stubborn", "trap '' TERM; echo up >\"$XINIT_LOG_ROOT/../deaf\"; while :; do sleep 0.1; done", "stop_timeout_ms: 4000,"),
    crashing: stubborn_unit("crashing", "exec sleep 600", "restart: {mode: \"always\", delay_ms: 100},"),
  }, stop_steps + """
let stubborn = await_state("stubborn", "running")?
let crashing = await_state("crashing", "running")?
wait until fp"{root}/deaf".exists() within 10s every 10ms
let asked = time.monotonic()?
request("stop", "stubborn")
healthy = restarts_at_once("healthy", healthy)?
process.kill(crashing.pid, signal: "KILL")
groups += [recovers_at_once("crashing", crashing)?.pid]
let answer = xinit_status("stubborn")?
assert answer.starts_with(f"stubborn stopping pid={stubborn.pid} "), answer
assert process.kill(stubborn.pid, signal: "0") is Ok(_), "the stop did not wait for its timeout"
assert await_state("stubborn", "down")?.pid == 0
let took_ms = (time.monotonic()? - asked) / 1000000
assert took_ms >= 4000 and took_ms < 6000, f"the stop took {took_ms} ms"
assert process.kill_group(stubborn.pid, "0") is Err(_)
""")
}

test test_what_a_crash_leaves_behind_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-leftover", {
    leaves: stubborn_unit("leaves", "sh -c 'trap \"\" TERM; echo up >\"$XINIT_LOG_ROOT/../deaf\"; while :; do sleep 0.1; done' & exec sleep 600", "stop_timeout_ms: 3000,\n  restart: {mode: \"always\", delay_ms: 100},"),
  }, stop_steps + """
let first = await_state("leaves", "running")?
wait until fp"{root}/deaf".exists() within 10s every 10ms
process.kill(first.pid, signal: "KILL")
healthy = restarts_at_once("healthy", healthy)?
assert process.kill_group(first.pid, "0") is Ok(_), "the rest of the group did not get its timeout"
let ending = await_state("leaves", "stopping")?
assert ending.desired == "up" and ending.pid == 0
groups += [await_state("leaves", "running", first.pid)?.pid]
assert process.kill_group(first.pid, "0") is Err(_), "a second start ran beside the first"
""")
}

test test_a_hook_that_ignores_term_holds_up_no_other_unit [fs, process, time, error] { |ctx|
  let deaf = """unix.signal_setup(["TERM"])
  fp"{env.get("XINIT_LOG_ROOT")?}/../NAME.up".write("")
  while true { let _ = process.run(process.command_argv("sleep", ["sleep", "0.1"]))? }
  fail "unreachable\""""
  check_containment(ctx, "contain-deaf-hook", {
    stops: unit_with_hook("stops", "stop", "Unit", deaf.replace("NAME", with: "stops"), "stop_timeout_ms: 3000,\n  hook_timeout_ms: 300"),
    reloads: unit_with_hook("reloads", "reload", "Unit", deaf.replace("NAME", with: "reloads"), "stop_timeout_ms: 3000,\n  hook_timeout_ms: 600000"),
  }, stop_steps + """
let stops = await_state("stops", "running")?
let reloads = await_state("reloads", "running")?
request("reload", "reloads")
wait until fp"{root}/reloads.up".exists() within 10s every 10ms
request("restart", "reloads")
request("stop", "stops")
await_log("xinit-stop-failed: service=stops the stop hook did not end within 300 ms")
healthy = restarts_at_once("healthy", healthy)?
for name in ["stops", "reloads"] { assert unit(name)?.state == "stopping", name }
assert await_state("stops", "failed")?.desired == "down"
let again = await_state("reloads", "running", reloads.pid)?
groups += [again.pid]
for pid in [stops.pid, reloads.pid] { assert process.kill_group(pid, "0") is Err(_), "a stopped unit left its process group" }
""")
}

test test_a_scanner_finishes_a_stop_it_was_asked_for_before_its_own [fs, process, time, error] { |ctx|
  check_containment(ctx, "contain-shutdown", {
    stubborn: stubborn_unit("stubborn", "trap '' TERM; echo up >\"$XINIT_LOG_ROOT/../deaf\"; while :; do sleep 0.1; done", "stop_timeout_ms: 1500,"),
  }, stop_steps + """
let stubborn = await_state("stubborn", "running")?
groups += [stubborn.pid]
wait until fp"{root}/deaf".exists() within 10s every 10ms
request("restart", "stubborn")
assert await_state("stubborn", "stopping")?.desired == "up"
""")
}

test test_a_hook_knows_the_process_of_its_service_and_runs_once_per_start [fs, process, time, error] { |ctx|
  check_containment(ctx, "hook-environment", {
    lazy: unit_with_hook("lazy", "ready", "Bool", """let asked = fp"{env.get("XINIT_LOG_ROOT")?}/../asked"
  let before = if asked.exists() { asked.read_text()? } else { "" }
  asked.write(f"{before}{process.current_pid()?} {env.get("XINIT_SERVICE_PID")?}\\n")
  before.lines().len() >= 2""", "ready_timeout_ms: 20000"),
    needy: unit_with_dependencies("needy", "need: [\"lazy\"]"),
    unready: unit_with_hook("unready", "ready", "Bool", "false", "ready_timeout_ms: 300"),
    waiting: unit_with_dependencies("waiting", "need: [\"unready\"]"),
  }, """
let lazy = await_state("lazy", "running")?
assert lazy.ready
let asked = fp"{root}/asked".read_text()?.trim().lines()
assert asked.len() == 3, asked.join(", ")
for question in asked { assert question == asked[0] and question.ends_with(f" {lazy.pid}"), asked.join(", ") }
await_log("xinit-readiness-timeout: service=unready timeout_ms=300")
let unready = await_state("unready", "running")?
assert ! unready.ready
groups += [lazy.pid, unready.pid, await_state("needy", "running")?.pid]
assert unit("waiting") is Err(_), "a unit started before the one it needs was ready"
""")
}

# A cgroup hierarchy this test may use: its own cgroup, where the host lets the caller make children in it.
proc delegated_root(name: Str) [fs, process, env, error] -> Result[Path] {
  let lines = [line for line in p"/proc/self/cgroup".read_lines() ?? [] if line.starts_with("0::")]
  if lines.is_empty() { test.skip("needs Linux with cgroup v2") }
  let root = fp"/sys/fs/cgroup{lines[0][3..]}/{name}-{process.current_pid()?}"
  if root.mkdir() is Err(_) or fs.access(fp"{root.parent}/cgroup.procs", write: true) is Err(_) {
    let _ = root.remove_dir()
    test.skip("this host does not delegate its cgroup to the caller")
  }
  root
}

pure tree_unit(name: Str, script: Str, fields: Str) -> Str {
  f"""##! A command whose descendants leave its process group and session.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv("/bin/sh", ["sh", "-c", {json.encode(script) ?? ""}]),
  targets: ["boot"],
  restart: {{mode: "always", delay_ms: 50}},
  {fields}
}}
"""
}

test test_a_service_owns_every_process_it_starts [fs, process, env, time, error] { |ctx|
  let cgroups = delegated_root("xinit-tree")?
  defer {
    fp"{cgroups}/cgroup.kill".write("1")
    wait until "populated 0" in fp"{cgroups}/cgroup.events".read_lines()? within 10s every 5ms
    for {path, kind} in fs.children(cgroups)? {
      if kind == "dir" { path.remove_dir() }
    }
    cgroups.remove_dir()
  }
  let runaway = "setsid sh -c 'trap \"\" TERM; echo $$ >>\"$XINIT_LOG_ROOT/../NAME.pids\"; while :; do sleep 0.05; done' & setsid sh -c 'echo $$ >>\"$XINIT_LOG_ROOT/../NAME.pids\"; exec sleep 600' & exec sleep 600"
  check_containment(ctx, "tree-ownership", {
    tree: tree_unit("tree", runaway.replace("NAME", with: "tree"), "stop_timeout_ms: 2000,"),
    group: tree_unit("group", runaway.replace("NAME", with: "group"), "stop_scope: \"group\","),
  }, stop_steps + """
type Placed = {cgroup_path: Str}

proc strays(name: Str, count: Int) -> Result[List[Int]] {
  let pids = fp"{root}/{name}.pids"
  wait until (pids.read_lines() ?? []).len() >= count within 10s every 10ms
  [line.parse_int()? for line in pids.read_lines()?]
}

proc alive(pid: Int) -> Bool { process.kill(pid, signal: "0") is Ok(_) }

proc await_gone(pid: Int) { wait until ! alive(pid) within 10s every 5ms }

for name in ["tree", "group"] {
  assert await_state(name, "running")?.pid > 0
  assert json.read(fp"{run_dir}/{name}.json")?.require(Placed)?.cgroup_path == f"{cgroups}/{name}"
}

let first = await_state("tree", "running")?
let left = strays("tree", 2)?
process.kill(first.pid, signal: "KILL")
healthy = restarts_at_once("healthy", healthy)?
assert alive(left[0]) or alive(left[1]), "the processes left behind did not get their timeout"
let second = await_state("tree", "running", previous: first.pid)?
for pid in left { assert ! alive(pid), "a second start ran beside the first" }
assert strays("tree", 4)?.len() == 4
request("stop", "tree")
assert await_state("tree", "down")?.pid == 0
for pid in strays("tree", 4)? { await_gone(pid) }
assert ! fp"{cgroups}/tree".exists()?

let kept = strays("group", 2)?
request("stop", "group")
assert await_state("group", "down")?.pid == 0
for pid in kept { assert alive(pid), "stop_scope group ended a process outside the group" }
request("start", "group")
assert await_state("group", "running")?.pid > 0
request("stop", "group")
assert await_state("group", "down")?.pid == 0
for pid in strays("group", 4)? { process.kill(pid, signal: "KILL") }
""", cgroups:)
  assert [entry.name for entry in fs.children(cgroups)? if entry.kind == "dir"] == ["group"]
  wait until fp"{cgroups}/group".remove_dir() is Ok(_) within 10s every 10ms
}

test test_a_host_without_cgroups_says_so_and_refuses_a_cpu_limit [fs, process, time, error] { |ctx|
  let missing = test.temp_dir(ctx, name: "no-hierarchy")?
  check_containment(ctx, "no-cgroups", {
    plain: tree_unit("plain", "exec sleep 600", ""),
    limited: tree_unit("limited", "exec sleep 600", "resources: {cpu_max: 50},"),
  }, """
groups += [await_state("plain", "running")?.pid]
await_log("xinit-cgroup-unavailable: service=plain no cgroup v2 hierarchy at ")
assert await_state("limited", "failed")?.pid == 0
await_log("xinit-start-failed: service=limited limited: cannot apply resources.cpu_max: no cgroup v2 hierarchy at ")
""", cgroups: fp"{missing}/xinit")
}

pure notify_unit(name: Str, script: Str, timeout_ms: Int) -> Str {
  f"""##! A command that owns a notification descriptor.

## The service declaration.
export let service = {{
  name: "{name}",
  command: process.command_argv("/bin/sh", ["sh", "-c", {json.encode(script) ?? ""}]),
  targets: ["boot"],
  readiness: "notify",
  ready_timeout_ms: {timeout_ms},
}}
"""
}

test test_a_notification_or_a_closed_descriptor_wakes_the_scanner [fs, process, error] { |ctx|
  check_containment(ctx, "notify-events", {
    waits: notify_unit("waits", "while ! [ -e \"$XINIT_LOG_ROOT/../go\" ]; do sleep 0.01; done; printf x >&$NOTIFY_FD; exec sleep 600", 600000),
    closes: notify_unit("closes", "eval \"exec $NOTIFY_FD>&-\"; exec sleep 600", 2000),
    ends: notify_unit("ends", "printf x >&$NOTIFY_FD; eval \"exec $NOTIFY_FD>&-\"; exec sleep 600", 600000),
  }, """
assert await_state("ends", "running")?.ready
assert await_state("waits", "starting")?.pid > 0
let closed = await_state("closes", "starting")?
assert ! closed.ready
fp"{root}/go".write("")
assert await_state("waits", "running")?.ready
let expired = await_state("closes", "running")?
assert ! expired.ready and expired.pid == closed.pid
await_log("xinit-readiness-timeout: service=closes timeout_ms=2000")
for name in ["waits", "closes", "ends"] { groups += [unit(name)?.pid] }
""")
}

test test_a_confined_service_reaches_only_its_paths_and_an_unenforceable_one_fails_alone [fs, process, error] { |ctx|
  guard linux.run_confined(process.command_argv("/bin/true", ["true"]), read: [p"/"]) is Ok(_) else {
    test.skip("needs a kernel that enforces Landlock")
    return
  }
  let own = test.temp_dir(ctx, name: "own")?
  let outside = test.temp_dir(ctx, name: "outside")?
  let probe = f"echo kept >{own}/kept; echo no >{outside}/made || echo refused >{own}/refused; printf x >&$NOTIFY_FD; exec sleep 600"
  let readable = ["/bin", "/lib", "/usr"] |> where { |dir| Path(dir).exists() ?? false } |> collect()
  let ready = "readiness: \"notify\","
  let unconfined = notify_unit("boxed", probe, 10000)
  let domain = f"confine: {{read: {json.encode(readable)?}, write: [\"{own}\"]}},"
  check_containment(ctx, "confined", {
    boxed: unconfined.replace(ready, with: f"{ready}\n  {domain}"),
    broken: unconfined.replace("boxed", with: "broken").replace(ready, with: f"{ready}\n  restart: {{delay_ms: 600000, max_delay_ms: 600000}},\n  confine: {{read: [\"/no-such-path\"]}},"),
  }, """
let boxed = await_state("boxed", "running")?
assert boxed.ready
groups += [boxed.pid]
await_log("cannot confine to /no-such-path")
assert unit("broken")?.pid == 0
""")
  assert fp"{own}/kept".exists()? and fp"{own}/refused".exists()?
  assert ! fp"{outside}/made".exists()?
}

test test_finish_runs_after_an_exit_that_is_not_retried [fs, process, error] { |ctx|
  check_containment(ctx, "finish-exit", {
    brief: unit_with_hook("brief", "finish", "Unit", "fp\"{env.get(\"XINIT_LOG_ROOT\")?}/../finished\".write(env.get(\"XINIT_SERVICE_PID\")?)", "hook_timeout_ms: 2000").replace("mode: \"always\"", with: "mode: \"never\""),
  }, """
process.kill(await_state("brief", "running")?.pid, signal: "KILL")
assert await_state("brief", "down")?.desired == "down"
assert fp"{root}/finished".read_text()? == "0"
""")
}

test test_a_failing_finish_hook_fails_its_unit_alone [fs, process, error] { |ctx|
  check_containment(ctx, "contain-finish", {broken: unit_with_failing_hook("finish", "fs, process, env, error")}, """
let crashed = await_state("broken", "running")?.pid
process.kill(crashed, signal: "KILL")
let failed = await_state("broken", "failed")?
assert failed.desired == "up" and failed.pid == 0
await_log("xinit-finish-failed: service=broken hook refused")
""")
}

test test_a_failing_stop_hook_fails_its_unit_alone_and_leaves_no_process [fs, process, error] { |ctx|
  check_containment(ctx, "contain-stop", {broken: unit_with_failing_hook("stop", "fs, process, env, time, error")}, """
let first = await_state("broken", "running")?.pid
proc scanner_children() -> Result[Int] {
  [entry for entry in process.list()? if entry.parent_pid == scanner.pid].len()
}
proc await_scanner_children(count: Int) {
  if try { wait until scanner_children()? == count within 10s every 10ms } is Err(_) {
    fail f"the scanner has {scanner_children()?} children, not {count}"
  }
}
await_scanner_children(4)
request("stop", "broken")
let failed = await_state("broken", "failed")?
assert failed.desired == "down" and failed.pid == 0
await_scanner_children(2)
assert process.kill_group(first, "0") is Err(_), "the failed stop left its process group"
await_log("xinit-stop-failed: service=broken hook refused")
request("start", "broken")
let second = await_state("broken", "running")?.pid
request("restart", "broken")
groups += [second, await_state("broken", "running", second)?.pid]
""")
}

test test_a_failing_reload_hook_leaves_its_unit_running [fs, process, error] { |ctx|
  check_containment(ctx, "contain-reload", {broken: unit_with_failing_hook("reload", "fs, process, env, error")}, """
let before = await_state("broken", "running")?
groups += [before.pid]
request("reload", "broken")
await_log("xinit-reload-failed: service=broken hook refused")
assert unit("broken")? == before
""")
}

test test_pid1_survives_a_failed_spawn_and_finishes_a_failed_shutdown [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "pid1-failures")?
  let inittab = fp"{root}/inittab"
  let action = fp"{root}/action"
  inittab.write("""::sysinit:/bin/echo boot
::respawn:/nonexistent/daemon
::poweroff:sleep 1
::shutdown:/nonexistent/hook
::shutdown:false
::shutdown:/bin/echo down
""")
  test.linux_fake(ctx, {})
  let result = run_xinit(ctx, [inittab.display(), "--respawn-delay-ms", "300"], {
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_SKIP_FINAL_CLEANUP: "1",
    XINIT_TEST_ACTION_LOG: action.display(),
  })?
  assert result.success, result.stderr
  assert result.stdout == "boot\ndown\n", result.stdout
  assert action.read_text()?.trim() == "poweroff"
  assert result.stderr.split("xinit-failure: step=spawn 2:").len() > 2, result.stderr
  assert result.stderr.split("xinit-failure: step=shutdown").len() == 3, result.stderr
}

test test_pid1_starts_its_entries_again_when_no_restart_entry_can_run [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "restart-failure")?
  let inittab = fp"{root}/inittab"
  let action = fp"{root}/action"
  let script = fp"{root}/signal"
  let seen = fp"{root}/seen"
  script.write(f"#!/bin/sh\nif [ -e '{seen}' ]; then kill -USR2 \$PPID; else : > '{seen}'; kill -HUP \$PPID; fi\nsleep 5\n")
  script.chmod(0o755)
  inittab.write(f"::once:{script}\n::restart:/nonexistent/xinit\n::shutdown:/bin/echo down\n")
  test.linux_fake(ctx, {})
  let result = run_xinit(ctx, [inittab.display()], {
    XINIT_TEST_ALLOW_NON_PID1: "1",
    XINIT_TEST_FAST_SHUTDOWN: "1",
    XINIT_TEST_SKIP_FINAL_CLEANUP: "1",
    XINIT_TEST_ACTION_LOG: action.display(),
  })?
  assert result.success, result.stderr
  assert "xinit-failure: step=restart" in result.stderr, result.stderr
  assert result.stdout == "down\n", result.stdout
  assert action.read_text()?.trim() == "poweroff"
}

test test_a_failing_shutdown_hook_does_not_stop_the_unmount_and_the_later_hooks [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "shutdown-hooks")?
  let hooks = fp"{root}/hooks"
  let trail = fp"{root}/trail"
  let linux_log = fp"{root}/linux.jsonl"
  hooks.mkdir()
  for hook in [
    {name: "1.pre.shutdown", status: 7},
    {name: "2.pre.shutdown", status: 0},
    {name: "3.post.shutdown", status: 8},
    {name: "4.post.shutdown", status: 0},
  ] {
    let path_value = fp"{hooks}/{hook.name}"
    path_value.write(f"#!/bin/sh\necho {hook.name} >> '{trail}'\nexit {hook.status}\n")
    path_value.chmod(0o755)
  }
  let shipped = p"packages/baselayout/files/rootfs/usr/lib/init/rc.shutdown".read_text()?
  let source = shipped.replace("/usr/lib/init/rc.d", with: hooks.display()).replace("/etc/rc.d", with: fp"{root}/none".display()).replace("/proc/self/mountinfo", with: fp"{root}/no-mounts".display())
  test.linux_fake(ctx, {log: linux_log})
  let result = test.run_xsh(ctx, source, name: "rc.shutdown.xsh")?
  assert ! result.success
  assert "1.pre.shutdown failed" in result.stderr, result.stderr
  assert "3.post.shutdown failed" not in result.stderr, result.stderr
  assert trail.read_text()? == "1.pre.shutdown\n2.pre.shutdown\n3.post.shutdown\n4.post.shutdown\n"
  let calls = linux_log.read_text()?
  assert "\"op\":\"swapoff_all\"" in calls and "remount" in calls, calls
}

test test_the_boot_goes_on_after_a_failing_hook_and_an_unreadable_setting [fs, process, error] { |ctx|
  let root = test.temp_dir(ctx, name: "boot-hooks")?
  let etc = fp"{root}/etc"
  let trail = fp"{root}/trail"
  fp"{etc}/rc.d".mkdir()
  for hook in [{name: "1.boot", status: 7}, {name: "2.boot", status: 0}] {
    fp"{etc}/rc.d/{hook.name}".write(f"#!/bin/sh\necho {hook.name} >> '{trail}'\nexit {hook.status}\n", mode: 0o755)
  }
  fp"{etc}/hostname".write(b"caf\xe9\n")
  fp"{etc}/xsh-boot-epoch-ms".write("soon\n")
  let shipped = p"packages/baselayout/files/rootfs/usr/lib/init/rc.boot".read_text()?
  let source = shipped.replace("/etc/", with: f"{etc}/").replace("/usr/bin/doas", with: fp"{root}/none".display())
  test.linux_fake(ctx, {})
  let result = test.run_xsh(ctx, source, name: "rc.boot.xsh")?
  assert result.success, result.stderr
  assert trail.read_text()? == "1.boot\n2.boot\n"
  let notices = [line.split(": ")[0] for line in result.stderr.lines() if line.starts_with("LAPUTA_BOOT_NOTICE")]
  assert notices == [
    f"LAPUTA_BOOT_NOTICE {etc}/xsh-boot-epoch-ms sets no clock",
    f"LAPUTA_BOOT_NOTICE {etc}/hostname names no host",
    f"LAPUTA_BOOT_NOTICE hook {etc}/rc.d/1.boot failed",
  ], result.stderr
}
