##! Quiesced, checked, retained rustic backups with a restore-bound receipt.

## Version of one backup configuration file.
export const BACKUP_CONFIG_FORMAT = "laputa-backup-config-1"
## Version of one backup receipt.
export const BACKUP_RECEIPT_FORMAT = "laputa-backup-receipt-1"
## The generation-owned default configuration path.
export const BACKUP_CONFIG_PATH = p"/etc/laputa/backup.json"
## The disks that the boot mounts.
export const BACKUP_FSTAB = p"/etc/fstab"
## The volatile directory for tool output, with one directory for each repository.
export const BACKUP_RUN_DIR = p"/run/laputa-backup"
## The receipt file name stored beside a repository.
export const BACKUP_RECEIPT_NAME = "laputa-backup-receipt.json"
## Format tag for data scrub receipts.
export const BACKUP_SCRUB_FORMAT = "laputa-backup-scrub-1"
## File name of the data scrub receipt, beside the backup receipt.
export const BACKUP_SCRUB_RECEIPT_NAME = "laputa-backup-scrub.json"
## Maximum backup source paths.
export const BACKUP_MAX_SOURCES = 16
## Maximum hook argv length.
export const BACKUP_MAX_ARGV = 64
## Maximum retained snapshot count.
export const BACKUP_MAX_KEEP_LAST = 90
## Maximum hook timeout in milliseconds.
export const BACKUP_MAX_HOOK_TIMEOUT_MS = 3600000
## Default hook timeout in milliseconds.
export const BACKUP_DEFAULT_HOOK_TIMEOUT_MS = 60000
## The packaged rustic binary.
export const BACKUP_RUSTIC = "/usr/bin/rustic"

# Half of the shipped jobs' timeout, so a run or scrub that had to wait still has the other half for its work.
const BACKUP_LOCK_WAIT = 30m
const BACKUP_LOCK_POLL = 200ms

## The tag that tells the runner's snapshots from those that somebody else saved in the repository.
export const BACKUP_TAG = "laputa-backup"

const BACKUP_SNAPSHOT_ID_RE = rx"^[0-9a-f]{64}$"

# rustic saves a snapshot without what it could not read, says so only in warnings and exits with 0.
# These openings, with the cause below, mean that something was deleted while rustic ran.
const BACKUP_VANISHED = [
  "[WARN] ignoring error /",
  "[WARN] ignoring error: Error: Failed to get next entry from walk iterator. ",
  "[WARN] ignoring error: Error: Failed to map Directory entry to ReadSourceEntry. ",
  "[WARN] ignoring error: Error: Failed to open ReadSourceOpen at `",
]
const BACKUP_VANISHED_CAUSE_RE = rx"No such file or directory \(os error 2\)\)?$"
# rustic reads such a directory in full; it only cannot reuse the previous snapshot for it.
const BACKUP_BECAME_DIRECTORY_RE = rx"^\[WARN\] ignoring parent node .*: is no tree!$"
# The file is gone (2), or its filesystem has no extended attributes (95).
const BACKUP_NO_ATTRIBUTES_RE = rx"^\[WARN\] ignoring error obtaining xargs: Error getting xattrs for `.*`: `Os \{ code: (2|95), kind: [A-Za-z]+, message: [^`]+ \}`$"
# These openings tell nothing about a file: time zones, a clock that was set back, names of owners, rustic's own configuration.
# They come from the source of rustic 0.11.4 and its libraries. docs/BACKUP.md lists the others; read them again for a new version.
const BACKUP_NOT_ABOUT_FILES = [
  "[WARN] failed to get system time zone, falling back to `",
  "[WARN] could not find zoneinfo, concatenated tzdata or bundled time zone database",
  "[WARN] found Unix timestamp `",
  "[WARN] leap second occurrence `",
  "[WARN] couldn't get elapsed time from system time: ",
  "[WARN] ignoring Datetime error: ",
  "[WARN] error getting user from uid ",
  "[WARN] error getting group from gid ",
  "[WARN] using no config file, none of these exist: ",
  "[WARN] Option `profile-substitute-env` is given without any profiles to load! ",
]
const BACKUP_UNREAD_FILE_RE = rx"^\[WARN\] ignoring error: Error: Error while backing up `([^`]*)`"
const BACKUP_UNOPENED_FILE_RE = rx"^\[WARN\] ignoring error: Error: Failed to open ReadSourceOpen at `([^`]*)`"
const BACKUP_NAMED_PROBLEMS = 5
# fstab and mountinfo write these characters of a path in octal. The backslash comes last, or it could start another one.
const BACKUP_MOUNT_ESCAPES = [
  {code: "\\040", character: " "},
  {code: "\\011", character: "\t"},
  {code: "\\012", character: "\n"},
  {code: "\\043", character: "#"},
  {code: "\\134", character: "\\"},
]
const BACKUP_USAGE = """usage: backup [run|scrub|init] [--config PATH] [--help]

run   quiesce, back up, check the repository, prune to retention, write a receipt;
      a run that could not read everything fails and prunes nothing
scrub read every retained pack, write a scrub receipt that records the outcome
init  initialize the configured repository (operator key ceremony is separate)
"""

## A repository that another backup, scrub or init held for the whole wait.
export error BackupLockError = Busy(message: Str)

## One quiesce or release hook.
export type BackupHook = {command: List[Str], timeout_ms: Int}

## A validated backup configuration.
export type BackupConfig = {
  repository: Str,
  password_file: Str,
  receipt: Str,
  sources: List[Str],
  exclude_if_present: Str,
  keep_last: Int,
  quiesce: BackupHook?,
  release: BackupHook?,
  rustic: Str,
}

