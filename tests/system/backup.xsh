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
  let plain = json.decode(f"""[{{"id": "{ID_A}", "tags": ["mine", "{backup.BACKUP_TAG}"]}}, {{"id": "{ID_B}"}}]""")?
  assert [found.tagged for found in backup.backup_snapshots(plain)?] == [true, false]
  assert [found.id for found in backup.backup_snapshots(plain)?] == [ID_A, ID_B]
  let grouped = json.decode(f"""[{{"group_key": {{}}, "snapshots": [{{"id": "{ID_A}"}}]}}, {{"group_key": {{}}, "snapshots": [{{"id": "{ID_B}"}}]}}]""")?
  assert [found.id for found in backup.backup_snapshots(grouped)?] == [ID_A, ID_B]
}

test test_snapshot_listing_rejects_a_bad_id [error] {
  let value = json.decode("""[{"id": "latest"}]""")?
  assert backup.backup_snapshots(value) is Err(_)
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
    "[WARN] ignoring error obtaining xargs: Error getting xattrs for `\"/var/a\"`: `Os { code: 2, kind: NotFound, message: \"No such file or directory\" }`",
    "[WARN] ignoring error obtaining xargs: Error getting xattrs for `\"/home/net/a\"`: `Os { code: 95, kind: Unsupported, message: \"Not supported\" }`",
    "[WARN] ignoring error: Error: Failed to map Directory entry to ReadSourceEntry. (kind: related to internal operations): caused by: Error reading link target for `\"/var/a\"`: `Os { code: 2, kind: NotFound, message: \"No such file or directory\" }` : (source: No such file or directory (os error 2))",
    "[WARN] ignoring error: Error: Failed to get next entry from walk iterator. (kind: related to internal operations): caused by: /var/a: IO error for operation on /var/a: No such file or directory (os error 2)",
    "[WARN] ignoring error: Error: Failed to map Directory entry to ReadSourceEntry. (kind: related to internal operations): caused by: Error acquiring metadata for `a`: `Io` : (source: /var/a: IO error for operation on /var/a: No such file or directory (os error 2))",
    denied + "No such file or directory (os error 2)",
    "[WARN] ignoring parent node a: is no tree!",
    "[WARN] could not find zoneinfo, concatenated tzdata or bundled time zone database",
    "[WARN] failed to get system time zone, falling back to `Etc/Unknown` (which behaves like UTC): failed to find system time zone",
    "[WARN] failed to get system time zone, falling back to `Etc/Unknown` (which behaves like UTC): `TZ` environment variable set, but failed to read value: failed to read `TZ` environment variable value as a TZif file after attempting (and failing) a tzdb lookup for that same value",
    "[WARN] found Unix timestamp `-576460752303423488` that is outside Jiff's supported range, clamping to `-9999-01-02T01:59:59Z`",
    "[WARN] leap second occurrence `9223372036854775807` is not in Jiff's supported range",
    "[WARN] couldn't get elapsed time from system time: SystemTimeError(3600s)",
    "[WARN] ignoring Datetime error: a span is out of range",
    "[WARN] error getting user from uid 1000: ENOENT: No such file or directory",
    "[WARN] error getting group from gid 1000: EMFILE: Too many open files",
    "[WARN] using no config file, none of these exist: /etc/rustic/home.toml, ./home.toml",
    "[WARN] Option `profile-substitute-env` is given without any profiles to load! Note that this option does NOT apply to the file where it is specified!",
  ]
  let problems = [
    UNREAD_FILE,
    denied + "Permission denied (os error 13)",
    "[WARN] ignoring error /home/closed: IO error for operation on /home/closed: Permission denied (os error 13)",
    "[WARN] ignoring error: Error: Error while backing up `/etc`\nwriting failed: No such file or directory (os error 2)",
    "[WARN] ignoring error when loading parent tree a: No such file or directory (os error 2)",
    "[WARN] ignoring error /home/No such file or directory (os error 2)/a: IO error for operation on it: Input/output error (os error 5)",
    "[WARN] ignoring error obtaining xargs: Error getting xattrs for `\"/home/a\"`: `Os { code: 5, kind: InputOutputError, message: \"I/O error\" }`",
    "[WARN] ignoring error obtaining xargs: Error getting xattrs for `\"/home/`: `Os { code: 2, }`\"`: `Os { code: 5, kind: InputOutputError, message: \"I/O error\" }`",
    "[WARN] missing blobs in index for unchanged file /home/a; re-reading file",
    "[ERROR] error listing data: Input/output error (os error 5)",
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

pure found(id: Str, tagged = true) -> backup.BackupFound { {id, tagged} }

test test_only_the_runners_own_snapshots_can_be_unfinished [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_B, ["/etc"], 3, [ID_A, ID_B], BASE)
  assert backup.backup_unfinished_snapshots(receipt, [found(ID_A, tagged: false), found(ID_B)]).is_empty()
  assert backup.backup_unfinished_snapshots(receipt, [found(ID_A), found(ID_B), found(ID_C)]) == [ID_C]
  assert backup.backup_unfinished_snapshots(receipt, [found(ID_C, tagged: false)]).is_empty()
  assert backup.backup_unfinished_snapshots(null, [found(ID_A), found(ID_B, tagged: false)]) == [ID_A]
}

