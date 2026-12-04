#!/usr/bin/env python3
"""Prove that a backup data scrub detects corrupt retained pack bytes.

A disposable container builds a repository with a snapshot whose data is shared
by a second snapshot and a third snapshot that shares nothing, scrubs it with
`backup.xsh scrub`, then flips one byte in the middle of the pack holding the
shared data without changing its length. The structural `rustic check` must
still pass, while `backup.xsh scrub`, `rustic check --read-data` and the
independent restic 0.18.1 `check --read-data` must fail. Restoring a snapshot
that uses the shared data must fail and restoring the unshared snapshot must
succeed. The failed scrub must replace the earlier successful scrub receipt
with a failed one, and the corrupt pack must remain for inspection.
"""

import argparse
import hashlib
import json
import os
import pathlib
import shutil
import subprocess
import sys
import tarfile
import uuid

ROOT = pathlib.Path(__file__).resolve().parents[2]
RESTIC = ROOT / ".cache/restore-tools/restic_0.18.1_linux_amd64"
RESTIC_BIN_SHA256 = "01143daba61a1dc8afb0cb3d03ba83e6b118f55b6b146b27473a09efc3df13d6"
WORK = pathlib.Path("/work")


def run(argv, env=None, check=True):
    result = subprocess.run(argv, env=env, capture_output=True, text=True, timeout=300)
    if check and result.returncode != 0:
        raise AssertionError(f"{argv} failed with {result.returncode}: {result.stderr[-2000:]}")
    return result


