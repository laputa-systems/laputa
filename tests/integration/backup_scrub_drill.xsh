##! Prove that a backup data scrub detects corrupt retained pack bytes.
##!
##! A disposable container builds a repository with a snapshot whose data is shared
##! by a second snapshot and a third snapshot that shares nothing, scrubs it with
##! `backup.xsh scrub`, then flips one byte in the middle of the pack holding the
##! shared data without changing its length. The structural `rustic check` must
##! still pass, while `backup.xsh scrub`, `rustic check --read-data` and the
##! independent restic 0.18.1 `check --read-data` must fail. Restoring a snapshot
##! that uses the shared data must fail and restoring the unshared snapshot must
##! succeed. The failed scrub must replace the earlier successful scrub receipt
##! with a failed one, and the corrupt pack must remain for inspection.
##!
##! Before the corruption, scrubs that fail to list the snapshots, lose their
##! password file, are killed during the read or cannot write their final receipt
##! must each withdraw the earlier success. A scrub that cannot write its first
##! receipt must say so and read nothing. A scrub that comes due during a backup
##! must wait until the backup, here cancelled, and its rustic have ended.
##!
##! A backup of a file that the real rustic cannot read must fail, name the file
##! and delete no snapshot, and the scrub must not vouch for what it saved. After
##! three such backups the file is deleted: the next backup must drop the
##! incomplete snapshots and keep the complete ones, so that the file can still be
##! restored. Backups killed while they prune must cost no complete snapshot either.
##! Then a source is taken out and somebody saves a snapshot by hand: five more
##! backups must succeed, keep three snapshots of their own and leave that one alone.
##! All of them run without a usable time zone, about which rustic only warns.
##!
##! A backup of a directory whose disk `/etc/fstab` lists and nobody mounted must
##! fail as well, though the real rustic reads the empty directory without a warning.

const RESTIC_BIN_SHA256 = "01143daba61a1dc8afb0cb3d03ba83e6b118f55b6b146b27473a09efc3df13d6"

const GUEST_FSTAB = "tmpfs /work tmpfs defaults 0 0\nLABEL=photos /work/my\\040photos ext4 defaults,nofail 0 2\n"

type ScrubReceipt = {ok: Bool, snapshot_ids: List[Str], failure: Str}

type Snapshots = {shared: List[Str], other: List[Str]}

type Artifact = {release: Int, name: Str, payload: Path}

proc attempt(argv: List[Str], overlay: Map[Str]) [process, env, error] {
  env (overlay) {
    run.capture --text --timeout=300s @argv
  }?
}

proc checked(argv: List[Str], overlay: Map[Str]) [process, env, error] -> Result[Str, Error] {
  let result = attempt(argv, overlay)?
  if ! result.status.ok {
    let size = result.stderr.count_chars()
    let tail = if size > 2000 { result.stderr[size - 2000..] } else { result.stderr }
    fail f"{argv.join(" ")} failed with {result.status.shell_code()?}: {tail}"
  }

  result.stdout
}

proc failing(argv: List[Str], overlay: Map[Str], label: Str) [process, env, error] {
  fail f"{label} succeeded over corrupt data" when attempt(argv, overlay)?.status.ok
}

proc read_receipt(file: Path) [fs, error] -> Result[ScrubReceipt, Error] {
  json.read(file)?.require()?
}

## Run a scrub that must fail and return its error output.
proc failed_scrub(argv: List[Str], overlay: Map[Str], label: Str) [process, env, error] -> Result[Str, Error] {
  let result = attempt(argv, overlay)?
  fail f"{label}: the scrub succeeded" when result.status.ok
  result.stderr
}

proc expect_withdrawn(file: Path, label: Str, failure: Str) [fs, error] {
  let receipt = read_receipt(file)?
  fail f"{label}: the earlier success stands" when receipt.ok
  fail f"{label}: the receipt records {receipt.failure}" unless failure in receipt.failure
}

proc wait_for(marker: Path) {
  wait until marker.exists() within 60s every 100ms
}