test test_retention_keeps_the_newest_complete_snapshots [error] {
  let receipt = backup.backup_receipt_new(BASE, ID_B, ["/etc"], 3, [ID_A, ID_B], BASE)
  let listed = [found(ID_C), found(ID_B), found(ID_A)]
  assert backup.backup_retention(receipt, listed, "new", 3)? == {kept: [ID_A, ID_B, "new"], dropped: [ID_C]}
  assert backup.backup_retention(receipt, listed, "new", 2)? == {kept: [ID_B, "new"], dropped: [ID_C, ID_A]}
  assert backup.backup_retention(receipt, [found(ID_B, tagged: false)], "new", 1)? == {kept: ["new"], dropped: [ID_B]}
}

test test_only_a_receipt_that_knows_the_repository_names_snapshots_to_forget [error] {
  let stranger = backup.backup_receipt_new(BASE, ID_C, ["/etc"], 3, [ID_C], BASE)
  let strangers: List[backup.BackupReceipt?] = [null, stranger]
  let older = [found(ID_A), found(ID_B)]
  for unknown in strangers {
    assert backup.backup_retention(unknown, older, "new", 2)? == {kept: [ID_B, "new"], dropped: [ID_A]}
    assert backup.backup_retention(unknown, older, "new", 1) is Err(_)
    assert backup.backup_retention(unknown, [], "new", 1)? == {kept: ["new"], dropped: []}
    assert backup.backup_retention(unknown, [found(ID_A, tagged: false)], "new", 1)? == {kept: ["new"], dropped: []}
  }
}

pure snapshot_named(letter: Str) -> Str { [letter for _ in range(64)].join("") }

type Machine = {config: Str, receipt: Path, home: Path, snapshots: Path, warnings: Path, next: Path, broken: Path}

## A repository with no snapshot, and a rustic that keeps snapshot ids in a file, oldest first, each with its tag. It fails at the step named in BROKEN.
proc machine(root: Path) -> Result[Machine, Error] {
  let fixture = scrub_fixture(root)?
  let home = fp"{root}/home"
  home.mkdir()
  for name in ["photo1", "photo2"] { fp"{home}/{name}".write(name) }
  let made = Machine(
    config: fixture.config.display(),
    receipt: fp"{fixture.receipt.parent()}/{backup.BACKUP_RECEIPT_NAME}",
    home:,
    snapshots: fp"{root}/snapshots",
    warnings: fp"{root}/warnings",
    next: fp"{root}/next",
    broken: fp"{root}/broken",
  )
  for file in [made.snapshots, made.warnings, made.broken] { file.write("") }
  fixture.rustic.write(f"""#!/bin/sh
broken=$(cat {made.broken})
[ -n "$broken" ] && case " $* " in *" $broken "*) echo "broken at $broken" >&2; exit 1 ;; esac
case " $* " in
*' snapshots '*)
  printf '['
  sed 's/ /","tags":["/; s/.*/{{"id":"&"]}}/' {made.snapshots} | paste -s -d ,
  echo ']' ;;
*' backup '*)
  case " $* " in *' --tag laputa-backup '*) tag=laputa-backup ;; *) tag= ;; esac
  sed "s/$/ $tag/" {made.next} >> {made.snapshots}
  echo '[INFO] starting to backup ["/etc"] ...' >&2
  cat {made.warnings} >&2
  printf '{{"id":"%s"}}' "$(cat {made.next})" ;;
*' ls '*) echo '["photo1"]' ;;
*' forget '*)
  shift 2
  for id; do sed -i "/^$id /d" {made.snapshots}; done ;;
esac
""", mode: 0o700)
  made
}