## The repository check recorded by a receipt.
export type BackupCheck = {ok: Bool, wall_ms: Int}

## The restore-bound outcome of one successful backup.
export type BackupReceipt = {
  format: Str,
  created_wall_ms: Int,
  snapshot_id: Str,
  sources: List[Str],
  keep_last: Int,
  kept_snapshot_ids: List[Str],
  check: BackupCheck,
}

## The outcome of one full read of every retained pack. A successful scrub covers exactly the listed snapshots.
export type BackupScrub = {format: Str, created_wall_ms: Int, ok: Bool, snapshot_ids: List[Str], failure: Str}

## What one invocation does to the repository.
export enum BackupAction { Run, Scrub, Init }

## One snapshot that rustic lists, and whether it has the runner's tag.
export type BackupFound = {id: Str, tagged: Bool}

## The ids of the runner's snapshots that stay after a good run, oldest first, and of those that go.
export type BackupRetention = {kept: List[Str], dropped: List[Str]}

type BackupSnapshot = {id: Str, problems: List[Str]}

## One line of fstab whose filesystem should be mounted.
export type ExpectedMount = {origin: Str, place: Str, bind: Bool}

type RusticOutput = {text: Str, log: Str}

type BackupOptions = {action: BackupAction, config: Str, help: Bool}

## Whether a value is a repository snapshot id.
export pure backup_snapshot_id_ok(value: Str) -> Bool {
  BACKUP_SNAPSHOT_ID_RE.matches(value)
}

## Trim trailing slashes from an absolute path.
export pure backup_normalize_path(value: Str) -> Str {
  var text = value.trim()
  while text.byte_len() > 1 and text.ends_with("/") {
    text = text[..text.byte_len() - 1]
  }
  text
}

## Whether a path is equal to or beneath a root.
export pure backup_path_under(candidate: Str, root: Str) -> Bool {
  candidate == root or candidate.starts_with(root + "/")
}

## Whether two paths contain one another.
export pure backup_paths_overlap(first: Str, second: Str) -> Bool {
  backup_path_under(first, second) or backup_path_under(second, first)
}

pure backup_absolute_path(value: Str, label: Str) -> Result[Str, Error] {
  let text = backup_normalize_path(value)
  guard text != "" else {
    return Err(error.failure(f"{label} is required"))
  }
  guard text.starts_with("/") else {
    return Err(error.failure(f"{label} must be an absolute path"))
  }
  guard text != "/" else {
    return Err(error.failure(f"{label} must not be the filesystem root"))
  }
  Ok(text)
}

pure backup_unknown_keys(value: Any, allowed: List[Str]) -> List[Str] {
  let record = value.require(Record) ?? {}
  [key for key in record.keys() if ! (key in allowed)]
}

pure backup_hook(value: Any, label: Str) -> Result[BackupHook?, Error] {
  return Ok(null) when value == null
  let unknown = backup_unknown_keys(value, ["command", "timeout_ms"])
  guard unknown.is_empty() else {
    return Err(error.failure(f"{label} has unknown keys: {unknown.join(",")}"))
  }
  let command = json.get(value, ["command"], []).require(List[Str])?
  guard ! command.is_empty() and command.len() <= BACKUP_MAX_ARGV else {
    return Err(error.failure(f"{label}.command must hold 1..{BACKUP_MAX_ARGV} arguments"))
  }
  guard command[0].starts_with("/") else {
    return Err(error.failure(f"{label}.command[0] must be an absolute path"))
  }
  let timeout_ms = json.get(value, ["timeout_ms"], BACKUP_DEFAULT_HOOK_TIMEOUT_MS).require(Int)?
  guard timeout_ms >= 1 and timeout_ms <= BACKUP_MAX_HOOK_TIMEOUT_MS else {
    return Err(error.failure(f"{label}.timeout_ms must be 1..{BACKUP_MAX_HOOK_TIMEOUT_MS}"))
  }
  Ok({command: command, timeout_ms: timeout_ms})
}