## Fail one scrub at each point after a successful scrub of the same snapshots.
proc interrupted_scrubs(
  work: Path,
  repo: Path,
  password: Path,
  settings: Map[Any],
  backup: List[Str],
  overlay: Map[Str],
) [fs, process, env, time, error] {
  let receipt = fp"{repo}/laputa-backup-scrub.json"
  let marker = fp"{work}/reading"
  let rustic = fp"{work}/rustic-during-read"
  var stubbed = settings
  stubbed["rustic"] = rustic.display()
  let stubbed_config = fp"{work}/stubbed.json"
  stubbed_config.write(json.encode(stubbed)?)
  let scrub = backup.extend(["scrub", "--config", f"{work}/backup.json"])
  let stubbed_scrub = backup.extend(["scrub", "--config", stubbed_config.display()])
  let unfinished = "the scrub did not finish"

  let missing: Map[Path] = {"snapshots-before-scrub failed": fp"{repo}/config", "password file is missing": password}
  for {key: label, value: moved} in missing {
    let _ = checked(scrub, overlay)?
    let aside = fp"{work}/aside"
    moved.rename(to: aside)
    let _ = failed_scrub(scrub, overlay, label)?
    aside.rename(to: moved)
    expect_withdrawn(receipt, label, label)
  }

  let _ = checked(scrub, overlay)?
  rustic.write(f"#!/bin/sh\ncase \" $* \" in *' check '*) : > {marker}; exec sleep 300 ;; esac\nexec /tools/rustic \"$@\"\n", mode: 0o700)
  let inherited = {key: bytes.from_text(value) for {key, value} in overlay}
  let reading = spawn process.command_argv(stubbed_scrub[0], stubbed_scrub, env: inherited, new_session: true)?
  let started = wait_for(marker)
  process.kill_group(reading.pid, "KILL")
  let _ = wait reading
  started?
  expect_withdrawn(receipt, "killed during the read", unfinished)

  let _ = checked(scrub, overlay)?
  rustic.write(f"#!/bin/sh\ncase \" $* \" in *' check '*) exec chmod 500 {repo} ;; esac\nexec /tools/rustic \"$@\"\n", mode: 0o700)
  let unwritten = failed_scrub(stubbed_scrub, overlay, "final receipt")?
  repo.chmod(0o700)
  fail f"the final receipt failure was reported as: {unwritten}" unless "cannot write the scrub receipt" in unwritten
  expect_withdrawn(receipt, "final receipt", unfinished)

  let _ = checked(scrub, overlay)?
  marker.remove()
  let changing = f"""#!/bin/sh
case " $* " in
*' check '*) : > {marker} ;;
*' snapshots '*) if [ -e {marker} ]; then echo '[]'; else exec /tools/rustic "$@"; fi ;;
esac
"""
  rustic.write(changing, mode: 0o700)
  let _ = failed_scrub(stubbed_scrub, overlay, "changed repository")?
  expect_withdrawn(receipt, "changed repository", "the repository changed during the scrub")

  let _ = checked(scrub, overlay)?
  marker.remove()
  rustic.write(f"#!/bin/sh\n: > {marker}\nexit 1\n", mode: 0o700)
  repo.chmod(0o500)
  let refused = failed_scrub(stubbed_scrub, overlay, "first receipt")?
  repo.chmod(0o700)
  fail f"the first receipt failure was reported as: {refused}" unless "cannot write the scrub receipt" in refused
  fail "the scrub used the repository without withdrawing the earlier success" when marker.exists()
}