proc backed_up(on: Machine, letter: Str, warnings = "") {
  on.next.write(snapshot_named(letter) + "\n")
  on.warnings.write(warnings)
  backup.backup_main("run", "--config", on.config)
}

## The first letters of the snapshots that are left, oldest first.
proc left(on: Machine) -> Result[Str, Error] {
  [line[..1] for line in on.snapshots.read_lines()?].join("")
}

proc recorded(on: Machine) -> Result[Str, Error] {
  [id[..1] for id in backup.backup_receipt_from_json(json.read(on.receipt)?)?.kept_snapshot_ids].join("")
}

proc root_only() [process, env, error] -> Result[Bool, Error] {
  let root = unix.id()?.euid == 0
  test.skip("only root can create the runner's scratch directory") unless root
  root
}

test test_an_incomplete_backup_deletes_no_snapshot_and_no_check_says_ok [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-incomplete")?)?
  let unread = UNREAD_FILE.replace("/home/ada", with: on.home.display()) + "\n"
  match backed_up(on, "a", unread) {
    Ok(_) => fail "a backup without one of its files succeeded"
    Err(problem) => {
      assert f"\n{on.home}/photo2: Input/output error (os error 5)" in problem.message
      assert ! ("photo1" in problem.message)
    }
  }
  assert ! on.receipt.exists()?
  assert snapshot_named("a") in scrub_failure(fp"{on.config}")?

  backed_up(on, "b")
  backup.backup_main("scrub", "--config", on.config)

  match backed_up(on, "c", [f"[WARN] {number} files were skipped\n" for number in range(1, 8)].join("")) {
    Ok(_) => fail "a backup with a warning nobody knows succeeded"
    Err(problem) => {
      assert "\n[WARN] 5 files were skipped\nand up to 2 more" in problem.message
    }
  }
  assert left(on)? == "abc"
  assert recorded(on)? == "ab"
  assert snapshot_named("c") in scrub_failure(fp"{on.config}")?
}

test test_incomplete_snapshots_never_push_out_complete_ones [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-retention")?)?
  for letter in ["a", "b"] { backed_up(on, letter) }
  for letter in ["1", "2", "3"] {
    assert backed_up(on, letter, UNREAD_FILE + "\n") is Err(_)
  }
  assert left(on)? == "ab123"
  backed_up(on, "c")
  assert left(on)? == "abc"
  backed_up(on, "d")
  assert left(on)? == "bcd"
  assert recorded(on)? == "bcd"
}

test test_a_run_that_ends_while_pruning_costs_no_complete_snapshot [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-cut")?)?
  for letter in ["a", "b", "c"] { backed_up(on, letter) }
  assert backed_up(on, "1", UNREAD_FILE + "\n") is Err(_)

  on.broken.write("prune")
  assert backed_up(on, "2") is Err(_)
  assert left(on)? == "bc2"
  assert recorded(on)? == "abc"

  on.broken.write("")
  backed_up(on, "d")
  assert left(on)? == "bcd"
}

test test_a_backup_that_cannot_tell_complete_snapshots_deletes_none [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-unknown")?)?
  for letter in ["a", "b", "c"] { backed_up(on, letter) }
  let receipt = on.receipt.read_text()?
  on.receipt.write("{")
  match backed_up(on, "1") {
    Ok(_) => fail "a backup pruned beside an unreadable receipt"
    Err(problem) => assert "cannot read the last backup receipt" in problem.message, problem.message
  }
  on.receipt.remove()
  match backed_up(on, "2") {
    Ok(_) => fail "a backup pruned a pile without a receipt"
    Err(problem) => assert "no receipt tells which of the 4 older snapshots are complete" in problem.message, problem.message
  }
  assert left(on)? == "abc12"

  on.receipt.write(receipt)
  backed_up(on, "d")
  assert left(on)? == "bcd"
}

type MountOutcome = {name: Str, failure: Str}