## Validate and decode one backup configuration.
export pure backup_config_from_json(value: Any) -> Result[BackupConfig, Error] {
  let unknown = backup_unknown_keys(
    value,
    ["format", "repository", "password_file", "receipt", "sources", "exclude_if_present", "retention", "quiesce", "release", "rustic"],
  )
  guard unknown.is_empty() else {
    return Err(error.failure(f"unknown keys: {unknown.join(",")}"))
  }
  let format = json.get(value, ["format"], "").require(Str)?
  guard format == BACKUP_CONFIG_FORMAT else {
    return Err(error.failure(f"format must be {BACKUP_CONFIG_FORMAT}"))
  }
  let repository = backup_absolute_path(json.get(value, ["repository"], "").require()?, "repository")?
  let password_file = backup_absolute_path(json.get(value, ["password_file"], "").require()?, "password_file")?
  let sources_value = json.get(value, ["sources"], []).require(List[Str])?
  guard ! sources_value.is_empty() and sources_value.len() <= BACKUP_MAX_SOURCES else {
    return Err(error.failure(f"sources must hold 1..{BACKUP_MAX_SOURCES} paths"))
  }
  var sources = []
  for source_value in sources_value {
    let source = backup_absolute_path(source_value, "sources[]")?
    guard ! (source in sources) else {
      return Err(error.failure(f"duplicate source {source}"))
    }
    guard ! backup_paths_overlap(repository, source) else {
      return Err(error.failure(f"repository {repository} overlaps source {source}"))
    }
    guard ! backup_path_under(password_file, source) else {
      return Err(error.failure(f"password_file {password_file} is inside source {source}"))
    }
    sources += [source]
  }
  let receipt_value = json.get(value, ["receipt"], "").require(Str)?
  let receipt = if receipt_value.trim() == "" {
    f"{repository}/{BACKUP_RECEIPT_NAME}"
  } else {
    backup_absolute_path(receipt_value, "receipt")?
  }
  for source in sources {
    guard ! backup_path_under(receipt, source) else {
      return Err(error.failure(f"receipt {receipt} is inside source {source}"))
    }
  }
  let exclude_if_present = json.get(value, ["exclude_if_present"], ".no-backup").require(Str)?
  guard exclude_if_present != "" and ! ("/" in exclude_if_present) else {
    return Err(error.failure("exclude_if_present must be a file name"))
  }
  let retention = json.get(value, ["retention"], null)
  guard retention != null else {
    return Err(error.failure("retention is required"))
  }
  let retention_unknown = backup_unknown_keys(retention, ["keep_last"])
  guard retention_unknown.is_empty() else {
    return Err(error.failure(f"unknown retention keys: {retention_unknown.join(",")}"))
  }
  let keep_last = json.get(retention, ["keep_last"], 0).require(Int)?
  guard keep_last >= 1 and keep_last <= BACKUP_MAX_KEEP_LAST else {
    return Err(error.failure(f"retention.keep_last must be 1..{BACKUP_MAX_KEEP_LAST}"))
  }
  let quiesce = backup_hook(json.get(value, ["quiesce"], null), "quiesce")?
  let release = backup_hook(json.get(value, ["release"], null), "release")?
  guard quiesce == null == (release == null) else {
    return Err(error.failure("quiesce and release must be configured together"))
  }
  let rustic = backup_absolute_path(json.get(value, ["rustic"], BACKUP_RUSTIC).require()?, "rustic")?
  Ok({
    repository: repository,
    password_file: password_file,
    receipt: receipt,
    sources: sources,
    exclude_if_present: exclude_if_present,
    keep_last: keep_last,
    quiesce: quiesce,
    release: release,
    rustic: rustic,
  })
}

## The snapshots in rustic's listing, grouped or not, in its order.
export pure backup_snapshots(value: Any) -> Result[List[BackupFound], Error] {
  var found: List[BackupFound] = []
  for entry in value.require(List[Any])? {
    let grouped = json.get(entry, ["snapshots"], null)
    for snapshot in if grouped == null { [entry] } else { grouped.require(List[Any])? } {
      let id = json.get(snapshot, ["id"], "").require(Str)?
      guard backup_snapshot_id_ok(id) else {
        return Err(error.failure("snapshot entry has an invalid id"))
      }
      guard ! (id in [known.id for known in found]) else {
        return Err(error.failure(f"duplicate snapshot id {id}"))
      }
      found += [{id, tagged: BACKUP_TAG in json.get(snapshot, ["tags"], []).require(List[Str])?}]
    }
  }
  found
}

## Build a checked receipt for one successful backup.
export pure backup_receipt_new(
  created_wall_ms: Int,
  snapshot_id: Str,
  sources: List[Str],
  keep_last: Int,
  kept_snapshot_ids: List[Str],
  check_wall_ms: Int,
) -> BackupReceipt {
  {
    format: BACKUP_RECEIPT_FORMAT,
    created_wall_ms: created_wall_ms,
    snapshot_id: snapshot_id,
    sources: sources,
    keep_last: keep_last,
    kept_snapshot_ids: kept_snapshot_ids,
    check: {ok: true, wall_ms: check_wall_ms},
  }
}

## Validate and decode one receipt.
export pure backup_receipt_from_json(value: Any) -> Result[BackupReceipt, Error] {
  let format = json.get(value, ["format"], "").require(Str)?
  guard format == BACKUP_RECEIPT_FORMAT else {
    return Err(error.failure(f"receipt format must be {BACKUP_RECEIPT_FORMAT}"))
  }
  let created_wall_ms = json.get(value, ["created_wall_ms"], 0).require(Int)?
  guard created_wall_ms > 0 else {
    return Err(error.failure("receipt created_wall_ms must be positive"))
  }
  let snapshot_id = json.get(value, ["snapshot_id"], "").require(Str)?
  guard backup_snapshot_id_ok(snapshot_id) else {
    return Err(error.failure("receipt snapshot_id is invalid"))
  }
  let sources = json.get(value, ["sources"], []).require(List[Str])?
  guard ! sources.is_empty() else {
    return Err(error.failure("receipt sources are empty"))
  }
  let keep_last = json.get(value, ["keep_last"], 0).require(Int)?
  guard keep_last >= 1 and keep_last <= BACKUP_MAX_KEEP_LAST else {
    return Err(error.failure("receipt keep_last is outside the supported range"))
  }
  let kept_snapshot_ids = json.get(value, ["kept_snapshot_ids"], []).require(List[Str])?
  for kept in kept_snapshot_ids {
    guard backup_snapshot_id_ok(kept) else {
      return Err(error.failure("receipt kept_snapshot_ids holds an invalid id"))
    }
  }
  let check_value = json.get(value, ["check"], null)
  guard check_value != null else {
    return Err(error.failure("receipt check is missing"))
  }
  let check_ok = json.get(check_value, ["ok"], false).require(Bool)?
  let check_wall_ms = json.get(check_value, ["wall_ms"], 0).require(Int)?
  guard check_wall_ms >= 0 else {
    return Err(error.failure("receipt check.wall_ms must not be negative"))
  }
  Ok({
    format: format,
    created_wall_ms: created_wall_ms,
    snapshot_id: snapshot_id,
    sources: sources,
    keep_last: keep_last,
    kept_snapshot_ids: kept_snapshot_ids,
    check: {ok: check_ok, wall_ms: check_wall_ms},
  })
}

