# Backups

R7 owns backup and restore for the maintained VM. The retained manual restore
drill in `tests/integration/restore_drill.xsh` is the primary proof: it backs up
`/etc /home /var`, removes the first repository key, restores a blank disk,
boots it, and checks identity, supervision, repository integrity, and the
re-backup difference. The scheduled path described here reuses the same
repository format, runner, and key material, but it does not replace that
manual drill.

## State ownership

- **Restored from the backup:** `/etc`, `/home`, and `/var`, including the
  OxiSH host key (`/etc/oxish/host_ed25519_key`), operator accounts and the
  `/etc/oxish/accounts` login keys, the applied
  first-boot record, service state, and logs. Restoring these files restores
  the machine's identity; it is not a clone. A clone requires a distinct host
  key and identity document. A restored host key must keep owner root and mode
  `0600`: `oxish-server` refuses a looser key, `oxish-hostkey` never replaces
  an existing key, and the restore drill hashes both OxiSH files before and
  after.
- **Reconstructed from the generation:** the kernel and `/usr`, which remain
  immutable generation content. A restore therefore needs the matching
  trusted image generation plus the repository.
- **On an installed disk, also** `/root`, `/opt`, `/srv`, `/mnt` and `/usr/local`, which
  [live in `/var/laputa-kept`](INSTALLER.md#files-saved-outside-the-state-trees). A disk mounted
  inside one of them isn't covered.
- **Not backed up:** files saved anywhere else, such as under `/usr`, and on a VM image those
  five folders. An update doesn't keep them either.
- **Excluded:** any directory carrying a `.no-backup` marker. The marker is a
  file name, not a path; the shipped configuration uses `.no-backup`.

## Scheduled job

`qemu-maintained` ships two generation inputs:

- `/etc/laputa/timers/jobs.d/backup.json` schedules
  `/usr/bin/xsh /usr/lib/laputa/backup.xsh run` as a calendar job at 03:47 UTC
  daily. `overlap` is `skip`, `missed` is `coalesce`, the run timeout is one
  hour, and two retries follow a failed attempt after five minutes.
- `/etc/laputa/backup.json` holds the runner configuration. The managed
  `/etc` is the state disk, so provision that copy with the rest of the static
  configuration.

The runner:

1. validates the configuration and lists the repository snapshots. A missing
   target, key, or repository fails before any service is stopped.
2. runs the configured quiesce hook.
3. runs `rustic backup --tag laputa-backup --exclude-if-present .no-backup /etc
   /home /var` and stops
   here with a failure if rustic [could not read everything](#files-that-cannot-be-read)
   or a [disk is not mounted](#disks-that-are-not-mounted).
4. runs `rustic check` over the repository and records the checked wall time.
5. forgets its [incomplete snapshots](#retention) and those past the newest 3
   complete ones, and runs `rustic prune`.
6. writes a receipt and runs the release hook.

A failed quiesce, backup, check, prune, receipt write, or release exits
nonzero. Ordinary caught failures attempt the release hook. A killed or crashed
runner can bypass that epilogue; the timer supervisor then restores the
services (see Quiescence). Quiescence runs only under the supervisor: start a
backup by hand with `xsh /usr/lib/laputa/timers.xsh run-now backup`, not by
running `backup.xsh run` yourself, which refuses to quiesce.

## Target and keys

The shipped configuration uses:

| Item | Path |
|---|---|
| Repository | `/mnt/backup/repo` |
| Password file | `/mnt/backup/keys/password` |
| Receipt | `/mnt/backup/repo/laputa-backup-receipt.json` |

The backup target must be mounted before the job fires; the runner does not
mount block devices. The password file and the repository must stay outside the
backup sources, and the loader refuses configurations where any of them
overlap. Tests use fixture passwords only.

The manual drill remains the authority for encryption-key recovery: it adds a
second password, exports the masterkey, removes the first key, proves the
removed password fails, and proves both the second key and the exported
masterkey recover access. `backup init` initializes a repository with the
configured single password for unattended operation; it does not replace that
ceremony, and an operator who needs recovery guarantees must run it.

## Retention

The policy is **keep the newest 3 complete snapshots** (`retention.keep_last`). The job
runs once a day, so the count is about three runs, not three guaranteed
calendar days: a missed or failed day is not backfilled. `keep-daily` was not
chosen because it would claim days for which no snapshot exists.

The count covers only the runner's own snapshots, which have the tag
`laputa-backup`. Save one by hand before a risky change with `rustic backup`,
without that tag, and the runner neither counts nor deletes it. Delete it
yourself when you no longer need it, because it keeps its data in the
repository. All the runner's snapshots count together, so after `sources` or the
host name changes, the older ones go one by one as before.

A snapshot counts as complete when the receipt of the last finished backup lists
it. A run that read everything first drops its own snapshots which that receipt
does not list. They come from runs that
[could not read everything](#files-that-cannot-be-read), missed a
[disk](#disks-that-are-not-mounted) or were killed, and
counting them would push out complete ones. Then it keeps the newest 3 of the
ones the receipt lists and the new one, forgets the others by their ids, runs
`rustic prune`, and verifies the result before it writes a receipt. A run killed
at any point in between costs no complete snapshot that the policy keeps.

Without a receipt, or with one that lists none of the snapshots in the
repository, the run only counts. If more than 3 older snapshots with the tag are
there, or the receipt cannot be read, it fails after saving its snapshot and
deletes nothing. Then look at the snapshots, delete the ones you don't need with
`rustic forget ID...` until at most 3 are left, move an unreadable receipt away,
and run the backup again.

Snapshots from before the runner set a tag count as its own while the receipt
lists them, so they go one by one too. An incomplete one from that time looks
like one saved by hand and stays. Delete it with `rustic forget ID`.

## Files that cannot be read

rustic saves a snapshot without a file or directory that it could not read,
only warns about it and exits with 0. The runner reads those warnings. When one
may mean a missing file, the run:

- keeps the new snapshot, which protects everything that could be read;
- deletes no older snapshot, writes no receipt, and still runs the release hook;
- exits nonzero and names up to five of the files, then counts the rest.

A warning the runner does not know counts as a missing file, and so does a
rustic that reports nothing at all. The [known ones](#warnings-of-rustic) are
listed below.

The receipt stays the one of the last finished run, so a restore still binds to
a complete snapshot. The scrub reads all data as usual, then records `ok: false`
because no finished run recorded the newer snapshots.

**Snapshots pile up until somebody acts.** Every attempt, retries included, adds
one, and none is deleted while a file stays unreadable. To end that:

1. Make the file readable, replace it, or delete it. To leave out its whole
   directory for good, put a `.no-backup` file there.
2. Run the backup again: `xsh /usr/lib/laputa/timers.xsh run-now backup`.

The first run that reads everything drops the incomplete snapshots and keeps the
newest 3 complete ones, itself included. The older two can still restore the
file: `rustic restore SNAPSHOT:/its/directory /somewhere/else`. Every further
run replaces one of them, so a file you deleted is gone after two more runs.

### Warnings of rustic

This is every warning that the packaged rustic 0.11.4 can print while it backs up
to a local repository. The list was made from the source of rustic, rustic_core
0.13.0, rustic_backend 0.7.0 and jiff 0.2.35. Read them again when rustic is
updated.

Harmless, because the snapshot has every file that is still there:

| Warning | Meaning |
|---|---|
| `ignoring error /PATH`, `Failed to get next entry`, `Failed to map Directory entry`, `Failed to open ReadSourceOpen`, each with "No such file or directory" | Something was deleted while rustic ran |
| `ignoring error obtaining xargs` with code 2 or 95 | The same, or a filesystem without extended attributes |
| `ignoring parent node … is no tree!` | A file has become a directory since the last backup |
| `failed to get system time zone`, `could not find zoneinfo` | No time zone data; rustic writes its dates in UTC |
| `found Unix timestamp`, `leap second occurrence` | Time zone data with dates that the library cannot hold |
| `couldn't get elapsed time from system time`, `ignoring Datetime error` | The clock was set back |
| `error getting user from uid`, `error getting group from gid` | `/etc/passwd` or `/etc/group` could not be read; the number is saved |
| `using no config file`, `Option profile-substitute-env` | rustic's own configuration names a missing profile |

These fail the run:

| Warning | Meaning |
|---|---|
| the four openings in the first row with any other cause, `Error while backing up` | A file or directory could not be read |
| `ignoring error obtaining xargs` with any other code | Extended attributes could not be read |
| `ignoring error reading parent snapshot`, `ignoring error when loading parent tree`, `missing blobs in index`, `Error reading snapshot` | An older snapshot is damaged |
| `error listing`, `Error while listing files`, `Failed to query metadata`, `Failed to convert file length` | The repository could not be read |
| `failed opening TZDIR`, `failed to cache time zone` and the like | Damaged time zone data. Harmless, but not to be expected |

rustic prints nothing about sockets, pipes and devices, which it saves as such,
or about slow disks. Warnings about a cache, hooks, metrics, remote repositories
and restores can't come up: the runner uses none of them.

## Disks that are not mounted

The machine [boots](BOOT.md#disks-in-etcfstab) even when a disk in `/etc/fstab`
can't be mounted. rustic then finds an empty directory and has nothing to warn
about. So the runner compares `/etc/fstab` with the mounted filesystems, before
and after rustic runs. A
missing one fails the run like a file that cannot be read, and the run names it:
the new snapshot stays, no older one is deleted, and the next run that finds
every disk drops the incomplete ones.

A line in `/etc/fstab` counts when its mount point is a source, lies inside one,
or holds one, as `/var` holds `/var/lib`. Links are followed, and for a bind
mount the directory it shows is checked as well. These do not count:

- a line with `noauto`. Use it for a disk that is often absent, such as a USB
  stick. `nofail` lines do count: with `nofail` the boot does not mention a
  missing disk, and the backup would miss its files.
- swap, and a mount point below a directory with a `.no-backup` file. The file
  must be there while the disk is missing, so put it in a directory above the
  mount point, or in the empty mount point itself. One that is only on the disk
  does not help, and rustic ignores one in a source itself.

To take a disk away for good, remove its line from `/etc/fstab`. Without an
`/etc/fstab` no disk is expected. If the file cannot be read, the run fails.

The runner can't notice a disk that is mounted without a line in `/etc/fstab`,
or another disk mounted in the same place.

## Quiescence

`/usr/lib/laputa/backup-quiesce.xsh stop SERVICE...` runs inside a supervised
attempt. It first writes a durable record
`/var/lib/laputa-timers/quiesce/JOB.json` (`laputa-quiesce-1`): the job, an
ownership token, the boot id, each service's prior desired state, and the
recovery bounds below. Only services whose desired state was `up` are
acquired; a service that was already down stays down and is never started. The
record is synced before the first stop. Each acquired service is then stopped
with `xinit stop --owner TOKEN`, and the hook waits for `desired=down`.

`start SERVICE...` (the release hook) and the supervisor's
`backup-quiesce.xsh reconcile JOB` do the same thing: for each acquired
service, read xinit's `SERVICE.control`. Only when it still names the token is
the stop handed back with `xinit start --if-owner TOKEN`; xinit checks the
owner and applies the start in one scanner pass
([control ownership](../xinit/docs/SUPERVISION.md#control-ownership)). A
service an operator stopped or started after acquisition, or one the attempt
never stopped, is left exactly as it is. A request queued in the inbox is waited
out before the owner is judged. The record is removed only after every acquired
service is released, and a repeat costs no transition. A release that fails
keeps the record.

If the backup job is lost (timeout, cancellation, SIGKILL, scheduler restart)
the supervisor settles the attempt's writer first and then releases the record
([Timers](TIMERS.md#writer-identity)).

The recovery bound is published in the `quiesce` command of
`profiles/qemu-maintained/etc/laputa/backup.json` and copied into the record:

| Flag | Shipped | Meaning |
|---|---|---|
| `--timeout-ms` | 30000 | Per service stop or start transition. |
| `--recover-timeout-ms` | 60000 | One release attempt, per service. |
| `--recover-retry-ms` | 30000 | Wait between the supervisor's release attempts. |
| `--recover-attempts` | 5 | Failed release attempts before the record is left for an operator. |

With these defaults and the two shipped services, a lost job is detected within
0.5 s, its writer is proven stopped within 4 s, and the release that follows
takes seconds when xinit answers and at most 60 s per service (120 s) when it
does not, so services are back within about 125 s in the worst first attempt. A release that keeps
failing is retried up to 5 times, 30 s apart, which bounds the whole recovery
at 4 + 5 x (120 + 30) = 754 s, after which the record is left in place and
logged as `quiesce-release-exhausted`.
The shipped hook timeouts (90 s and 130 s) stay above these bounds, which
`tests/system/backup.xsh` checks. Restarting the supervisor starts a fresh
attempt count. An operator can release by hand with
`xsh /usr/lib/laputa/backup-quiesce.xsh reconcile backup`.

This bounds writes to `/var/log`, `/var/lib/dhcpc`, and `/etc/resolv.conf`
during the snapshot.

The timer scheduler is not stopped: it is the backup job's parent, and its
durable state is replaced atomically. A quiesced snapshot can still contain
scheduler state from an adjacent pass; the restore proof checks identity and
the configured application boundary, not every volatile byte.

## Receipt and restore binding

The receipt is `laputa-backup-receipt-1`, written atomically beside the
repository:

```json
{
  "format": "laputa-backup-receipt-1",
  "created_wall_ms": 1767225600000,
  "snapshot_id": "<64 hex characters>",
  "sources": ["/etc", "/home", "/var"],
  "keep_last": 3,
  "kept_snapshot_ids": ["<newest retained id>", "..."],
  "check": {"ok": true, "wall_ms": 1767225600100}
}
```

A restore binds to the receipt rather than to "latest": it requires the receipt
format, a successful recorded check, the named snapshot in the repository, the
retained set to be no larger than the policy and present in the repository, and
the named snapshot to be inside that set. Only then does it run
`rustic restore <snapshot_id> <blank-disk>`.

## Data scrub

The receipt's `check` is `rustic check`: it validates repository structure,
indexes and blob membership, but reads no pack contents. The data scrub is a
separate job, `/etc/laputa/timers/jobs.d/backup-scrub.json`, which runs
`backup.xsh scrub` daily at 05:17 UTC, after the one-hour backup window and
without quiescing services. [One at a time](#one-operation-at-a-time) covers a
backup that is still running then. The scrub first replaces the scrub receipt with an
unfinished one (`ok: false`), then lists the snapshots, runs
`rustic check --read-data` over every retained pack, lists them again and
atomically writes `laputa-backup-scrub-1` beside the backup receipt as
`laputa-backup-scrub.json`:

```json
{"format": "laputa-backup-scrub-1", "created_wall_ms": 1767225600000, "ok": true, "snapshot_ids": ["..."], "failure": ""}
```

A missing password file or rustic, a failed listing or read, or a snapshot set
that changed during the scrub replaces the receipt with `ok: false` and the
failure text and exits nonzero. A killed scrub, or one that cannot write its
final receipt, leaves the unfinished receipt. An earlier success therefore stops
binding once a scrub starts. If the first receipt cannot be written, the scrub
reports that and stops before it uses the repository; the earlier receipt then
remains. When the receipt directory is missing, for example because the
repository is not mounted, the scrub creates nothing there and fails. A snapshot
that the backup receipt does not list also ends as `ok: false`, after the data
was read, because no finished backup vouches for it. A scrub covers only the snapshots it lists: once a backup
or retention prune changes that set, `backup_scrub_bind` reports the data as
unchecked until the next scrub. The scrub always reads all data; there is no
subset mode, so no partial run can claim completeness. It never prunes or
repairs, so a corrupt pack stays in place for inspection.

## One operation at a time

`run`, `scrub` and `init` each lock the repository directory before they use
the repository and hold it until they end (`init` first creates the directory), so a backup retry, a missed run or a
manual run cannot overlap a scrub. The lock covers one host. An operation that
finds the repository held logs `event=repository-wait` and waits up to 30
minutes, half of the shipped jobs' timeout. After that it exits nonzero with
`backup repository is busy`, and the job's own retries apply. A waiting backup
has not quiesced any service. A scrub that gives up logs
`event=scrub-finish outcome=busy` and, without the lock, replaces the scrub
receipt with a failed one that holds the same text. This can only withdraw a
success. A scrub that is killed while it waits has read nothing and leaves the
receipt as it was.

The kernel releases the lock when the holder ends, however it ends. Cancelling
the runner or its timer job also ends its rustic. If only the runner is killed
with SIGKILL, its rustic can outlive the lock; rustic itself tolerates such an
overlap by delaying pack deletion.

## Failure reporting

The runner never retries by itself. A nonzero exit becomes the timer job's
`last_outcome` and `last_exit_code`, and the failure counter advances. The job
definition's bounded retries are the only retries; a cancelled job starts
nothing and a running attempt is terminated. The guest proof observes the
failure in timer state, bounds it to the configured attempts, and shows that a
cancelled failing backup stops advancing its failure counter.

## Verification

- `tests/integration/backup_scrub_drill.xsh` builds a disposable repository in a
  container with shared and unshared snapshot data, scrubs it, then flips one
  byte in the pack holding the shared data without changing its length. The
  structural `rustic check` still passes; `backup.xsh scrub`,
  `rustic check --read-data` and restic 0.18.1 `check --read-data` fail, the
  scrub receipt becomes `ok: false`, restoring a snapshot that uses the shared
  data fails, the unshared snapshot restores, and the corrupt pack remains.
  Before that, a failed listing, a missing password file, a kill during the read,
  a changed snapshot set and a failed final receipt write each withdraw an
  earlier success, an unwritable first receipt stops the scrub before it uses the
  repository, a backup over its retention policy still runs its release hook,
  three backups of a file that the real rustic cannot read name it and delete no
  snapshot, the next backup after the file is deleted drops those three and keeps
  the complete ones, a backup killed while it prunes costs no complete one, a
  backup without a disk that the container's `/etc/fstab` lists names it, and
  a scrub that comes due during a backup waits, then succeeds once that backup is
  cancelled and its rustic is gone.
- `tests/system/backup.xsh` checks the shipped job and configuration, retention
  decisions, receipt decoding and binding, snapshot JSON shapes, which rustic
  warnings fail a backup, which missing disks fail one (with real mounts in a
  private namespace), path overlap,
  configuration rejection with the injected values, and that a held repository
  keeps out every action.
- `tests/integration/backup_schedule.xsh` runs on a rebuilt `qemu-maintained`
  bundle under KVM: a timer interval job invokes the shipped runner, the
  fixture application is stopped at the snapshot boundary, the repository is
  checked, pruning leaves exactly `keep_last` snapshots, a bounded failing
  backup is reported through timer state, and a second boot restores the
  receipt's snapshot onto a blank disk and verifies identity and the quiesced
  writer boundary.
- `tests/integration/backup_recovery.xsh` proves the recovery described under
  Quiescence on a rebuilt `qemu-maintained` bundle under KVM. Timer jobs run the
  shipped quiesce hook, with the shipped recovery flags read from
  `profiles/qemu-maintained/etc/laputa/backup.json`, over `logger` and `dhcp-eth0`
  plus `oxish`, which the test stops first, and then block as a backup does while
  rustic runs. Each job is lost a different way: its timeout expires, an operator
  cancels it, its leader is killed with SIGKILL, and the scheduler restarts. The
  drill requires, for every case, that the record names `logger` and `dhcp-eth0` as
  acquired and `oxish` as not, that both acquired services stand down under the
  attempt's token, that both are `desired=up state=running` again within the
  published bound (124.5 s here: 0.5 + 4 + 2 x 60), that `oxish` stays `desired=down`
  with its control file and state untouched, that the record is gone, that the
  scheduler logged exactly one `quiesce-released` and no `quiesce-release-exhausted`,
  and that two further `backup-quiesce.xsh reconcile JOB` runs print `released=false`
  and move no service. After the cancellation it also requires that no attempt or
  retry starts, though the job allows two retries. On 2026-11-14 it passed with
  exit 0; a subsequent independently reviewed rerun released in 3.9 s (timeout),
  4.3 s (cancel), 4.1 s (SIGKILL) and 3.5 s (scheduler restart). The timeout
  measurement starts at the host's run request plus the configured timeout,
  no later than the actual timeout deadline, so detection and cancellation are included.
  A fifth lost attempt verifies that an operator stop of `logger` after acquisition
  survives recovery while `dhcp-eth0` resumes; it completed in 3.1 s. Current rerun logs are in
  `.work/logs/resume-backup-recovery-final.log` in the guest-drills worktree.
  The drill uses a tap with no DHCP server and
  leaves `/usr` untouched: the jobs and a runner script live on the state disk.
- The same guest drill also kills supervised jobs after the record's fsync,
  the first and last stops, the first and last releases, and record retirement.
  It imports a copy of the installed helper whose complete bytes must match
  the shipped module. Each cut must restore acquired services without restarting
  untouched services, leave a previously stopped service alone, and make repeated
  reconciliation a no-op. A final case pauses the scanner, requires a failed
  bounded release to retain its record, resumes the scanner, and requires retry
  to complete within the fixture's declared policy. All twelve cases pass;
  evidence is in `.work/archive/backup-recovery-windows/recovery-windows-complete.log`.
- `tests/integration/backup_schedule.xsh` passed on the same date with exit 0 in 103 s
  (five scheduled runs, three snapshots kept, receipt-bound restore of the quiesced
  state). `tests/integration/timers_guest.xsh` passed in 91 s.
- `tests/integration/restore_drill.xsh` remains the primary manual restore
  proof, including the two-key and masterkey recovery checks.
