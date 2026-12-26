##! Install the pinned pnpm for the mirror's frontend build: the native program from npm's `@pnpm/exe.*` archive for this host, checked against the SHA-512 in the lock before it is unpacked or run. Usage: xsh infra/mirror/fetch_pnpm.xsh -- LOCK OUTPUT_DIR
##!
##! The lock has a `version VERSION` line and one `archive HOST NAME SHA512` line per host, where HOST is `uname -s`/`uname -m`. The digests are npm's own `dist.integrity` values in hex. The `pnpm` package itself is not used: it is a wrapper that picks or downloads the native program, so its digest would not cover what runs.

const SHA512 = rx"^[0-9a-f]{128}$"

type Pin = {version: Str, name: Str, sha512: Str}

pure locked(text: Str, host: Str) -> Result[Pin] {
  let rows = [line.words() for line in text.lines()]
  let versions = [row[1] for row in rows if row.len() == 2 and row[0] == "version"]
  let archives = [row for row in rows if row.len() == 4 and row[0] == "archive" and row[1] == host]
  fail "the lock must name one pnpm version" when versions.len() != 1
  fail f"the lock pins no pnpm for {host}" when archives.len() != 1
  fail f"the lock has no SHA-512 for {host}" when ! SHA512.matches(archives[0][3])
  Pin(version: versions[0], name: archives[0][2], sha512: archives[0][3])
}

proc matches(archive: Path, pin: Pin) [fs, error] -> Bool {
  archive.exists()? and hash.digest_file(archive, "sha512")?.hex() == pin.sha512
}

proc download(archive: Path, pin: Pin) [fs, process, error] {
  let part = fp"{archive}.part"
  let url = f"https://registry.npmjs.org/@pnpm/{pin.name}/-/{archive.name()}"
  run curl --silent --show-error --fail --location --retry 3 --connect-timeout 10 --max-time 600 --proto "=https" --proto-redir "=https" --output $part $url
  if ! matches(part, pin)? {
    let found = hash.digest_file(part, "sha512")?.hex()
    part.unlink()
    fail f"{archive.name()} has SHA-512 {found}; the lock pins {pin.sha512}"
  }

  part.rename(to: archive, overwrite: true)
}

proc main(lock: Path, output: Path) [fs, process, env, error] {
  let identity = system.uname()?
  let pin = locked(lock.read_text()?, f"{identity.sysname}/{identity.machine}")?
  let bin = output / "bin"
  bin.mkdir()
  let archive = output / f"{pin.name}-{pin.version}.tgz"
  if ! matches(archive, pin)? {
    download(archive, pin)
  }

  let staged = fs.tempdir_in(output)?
  let unpacked = staged.host_path()?
  run tar -xzf $archive -C $unpacked package/pnpm
  let program = unpacked / "package/pnpm"
  let reported = (run.text $program --version)?.trim()
  fail f"the pinned pnpm reports {reported}, not {pin.version}" when reported != pin.version
  program.rename(to: bin / "pnpm", overwrite: true)
  print f"pnpm {pin.version} installed in {bin}"
}