## The scrub receipt path for a configuration: beside its backup receipt.
export pure backup_scrub_path(config: BackupConfig) -> Path {
  fp"{fp"{config.receipt}".parent()}/{BACKUP_SCRUB_RECEIPT_NAME}"
}

## Validate and decode one scrub receipt.
export pure backup_scrub_from_json(value: Any) -> Result[BackupScrub, Error] {
  let format = json.get(value, ["format"], "").require(Str)?
  guard format == BACKUP_SCRUB_FORMAT else {
    return Err(error.failure(f"scrub receipt format must be {BACKUP_SCRUB_FORMAT}"))
  }
  let created_wall_ms = json.get(value, ["created_wall_ms"], 0).require(Int)?
  guard created_wall_ms > 0 else {
    return Err(error.failure("scrub receipt created_wall_ms must be positive"))
  }
  let ok = json.get(value, ["ok"], false).require(Bool)?
  let snapshot_ids = json.get(value, ["snapshot_ids"], []).require(List[Str])?
  for id in snapshot_ids {
    guard backup_snapshot_id_ok(id) else {
      return Err(error.failure("scrub receipt snapshot_ids holds an invalid id"))
    }
  }
  let failure = json.get(value, ["failure"], "").require(Str)?
  guard ok == (failure == "") else {
    return Err(error.failure("scrub receipt must record a failure exactly when it did not succeed"))
  }
  Ok({format, created_wall_ms, ok, snapshot_ids, failure})
}

## Accept a scrub only as complete coverage of the snapshots a repository lists now.
export pure backup_scrub_bind(scrub: BackupScrub, available: List[Str]) -> Result[Unit, Error] {
  guard scrub.ok else {
    return Err(error.failure(f"the last scrub failed: {scrub.failure}"))
  }
  let scrubbed = scrub.snapshot_ids |> sort
  let listed = available |> sort
  guard scrubbed == listed else {
    return Err(error.failure("the repository changed after the last scrub; its data is unchecked"))
  }
  Ok()
}

## The runner's snapshots that no finished backup recorded: a backup that failed or was killed after saving them left them behind.
export pure backup_unfinished_snapshots(receipt: BackupReceipt?, listed: List[BackupFound]) -> List[Str] {
  let finished = receipt?.kept_snapshot_ids ?? []
  [found.id for found in listed if found.tagged and ! (found.id in finished)]
}

## Which snapshots stay after the complete new one SNAPSHOT_ID, when OLDER is what the repository held before it, oldest first.
## Incomplete ones go before anything is counted, so that they never push out complete ones. The runner's own snapshots are those
## with its tag and, from before it set one, those in the receipt. Any other is somebody else's, and is neither counted nor dropped.
## When no receipt tells which are complete, a pile above KEEP_LAST is an error, because counting could drop the complete ones.
export pure backup_retention(receipt: BackupReceipt?, older: List[BackupFound], snapshot_id: Str, keep_last: Int) -> Result[BackupRetention, Error] {
  let present = [found.id for found in older]
  var complete = [id for id in receipt?.kept_snapshot_ids ?? [] if id in present]
  var unfinished = backup_unfinished_snapshots(receipt, older)
  if complete.is_empty() {
    if unfinished.len() > keep_last {
      return Err(error.failure(f"no receipt tells which of the {unfinished.len()} older snapshots are complete, so none was deleted; delete all but {keep_last} of them with `rustic forget`"))
    }
    complete = unfinished
    unfinished = []
  }
  complete += [snapshot_id]
  let surplus = if complete.len() > keep_last { complete.len() - keep_last } else { 0 }
  Ok({kept: complete[surplus..], dropped: [@unfinished, @complete[..surplus]]})
}

pure backup_mount_field(field: Str) -> Str {
  var text = field
  for {code, character} in BACKUP_MOUNT_ESCAPES {
    text = text.replace(code, with: character)
  }
  text
}

## The filesystems that the boot mounts from FSTAB. `noauto` ones are not expected, and neither is swap.
export pure backup_expected_mounts(fstab: Str) -> List[ExpectedMount] {
  var expected: List[ExpectedMount] = []
  for line in fstab.lines() {
    let fields = line.split("#")[0].words()
    continue when fields.len() < 4 or fields[2] == "swap" or ! fields[1].starts_with("/")
    let options = fields[3].split(",")
    continue when "noauto" in options
    expected += [
      ExpectedMount(
        origin: backup_normalize_path(backup_mount_field(fields[0])),
        place: backup_normalize_path(backup_mount_field(fields[1])),
        bind: "bind" in options or "rbind" in options,
      ),
    ]
  }
  expected
}

## The mount points in the text of `/proc/self/mountinfo`.
export pure backup_mount_points(mountinfo: Str) -> List[Str] {
  [backup_mount_field(line.split(" ")[4]) for line in mountinfo.lines() if line != ""]
}

## Whether a filesystem mounted on PLACE holds something of SOURCE: PLACE is SOURCE or inside it, or above it with no other mount between.
export pure backup_mount_matters(place: Str, source: Str, mounted: List[Str]) -> Bool {
  return true when backup_path_under(place, source)
  return false unless backup_path_under(source, place)
  for point in mounted {
    return false when point != place and backup_path_under(point, place) and backup_path_under(source, point)
  }
  true
}

