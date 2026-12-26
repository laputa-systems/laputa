use system.backup
use system.timers

const BASE = 1767225600000
const HOUR = 3600000
const MINUTE = 60000
const ID_A = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
const ID_B = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
const ID_C = "cccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccccc"
const UNREAD_FILE = "[WARN] ignoring error: Error: Error while backing up `/home/ada`\nFailed to read from reader in iterator (kind: related to input/output operations): caused by: Input/output error (os error 5)"

pure raw_config(fields: Record) -> Result[Any, Error] {
  let base = {
    format: "laputa-backup-config-1",
    repository: "/mnt/backup/repo",
    password_file: "/mnt/backup/keys/password",
    sources: ["/etc", "/home", "/var"],
    exclude_if_present: ".no-backup",
    retention: {keep_last: 3},
    rustic: "/usr/bin/rustic",
  }
  var merged: Map[Any] = {key: base[key] for key in base.keys()}
  for key in fields.keys() {
    merged[key] = fields[key]
  }
  json.decode(json.encode(merged)?)?
}

pure raw_receipt(fields: Record) -> Result[Any, Error] {
  let base = {
    format: "laputa-backup-receipt-1",
    created_wall_ms: BASE,
    snapshot_id: ID_A,
    sources: ["/etc", "/home", "/var"],
    keep_last: 3,
    kept_snapshot_ids: [ID_A, ID_B],
    check: {ok: true, wall_ms: BASE + 1},
  }
  var merged: Map[Any] = {key: base[key] for key in base.keys()}
  for key in fields.keys() {
    merged[key] = fields[key]
  }
  json.decode(json.encode(merged)?)?
}

test test_shipped_job_is_a_bounded_daily_calendar_backup [fs, error] {
  let value = json.read(p"profiles/qemu-maintained/etc/laputa/timers/jobs.d/backup.json")?
  let job = timers.timer_job_from_json("backup", value)?
  assert job.schedule == "calendar"
  assert job.hour == 3 and job.minute == 47
  assert job.argv == ["/usr/bin/xsh", "/usr/lib/laputa/backup.xsh", "run"]
  assert job.timeout_ms == 3600000
  assert job.overlap == "skip"
  assert job.missed == "coalesce"
  assert job.retries == 2
  assert job.retry_delay_ms == 300000
  assert timers.timer_calendar_next(3, 47, BASE) == BASE + 3 * HOUR + 47 * MINUTE
}

type QuiesceBound = {transition_ms: Int, release_ms: Int, retry_ms: Int, attempts: Int}

pure quiesce_flag(command: List[Str], flag: Str) -> Result[Int, Error] {
  var index = 0
  while index < command.len() - 1 {
    return Ok(command[index + 1] as Int) when command[index] == flag
    index += 1
  }
  Err(error.failure(f"the shipped quiesce command does not publish {flag}"))
}

pure quiesce_bound(command: List[Str]) -> Result[QuiesceBound, Error] {
  Ok({
    transition_ms: quiesce_flag(command, "--timeout-ms")?,
    release_ms: quiesce_flag(command, "--recover-timeout-ms")?,
    retry_ms: quiesce_flag(command, "--recover-retry-ms")?,
    attempts: quiesce_flag(command, "--recover-attempts")?,
  })
}

test test_shipped_config_defines_the_backup_contract [fs, error] {
  let value = json.read(p"profiles/qemu-maintained/etc/laputa/backup.json")?
  let config = backup.backup_config_from_json(value)?
  assert config.repository == "/mnt/backup/repo"
  assert config.password_file == "/mnt/backup/keys/password"
  assert config.receipt == "/mnt/backup/repo/laputa-backup-receipt.json"
  assert config.sources == ["/etc", "/home", "/var"]
  assert config.exclude_if_present == ".no-backup"
  assert config.keep_last == 3
  assert config.rustic == "/usr/bin/rustic"
  if let quiesce = config.quiesce {
    assert quiesce.command[0] == "/usr/bin/xsh"
    assert quiesce.command[1] == "/usr/lib/laputa/backup-quiesce.xsh"
    assert "stop" in quiesce.command
    assert "logger" in quiesce.command
    assert "dhcp-eth0" in quiesce.command
    let published = quiesce_bound(quiesce.command)?
    assert published.transition_ms == 30000 and published.release_ms == 60000
    assert published.retry_ms == 30000 and published.attempts == 5
    assert quiesce.timeout_ms >= 2 * published.transition_ms
    if let release = config.release {
      assert release.timeout_ms >= 2 * published.release_ms
    }
  } else {
    fail "the shipped config has no quiesce hook"
  }
  if let release = config.release {
    assert "start" in release.command
  } else {
    fail "the shipped config has no release hook"
  }
}

