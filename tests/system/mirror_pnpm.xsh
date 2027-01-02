type Fake = {root: Path, bin: Path, output: Path}

type Manifest = {packageManager: Str}

type Ended = {ok: Bool, stdout: Str, stderr: Str}

const fake_pnpm = """#!/bin/sh
if [ "$1" = --version ]; then echo 9.9.9; exit; fi
printf '%s\n' "$*" >> "$PNPM_LOG"
"""

# A registry that serves $SERVED, whatever is asked, and an npm that installs a pnpm of its own.
proc fake(ctx: TestContext) [fs, process, error] -> Fake {
  let root = test.temp_dir(ctx, name: "mirror-pnpm")?
  let bin = root / "fakes"
  bin.mkdir()
  (bin / "curl").write("""#!/bin/sh
printf '%s\n' "$*" >> "$CURL_LOG"
while [ "$#" -gt 1 ]; do
  if [ "$1" = --output ]; then cp "$SERVED" "$2"; fi
  shift
done
""", mode: 0o755)
  (bin / "npm").write("""#!/bin/sh
while [ "$#" -gt 1 ]; do
  if [ "$1" = --prefix ]; then mkdir -p "$2/bin"; cp "$NPM_PNPM" "$2/bin/pnpm"; fi
  shift
done
""", mode: 0o755)
  (root / "package").mkdir()
  (root / "package/pnpm").write(fake_pnpm, mode: 0o755)
  let served = root / "served.tgz"
  run tar -czf $served -C $root package
  Fake(root:, bin:, output: root / "output")
}

proc offline(it: Fake, command: List[Str]) [process, env, error] -> Ended {
  let settings = {
    PATH: f"{it.bin}:{e"PATH"?}",
    SERVED: f"{it.root}/served.tgz",
    NPM_PNPM: f"{it.root}/package/pnpm",
    CURL_LOG: f"{it.root}/curl.log",
    PNPM_LOG: f"{it.root}/pnpm.log",
  }
  env (settings) {
    let out = run.capture --text @command
    Ended(ok: out.status.ok, stdout: out.stdout, stderr: out.stderr)
  }?
}

proc lock(it: Fake, sha512: Str) [fs, env, error] -> Path {
  let identity = system.uname()?
  let path = it.root / "pnpm.lock"
  path.write(f"version 9.9.9\narchive {identity.sysname}/{identity.machine} exe.fake {sha512}\n")
  path
}

proc fetch(it: Fake, pinned: Path) [process, env, error] -> Ended {
  offline(it, ["xsh", "infra/mirror/fetch_pnpm.xsh", "--", f"{pinned}", f"{it.output}"])
}

test mirror_frontend_never_runs_a_pnpm_that_the_lock_does_not_pin { |ctx|
  test.skip("needs make") when process.which("make") is Err(_)
  let it = fake(ctx)?
  let xsh = process.which("xsh")?
  let xsht = process.which("xsht")?
  let out = offline(it, ["make", "mirror-frontend", f"XSH={xsh}", f"XSHT={xsht}", f"PNPM_ROOT={it.output}"])
  assert ! out.ok, out.stdout
  assert ! (it.root / "pnpm.log").exists()?, (it.root / "pnpm.log").read_text() ?? ""
  assert "the lock pins" in out.stderr, out.stderr
}

test the_pinned_pnpm_is_installed_and_checked_again_on_reuse { |ctx|
  let it = fake(ctx)?
  let served = it.root / "served.tgz"
  let pinned = lock(it, hash.digest_file(served, "sha512")?.hex())?
  let first = fetch(it, pinned)
  assert first.ok, first.stderr
  assert (it.output / "bin/pnpm").read_text()? == fake_pnpm
  assert (it.root / "curl.log").read_lines()?.len() == 1

  (it.output / "bin/pnpm").write("tampered\n")
  assert fetch(it, pinned).ok
  assert (it.output / "bin/pnpm").read_text()? == fake_pnpm
  assert (it.root / "curl.log").read_lines()?.len() == 1

  (it.output / "exe.fake-9.9.9.tgz").write("tampered\n")
  assert fetch(it, pinned).ok
  assert (it.root / "curl.log").read_lines()?.len() == 2
}

test a_pnpm_with_another_digest_or_version_is_not_installed { |ctx|
  let it = fake(ctx)?
  let served = it.root / "served.tgz"
  let other = fetch(it, lock(it, hash.sha512(b"other").hex())?)
  assert ! other.ok
  assert "the lock pins" in other.stderr, other.stderr

  let pinned = lock(it, hash.digest_file(served, "sha512")?.hex())?
  pinned.write(pinned.read_text()?.replace("version 9.9.9", with: "version 9.9.8"))
  let stale = fetch(it, pinned)
  assert ! stale.ok
  assert "reports 9.9.9, not 9.9.8" in stale.stderr, stale.stderr
  assert ! (it.output / "bin/pnpm").exists()?
}

test the_lock_pins_the_version_that_package_json_names_for_every_host {
  let rows = [line.words() for line in p"infra/mirror/pnpm.lock".read_lines()?]
  let manifest = json.decode(p"mirror/package.json".read_text()?)?.require(Manifest)?
  assert manifest.packageManager == f"pnpm@{rows[0][1]}"
  assert [row[1] for row in rows if row[0] == "archive"] == ["Linux/x86_64", "Linux/aarch64", "Darwin/arm64"]
}