pure backup_harmless_warning(entry: Str) -> Bool {
  return true when BACKUP_BECAME_DIRECTORY_RE.matches(entry) or BACKUP_NO_ATTRIBUTES_RE.matches(entry)
  for opening in BACKUP_NOT_ABOUT_FILES {
    return true when entry.starts_with(opening)
  }
  return false unless BACKUP_VANISHED_CAUSE_RE.matches(entry)
  for opening in BACKUP_VANISHED {
    return true when entry.starts_with(opening)
  }
  false
}

## What a `rustic backup` log says besides progress and warnings known to be harmless. Anything else may mean a file that the snapshot lacks.
export pure backup_log_problems(log: Str) -> List[Str] {
  var entries = []
  var informed = false
  var continues = false
  for line in log.lines() {
    if line.starts_with("[INFO] ") {
      informed = true
      continues = false
    } else if continues and ! line.starts_with("[") {
      entries[entries.len() - 1] = f"{entries[-1]}\n{line}"
    } else if line.trim() != "" {
      entries += [line]
      continues = true
    }
  }
  return ["rustic reported nothing about the backup"] unless informed
  [entry for entry in entries if ! backup_harmless_warning(entry)]
}

## Bind a receipt to the snapshots a repository lists.
export pure backup_receipt_bind(receipt: BackupReceipt, available: List[Str]) -> Result[Unit, Error] {
  guard receipt.format == BACKUP_RECEIPT_FORMAT else {
    return Err(error.failure("receipt format is not current"))
  }
  guard receipt.check.ok else {
    return Err(error.failure("receipt records no successful repository check"))
  }
  guard backup_snapshot_id_ok(receipt.snapshot_id) else {
    return Err(error.failure("receipt snapshot_id is invalid"))
  }
  guard receipt.snapshot_id in available else {
    return Err(error.failure(f"receipt snapshot {receipt.snapshot_id} is absent from the repository"))
  }
  guard ! receipt.kept_snapshot_ids.is_empty() else {
    return Err(error.failure("receipt retains no snapshots"))
  }
  guard receipt.kept_snapshot_ids.len() <= receipt.keep_last else {
    return Err(error.failure("receipt retains more snapshots than its policy"))
  }
  guard receipt.snapshot_id in receipt.kept_snapshot_ids else {
    return Err(error.failure("receipt snapshot is not inside its retained set"))
  }
  for kept in receipt.kept_snapshot_ids {
    guard kept in available else {
      return Err(error.failure(f"retained snapshot {kept} is absent from the repository"))
    }
  }
  Ok()
}

pure backup_action_named(word: Str) -> Result[BackupAction, Str] {
  match word {
    "run" => Ok(.Run)
    "scrub" => Ok(.Scrub)
    "init" => Ok(.Init)
    else => Err(f"unexpected argument {word}")
  }
}

pure backup_options(argv: List[Str]) -> Result[BackupOptions, Str] {
  var options = BackupOptions(action: .Run, config: BACKUP_CONFIG_PATH.display(), help: false)
  var saw_action = false
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    index += 1
    if word == "--help" or word == "-h" or word == "help" {
      options.help = true
      continue
    }
    if word == "--config" {
      guard index < argv.len() else {
        return Err("--config requires a path")
      }
      let value = argv[index]
      index += 1
      guard value.starts_with("/") else {
        return Err("--config requires an absolute path")
      }
      options.config = value
      continue
    }
    return Err(f"unknown option {word}") when word.starts_with("-")
    return Err(f"unexpected argument {word}") when saw_action
    options.action = backup_action_named(word)?
    saw_action = true
  }
  Ok(options)
}

proc backup_log(line: Str) [io, error] {
  print $line
  io.flush_stdout()
}

pure backup_tail(text: Str, limit: Int) -> Str {
  if text.byte_len() <= limit {
    text
  } else {
    text[text.byte_len() - limit..]
  }
}

# PATH without links, also when its last parts do not exist.
proc backup_real_path(named: Str) -> Result[Str, Error] {
  var existing = fp"{named}"
  var rest = ""
  while ! existing.exists() {
    rest = f"/{existing.name()}{rest}"
    existing = existing.parent()
  }
  Ok(backup_normalize_path(f"{existing.resolve()?}{rest}"))
}

# Whether a marker file keeps PLACE, a directory inside SOURCE, out of the backup. rustic ignores a marker in SOURCE itself.
proc backup_marked(config: BackupConfig, source: Str, place: Str) -> Result[Bool, Error] {
  var directory = place
  while directory != source and backup_path_under(directory, source) {
    return Ok(true) when fp"{directory}/{config.exclude_if_present}".exists()
    directory = fp"{directory}".parent().display()
  }
  Ok(false)
}

# The mount points that fstab lists for the sources and that are not mounted. rustic finds an empty directory there and has nothing to warn about.
proc backup_missing_mounts(config: BackupConfig) -> Result[List[Str], Error] {
  let read = BACKUP_FSTAB.read_text()
  if let Err(problem) = read {
    return Ok([]) when problem is NotFound
    return Err(error.failure(f"cannot read {BACKUP_FSTAB}, so nobody knows which disks are missing: {problem.message}"))
  }
  let expected = backup_expected_mounts(read?)
  let mounted = backup_mount_points(p"/proc/self/mountinfo".read_text()?)
  var sources = [backup_real_path(source)? for source in config.sources]
  var missing = []
  var index = 0
  while index < sources.len() {
    let source = sources[index]
    index += 1
    for mount in expected {
      let place = backup_real_path(mount.place)?
      continue when ! backup_mount_matters(place, source, mounted) or backup_marked(config, source, place)
      missing += [place] unless place in mounted or place in missing
      if mount.bind {
        # A bind mount shows a directory from elsewhere, whose own disk can be the missing one.
        let origin = backup_real_path(mount.origin)?
        sources += [origin] unless origin in sources
      }
    }
  }
  Ok(missing)
}

