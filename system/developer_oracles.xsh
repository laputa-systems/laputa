##! Test-only oracle disk for the Developer guest drill: pinned input cache, pinned source builds, and a deterministic ext4 tree.

## Fixed mount point inside the Developer guest for the read-only oracle disk.
export const oracle_mount = p"/run/developer-oracles"

## Deterministic oracle image size.
export const oracle_image_size = 256MiB

## Deterministic ext4 label for the oracle image.
export const oracle_image_label = "LAPUTA_ORACLES"

const source_date_epoch = "1700000000"
const apk_prefixes: List[Path] = [p"usr", p"lib", p"etc", p"bin", p"sbin"]
const oracle_exec_dir = "usr/libexec/developer-oracles"

type OracleArtifact = {kind: Str, name: Str, url: Str, size: Int, sha256: Str}

## The checked-in lock path for the oracle inputs.
export pure oracle_lock_path(root: Path) -> Path {
  fp"{root}/guest/developer-oracles.lock"
}

## The content-addressed cache path of one locked input.
export pure oracle_cache_path(root: Path, sha256: Str) -> Path {
  fp"{root}/.cache/sources/sha256/{sha256}"
}

## The default required oracle image path for one checkout.
export pure oracle_disk_path(root: Path) -> Path {
  fp"{root}/.work/tmp/developer/oracles.ext4"
}

proc parse_lock(root: Path) [fs, error] -> Result[List[OracleArtifact], Error] {
  var artifacts: List[OracleArtifact] = []
  var names: Set[Str] = set.empty()
  var number = 0
  for raw in oracle_lock_path(root).lines()? {
    number += 1
    let line = raw.trim()
    continue when line == "" or line.starts_with("#")
    let fields = line.fields()
    guard fields.len() == 5 else {
      fail f"{oracle_lock_path(root)} line {number}: expected kind NAME URL SIZE SHA256"
    }
    let kind = fields[0]
    guard kind in ["apk", "build-apk", "source"] else {
      fail f"{oracle_lock_path(root)} line {number}: unknown artifact kind {kind}"
    }
    let name = fields[1]
    guard name != "" and name not in names else {
      fail f"{oracle_lock_path(root)} line {number}: duplicate or empty artifact name {name}"
    }
    let url = fields[2]
    guard url.starts_with("https://") else {
      fail f"{oracle_lock_path(root)} line {number}: artifact URL must use https"
    }
    let size = fields[3].parse_int_decimal()?
    guard size > 0 else {
      fail f"{oracle_lock_path(root)} line {number}: artifact size must be positive"
    }
    let sha256 = fields[4]
    guard rx"^[0-9a-f]{64}$".matches(sha256) else {
      fail f"{oracle_lock_path(root)} line {number}: artifact SHA-256 must be 64 lowercase hex digits"
    }
    names = names.add(name)
    artifacts += [OracleArtifact(kind:, name:, url:, size:, sha256:)]
  }
  guard !artifacts.is_empty() else { fail f"{oracle_lock_path(root)} has no artifacts" }
  artifacts
}

proc artifact_named(artifacts: List[OracleArtifact], name: Str) -> Result[OracleArtifact, Error] {
  for artifact in artifacts {
    return artifact when artifact.name == name
  }
  fail f"the oracle lock has no {name}"
}

proc artifact_matches(path: Path, artifact: OracleArtifact) [fs, error] -> Result[Bool, Error] {
  if !path.exists()? or !path.is_file()? {
    return Ok(false)
  }
  return Ok(path.metadata()?.size == artifact.size and hash.sha256(path)?.hex() == artifact.sha256)
}

proc verify_artifact(path: Path, artifact: OracleArtifact) [fs, error] -> Result[Unit, Error] {
  guard path.exists()? and path.is_file()? else {
    fail f"oracle input {artifact.name} is missing at {path}"
  }
  let actual_size = path.metadata()?.size
  guard actual_size == artifact.size else {
    fail f"oracle input {artifact.name} is {actual_size} bytes; the lock pins {artifact.size}"
  }
  let actual_sha256 = hash.sha256(path)?.hex()
  guard actual_sha256 == artifact.sha256 else {
    fail f"oracle input {artifact.name} has SHA-256 {actual_sha256}; the lock pins {artifact.sha256}"
  }
  Ok(())
}

## Download every missing locked input into the content-addressed source cache.
export proc oracle_fetch(root: Path) [fs, net, error] -> Result[Unit, Error] {
  let artifacts = parse_lock(root)?
  let cache = fp"{root}/.cache/sources/sha256"
  if !cache.exists()? {
    cache.mkdir(parents: true)?
  }
  let staging = fp"{root}/.work/tmp/developer-oracles-download"
  staging.remove()
  staging.mkdir(parents: true)?
  defer staging.remove()
  for artifact in artifacts {
    let dest = oracle_cache_path(root, artifact.sha256)
    continue when artifact_matches(dest, artifact)?
    let temporary = fp"{staging}/{artifact.name}"
    let _ = net.download({
      url: artifact.url,
      dest: temporary,
      atomic: true,
      overwrite: true,
      fail_status: true,
      connect_timeout: 15s,
      timeout: 600s,
      headers: [{name: "User-Agent", value: "laputa-developer-oracles"}],
    })?
    verify_artifact(temporary, artifact)?
    temporary.rename(to: dest, overwrite: true)?
  }
  Ok(())
}