test test_retention_keeps_exactly_the_newest_policy_count [error] {
  let newest_first = ["s5", "s4", "s3", "s2", "s1"]
  assert backup.backup_retention_keep_newest(newest_first, 3) == ["s5", "s4", "s3"]
  assert backup.backup_retention_forget(newest_first, 3) == ["s2", "s1"]
  assert backup.backup_retention_keep_newest(["s2", "s1"], 3) == ["s2", "s1"]
  assert backup.backup_retention_forget(["s2", "s1"], 3) == []
  assert backup.backup_retention_keep_newest([], 3) == []
}

test test_receipt_roundtrip_and_binding [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_A, ["/etc", "/home", "/var"], 3, [ID_A, ID_B], BASE + 5)
  let encoded = json.encode(receipt)?
  let decoded = backup.backup_receipt_from_json(json.decode(encoded)?)?
  assert decoded.format == backup.BACKUP_RECEIPT_FORMAT
  assert decoded.created_wall_ms == BASE
  assert decoded.snapshot_id == ID_A
  assert decoded.sources == ["/etc", "/home", "/var"]
  assert decoded.keep_last == 3
  assert decoded.kept_snapshot_ids == [ID_A, ID_B]
  assert decoded.check.ok
  assert decoded.check.wall_ms == BASE + 5
  let _ = backup.backup_receipt_bind(decoded, [ID_A, ID_B, ID_C])?
}

test test_receipt_binding_rejects_a_missing_snapshot [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_A, ["/etc"], 3, [ID_A], BASE)
  assert backup.backup_receipt_bind(receipt, [ID_B]) is Err(_)
}

test test_receipt_binding_rejects_an_unchecked_repository [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_A, ["/etc"], 3, [ID_A], BASE)
  let unchecked = {...receipt, check: {ok: false, wall_ms: BASE}}
  assert backup.backup_receipt_bind(unchecked, [ID_A]) is Err(_)
}

test test_receipt_binding_rejects_a_missing_retained_entry [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_A, ["/etc"], 3, [ID_A, ID_B], BASE)
  assert backup.backup_receipt_bind(receipt, [ID_A]) is Err(_)
}

test test_receipt_binding_rejects_a_new_snapshot_outside_the_retained_set [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_A, ["/etc"], 3, [ID_B], BASE)
  assert backup.backup_receipt_bind(receipt, [ID_A, ID_B]) is Err(_)
}

test test_receipt_decoding_rejects_an_old_format [error] {
  let value = raw_receipt({format: "laputa-backup-receipt-0"})?
  assert backup.backup_receipt_from_json(value) is Err(_)
}

test test_receipt_decoding_rejects_an_invalid_snapshot_id [error] {
  let value = raw_receipt({snapshot_id: "latest"})?
  assert backup.backup_receipt_from_json(value) is Err(_)
}

test test_config_defaults_the_receipt_beside_the_repository [error] {
  let config = backup.backup_config_from_json(raw_config({})?)?
  assert config.receipt == "/mnt/backup/repo/laputa-backup-receipt.json"
  assert config.exclude_if_present == ".no-backup"
}