# Each repository has its own directory, so its lock also keeps another run's rustic output out of this one.
proc backup_scratch(config: BackupConfig) -> Result[Path] {
  let scratch = fp"{BACKUP_RUN_DIR}/{bytes.from_text(config.repository).sha256().hex()[..16]}"
  scratch.mkdir()
  Ok(scratch)
}

proc backup_rustic(config: BackupConfig, args: List[Str], label: Str) -> Result[Str, Error] {
  Ok(backup_rustic_output(config, args, label)?.text)
}

proc backup_rustic_output(
  config: BackupConfig,
  args: List[Str],
  label: Str,
) -> Result[RusticOutput, Error] {
  let scratch = backup_scratch(config)?
  let home = fp"{scratch}/home"
  home.mkdir()
  let out = fp"{scratch}/rustic-{label}.out"
  let errors = fp"{scratch}/rustic-{label}.err"
  out.remove()
  errors.remove()
  let environment = {
    RUSTIC_REPOSITORY: config.repository,
    RUSTIC_PASSWORD_FILE: config.password_file,
    RUSTIC_NO_CACHE: "true",
    HOME: home.display(),
  }
  let status = process.run(process.command_argv(
    config.rustic,
    [config.rustic, "--no-cache", @args],
    cwd: p"/",
    env: environment,
    stdin: p"/dev/null",
    stdout: out,
    stderr: errors,
  ))?
  let errors_text = if errors.exists() { errors.read_text()? } else { "" }
  guard status.ok else {
    out.remove()
    errors.remove()
    return Err(error.failure(f"{label} failed: {backup_tail(errors_text, 2000)}"))
  }
  let text = if out.exists() { out.read_text()? } else { "" }
  out.remove()
  errors.remove()
  Ok({text, log: errors_text})
}

# Ungrouped, rustic lists the snapshots by their time.
proc backup_list_snapshots(config: BackupConfig, label: Str) -> Result[List[BackupFound], Error] {
  let text = backup_rustic(config, ["snapshots", "--json", "--group-by", ""], label)?
  match json.decode(text) {
    Ok(value) => backup_snapshots(value),
    Err(problem) => Err(error.failure(f"{label} output is not JSON: {problem.message}")),
  }
}

proc backup_run_hook(config: BackupConfig, hook: BackupHook?, label: Str) {
  guard let value = hook else {
    return
  }
  let scratch = backup_scratch(config)?
  let out = fp"{scratch}/hook-{label}.out"
  let errors = fp"{scratch}/hook-{label}.err"
  out.remove()
  errors.remove()
  let status = process.run(process.command_argv(
    value.command[0],
    value.command,
    cwd: p"/",
    stdin: p"/dev/null",
    stdout: out,
    stderr: errors,
    timeout: time.millis(value.timeout_ms),
  )) ?? {
    return Err(error.failure(f"{label} hook did not run: {.message}"))
  }
  let errors_text = if errors.exists() { errors.read_text()? } else { "" }
  out.remove()
  errors.remove()
  guard status.ok else {
    return Err(error.failure(f"{label} hook failed: {backup_tail(errors_text, 2000)}"))
  }
  backup_log(f"event=backup-hook name={label} outcome=ok")
  Ok()
}

proc backup_new_snapshot(config: BackupConfig, before: List[BackupFound]) -> Result[BackupSnapshot, Error] {
  # The level is set here so that no rustic configuration file can hide the warnings.
  let args = ["--log-level", "info", "backup", "--json", "--tag", BACKUP_TAG, "--exclude-if-present", config.exclude_if_present, @config.sources]
  let {text, log} = backup_rustic_output(config, args, "backup")?
  let problems = backup_log_problems(log)
  if let Ok(value) = json.decode(text) {
    let id = json.get(value, ["id"], "").require(Str) ?? ""
    return Ok({id, problems}) when backup_snapshot_id_ok(id)
  }

  let known = [found.id for found in before]
  for found in backup_list_snapshots(config, "snapshots-after-backup")? {
    return Ok({id: found.id, problems}) when found.tagged and ! (found.id in known)
  }
  Err(error.failure("backup produced no new snapshot"))
}

# The files directly in DIRECTORY that a snapshot lacks.
proc backup_files_left_out(config: BackupConfig, snapshot_id: Str, directory: Str) -> Result[List[Str], Error] {
  let text = backup_rustic(config, ["ls", "--json", f"{snapshot_id}:{directory}"], "ls")?
  let saved = json.decode(text)?.require(List[Str])?
  let files = fs.children(fp"{directory}")? |> where .kind == "file" |> sort-by .name
  Ok([entry.path.display() for entry in files if ! (entry.name in saved)])
}

# What one problem is about. After a failed read rustic names only the file's directory, so the snapshot has to tell which file it lacks.
proc backup_name_problem(config: BackupConfig, snapshot_id: Str, entry: Str) -> Result[List[Str], Error] {
  let cause = entry.split("caused by: ")[-1]
  if let [_, directory] = BACKUP_UNREAD_FILE_RE.captures(entry) {
    let files = backup_files_left_out(config, snapshot_id, directory) ?? []
    return Ok([f"a file in {directory}: {cause}"]) when files.is_empty()
    return Ok([f"{file}: {cause}" for file in files])
  }
  if let [_, file] = BACKUP_UNOPENED_FILE_RE.captures(entry) {
    return Ok([f"{file}: {cause}"])
  }
  Ok([entry.split("IO error for operation on ")[-1]])
}

