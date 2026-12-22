##! The XSH native batch accounting: passing, failing, interrupted, timed out, unknown, missing and malformed records.
const SCRIPT = "infra/asterinas/account-native.xsh"
const DISCOVERED = ["core/tests/a.xsh::t_improved", "core/tests/a.xsh::t_debt", "core/tests/a.xsh::t_stable", "core/tests/b.xsh::t_in_flight", "core/tests/b.xsh::t_late"]

type Ran = {code: Int, out: Str, err: Str}
type Accounting = {discovered: Int, passed: List[Str], failed: List[Str], skipped: List[Str], unknown: List[Str], unexecuted: List[Str], interrupted_modules: List[Str]}

proc overlay(root: Path, extra: Map[Str, Str]) -> Result[Map[Str, Bytes], Error] {
  var merged: Map[Str, Bytes] = {
    PATH: bytes.from_text(f"{root}/bin:{env.get_or("PATH", "/usr/bin:/bin")?}"),
    XSH_MODULE_PATH: bytes.from_text(f"{root}"),
  }
  for {key, value} in extra {
    merged[key] = bytes.from_text(value)
  }
  merged
}

proc run_account(ctx: TestContext, root: Path, args: List[Str], extra: Map[Str, Str]) -> Result[Ran, Error] {
  let repo_root = fs.cwd()?
  let out = fp"{root}/stdout"
  let err = fp"{root}/stderr"
  let command = process.command_argv(
    ctx.xsh_bin,
    [ctx.xsh_bin.display(), f"{repo_root}/{SCRIPT}", "--", @args],
    cwd: root,
    env: overlay(root, extra)?,
    stdout: out,
    stderr: err,
    timeout: 60s,
  )
  let status = process.run(command)?
  {code: status.shell_code()?, out: out.read_text()?, err: err.read_text()?}
}

proc write_run(root: Path, name: Str, improved: Str, stable: Str) [fs, error] {
  let dir = root / "account" / name
  dir.mkdir(parents: true)?
  (dir / "interrupted.txt").write("")
  (dir / "1.console.log").write(
    f"LAPUTA_ASTERINAS_XSH_TEST_START core/tests/a.xsh\ncore/tests/a.xsh::t_improved ... {improved} 10ms\ncore/tests/a.xsh::t_debt ... FAILED 10ms\ncore/tests/a.xsh::t_stable ... {stable} 10ms\n",
  )
}

proc accounting(root: Path, name: Str) [fs, error] -> Result[Accounting, Error] {
  let text = (root / "account" / name / "accounting.json").read_text()?
  Ok(json.decode(text)?.require(Accounting)?)
}

test test_account_native_reports_passed_failed_and_unexecuted [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "account-native")?
  let account = root / "account"
  account.mkdir(parents: true)?
  (account / "discovered.json").write(json.encode(DISCOVERED)? + "\n")
  write_run(root, "baseline", "FAILED", "ok")?
  write_run(root, "improved", "ok", "ok")?
  write_run(root, "regressed", "FAILED", "FAILED")?

  let baseline = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/baseline"], {})?
  assert baseline.code == 0, baseline.err
  assert baseline.out == "discovered 5 passed 1 failed 2 skipped 0 unexecuted 2 unknown 0\n", baseline.out
  let baseline_data = accounting(root, "baseline")?
  assert baseline_data.discovered == 5
  assert baseline_data.passed == ["core/tests/a.xsh::t_stable"]
  assert baseline_data.failed == ["core/tests/a.xsh::t_debt", "core/tests/a.xsh::t_improved"]
  assert baseline_data.skipped == []
  assert baseline_data.unknown == []
  assert baseline_data.unexecuted == ["core/tests/b.xsh::t_in_flight", "core/tests/b.xsh::t_late"]

  let improved = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/improved", "--baseline", f"{account}/baseline/accounting.json"], {})?
  assert improved.code == 0, improved.err
  assert (accounting(root, "improved")?).failed == ["core/tests/a.xsh::t_debt"]

  let regressed = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/regressed", "--baseline", f"{account}/improved/accounting.json"], {})?
  assert regressed.code == 1
  assert "account-native: cases that passed at the baseline no longer pass:\ncore/tests/a.xsh::t_improved\n" in regressed.err, regressed.err
}