def guest():
    assert os.getuid() == 0
    repo, keys, data, other = WORK / "repo", WORK / "keys", WORK / "data", WORK / "other"
    for path in (keys, data / "shared", data / "unique", other):
        path.mkdir(parents=True)
    (keys / "password").write_text("scrub drill password\n")
    (keys / "password").chmod(0o600)
    (data / "shared/large.bin").write_bytes(os.urandom(4 * 1024 * 1024))
    (data / "unique/first.txt").write_text("first\n")
    (other / "alone.bin").write_bytes(os.urandom(256 * 1024))
    config = WORK / "backup.json"
    config.write_text(json.dumps({
        "format": "laputa-backup-config-1", "repository": str(repo),
        "password_file": str(keys / "password"), "sources": [str(data)],
        "exclude_if_present": ".no-backup", "retention": {"keep_last": 3}, "rustic": "/tools/rustic",
    }))
    backup = ["/xsh/xsh", "/laputa/system/backup.xsh", "--"]
    xsh_env = dict(os.environ, XSH_ROOT="/xsh", XSH_MODULE_PATH="/laputa")
    rustic_env = dict(os.environ, RUSTIC_REPOSITORY=str(repo), RUSTIC_PASSWORD_FILE=str(keys / "password"),
                      RUSTIC_NO_CACHE="true", HOME=str(WORK))
    restic_env = dict(os.environ, RESTIC_REPOSITORY=str(repo), RESTIC_PASSWORD_FILE=str(keys / "password"),
                      RESTIC_CACHE_DIR=str(WORK / "restic-cache"), HOME=str(WORK))
    rustic = ["/tools/rustic", "--no-cache"]
    restic = ["/tools/restic", "--no-cache"]

    run([*backup, "init", "--config", str(config)], xsh_env)
    run([*rustic, "backup", str(data)], rustic_env)
    (data / "unique/second.txt").write_text("second\n")
    run([*rustic, "backup", str(data)], rustic_env)
    run([*rustic, "backup", str(other)], rustic_env)
    snapshots = json.loads(run([*rustic, "snapshots", "--json"], rustic_env).stdout)
    by_path = {}
    pending = [snapshots]
    while pending:
        value = pending.pop()
        if isinstance(value, dict) and "id" in value and "paths" in value:
            by_path.setdefault(value["paths"][0], []).append(value["id"])
        elif isinstance(value, dict):
            pending.extend(value.values())
        elif isinstance(value, list):
            pending.extend(value)
    shared_ids, other_ids = by_path[str(data)], by_path[str(other)]
    assert len(shared_ids) == 2 and len(other_ids) == 1, by_path

    scrub_receipt = repo / "laputa-backup-scrub.json"
    run([*backup, "scrub", "--config", str(config)], xsh_env)
    first = json.loads(scrub_receipt.read_text())
    assert first["ok"] and sorted(first["snapshot_ids"]) == sorted(shared_ids + other_ids), first
    print("SCRUB_DRILL_CLEAN_OK", flush=True)

    packs = sorted((path for path in (repo / "data").rglob("*") if path.is_file()), key=lambda path: path.stat().st_size)
    target = packs[-1]
    size = target.stat().st_size
    assert size > 4 * 1024 * 1024, f"the largest pack {target} does not hold the shared data"
    with open(target, "r+b") as handle:
        handle.seek(size // 2)
        byte = handle.read(1)
        handle.seek(size // 2)
        handle.write(bytes([byte[0] ^ 0xFF]))
    assert target.stat().st_size == size
    corrupt_digest = hashlib.sha256(target.read_bytes()).hexdigest()

    run([*rustic, "check"], rustic_env)
    print("SCRUB_DRILL_STRUCTURAL_PASSES", flush=True)
    failed_scrub = run([*backup, "scrub", "--config", str(config)], xsh_env, check=False)
    assert failed_scrub.returncode != 0, failed_scrub.stdout
    second = json.loads(scrub_receipt.read_text())
    assert second["ok"] is False and second["failure"], second
    assert run([*rustic, "check", "--read-data"], rustic_env, check=False).returncode != 0
    assert run([*restic, "check", "--read-data"], restic_env, check=False).returncode != 0
    print("SCRUB_DRILL_READ_DATA_FAILS rustic backup-scrub restic", flush=True)
    for snapshot in shared_ids:
        restored = run([*rustic, "restore", snapshot, str(WORK / f"restore-{snapshot[:8]}")], rustic_env, check=False)
        assert restored.returncode != 0, f"restore of {snapshot} succeeded over corrupt shared data"
    run([*rustic, "restore", other_ids[0], str(WORK / "restore-other")], rustic_env)
    assert next((WORK / "restore-other").rglob("alone.bin")).read_bytes() == (other / "alone.bin").read_bytes()
    print("SCRUB_DRILL_RESTORE shared=failed unshared=ok", flush=True)
    assert target.exists() and hashlib.sha256(target.read_bytes()).hexdigest() == corrupt_digest
    print("SCRUB_DRILL_EVIDENCE_RETAINED", flush=True)
    print("SCRUB_DRILL_OK", flush=True)


def packaged_rustic(store):
    candidates = []
    for entry in store.iterdir():
        meta = entry / "artifact.json"
        if meta.exists():
            record = json.loads(meta.read_text())
            if record.get("package_name") == "rustic":
                candidates.append((int(record["package_id"].rsplit("-", 1)[1]), entry.name, entry / "payload.tar.gz"))
    if not candidates:
        raise RuntimeError(f"no rustic artifact in {store}; build it with make build PKGS=rustic")
    return max(candidates)[2]


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--guest", action="store_true")
    parser.add_argument("--tools", type=pathlib.Path, default=ROOT / ".out/seed/x86_64")
    args = parser.parse_args()
    if args.guest:
        guest()
        return
    assert (args.tools / "xsh").is_file() and (args.tools / "core").is_dir(), args.tools
    assert hashlib.sha256(RESTIC.read_bytes()).hexdigest() == RESTIC_BIN_SHA256, f"{RESTIC} is not restic 0.18.1"
    store = pathlib.Path(os.environ.get("LAPUTA_ARTIFACT_STORE", ROOT / ".out/artifacts/x86_64/v2/sha256"))
    scratch = ROOT / ".work/tmp" / ("backup-scrub-" + uuid.uuid4().hex[:10])
    (scratch / "tools").mkdir(parents=True)
    name = "laputa-backup-scrub-" + uuid.uuid4().hex[:10]
    try:
        payload = packaged_rustic(store)
        with tarfile.open(payload) as archive:
            source = archive.extractfile("usr/bin/rustic")
            (scratch / "tools/rustic").write_bytes(source.read())
        shutil.copyfile(RESTIC, scratch / "tools/restic")
        for tool in ("rustic", "restic"):
            (scratch / "tools" / tool).chmod(0o755)
        print(f"rustic payload {payload}", flush=True)
        command = ["docker", "run", "--rm", "--name", name, "--network", "none", "--user", "0:0",
                   "--cap-drop", "ALL", "--read-only", "--pids-limit", "128", "--memory", "1g", "--cpus", "2",
                   "--tmpfs", "/work:rw,mode=0700,size=256m", "--tmpfs", "/run:rw,mode=0755",
                   "--env", "TMPDIR=/work", "--env", "PYTHONDONTWRITEBYTECODE=1",
                   "--mount", f"type=bind,src={ROOT},dst=/laputa,readonly",
                   "--mount", f"type=bind,src={args.tools.resolve()},dst=/xsh,readonly",
                   "--mount", f"type=bind,src={scratch / 'tools'},dst=/tools,readonly",
                   "--workdir", "/laputa", "--entrypoint", "python3", "xsh-test",
                   "/laputa/tests/integration/backup_scrub_drill.py", "--guest"]
        result = subprocess.run(command, timeout=600)
        if result.returncode != 0:
            raise SystemExit(f"scrub drill failed with container exit {result.returncode}")
    finally:
        subprocess.run(["docker", "rm", "--force", name], capture_output=True, timeout=10)
        shutil.rmtree(scratch)


if __name__ == "__main__":
    main()