# Say what an incomplete snapshot lacks: a few names, then a count.
proc backup_describe_incomplete(config: BackupConfig, snapshot: BackupSnapshot) -> Result[Str, Error] {
  var names = []
  var asked = []
  for entry in snapshot.problems {
    continue when entry in asked or names.len() >= BACKUP_NAMED_PROBLEMS
    asked += [entry]
    for name in backup_name_problem(config, snapshot.id, entry)? {
      names += [name] unless name in names or names.len() >= BACKUP_NAMED_PROBLEMS
    }
  }
  let unnamed = snapshot.problems.len() - names.len()
  names += [f"and up to {unnamed} more"] when unnamed > 0
  Ok(f"the backup is incomplete: snapshot {snapshot.id} lacks what rustic could not read, and no older snapshot was deleted\n{names.join("\n")}")
}

# `fail` leaves the enclosing proc, past any `try`; propagating this result does not.
pure backup_require(ok: Bool, message: Str) -> Result[Unit, Error] {
  if ok { Ok() } else { Err(error.failure(message)) }
}

# The receipt of the last finished backup. One that cannot be read is an error: without it no snapshot is known to be complete.
proc backup_last_receipt(config: BackupConfig) -> Result[BackupReceipt?, Error] {
  let file = fp"{config.receipt}"
  return Ok(null) unless file.exists()
  let read = try { backup_receipt_from_json(json.read(file)?)? }
  if let Err(problem) = read {
    return Err(error.failure(f"cannot read the last backup receipt {file}, so no snapshot is known to be complete: {problem.message}"))
  }
  read
}

proc backup_write_receipt(config: BackupConfig, receipt: BackupReceipt) {
  let file = fp"{config.receipt}"
  file.parent().mkdir()
  let body = json.encode(receipt)? + "\n"
  atomically replace file as next {
    next.write(body, mode: 0o600)
    fs.fsync(next)
  }
  fs.fsync(file.parent())
}

proc backup_write_scrub(config: BackupConfig, scrub: BackupScrub) {
  let file = backup_scrub_path(config)
  let written = try {
    let body = json.encode(scrub)? + "\n"
    atomically replace file as next {
      next.write(body, mode: 0o600)
      fs.fsync(next)
    }
    fs.fsync(file.parent())?
  }
  if let Err(problem) = written {
    fail f"cannot write the scrub receipt {file}: {problem.message}"
  }
}

# A missing receipt directory holds no earlier success, and creating it could
# write below an unmounted repository path.
proc backup_write_unsuccessful_scrub(config: BackupConfig, snapshot_ids: List[Str], failure: Str) {
  return unless backup_scrub_path(config).parent().exists()
  backup_write_scrub(config, {format: BACKUP_SCRUB_FORMAT, created_wall_ms: time.now(), ok: false, snapshot_ids, failure})
}

# Record why a scrub did not succeed and return that failure.
proc backup_fail_scrub(config: BackupConfig, snapshot_ids: List[Str], problem: Error) [fs, time, io, error] -> Result[Unit, Error] {
  let failure = if problem.message == "" { "scrub failed" } else { problem.message }
  let job = e"LAPUTA_TIMER_NAME" ?? ""
  let outcome = if problem is BackupLockError.Busy { "busy" } else { "failed" }
  backup_log(f"event=scrub-finish job={job} outcome={outcome}")
  if let Err(unwritten) = backup_write_unsuccessful_scrub(config, snapshot_ids, failure) {
    return Err(error.failure(f"{failure}; {unwritten.message}"))
  }
  Err(problem)
}

proc backup_scrub(config: BackupConfig) [fs, process, time, io, error] {
  let job = e"LAPUTA_TIMER_NAME" ?? ""
  backup_write_unsuccessful_scrub(config, [], "the scrub did not finish")
  var before: List[Str] = []
  let outcome = try {
    backup_require(fp"{config.password_file}".exists()?, f"backup password file is missing: {config.password_file}")
    backup_require(fp"{config.rustic}".exists()?, f"rustic is missing: {config.rustic}")
    let found = backup_list_snapshots(config, "snapshots-before-scrub")?
    before = [snapshot.id for snapshot in found]
    backup_scrub_path(config).parent().mkdir()
    backup_log(f"event=scrub-start job={job} repository={config.repository} snapshots={before.len()}")
    let _ = backup_rustic(config, ["check", "--read-data"], "scrub")?
    let after = [snapshot.id for snapshot in backup_list_snapshots(config, "snapshots-after-scrub")?]
    let listed_after = after |> sort
    let listed_before = before |> sort
    backup_require(listed_after == listed_before, "the repository changed during the scrub")
    let unfinished = backup_unfinished_snapshots(backup_last_receipt(config)?, found)
    backup_require(unfinished.is_empty(), f"all data is readable, but no finished backup recorded these snapshots, so they may lack files: {unfinished.join(" ")}")?
  }
  match outcome {
    Ok(_) => {
      backup_write_scrub(config, {format: BACKUP_SCRUB_FORMAT, created_wall_ms: time.now(), ok: true, snapshot_ids: before, failure: ""})
      backup_log(f"event=scrub-finish job={job} outcome=ok snapshots={before.len()}")
      Ok()
    }
    Err(problem) => backup_fail_scrub(config, before, problem)
  }
}

proc backup_init(config: BackupConfig) {
  let repository = fp"{config.repository}"
  let marker = fp"{repository}/config"
  if marker.exists() {
    backup_log(f"event=backup-init repository={config.repository} state=already-initialized")
    return
  }
  let text = backup_rustic(config, ["init"], "init")?
  backup_log(f"event=backup-init repository={config.repository} state=initialized bytes={text.byte_len()}")
  Ok()
}