## A scrub that comes due while a backup runs must wait for it. Cancelling the backup must take its rustic along and let the scrub finish.
proc scrub_waits_for_backup(
  work: Path,
  repo: Path,
  settings: Map[Any],
  backup: List[Str],
  overlay: Map[Str],
) [fs, process, env, time, error] {
  let child = fp"{work}/backing-up"
  let rustic = fp"{work}/rustic-during-backup"
  rustic.write(f"#!/bin/sh\ncase \" $* \" in *' backup '*) echo $$ > {child}.next; mv {child}.next {child}; exec sleep 300 ;; esac\nexec /tools/rustic \"$@\"\n", mode: 0o700)
  var stubbed = settings
  stubbed["rustic"] = rustic.display()
  let config = fp"{work}/slow-backup.json"
  config.write(json.encode(stubbed)?)
  let inherited = {key: bytes.from_text(value) for {key, value} in overlay}
  let run_argv = backup.extend(["run", "--config", config.display()])
  let running = spawn process.command_argv(run_argv[0], run_argv, env: inherited, new_session: true)?
  wait_for(child)?

  let log = fp"{work}/waiting-scrub.log"
  let scrub_argv = backup.extend(["scrub", "--config", f"{work}/backup.json"])
  let scrub = spawn process.command_argv(scrub_argv[0], scrub_argv, env: inherited, stdout: log)?
  wait until log.exists() and "event=repository-wait" in log.read_text()? within 60s every 100ms
  time.sleep(1s)
  fail "the scrub used the repository beside a running backup" when "event=scrub-start" in log.read_text()?

  process.kill(running.pid, "TERM")
  let _ = wait running
  let rustic_pid = child.read_text()?.trim() as Int
  fail "the cancelled backup left its rustic running" when process.kill(rustic_pid, "0") is Ok(_)
  let finished = wait scrub?
  fail f"the scrub failed after the backup ended: {log.read_text()?}" unless finished.ok
  fail "the scrub that waited left no successful receipt" unless read_receipt(fp"{repo}/laputa-backup-scrub.json")?.ok
}

## A backup that breaks its retention policy must still run its release hook.
proc retention_failure_releases(
  work: Path,
  settings: Map[Any],
  backup: List[Str],
  overlay: Map[Str],
) [fs, process, env, error] {
  let released = fp"{work}/released"
  let saved = fp"{work}/saved"
  let rustic = fp"{work}/rustic-over-retention"
  let id = "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"
  let older = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
  let script = f"""#!/bin/sh
case " $* " in
*' snapshots '*) if [ -e {saved} ]; then echo '[{{"id": "{id}", "tags": ["laputa-backup"]}}, {{"id": "{older}", "tags": ["laputa-backup"]}}]'; else echo '[{{"id": "{older}", "tags": ["laputa-backup"]}}]'; fi ;;
*' backup '*) : > {saved}; echo '[INFO] starting to backup' >&2; echo '{{"id": "{id}"}}' ;;
esac
"""
  rustic.write(script, mode: 0o700)
  var policy = settings
  policy["rustic"] = rustic.display()
  policy["retention"] = {keep_last: 1}
  policy["quiesce"] = {command: ["/bin/true"], timeout_ms: 60000}
  policy["release"] = {command: ["/usr/bin/touch", released.display()], timeout_ms: 60000}
  let config = fp"{work}/over-retention.json"
  config.write(json.encode(policy)?)
  let result = attempt(backup.extend(["run", "--config", config.display()]), overlay)?
  fail "a backup over its retention policy succeeded" when result.status.ok
  fail f"the backup failed for another reason: {result.stderr}" unless f"retention left the snapshot {older} with keep_last=1" in result.stderr
  fail "the failed backup did not run its release hook" unless released.exists()
}

proc receipt_ids(receipt: Path) [fs, error] -> Result[List[Str], Error] {
  json.get(json.read(receipt)?, ["kept_snapshot_ids"], []).require(List[Str])?
}

proc snapshot_ids(repo: Path) [fs, error] -> Result[List[Str], Error] {
  let files = fs.children(fp"{repo}/snapshots")? |> sort-by .name
  [file.name for file in files]
}