test test_account_native_handles_empty_unknown_interrupted_and_timeouts [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "account-native-timeouts")?
  let account = root / "account"
  account.mkdir(parents: true)?
  (account / "discovered.json").write(json.encode(DISCOVERED)? + "\n")

  for name in ["empty", "unknown", "interrupted", "interrupted-exact", "cancelled-timeout", "reported-timeout"] {
    let dir = account / name
    dir.mkdir(parents: true)?
    (dir / "interrupted.txt").write("")
  }
  (account / "empty/1.console.log").write("")
  (account / "unknown/interrupted.txt").write("")
  (account / "unknown/1.console.log").write("core/tests/z.xsh::t_other ... ok 1ms\n")
  (account / "interrupted/interrupted.txt").write("core/tests/b.xsh\n")
  (account / "interrupted/1.console.log").write(
    "core/tests/a.xsh::t_stable ... ok 1ms\ncore/tests/b.xsh::t_in_flight ... FAILED 1ms\n",
  )
  (account / "interrupted-exact/interrupted.txt").write("core/tests/b.xsh::t_in_flight\n")
  (account / "interrupted-exact/1.console.log").write(
    "core/tests/a.xsh::t_stable ... ok 1ms\ncore/tests/b.xsh::t_in_flight ... ok 1ms\ncore/tests/b.xsh::t_late ... ok 1ms\n",
  )
  let timeout_log = account / "cancelled-timeout/1.console.log"
  timeout_log.write(
    "core/tests/a.xsh::t_stable ... ok 1ms\n---- core/tests/b.xsh::t_in_flight ----\nTIMEOUT after 2m\ntest did not produce a result during bounded cancellation\n",
  )
  let reported_log = account / "reported-timeout/1.console.log"
  reported_log.write(
    "core/tests/b.xsh::t_in_flight ... TIMEOUT 2m\n---- core/tests/b.xsh::t_in_flight ----\nTIMEOUT after 2m\ncanceled: process work was canceled by signal 15\ntest result: FAILED. 0 passed; 1 failed; 0 skipped\n",
  )

  assert run_account(ctx, root, [f"{account}/discovered.json", f"{account}/empty"], {})?.code == 1
  assert run_account(ctx, root, [f"{account}/discovered.json", f"{account}/unknown"], {})?.code == 1
  let interrupted = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/interrupted"], {})?
  assert interrupted.code == 0, interrupted.err
  let interrupted_data = accounting(root, "interrupted")?
  assert interrupted_data.failed == []
  assert interrupted_data.unexecuted.len() == 4
  let exact = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/interrupted-exact"], {})?
  assert exact.code == 0, exact.err
  let exact_data = accounting(root, "interrupted-exact")?
  assert exact_data.passed == ["core/tests/a.xsh::t_stable", "core/tests/b.xsh::t_late"]
  assert exact_data.failed == []
  assert exact_data.unexecuted.len() == 3

  let timeout = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/cancelled-timeout"], {})?
  assert timeout.code == 0, timeout.err
  assert (accounting(root, "cancelled-timeout")?).failed == ["core/tests/b.xsh::t_in_flight"]
  timeout_log.write(timeout_log.read_text()? + "core/tests/b.xsh::t_in_flight ... ok 1ms\n")
  let recovered = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/cancelled-timeout"], {})?
  assert recovered.code == 0, recovered.err
  let recovered_data = accounting(root, "cancelled-timeout")?
  assert recovered_data.passed == ["core/tests/a.xsh::t_stable", "core/tests/b.xsh::t_in_flight"]
  assert recovered_data.failed == []
  assert recovered_data.unexecuted.len() == 3
  timeout_log.write(
    timeout_log.read_text()? + "---- core/tests/b.xsh::t_in_flight ----\nTIMEOUT after 2m\ntest did not produce a result during bounded cancellation\n",
  )
  let failed_again = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/cancelled-timeout"], {})?
  assert failed_again.code == 0, failed_again.err
  assert (accounting(root, "cancelled-timeout")?).failed == ["core/tests/b.xsh::t_in_flight"]
  timeout_log.write(
    timeout_log.read_text()? + "---- core/tests/z.xsh::t_other ----\nTIMEOUT after 2m\ntest did not produce a result during bounded cancellation\n",
  )
  assert run_account(ctx, root, [f"{account}/discovered.json", f"{account}/cancelled-timeout"], {})?.code == 1

  let reported = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/reported-timeout"], {})?
  assert reported.code == 0, reported.err
  let reported_data = accounting(root, "reported-timeout")?
  assert reported_data.passed == []
  assert reported_data.failed == ["core/tests/b.xsh::t_in_flight"]
  assert reported_data.unexecuted.len() == 4
  reported_log.write(reported_log.read_text()? + "core/tests/z.xsh::t_other ... TIMEOUT 2m\n")
  assert run_account(ctx, root, [f"{account}/discovered.json", f"{account}/reported-timeout"], {})?.code == 1
}