proc backup_run(config: BackupConfig) [fs, process, time, io, error] {
  let attempt = e"LAPUTA_TIMER_ATTEMPT" ?? "0"
  let job = e"LAPUTA_TIMER_NAME" ?? ""
  guard fp"{config.password_file}".exists() else {
    return Err(error.failure(f"backup password file is missing: {config.password_file}"))
  }
  guard fp"{config.rustic}".exists() else {
    return Err(error.failure(f"rustic is missing: {config.rustic}"))
  }
  let before = backup_list_snapshots(config, "snapshots-before")?
  backup_log(f"event=backup-start job={job} attempt={attempt} repository={config.repository} snapshots={before.len()} keep_last={config.keep_last}")
  var release_needed = false
  let outcome = try {
    release_needed = config.release != null
    backup_run_hook(config, config.quiesce, "quiesce")
    let missing_before = backup_missing_mounts(config)
    let snapshot = backup_new_snapshot(config, before)?
    let snapshot_id = snapshot.id
    backup_log(f"event=backup-snapshot job={job} snapshot={snapshot_id} problems={snapshot.problems.len()}")
    if ! snapshot.problems.is_empty() {
      backup_require(false, backup_describe_incomplete(config, snapshot)?)
    }
    # Look twice: when a disk goes away while rustic runs, its files look deleted.
    var missing = missing_before?
    for place in backup_missing_mounts(config)? {
      missing += [place] unless place in missing
    }
    backup_require(missing.is_empty(), f"the backup is incomplete: snapshot {snapshot_id} lacks the files of a disk that {BACKUP_FSTAB} lists, and no older snapshot was deleted\n{[f"{place} is not mounted" for place in missing].join("\n")}")
    let _ = backup_rustic(config, ["check"], "check")?
    let checked_wall_ms = time.now()
    backup_log(f"event=backup-check job={job} outcome=ok")
    let {kept, dropped} = backup_retention(backup_last_receipt(config)?, before, snapshot_id, config.keep_last)?
    if ! dropped.is_empty() {
      let _ = backup_rustic(config, ["forget", @dropped], "forget")?
      backup_log(f"event=backup-forget job={job} snapshots={dropped.len()}")
    }
    let _ = backup_rustic(config, ["prune"], "prune")?
    let listed = [found.id for found in backup_list_snapshots(config, "snapshots-after-prune")?]
    for id in kept {
      backup_require(id in listed, f"retention pruned the snapshot {id}")
    }
    for id in dropped {
      backup_require(! (id in listed), f"retention left the snapshot {id} with keep_last={config.keep_last}")
    }
    backup_write_receipt(
      config,
      backup_receipt_new(time.now(), snapshot_id, config.sources, config.keep_last, kept, checked_wall_ms),
    )
    backup_log(f"event=backup-finish job={job} outcome=ok snapshot={snapshot_id} kept={kept.len()}")?
  }
  let release = if release_needed {
    backup_run_hook(config, config.release, "release")
  } else {
    Ok()
  }
  outcome?
  release?
  Ok()
}

proc backup_read_config(options: BackupOptions) -> Result[BackupConfig, Error] {
  let file = fp"{options.config}"
  guard file.exists() and file.is_file() else {
    return Err(error.failure(f"backup config is missing: {options.config}"))
  }
  backup_config_from_json(json.read(file)?)
}

# The lock is the repository directory's own, so every configuration that names the repository shares it. The kernel releases it when the holder dies.
proc backup_lock_repository(config: BackupConfig, wait_limit: Duration) [fs, time, io, error] -> Result[FsLock, Error] {
  let named = fp"{config.repository}"
  guard named.is_dir()? else {
    return Err(error.failure(f"backup repository is missing: {config.repository}"))
  }
  let repository = named.resolve()?
  let started = time.monotonic()?
  var announced = false
  loop {
    match fs.lock(repository, nonblocking: true) {
      Ok(lock) => return Ok(lock)
      Err(problem) => return Err(problem) unless problem is WouldBlock
    }
    if time.millis((time.monotonic()? - started) / 1000000) >= wait_limit {
      return Err(BackupLockError.Busy(f"backup repository is busy: {config.repository}"))
    }
    if ! announced {
      backup_log(f"event=repository-wait repository={config.repository}")
      announced = true
    }
    time.sleep(BACKUP_LOCK_POLL)
  }
}

## Do ACTION while holding the repository, after waiting at most WAIT_LIMIT for it.
export proc backup_action(config: BackupConfig, action: BackupAction, wait_limit: Duration) [fs, process, time, io, env, error] -> Result[Unit, Error] {
  if action == .Init { fp"{config.repository}".mkdir() }
  let locked = backup_lock_repository(config, wait_limit)
  if let Err(problem) = locked {
    return backup_fail_scrub(config, [], problem) when action == .Scrub
    return Err(problem)
  }
  let _held = locked?
  match action {
    Run => backup_run(config)
    Scrub => backup_scrub(config)
    Init => backup_init(config)
  }
}

## Run or initialize one configured backup.
export proc backup_main(...argv: List[Str]) [fs, process, time, io, env, error] -> Result[Unit, Error] {
  let parsed = backup_options(argv) ?? { |problem|
    eprint f"laputa-backup: {problem}"
    eprint $BACKUP_USAGE
    exit 2
  }
  if parsed.help {
    print $BACKUP_USAGE
    return
  }
  let config = backup_read_config(parsed)?
  backup_action(config, parsed.action, BACKUP_LOCK_WAIT)
}

## Entry point when this module runs as a script.
export proc main(...argv: List[Str]) [fs, process, time, io, env, error] -> Result[Unit, Error] {
  backup_main(@argv)
}