## Run a backup whose rustic does CASE_BODY at a step, then stop the backup with SIGKILL there.
proc killed_backup(work: Path, settings: Map[Any], backup: List[Str], overlay: Map[Str], case_body: Str) [fs, process, env, time, error] {
  let marker = fp"{work}/killed-here"
  marker.remove()
  let rustic = fp"{work}/rustic-killed"
  rustic.write(f"#!/bin/sh\nhalt() {{ : > {marker}; exec sleep 300; }}\ncase \" $* \" in {case_body} esac\nexec /tools/rustic \"$@\"\n", mode: 0o700)
  var stubbed = settings
  stubbed["rustic"] = rustic.display()
  let config = fp"{work}/killed.json"
  config.write(json.encode(stubbed)?)
  let argv = backup.extend(["run", "--config", config.display()])
  let inherited = {key: bytes.from_text(value) for {key, value} in overlay}
  let running = spawn process.command_argv(argv[0], argv, env: inherited, new_session: true)?
  let reached = wait_for(marker)
  process.kill_group(running.pid, "KILL")
  let _ = wait running
  reached?
}

## Make a file unreadable for three backups, delete it, and back up again. Without capabilities the file's mode stops root too.
## The complete snapshots that hold the file must outlive the incomplete ones, also when a backup is killed while it prunes.
proc incomplete_backups_cost_no_complete_snapshot(
  work: Path,
  settings: Map[Any],
  backup: List[Str],
  overlay: Map[Str],
) [fs, process, env, time, error] {
  let source = fp"{work}/unread/source"
  let file = fp"{source}/diary.txt"
  let turned = fp"{source}/turned"
  let repo = fp"{work}/unread/repo"
  source.mkdir()
  file.write("diary\n")
  turned.write("a file\n")
  var unread = settings
  unread["repository"] = repo.display()
  unread["sources"] = [source.display()]
  let config = fp"{work}/unread.json"
  config.write(json.encode(unread)?)
  let run_backup = backup.extend(["run", "--config", config.display()])
  let scrub = backup.extend(["scrub", "--config", config.display()])
  let receipt = fp"{repo}/laputa-backup-receipt.json"
  let _ = checked(backup.extend(["init", "--config", config.display()]), overlay)?
  for _ in range(2) {
    let _ = checked(run_backup, overlay)?
  }
  let complete = snapshot_ids(repo)?
  let finished = receipt.read_text()?

  file.chmod(0)
  for _ in range(3) {
    let incomplete = attempt(run_backup, overlay)?
    fail "a backup that could not read a file succeeded" when incomplete.status.ok
    fail f"the incomplete backup did not name the file: {incomplete.stderr}" unless f"{file}: Permission denied" in incomplete.stderr
    fail f"the incomplete backup reached the check: {incomplete.stdout}" when "event=backup-check" in incomplete.stdout
  }
  fail "an incomplete backup wrote a receipt" unless receipt.read_text()? == finished
  fail "an incomplete backup deleted a snapshot or saved none" unless snapshot_ids(repo)?.len() == 5
  let _ = failed_scrub(scrub, overlay, "incomplete backup")?
  expect_withdrawn(fp"{repo}/laputa-backup-scrub.json", "incomplete backup", "no finished backup recorded")

  # rustic warns about a file that became a directory too, but reads the directory in full.
  file.remove()
  turned.remove()
  turned.mkdir()
  fp"{turned}/inside.txt".write("inside\n")
  let _ = checked(run_backup, overlay)?
  var kept = snapshot_ids(repo)?
  fail f"the finished backup kept {kept.join(" ")}" unless kept.len() == 3
  for id in complete {
    fail f"the finished backup deleted the complete snapshot {id}" unless id in kept
  }
  let tool: Map[Str] = {RUSTIC_REPOSITORY: repo.display(), RUSTIC_PASSWORD_FILE: unread["password_file"].require()?, HOME: work.display()}
  let restored = fp"{work}/unread/restored"
  let _ = checked(
    ["/tools/rustic", "--no-cache", "restore", f"{complete[0]}:{source}", restored.display()],
    tool,
  )?
  fail "the deleted file cannot be restored" unless fp"{restored}/diary.txt".read_text()? == "diary\n"
  let _ = checked(scrub, overlay)?

  # Killed after it dropped the incomplete snapshots and the oldest complete one, and before it prunes.
  file.write("diary\n", mode: 0)
  file.chmod(0)
  let _ = attempt(run_backup, overlay)?
  file.remove()
  killed_backup(work, unread, backup, overlay, "*' prune '*) halt ;;")
  let between = snapshot_ids(repo)?
  fail f"a backup killed between the two steps left {between.join(" ")}" unless between.len() == 3
  for id in receipt_ids(receipt)?[1..] {
    fail f"a backup killed between the two steps deleted {id}" unless id in between
  }

  # Killed after it pruned and before it writes the receipt.
  let counted = fp"{work}/counted"
  killed_backup(work, unread, backup, overlay, f"*' prune '*) /tools/rustic \"$@\" && : > {counted}; exit ;; *' snapshots '*) [ -e {counted} ] && halt ;;")
  let unrecorded = snapshot_ids(repo)?
  let _ = checked(run_backup, overlay)?
  let last = snapshot_ids(repo)?
  fail f"the backup after the killed ones left {last.join(" ")}" unless last.len() == 3
  for id in unrecorded {
    continue unless id in kept
    fail f"the backup after the killed ones deleted the complete snapshot {id}" unless id in last
  }
  let _ = checked(scrub, overlay)?

  # Fewer sources, and a snapshot that somebody saves by hand: neither stops a backup, and the one by hand stays.
  let _ = checked(["/tools/rustic", "--no-cache", "backup", source.display()], tool)?
  let by_hand = [id for id in snapshot_ids(repo)? if ! (id in last)]
  fail "no snapshot was saved by hand" unless by_hand.len() == 1
  unread["sources"] = [turned.display()]
  config.write(json.encode(unread)?)
  for _ in range(5) {
    let _ = checked(run_backup, overlay)?
    let now = snapshot_ids(repo)?
    let owned = receipt_ids(receipt)?
    fail f"the repository holds {now.join(" ")}, the receipt {owned.join(" ")}" unless owned.len() == 3 and now == ([@owned, @by_hand] |> sort)
  }
  let _ = checked(scrub, overlay)?
}