test test_account_native_rejects_missing_and_malformed_inputs_and_cleans_ansi [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "account-native-inputs")?
  let account = root / "account"
  account.mkdir(parents: true)?
  (account / "discovered.json").write(json.encode(DISCOVERED)? + "\n")
  let clean_run = account / "clean"
  clean_run.mkdir()
  (clean_run / "interrupted.txt").write("")
  (clean_run / "1.console.log").write("\x1b[32mcore/tests/a.xsh::t_stable ... ok 1ms\x1b[0m\r\n")
  (clean_run / "2.console.log").write("malformed ... perhaps\nnot-a-test ... ok 1ms\n")
  let cleaned = run_account(ctx, root, [f"{account}/discovered.json", f"{clean_run}"], {})?
  assert cleaned.code == 0, cleaned.err
  assert (accounting(root, "clean")?).passed == ["core/tests/a.xsh::t_stable"]

  let missing_discovered = run_account(ctx, root, [f"{account}/missing.json", f"{clean_run}"], {})?
  assert missing_discovered.code == 1
  assert missing_discovered.err == f"account-native: discovered identities are missing: {account}/missing.json\n"
  (account / "empty.json").write("")
  let empty_discovered = run_account(ctx, root, [f"{account}/empty.json", f"{clean_run}"], {})?
  assert empty_discovered.code == 1
  assert empty_discovered.err == f"account-native: discovered identities are missing: {account}/empty.json\n"
  let missing_result = run_account(ctx, root, [f"{account}/discovered.json", f"{account}/missing-result"], {})?
  assert missing_result.code == 1
  assert missing_result.err == f"account-native: not a native batch result directory: {account}/missing-result\n"
  let no_logs = account / "no-logs"
  no_logs.mkdir()
  (no_logs / "interrupted.txt").write("")
  let no_log_result = run_account(ctx, root, [f"{account}/discovered.json", f"{no_logs}"], {})?
  assert no_log_result.code == 1
  assert no_log_result.err == f"account-native: no console logs in {no_logs}\n"
  let usage = run_account(ctx, root, [], {})?
  assert usage.code == 2
  assert usage.err == "usage: account-native.xsh DISCOVERED_IDS_JSON RESULT_DIR [--baseline ACCOUNTING_JSON]\n"
  let bad_flag = run_account(ctx, root, [f"{account}/discovered.json", f"{clean_run}", "--other", "x"], {})?
  assert bad_flag.code == 2
  (account / "broken.json").write("[\"core/tests/a.xsh::t_stable\"")
  let malformed = run_account(ctx, root, [f"{account}/broken.json", f"{clean_run}"], {})?
  assert malformed.code == 2, malformed.err
  assert malformed.err.starts_with(f"Error: \"{account}/broken.json\": "), malformed.err
  assert (clean_run / "accounting.json").read_text()? == ""
}

test test_account_native_writes_the_expected_accounting_json [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "account-native-json")?
  let account = root / "account"
  account.mkdir(parents: true)?
  (account / "discovered.json").write(json.encode(DISCOVERED)? + "\n")
  let result = account / "result"
  result.mkdir()
  (result / "interrupted.txt").write("core/tests/b.xsh::t_late\n")
  (result / "1.console.log").write(
    "core/tests/a.xsh::t_stable ... ok 1ms\ncore/tests/a.xsh::t_debt ... skipped 1ms\ncore/tests/a.xsh::t_improved ... FAILED 1ms\ncore/tests/b.xsh::t_late ... ok 1ms\n",
  )
  let ran = run_account(ctx, root, [f"{account}/discovered.json", f"{result}"], {})?
  assert ran.code == 0, ran.err
  let expected = """{
  "discovered": 5,
  "passed": [
    "core/tests/a.xsh::t_stable"
  ],
  "failed": [
    "core/tests/a.xsh::t_improved"
  ],
  "skipped": [
    "core/tests/a.xsh::t_debt"
  ],
  "unknown": [],
  "unexecuted": [
    "core/tests/b.xsh::t_in_flight",
    "core/tests/b.xsh::t_late"
  ],
  "interrupted_modules": [
    "core/tests/b.xsh::t_late"
  ]
}
"""
  assert (result / "accounting.json").read_text()? == expected
}