proc require_cached(root: Path, artifact: OracleArtifact) [fs, error] -> Result[Path, Error] {
  let path = oracle_cache_path(root, artifact.sha256)
  guard path.exists()? else {
    fail f"oracle input {artifact.name} is not cached at {path}; run: xsh guest/developer-oracles.xsh -- fetch"
  }
  verify_artifact(path, artifact)?
  Ok(path)
}

proc run_logged(
  program: Path,
  argv: List[Str],
  cwd: Path,
  overlay: Record,
  log: Path,
  timeout: Duration,
) [fs, process, error] -> Result[Unit, Error] {
  log.parent().mkdir()
  let plan = process.command_argv(program, argv, cwd: cwd, env: overlay, stdout: log, stderr: log, stdout_append: true, stderr_append: true, timeout: timeout)
  let status = process.run(plan)?
  guard status.ok else {
    fail f"oracle build step failed ({status.shell_code()?}): {argv.join(" ")}; see {log}"
  }
  Ok(())
}

proc extract_apk(apk: Path, dest: Path, members: List[Path]) [fs, error] -> Result[Unit, Error] {
  archive.extract(apk, dest, .Tar, members:, collision: .Replace)?
  Ok(())
}

proc write_wrapper(path: Path, lines: List[Str]) [fs, error] -> Result[Unit, Error] {
  if !path.parent().exists()? {
    path.parent().mkdir(parents: true)?
  }
  path.remove()
  path.write(lines.join("\n") + "\n")?
  path.chmod(0o755)?
  Ok(())
}

proc make_dir(path: Path) [fs, error] -> Result[Unit, Error] {
  if !path.exists()? {
    path.mkdir(parents: true)?
  }
  path.chmod(0o755)?
  Ok(())
}

pure mount_text() -> Str {
  oracle_mount.display()
}

proc wrapper_lines(real: Str, perl = false) -> List[Str] {
  let mount = mount_text()
  let loader = f"{mount}/lib/ld-musl-x86_64.so.1"
  let library_path = if perl {
    f"{mount}/usr/lib/perl5/core_perl/CORE:{mount}/usr/lib:{mount}/lib"
  } else {
    f"{mount}/usr/lib:{mount}/lib"
  }
  let exec_line = f"exec {loader} --library-path {library_path} {mount}/{oracle_exec_dir}/{real} \"$@\""
  if perl {
    [
      "#!/bin/sh",
      f"PERL5LIB={mount}/usr/share/perl5/core_perl:{mount}/usr/lib/perl5/core_perl",
      "export PERL5LIB",
      exec_line,
    ]
  } else {
    ["#!/bin/sh", exec_line]
  }
}

proc extract_source(source: Path, dir: Path, log: Path) [fs, process, error] -> Result[Unit, Error] {
  dir.mkdir(parents: true)?
  let tar = process.which("tar")?
  let status = process.run(process.command_argv(tar, [tar.display(), "-xf", source.display(), "-C", dir.display(), "--strip-components=1", "--no-same-owner"], stdout: log, stderr: log, stdout_append: true, stderr_append: true))?
  guard status.ok else { fail f"could not unpack {source}; see {log}" }
  Ok(())
}

proc build_util_linux(root: Path, artifact: OracleArtifact, work: Path, tree: Path) [fs, process, error] -> Result[Unit, Error] {
  let source = require_cached(root, artifact)?
  let dir = fp"{work}/util-linux"
  extract_source(source, dir, fp"{work}/util-linux-extract.log")?
  let log = fp"{work}/util-linux.log"
  let overlay: Record = {
    LC_ALL: "C",
    TZ: "UTC",
    SOURCE_DATE_EPOCH: source_date_epoch,
    CFLAGS: f"-O2 -ffile-prefix-map={dir}=. -fdebug-prefix-map={dir}=.",
    LDFLAGS: "-Wl,--build-id=none",
  }
  let configure = fp"{dir}/configure"
  run_logged(
    configure,
    [
      "./configure",
      "--prefix=/usr",
      "--disable-nls",
      "--disable-shared",
      "--enable-static",
      "--without-python",
      "--without-udev",
      "--without-systemd",
      "--without-ncurses",
    ],
    dir,
    overlay,
    log,
    900s,
  )?
  let make = process.which("make")?
  run_logged(
    make,
    [make.display(), "-j2", "namei", "mountpoint", "lsipc", "lsmem", "lslocks"],
    dir,
    overlay,
    log,
    900s,
  )?
  let exec_dir = fp"{tree}/{oracle_exec_dir}"
  make_dir(exec_dir)?
  for name in ["namei", "mountpoint", "lsipc", "lsmem", "lslocks"] {
    fs.install(fp"{dir}/{name}", fp"{exec_dir}/{name}", 0o755, overwrite: true)?
  }
  make_dir(fp"{tree}/bin")?
  write_wrapper(fp"{tree}/bin/mountpoint", wrapper_lines("mountpoint"))?
  for name in ["namei", "lsipc", "lsmem", "lslocks"] {
    write_wrapper(fp"{tree}/usr/bin/{name}", wrapper_lines(name))?
  }
  Ok(())
}

