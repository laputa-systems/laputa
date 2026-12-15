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

const RESTIC_BIN_SHA256 = "01143daba61a1dc8afb0cb3d03ba83e6b118f55b6b146b27473a09efc3df13d6"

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

proc guest_drill() [fs, process, env, error] {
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
  config.write(
    json.encode(
      {
        format: "laputa-backup-config-1",
        repository: repo.display(),
        password_file: password.display(),
        sources: [data.display()],
        exclude_if_present: ".no-backup",
        retention: {keep_last: 3},
        rustic: "/tools/rustic",
      },
    )?,
  )
  let backup = ["/xsh/xsh", "/laputa/system/backup.xsh", "--"]
  let xsh_env: Map[Str] = {XSH_ROOT: "/xsh", XSH_MODULE_PATH: "/laputa"}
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
  let _ = checked(backup.extend(["scrub", "--config", config.display()]), xsh_env)?
  let first = json.read(scrub_receipt)?.require(ScrubReceipt)?
  let covered = first.snapshot_ids |> sort
  let expected = shared_ids.extend(other_ids) |> sort
  fail f"the clean scrub did not cover every snapshot: ok={first.ok} ids={covered.join(",")}" unless first.ok and covered == expected
  print "SCRUB_DRILL_CLEAN_OK"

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
  let failed_scrub = attempt(backup.extend(["scrub", "--config", config.display()]), xsh_env)?
  fail f"backup scrub passed over corrupt data: {failed_scrub.stdout}" when failed_scrub.status.ok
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
    "/work:rw,mode=0700,size=256m",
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