## The container has no disk on `/work/my photos`, which its fstab lists. `/work` itself is mounted.
proc missing_disk_fails(
  work: Path,
  settings: Map[Any],
  backup: List[Str],
  overlay: Map[Str],
) [fs, process, env, error] {
  fail "the container's fstab is not the drill's" unless p"/etc/fstab".read_text()? == GUEST_FSTAB
  let photos = fp"{work}/my photos"
  let repo = fp"{work}/unmounted/repo"
  photos.mkdir()
  var unmounted = settings
  unmounted["repository"] = repo.display()
  unmounted["sources"] = [photos.display()]
  let config = fp"{work}/unmounted.json"
  config.write(json.encode(unmounted)?)
  let _ = checked(backup.extend(["init", "--config", config.display()]), overlay)?
  let missing = attempt(backup.extend(["run", "--config", config.display()]), overlay)?
  fail "a backup without the disk of its source succeeded" when missing.status.ok
  fail f"the backup did not name the missing disk: {missing.stderr}" unless f"{photos} is not mounted" in missing.stderr
  fail "the backup without a disk reported unreadable files" unless "problems=0" in missing.stdout
  fail "the backup without a disk saved no snapshot" unless snapshot_ids(repo)?.len() == 1
  fail "the backup without a disk wrote a receipt" when fp"{repo}/laputa-backup-receipt.json".exists()
}

proc collect_snapshots(value: Any, data: Str, other: Str) [error] -> Result[Snapshots, Error] {
  var shared_ids = []
  var other_ids = []
  var pending: List[Any] = [value]
  while ! pending.is_empty() {
    let item = pending[-1]
    pending = pending[..pending.len() - 1]
    if let Ok(items) = item.require(List[Any]) {
      pending += items
    } else {
      if let Ok(record) = item.require(Record) {
        let keys = record.keys()
        if "id" in keys and "paths" in keys {
          let id = json.get(item, ["id"])?.require(Str)?
          let paths = json.get(item, ["paths"])?.require(List[Str])?
          if paths[0] == data {
            shared_ids += [id]
          } else if paths[0] == other {
            other_ids += [id]
          }
        } else {
          for key in keys {
            pending += [record.get(key)?]
          }
        }
      }
    }
  }

  {shared: shared_ids, other: other_ids}
}