test test_config_rejects_relative_paths [error] {
  assert backup.backup_config_from_json(raw_config({repository: "repo"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({password_file: "keys/password"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({rustic: "rustic"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({sources: ["/etc", "home"]})?) is Err(_)
}

test test_config_rejects_a_repository_or_key_inside_a_source [error] {
  assert backup.backup_config_from_json(raw_config({repository: "/var/lib/backup"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({password_file: "/etc/laputa/backup/password"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({receipt: "/var/lib/backup/receipt.json"})?) is Err(_)
}

test test_config_rejects_duplicate_or_root_sources [error] {
  assert backup.backup_config_from_json(raw_config({sources: ["/etc", "/etc"]})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({sources: ["/"]})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({sources: []})?) is Err(_)
}

test test_config_rejects_out_of_range_retention [error] {
  assert backup.backup_config_from_json(raw_config({retention: {keep_last: 0}})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({retention: {keep_last: 91}})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({retention: {}})?) is Err(_)
}

test test_config_rejects_unknown_keys [error] {
  assert backup.backup_config_from_json(raw_config({retain: 3})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({retention: {keep_last: 3, keep_daily: 2}})?) is Err(_)
}

test test_config_rejects_a_partial_hook_pair [error] {
  let quiesce = {
    command: ["/usr/bin/true"],
    timeout_ms: 1000,
  }
  assert backup.backup_config_from_json(raw_config({quiesce: quiesce})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({release: quiesce})?) is Err(_)
}

test test_config_rejects_an_unbounded_or_relative_hook [error] {
  let relative = {command: ["true"], timeout_ms: 1000}
  let zero_timeout = {command: ["/usr/bin/true"], timeout_ms: 0}
  let both = {command: ["/usr/bin/true"], timeout_ms: 1000}
  assert backup.backup_config_from_json(raw_config({quiesce: relative, release: both})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({quiesce: zero_timeout, release: both})?) is Err(_)
}

test test_config_rejects_an_exclude_name_with_a_path [error] {
  assert backup.backup_config_from_json(raw_config({exclude_if_present: "dir/.no-backup"})?) is Err(_)
  assert backup.backup_config_from_json(raw_config({exclude_if_present: ""})?) is Err(_)
}

test test_snapshot_listing_accepts_plain_and_grouped_shapes [error] {
  let plain = json.decode(f"""[{{"id": "{ID_A}"}}, {{"id": "{ID_B}"}}]""")?
  assert backup.backup_snapshot_ids(plain)? == [ID_A, ID_B]
  let grouped = json.decode(f"""[{{"group_key": {{}}, "snapshots": [{{"id": "{ID_A}"}}]}}, {{"group_key": {{}}, "snapshots": [{{"id": "{ID_B}"}}]}}]""")?
  assert backup.backup_snapshot_ids(grouped)? == [ID_A, ID_B]
}

test test_snapshot_listing_rejects_a_bad_id [error] {
  let value = json.decode("""[{"id": "latest"}]""")?
  assert backup.backup_snapshot_ids(value) is Err(_)
}

test test_path_overlap_is_bidirectional [error] {
  assert backup.backup_path_under("/etc", "/etc")
  assert backup.backup_path_under("/etc/laputa", "/etc")
  assert ! backup.backup_path_under("/etcetera", "/etc")
  assert backup.backup_paths_overlap("/etc", "/etc/laputa")
  assert backup.backup_paths_overlap("/mnt/backup/repo", "/mnt/backup")
  assert ! backup.backup_paths_overlap("/etc", "/home")
}

test test_removing_the_required_repository_is_rejected [error] {
  let value = json.remove(raw_config({})?, ["repository"])?
  assert backup.backup_config_from_json(value) is Err(_)
}

test test_shipped_scrub_job_reads_data_outside_the_quiesced_backup_window [fs, error] {
  let backup_value = json.read(p"profiles/qemu-maintained/etc/laputa/timers/jobs.d/backup.json")?
  let backup_job = timers.timer_job_from_json("backup", backup_value)?
  let value = json.read(p"profiles/qemu-maintained/etc/laputa/timers/jobs.d/backup-scrub.json")?
  let job = timers.timer_job_from_json("backup-scrub", value)?
  assert job.schedule == "calendar"
  assert job.argv == ["/usr/bin/xsh", "/usr/lib/laputa/backup.xsh", "scrub"]
  assert job.overlap == "skip"
  let backup_start = backup_job.hour * 60 + backup_job.minute
  let scrub_start = job.hour * 60 + job.minute
  assert scrub_start >= backup_start + backup_job.timeout_ms / MINUTE, "the scrub starts inside the backup window"
}

test test_scrub_receipt_binds_only_a_successful_read_of_the_current_snapshots [error] {
  let config = backup.backup_config_from_json(raw_config({})?)?
  assert backup.backup_scrub_path(config) == p"/mnt/backup/repo/laputa-backup-scrub.json"
  let ok = backup.backup_scrub_from_json(json.decode(json.encode({format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: true, snapshot_ids: [ID_A, ID_B], failure: ""})?)?)?
  assert backup.backup_scrub_bind(ok, [ID_B, ID_A]) is Ok(_)
  assert backup.backup_scrub_bind(ok, [ID_A, ID_B, ID_C]) is Err(_)
  assert backup.backup_scrub_bind(ok, [ID_A]) is Err(_)
  let failed = backup.backup_scrub_from_json(json.decode(json.encode({format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: false, snapshot_ids: [ID_A, ID_B], failure: "pack data mismatch"})?)?)?
  assert backup.backup_scrub_bind(failed, [ID_A, ID_B]) is Err(_)
  for invalid in [
    {format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: false, snapshot_ids: [ID_A], failure: ""},
    {format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: true, snapshot_ids: [ID_A], failure: "late"},
    {format: "laputa-backup-receipt-1", created_wall_ms: BASE, ok: true, snapshot_ids: [ID_A], failure: ""},
    {format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: true, snapshot_ids: ["short"], failure: ""},
  ] {
    assert backup.backup_scrub_from_json(json.decode(json.encode(invalid)?)?) is Err(_)
  }
}

type ScrubFixture = {config: Path, receipt: Path, password: Path, rustic: Path}

proc scrub_fixture(root: Path) -> Result[ScrubFixture, Error] {
  let repository = fp"{root}/repo"
  repository.mkdir()
  let password = fp"{root}/password"
  let rustic = fp"{root}/rustic"
  password.write("password\n")
  rustic.write("")
  let config = fp"{root}/backup.json"
  config.write(json.encode(raw_config({repository: repository.display(), password_file: password.display(), sources: ["/etc"], rustic: rustic.display()})?)?)
  let receipt = fp"{repository}/laputa-backup-scrub.json"
  receipt.write(json.encode({format: "laputa-backup-scrub-1", created_wall_ms: BASE, ok: true, snapshot_ids: [ID_A], failure: ""})?)
  {config, receipt, password, rustic}
}

proc scrub_failure(config: Path) -> Result[Str, Error] {
  match backup.backup_main("scrub", "--config", config.display()) {
    Ok(_) => fail "the scrub succeeded",
    Err(problem) => problem.message,
  }
}

test test_scrub_that_cannot_start_withdraws_the_earlier_success [fs, process, time, io, env, error] { |ctx|
  for missing in ["password", "rustic"] {
    let fixture = scrub_fixture(test.temp_dir(ctx, name: f"scrub-without-{missing}")?)?
    let earlier = backup.backup_scrub_from_json(json.read(fixture.receipt)?)?
    assert backup.backup_scrub_bind(earlier, [ID_A]) is Ok(_)
    let removed = if missing == "password" { fixture.password } else { fixture.rustic }
    removed.remove()

    let failure = scrub_failure(fixture.config)?
    assert removed.display() in failure
    let receipt = backup.backup_scrub_from_json(json.read(fixture.receipt)?)?
    assert backup.backup_scrub_bind(receipt, [ID_A]) is Err(_)
    assert receipt.failure == failure
  }
}

test test_scrub_reports_an_unwritable_receipt_as_such [fs, process, time, io, env, error] { |ctx|
  let fixture = scrub_fixture(test.temp_dir(ctx, name: "scrub-unwritable-receipt")?)?
  fixture.receipt.remove()
  fixture.receipt.mkdir()
  assert f"cannot write the scrub receipt {fixture.receipt}: " in scrub_failure(fixture.config)?
}

test test_scrub_whose_receipt_directory_cannot_be_synced_stops_before_reading [fs, process, time, io, env, error] { |ctx|
  guard unix.id()?.euid != 0 else {
    test.skip("root opens the directory despite the mode this test relies on")
    return
  }
  let fixture = scrub_fixture(test.temp_dir(ctx, name: "scrub-unsynced-receipt")?)?
  let marker = fp"{fixture.rustic.parent()}/used"
  fixture.rustic.write(f"#!/bin/sh\n: > {marker}\nexit 1\n", mode: 0o700)
  let receipts = fp"{fixture.config.parent()}/receipts"
  receipts.mkdir()
  fixture.config.write(json.encode(raw_config({
    repository: fixture.receipt.parent().display(),
    password_file: fixture.password.display(),
    rustic: fixture.rustic.display(),
    receipt: f"{receipts}/backup.json",
  })?)?)
  receipts.chmod(0o300)
  defer receipts.chmod(0o700)

  let written = fp"{receipts}/laputa-backup-scrub.json"
  assert f"cannot write the scrub receipt {written}: " in scrub_failure(fixture.config)?
  let receipt = backup.backup_scrub_from_json(json.read(written)?)?
  assert receipt.failure == "the scrub did not finish"
  assert ! marker.exists()?
}

test test_scrub_leaves_a_missing_repository_path_absent [fs, process, time, io, env, error] { |ctx|
  let fixture = scrub_fixture(test.temp_dir(ctx, name: "scrub-unmounted")?)?
  fixture.receipt.parent().remove()
  let _ = scrub_failure(fixture.config)?
  assert ! fixture.receipt.parent().exists()?
}

test test_a_held_repository_keeps_every_action_out [fs, process, time, io, env, error] { |ctx|
  let fixture = scrub_fixture(test.temp_dir(ctx, name: "backup-busy")?)?
  let used = fp"{fixture.rustic.parent()}/used"
  fixture.rustic.write(f"#!/bin/sh\n: > {used}\nexit 1\n", mode: 0o700)
  let hook = {command: ["/usr/bin/touch", used.display()], timeout_ms: MINUTE}
  let repository = fixture.receipt.parent()
  let config = backup.backup_config_from_json(raw_config({
    repository: repository.display(),
    password_file: fixture.password.display(),
    rustic: fixture.rustic.display(),
    quiesce: hook,
    release: hook,
  })?)?

  let held = fs.lock(repository)?
  let actions: List[backup.BackupAction] = [.Run, .Init, .Scrub]
  for action in actions {
    let earlier = fixture.receipt.read_text()?
    match backup.backup_action(config, action, 1ms) {
      Err(backup.BackupLockError.Busy {..}) => {}
      Err(problem) => fail f"a held repository failed an action for another reason: {problem.message}"
      Ok(_) => fail "an action used a held repository"
    }
    assert (fixture.receipt.read_text()? == earlier) == (action != .Scrub)
  }
  assert ! used.exists()?
  let receipt = backup.backup_scrub_from_json(json.read(fixture.receipt)?)?
  assert receipt.failure == f"backup repository is busy: {repository}"

  fs.unlock(held)
  assert ! (backup.backup_action(config, .Scrub, 1ms) is Err(backup.BackupLockError.Busy {..}))
}

test test_rustic_warnings_count_as_missing_files_unless_known_to_be_harmless [error] {
  let denied = "[WARN] ignoring error: Error: Failed to open ReadSourceOpen at `/etc/a`\nFailed to open file at `/etc/a`. Please make sure the file exists and is accessible. (kind: related to input/output operations): caused by: "
  let harmless = [
    "[WARN] ignoring error /var/log/a: IO error for operation on /var/log/a: No such file or directory (os error 2)",
    "[WARN] ignoring error obtaining xargs: No such file or directory (os error 2)",
    "[WARN] ignoring error: Error: Failed to get next entry from walk iterator. (kind: related to internal operations): caused by: /var/a: IO error for operation on /var/a: No such file or directory (os error 2)",
    "[WARN] ignoring error: Error: Failed to map Directory entry to ReadSourceEntry. (kind: related to internal operations): caused by: Error acquiring metadata for `a`: `Io` : (source: /var/a: IO error for operation on /var/a: No such file or directory (os error 2))",
    denied + "No such file or directory (os error 2)",
    "[WARN] ignoring parent node a: is no tree!",
  ]
  let problems = [
    UNREAD_FILE,
    denied + "Permission denied (os error 13)",
    "[WARN] ignoring error /home/closed: IO error for operation on /home/closed: Permission denied (os error 13)",
    "[WARN] ignoring error: Error: Error while backing up `/etc`\nwriting failed: No such file or directory (os error 2)",
    "[WARN] ignoring error when loading parent tree a: No such file or directory (os error 2)",
    "[WARN] ignoring error /home/No such file or directory (os error 2)/a: IO error for operation on it: Input/output error (os error 5)",
    "[WARN] 1 file was skipped",
    "[ERROR] a file was skipped",
    "WARN skipped a file",
  ]
  let started = "[INFO] starting to backup [\"/etc\"] ...\n"
  let finished = "\n[INFO] backup of /etc done.\n"
  for entry in harmless {
    assert backup.backup_log_problems(started + entry + finished).is_empty(), entry
  }
  for entry in problems {
    assert backup.backup_log_problems(started + entry + finished) == [entry], entry
  }
  let mixed = [@harmless, UNREAD_FILE, @harmless].join("\n")
  assert backup.backup_log_problems(started + mixed + finished) == [UNREAD_FILE]
  for silent in ["", "backup of /etc done\n"] {
    assert ! backup.backup_log_problems(silent).is_empty()
  }
}

test test_snapshots_that_no_finished_backup_recorded_are_unfinished [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_B, ["/etc"], 3, [ID_A, ID_B], BASE)
  assert backup.backup_unfinished_snapshots(receipt, [ID_A, ID_B]).is_empty()
  assert backup.backup_unfinished_snapshots(receipt, [ID_A, ID_B, ID_C]) == [ID_C]
  assert backup.backup_unfinished_snapshots(null, [ID_A]) == [ID_A]
  assert backup.backup_unfinished_snapshots(null, []).is_empty()
}

test test_an_incomplete_backup_deletes_no_snapshot_and_no_check_says_ok [fs, process, time, io, env, error] { |ctx|
  guard unix.id()?.euid == 0 else {
    test.skip("only root can create the runner's scratch directory")
    return
  }
  let fixture = scrub_fixture(test.temp_dir(ctx, name: "backup-incomplete")?)?
  let config = fixture.config.display()
  let state = fixture.rustic.parent()
  let home = fp"{state}/home"
  home.mkdir()
  for name in ["photo1", "photo2"] { fp"{home}/{name}".write(name) }
  let snapshots = fp"{state}/snapshots"
  let pruned = fp"{state}/pruned"
  let warning = fp"{state}/warning"
  let next = fp"{state}/next"
  snapshots.write(json.encode({id: ID_A})?)
  next.write(ID_B)
  warning.write(UNREAD_FILE.replace("/home/ada", with: home.display()) + "\n")
  fixture.rustic.write(f"""#!/bin/sh
case " $* " in
*' snapshots '*) echo "[$(cat {snapshots})]" ;;
*' backup '*)
  id=$(cat {next})
  printf ',{{"id":"%s"}}' "$id" >> {snapshots}
  echo '[INFO] starting to backup ["/etc"] ...' >&2
  cat {warning} >&2
  printf '{{"id":"%s"}}' "$id" ;;
*' ls '*) echo '["photo1"]' ;;
*' forget '*) : > {pruned} ;;
esac
""", mode: 0o700)
  let receipt = fp"{fixture.receipt.parent()}/{backup.BACKUP_RECEIPT_NAME}"

  match backup.backup_main("run", "--config", config) {
    Ok(_) => fail "a backup without one of its files succeeded"
    Err(problem) => {
      assert f"\n{home}/photo2: Input/output error (os error 5)" in problem.message
      assert ! ("photo1" in problem.message)
    }
  }
  assert ! pruned.exists()?
  assert ! receipt.exists()?
  assert f"{ID_A} {ID_B}" in scrub_failure(fixture.config)?

  warning.write("")
  next.write(ID_C)
  backup.backup_main("run", "--config", config)
  assert pruned.exists()?
  let finished = backup.backup_receipt_from_json(json.read(receipt)?)?
  assert finished.snapshot_id == ID_C
  backup.backup_main("scrub", "--config", config)

  let later = "dddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddddd"
  pruned.remove()
  next.write(later)
  warning.write_lines([f"[WARN] {number} files were skipped" for number in range(1, 8)])
  match backup.backup_main("run", "--config", config) {
    Ok(_) => fail "a backup with a warning nobody knows succeeded"
    Err(problem) => {
      assert "\n[WARN] 5 files were skipped\nand up to 2 more" in problem.message
    }
  }
  assert ! pruned.exists()?
  assert backup.backup_receipt_from_json(json.read(receipt)?)? == finished
  assert later in scrub_failure(fixture.config)?
}