proc build_tcpdump(root: Path, artifacts: List[OracleArtifact], work: Path, tree: Path) [fs, process, error] -> Result[Unit, Error] {
  let source = require_cached(root, artifact_named(artifacts, "tcpdump-4.99.6")?)?
  let dev = require_cached(root, artifact_named(artifacts, "libpcap-dev-1.10.7-r0")?)?
  let sysroot = fp"{work}/pcap-sysroot"
  extract_apk(dev, sysroot, apk_prefixes)?
  let dir = fp"{work}/tcpdump"
  let log = fp"{work}/tcpdump.log"
  extract_source(source, dir, fp"{work}/tcpdump-extract.log")?
  let overlay: Record = {
    LC_ALL: "C",
    TZ: "UTC",
    SOURCE_DATE_EPOCH: source_date_epoch,
    CFLAGS: f"-O2 -ffile-prefix-map={dir}=. -fdebug-prefix-map={dir}=.",
    CPPFLAGS: f"-I{sysroot}/usr/include",
    LDFLAGS: f"-L{sysroot}/usr/lib -Wl,--build-id=none",
  }
  let configure = fp"{dir}/configure"
  run_logged(configure, ["./configure", "--without-crypto", "--prefix=/usr"], dir, overlay, log, 900s)?
  let make = process.which("make")?
  run_logged(make, [make.display(), "-j2", "tcpdump"], dir, overlay, log, 900s)?
  let exec_dir = fp"{tree}/{oracle_exec_dir}"
  make_dir(exec_dir)?
  fs.install(fp"{dir}/tcpdump", fp"{exec_dir}/tcpdump", 0o755, overwrite: true)?
  write_wrapper(fp"{tree}/usr/bin/tcpdump", wrapper_lines("tcpdump"))?
  Ok(())
}

## Build the deterministic read-only oracle ext4 image from the lock and its cached inputs without network access.
export proc build_oracle_image(root: Path, output: Path) [fs, process, error] -> Result[Unit, Error] {
  let artifacts = parse_lock(root)?
  let work = fp"{root}/.work/tmp/developer-oracles"
  work.remove()
  work.mkdir(parents: true)?
  let tree = fp"{work}/tree"
  tree.mkdir()?

  for name in [
    "musl-1.2.6-r3",
    "zlib-1.4-r0",
    "libbz2-1.0.8-r6",
    "perl-5.42.3-r0",
    "dnsmasq-2.92_p2-r0",
    "dnsmasq-common-2.92_p2-r0",
    "libpcap-1.10.7-r0",
  ] {
    let artifact = artifact_named(artifacts, name)?
    extract_apk(require_cached(root, artifact)?, tree, apk_prefixes)?
  }

  let exec_dir = fp"{tree}/{oracle_exec_dir}"
  make_dir(exec_dir)?
  fs.install(fp"{tree}/usr/bin/perl", fp"{exec_dir}/perl", 0o755, overwrite: true)?
  write_wrapper(fp"{tree}/usr/bin/perl", wrapper_lines("perl", perl: true))?
  fs.install(fp"{tree}/usr/sbin/dnsmasq", fp"{exec_dir}/dnsmasq", 0o755, overwrite: true)?
  write_wrapper(fp"{tree}/usr/sbin/dnsmasq", wrapper_lines("dnsmasq"))?

  build_util_linux(root, artifact_named(artifacts, "util-linux-2.42.4")?, work, tree)?
  build_tcpdump(root, artifacts, work, tree)?

  output.parent().mkdir()
  atomically replace output as temporary {
    temporary.write(b"")
    temporary.truncate(oracle_image_size)
    let xsh = applet.current_exe()?
    let mkfs = fp"{root}/packages/laputa-fs/files/mkfs.ext4.xsh"
    let argv = [
      xsh.display(),
      mkfs.display(),
      "--",
      "-q",
      "-O",
      "^64bit,^metadata_csum",
      "-E",
      "no_copy_xattrs",
      "-L",
      oracle_image_label,
      "-d",
      tree.display(),
      temporary.display(),
    ]
    let status = process.run(process.command_argv(xsh, argv))?
    guard status.ok else { fail f"laputa-fs mkfs.ext4 failed for {output}" }
    fs.fsync(temporary)
    temporary.chmod(0o600)
  }
  Ok(())
}