proc packs_by_size(directory: Path) [fs, error] -> Result[List[Path], Error] {
  let files = fs.walk(directory, gitignore: false, hidden: true, stat: true)? |> where .kind == "file" |> sort-by .size
  [entry.path for entry in files]
}

proc guest_drill() [fs, process, env, time, error] {
  fail "the guest half needs uid 0" unless unix.id()?.uid == 0
  let work = p"/work"
  let repo = fp"{work}/repo"
  let keys = fp"{work}/keys"
  let data = fp"{work}/data"
  let other = fp"{work}/other"
  for directory in [keys, fp"{data}/shared", fp"{data}/unique", other] {
    fail f"{directory} already exists" when directory.exists()
    directory.mkdir()
  }

  let password = fp"{keys}/password"
  password.write("scrub drill password\n", mode: 0o600)
  fp"{data}/shared/large.bin".write(random.bytes(4MiB)?)
  fp"{data}/unique/first.txt".write("first\n")
  fp"{other}/alone.bin".write(random.bytes(256KiB)?)
  let config = fp"{work}/backup.json"
  let settings: Map[Any] = {
    format: "laputa-backup-config-1",
    repository: repo.display(),
    password_file: password.display(),
    sources: [data.display()],
    exclude_if_present: ".no-backup",
    retention: {keep_last: 3},
    rustic: "/tools/rustic",
  }
  config.write(json.encode(settings)?)
  let backup = ["/xsh/xsh", "/laputa/system/backup.xsh", "--"]
  # rustic warns on every run when it finds no time zone, as on an image without tzdata.
  let xsh_env: Map[Str] = {XSH_ROOT: "/xsh", XSH_MODULE_PATH: "/laputa", TZ: "Nowhere/Unknown"}
  let rustic_env: Map[Str] = {
    RUSTIC_REPOSITORY: repo.display(),
    RUSTIC_PASSWORD_FILE: password.display(),
    RUSTIC_NO_CACHE: "true",
    HOME: work.display(),
  }
  let restic_env: Map[Str] = {
    RESTIC_REPOSITORY: repo.display(),
    RESTIC_PASSWORD_FILE: password.display(),
    RESTIC_CACHE_DIR: f"{work}/restic-cache",
    HOME: work.display(),
  }
  let rustic = ["/tools/rustic", "--no-cache"]
  let restic = ["/tools/restic", "--no-cache"]

  let _ = checked(backup.extend(["init", "--config", config.display()]), xsh_env)?
  let _ = checked(rustic.extend(["backup", data.display()]), rustic_env)?
  fp"{data}/unique/second.txt".write("second\n")
  let _ = checked(rustic.extend(["backup", data.display()]), rustic_env)?
  let _ = checked(rustic.extend(["backup", other.display()]), rustic_env)?
  let listing = json.decode(checked(rustic.extend(["snapshots", "--json"]), rustic_env)?)?
  let snapshots = collect_snapshots(listing, data.display(), other.display())?
  let {shared: shared_ids, other: other_ids, ..} = snapshots
  fail f"unexpected snapshots: shared={shared_ids.join(",")} other={other_ids.join(",")}" unless shared_ids.len() == 2 and other_ids.len() == 1

  let scrub_receipt = fp"{repo}/laputa-backup-scrub.json"
  let recorded = shared_ids.extend(other_ids)
  let backup_receipt = {
    format: "laputa-backup-receipt-1",
    created_wall_ms: time.now(),
    snapshot_id: recorded[0],
    sources: [data.display()],
    keep_last: 3,
    kept_snapshot_ids: recorded,
    check: {ok: true, wall_ms: time.now()},
  }
  fp"{repo}/laputa-backup-receipt.json".write(json.encode(backup_receipt)?)
  let _ = checked(backup.extend(["scrub", "--config", config.display()]), xsh_env)?
  let first = json.read(scrub_receipt)?.require(ScrubReceipt)?
  let covered = first.snapshot_ids |> sort
  let expected = recorded |> sort
  fail f"the clean scrub did not cover every snapshot: ok={first.ok} ids={covered.join(",")}" unless first.ok and covered == expected
  print "SCRUB_DRILL_CLEAN_OK"

  interrupted_scrubs(work, repo, password, settings, backup, xsh_env)
  print "SCRUB_DRILL_INTERRUPTED_WITHDRAWS listing password kill receipt change"
  retention_failure_releases(work, settings, backup, xsh_env)
  print "SCRUB_DRILL_RETENTION_RELEASES"
  incomplete_backups_cost_no_complete_snapshot(work, settings, backup, xsh_env)
  print "SCRUB_DRILL_INCOMPLETE_KEEPS_COMPLETE unread deleted killed-between killed-before-receipt fewer-sources by-hand"
  missing_disk_fails(work, settings, backup, xsh_env)
  print "SCRUB_DRILL_MISSING_DISK_FAILS"
  scrub_waits_for_backup(work, repo, settings, backup, xsh_env)
  print "SCRUB_DRILL_WAITS_FOR_BACKUP"
  let _ = checked(backup.extend(["scrub", "--config", config.display()]), xsh_env)?

  let packs = packs_by_size(fp"{repo}/data")?
  let target = packs[-1]
  let size = fs.stat(target)?.size
  fail f"the largest pack {target} does not hold the shared data" unless size > 4MiB
  let original = bytes.read_at(target, size / 2, 1)?.byte_at(0) ?? -1
  fail f"cannot read the middle byte of {target}" when original < 0
  let _ = bytes.write_at(target, size / 2, bytes.from_ints([255 - original])?)?
  fail f"the pack {target} changed length" unless fs.stat(target)?.size == size
  let corrupt_digest = hash.sha256(target)?.hex()

  let _ = checked(rustic.extend(["check"]), rustic_env)?
  print "SCRUB_DRILL_STRUCTURAL_PASSES"
  let corrupt_scrub = attempt(backup.extend(["scrub", "--config", config.display()]), xsh_env)?
  fail f"backup scrub passed over corrupt data: {corrupt_scrub.stdout}" when corrupt_scrub.status.ok
  let second = json.read(scrub_receipt)?.require(ScrubReceipt)?
  fail f"the failed scrub left a successful receipt: ok={second.ok} failure={second.failure}" unless ! second.ok and second.failure != ""
  failing(rustic.extend(["check", "--read-data"]), rustic_env, "rustic check --read-data")
  failing(restic.extend(["check", "--read-data"]), restic_env, "restic check --read-data")
  print "SCRUB_DRILL_READ_DATA_FAILS rustic backup-scrub restic"
  for snapshot in shared_ids {
    failing(
      rustic.extend(["restore", snapshot, f"{work}/restore-{snapshot[..8]}"]),
      rustic_env,
      f"restore of {snapshot}",
    )
  }

  let _ = checked(rustic.extend(["restore", other_ids[0], f"{work}/restore-other"]), rustic_env)?
  let restored = fs.walk(fp"{work}/restore-other", gitignore: false, hidden: true)? |> where .name == "alone.bin"
  fail "the unshared snapshot restored no alone.bin" when restored.is_empty()
  fail "the restored alone.bin differs" unless restored[0].path.read_bytes()? == fp"{other}/alone.bin".read_bytes()?
  print "SCRUB_DRILL_RESTORE shared=failed unshared=ok"
  fail "the corrupt pack was not retained" unless target.exists() and hash.sha256(target)?.hex() == corrupt_digest
  print "SCRUB_DRILL_EVIDENCE_RETAINED"
  print "SCRUB_DRILL_OK"
}