test test_a_backup_fails_while_a_disk_that_fstab_lists_is_missing [fs, process, time, io, env, error] { |ctx|
  let work = test.temp_dir(ctx, name: "backup-mounts")?
  let probe = run.capture --text unshare -Urm mount -t tmpfs tmpfs $work
  test.skip("unprivileged user and mount namespaces are unavailable") when ! probe.status.ok
  let on = machine(fp"{work}/machine")?
  let rustic = fp"{work}/machine/rustic"
  let leaving = fp"{work}/leaving"
  leaving.write("")
  rustic.write(rustic.read_text()?.replace("*' backup '*)", with: f"*' backup '*)\n  [ ! -s {leaving} ] || umount \"$(cat {leaving})\""), mode: 0o700)

  let log = fp"{work}/log"
  let fixture = p"tests/system/fixtures/backup_mounts.xsh".resolve()?
  let status = linux.run_in_namespaces(
    process.command_argv(
      ctx.xsh_bin,
      ["xsh", fixture, "--", work, on.config, on.next],
      fs.cwd()?,
      {XSH_MODULE_PATH: fs.cwd()?.display(), PATH: e"PATH"?},
      stdout: log,
    ),
    unshare: ["user", "mnt"],
    map_root_user: true,
    propagation: "private",
  )?
  assert status.ok, "the backups did not run in their namespace"
  let outcomes = json.decode(log.read_lines()?[-1])?.require(List[MountOutcome])?
  assert outcomes.len() == 19
  for outcome in outcomes {
    let expected = outcome.name.split(": ")[0]
    if expected == "ok" {
      assert outcome.failure == "", f"{outcome.name}: {outcome.failure}"
    } else if expected == "/etc/fstab" {
      assert "cannot read /etc/fstab" in outcome.failure, f"{outcome.name}: {outcome.failure}"
    } else {
      assert outcome.failure.lines()[1..] == [f"{expected} is not mounted"], f"{outcome.name}: {outcome.failure}"
    }
  }
}

test test_mount_tables_are_read_as_the_boot_and_the_kernel_write_them [error] {
  let fstab = "# /old /old ext4 defaults 0 0\nLABEL=a /a\\134040b\\011c/ ext4 rw,nofail 0 2\n/x\\040y /b none rw,rbind\nLABEL=s none swap sw 0 0\n/swap /swap swap sw 0 0\nLABEL=u /usb vfat noauto,user 0 0\nLABEL=short /short ext4\n"
  let expected = backup.backup_expected_mounts(fstab)
  assert [mount.place for mount in expected] == ["/a\\040b\tc", "/b"]
  assert [mount.origin for mount in expected] == ["LABEL=a", "/x y"]
  assert [mount.bind for mount in expected] == [false, true]
  let mountinfo = "22 1 0:21 / / rw - ext4 /dev/vda rw\n23 22 0:22 /sub /a\\040b rw shared:1 - xfs /dev/vdb rw\n"
  assert backup.backup_mount_points(mountinfo) == ["/", "/a b"]

  assert backup.backup_mount_matters("/home", "/home", ["/"])
  assert backup.backup_mount_matters("/home/ada", "/home", ["/"])
  assert backup.backup_mount_matters("/var", "/var/lib", ["/"])
  assert ! backup.backup_mount_matters("/var", "/var/lib", ["/", "/var/lib"])
  assert ! backup.backup_mount_matters("/homes", "/home", ["/"])
}

test test_snapshots_saved_by_hand_are_neither_counted_nor_deleted [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-by-hand")?)?
  for letter in ["1", "a", "2", "b", "3", "4", "c", "d"] {
    if letter.parse_int() is Ok(_) {
      on.snapshots.write(f"{on.snapshots.read_text()?}{snapshot_named(letter)} \n")
    } else {
      backed_up(on, letter)
    }
  }
  assert left(on)? == "12b34cd"
  assert recorded(on)? == "bcd"
  backup.backup_main("scrub", "--config", on.config)

  # Without a receipt the ones saved by hand still don't make a pile.
  on.receipt.remove()
  backed_up(on, "e")
  assert left(on)? == "1234cde"
}

test test_snapshots_from_before_the_tag_age_out_by_the_receipt [fs, process, time, io, env, error] { |ctx|
  return unless root_only()
  let on = machine(test.temp_dir(ctx, name: "backup-untagged")?)?
  for letter in ["a", "b", "c"] { backed_up(on, letter) }
  on.snapshots.write(on.snapshots.read_text()?.replace("laputa-backup", with: ""))
  for {letter, expected} in [{letter: "d", expected: "bcd"}, {letter: "e", expected: "cde"}, {letter: "f", expected: "def"}] {
    backed_up(on, letter)
    assert left(on)? == expected
    assert recorded(on)? == expected
  }
}