proc packaged_rustic(store: Path) [fs, error] -> Result[Path, Error] {
  var best: Artifact? = null
  for entry in fs.children(store)? {
    let meta = fp"{entry.path}/artifact.json"
    continue unless meta.exists()
    let record = json.read(meta)?
    continue unless json.get(record, ["package_name"], null) == "rustic"
    let parts = json.get(record, ["package_id"])?.require(Str)?.split("-")
    let candidate: Artifact = Artifact(
      release: parts[-1] as Int,
      name: entry.name,
      payload: fp"{entry.path}/payload.tar.gz",
    )
    if best == null or candidate.release > best.release or (candidate.release == best.release and candidate.name > best.name) {
      best = candidate
    }
  }

  fail f"no rustic artifact in {store}; build it with make build PKGS=rustic" when best == null
  best.payload
}

proc host(root: Path, tools: Path) [fs, process, env, time, error] {
  fail f"{tools} needs xsh and core/" unless fp"{tools}/xsh".is_file() and fp"{tools}/core".is_dir()
  let restic = fp"{root}/.cache/restore-tools/restic_0.18.1_linux_amd64"
  fail f"{restic} is not restic 0.18.1" unless hash.sha256(restic)?.hex() == RESTIC_BIN_SHA256
  let store = env.path("LAPUTA_ARTIFACT_STORE", fallback: fp"{root}/.out/artifacts/x86_64/v2/sha256")?
  let unique = bytes.from_text(f"{process.current_pid()?}-{time.now()}").sha256().hex()[..10]
  let scratch = fp"{root}/.work/tmp/backup-scrub-{unique}"
  fail f"{scratch} already exists" when scratch.exists()
  let tool_dir = fp"{scratch}/tools"
  tool_dir.mkdir()
  let name = f"laputa-backup-scrub-{unique}"
  defer scratch.remove()
  defer {
    let _ = try run.capture --text --timeout=10s docker rm --force $name
  }
  let payload = packaged_rustic(store)?
  let unpacked = fp"{scratch}/payload"
  unpacked.mkdir()
  archive.extract(payload, unpacked, .Tar, compression: .Gzip, members: [p"usr/bin/rustic"])
  fp"{unpacked}/usr/bin/rustic".copy(to: fp"{tool_dir}/rustic")
  restic.copy(to: fp"{tool_dir}/restic")
  for tool in ["rustic", "restic"] {
    fp"{tool_dir}/{tool}".chmod(0o755)
  }

  let fstab = fp"{scratch}/fstab"
  fstab.write(GUEST_FSTAB)
  print f"rustic payload {payload}"
  let argv = [
    "docker",
    "run",
    "--rm",
    "--name",
    name,
    "--network",
    "none",
    "--user",
    "0:0",
    "--cap-drop",
    "ALL",
    "--read-only",
    "--pids-limit",
    "128",
    "--memory",
    "1g",
    "--cpus",
    "2",
    "--tmpfs",
    "/work:rw,exec,mode=0700,size=256m",
    "--tmpfs",
    "/run:rw,mode=0755",
    "--env",
    "TMPDIR=/work",
    "--mount",
    f"type=bind,src={root},dst=/laputa,readonly",
    "--mount",
    f"type=bind,src={tools.resolve()?},dst=/xsh,readonly",
    "--mount",
    f"type=bind,src={tool_dir},dst=/tools,readonly",
    "--mount",
    f"type=bind,src={fstab},dst=/etc/fstab,readonly",
    "--workdir",
    "/laputa",
    "--entrypoint",
    "/xsh/xsh",
    "xsh-test",
    "/laputa/tests/integration/backup_scrub_drill.xsh",
    "--",
    "--guest",
  ]
  let status = process.run(process.command_argv("docker", argv, timeout: 600s))?
  fail f"scrub drill failed with container exit {status.shell_code()?}" unless status.ok
}

proc main(...argv: List[Str]) [fs, process, env, time, error] -> Result[Unit, Error] {
  let parsed = cli.parse(
    argv,
    {
      guest: {form: "--guest", default: false},
      tools: {form: "--tools DIR", default: ""},
    },
    command: "backup_scrub_drill.xsh",
  )?
  let {guest, tools, ..} = parsed
  let root = process.script_path()?.resolve()?.parent().parent().parent()
  match try {
    if guest {
      guest_drill()?
    } else {
      host(root, if tools == "" { fp"{root}/.out/seed/x86_64" } else { fp"{tools}" })
    }
  } {
    Ok(_) => {}
    Err(problem) => {
      eprint f"backup_scrub_drill: {problem.message}"
      exit 1
    }
  }
}
