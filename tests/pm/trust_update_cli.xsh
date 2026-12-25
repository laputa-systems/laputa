##! Trust command entrypoint, usage errors, and process-lifecycle tests.
##! Subprocess tests run trust.xsh in a child XSH with isolated environments.

use tests.pm.fixtures.tls_fixture

proc runner() -> Result[Path] {
  let configured = e"XSH_HOST" ?? ""
  return fp"{configured}" when configured != ""
  process.which("xsh")
}

proc module_root() [fs, env, error] -> Result[Path] {
  path.absolute(p".")
}

type TrustCliResult = {ok: Bool, code: Int, err: Str, out: Str}

proc trust_run(args: List[Str], err: Path, out: Path) -> Result[TrustCliResult, Error] {
  let xsh = runner()?
  let modules = module_root()?
  let command = process.command_argv(
    xsh,
    [xsh.display(), p"trust.xsh".display(), "--"].extend(args),
    modules,
    {XSH_MODULE_PATH: modules, XSH_HOST: xsh},
    stdout: out,
    stderr: err,
  )
  let status = process.run(command)?
  {ok: status.ok, code: status.exit_code()?, err: err.read_text()?, out: out.read_text()?}
}

test trust_cli_help_lists_commands [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "trust-help.err")
  let out = test.temp_path(ctx, name: "trust-help.out")
  let status = trust_run(["--help"], err, out)?
  assert status.ok
}

test trust_cli_rejects_unknown_command [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "trust-unknown.err")
  let out = test.temp_path(ctx, name: "trust-unknown.out")
  let status = trust_run(["frobnicate"], err, out)?
  assert ! status.ok
  assert "unknown trust command" in status.err
}

test trust_cli_update_requires_a_source [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "trust-no-source.err")
  let out = test.temp_path(ctx, name: "trust-no-source.out")
  let root = test.temp_dir(ctx, name: "trust-cli-no-source")?
  let status = trust_run(["update", "--root", root.display()], err, out)?
  assert ! status.ok
  assert "requires --from DIR or --url URL" in status.err
}

test trust_cli_rejects_conflicting_sources [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "trust-both-sources.err")
  let out = test.temp_path(ctx, name: "trust-both-sources.out")
  let root = test.temp_dir(ctx, name: "trust-cli-both-sources")?
  let status = trust_run(["update", "--from", "a", "--url", "https://example.invalid/r", "--root", root.display()], err, out)?
  assert ! status.ok
  assert "exactly one of --from and --url" in status.err
}

test trust_cli_status_reports_uninitialized_root [fs, process, env, error] { |ctx|
  let err = test.temp_path(ctx, name: "trust-status.err")
  let out = test.temp_path(ctx, name: "trust-status.out")
  let root = test.temp_dir(ctx, name: "trust-cli-status")?
  let status = trust_run(["status", "--root", root.display()], err, out)?
  assert status.ok
}
use trust.store as trust_store
use trust.update as trust_update

proc fixture(name: Str) -> Path {
  fp"tests/pm/fixtures/trust-update/{name}"
}

proc stage_system(ctx: TestContext, name: Str, key: Str) -> Result[Path, Error] {
  let root = test.temp_dir(ctx, name:)?
  let seed_bundle = fp"{root}/usr/share/laputa/trust/seed/ca-certificates.crt"
  let seed_policy = fp"{root}/usr/share/laputa/trust/seed/trust-policy"
  let key_path = fp"{root}/etc/laputa/trust-update-key"
  for parent in [seed_bundle.parent, key_path.parent, fp"{root}/etc/ssl/certs", fp"{root}/var/lib/xsh-pm/packages/ca-certificates"] {
    parent.mkdir()
  }

  seed_bundle.write(p"packages/ca-certificates/files/cacert.pem".read_bytes()?)
  seed_policy.write(p"packages/ca-certificates/files/trust-policy".read_bytes()?)
  key_path.write(fixture(f"keys/{key}.public.base64").read_text()?.trim().base64_decode()?)
  fp"{root}/etc/ssl/certs/ca-certificates.crt".symlink(to: p"../../../var/lib/laputa/trust/active/ca-certificates.crt")
  fp"{root}/etc/laputa/trust-policy".symlink(to: p"../../var/lib/laputa/trust/active/trust-policy")
  fp"{root}/etc/ssl/cert.pem".symlink(to: p"certs/ca-certificates.crt")
  root
}

proc stage_release(ctx: TestContext, name: Str, which: Str) -> Result[Path, Error] {
  let out = fp"{test.temp_dir(ctx, name:)?}/release"
  out.mkdir()
  for file in ["metadata", "metadata.sig", "ca-certificates.crt", "trust-policy"] {
    fp"{fixture(which)}/{file}".copy(to: fp"{out}/{file}")
  }

  out
}

proc active_bundle(root: Path) [fs, error] -> Result[Bytes, Error] {
  fp"{root}/var/lib/laputa/trust/active/ca-certificates.crt".read_bytes()
}

test trust_update_url_converges_with_from [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-update-url", "signing-key")?
  let bundle = fp"{root}/transport-bundle.pem"
  bundle.write(fixture("release-b/ca-certificates.crt").read_bytes()?)
  let server = tls_fixture.serve(ctx, "trust-update-url-server", "server-a.crt", "server-a.key", fixture("release-b"))?
  defer tls_fixture.stop(server)

  let url = f"https://127.0.0.1:{server.port}/"
  let out = test.temp_path(ctx, name: "trust-update-url.out")
  let err = test.temp_path(ctx, name: "trust-update-url.err")
  let xsh = runner()?
  let modules = module_root()?
  let fetch = process.command_argv(
    xsh,
    [xsh, fp"{modules}/trust.xsh", "--", "update", "--url", url, "--root", root],
    modules,
    {XSH_MODULE_PATH: modules, XSH_HOST: xsh, SSL_CERT_FILE: bundle},
    stdout: out,
    stderr: err,
  )
  let status = process.run(fetch)?
  assert status.ok, err.read_text()?
  assert trust_update.trust_status(root)?.generation == "2"
}

test trust_update_interrupted_download_leaves_no_store_mutation [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-update-trickle", "signing-key")?
  let bundle = fp"{root}/transport-bundle.pem"
  bundle.write(fixture("release-b/ca-certificates.crt").read_bytes()?)
  let server = tls_fixture.serve(ctx, "trust-update-trickle-server", "server-a.crt", "server-a.key", fixture("release-b"), drip: 2048, delay_ms: 100)?
  defer tls_fixture.stop(server)

  let xsh = runner()?
  let modules = module_root()?
  let url = f"https://127.0.0.1:{server.port}/"
  let child = spawn run XSH_MODULE_PATH=$modules XSH_HOST=$xsh SSL_CERT_FILE=$bundle $xsh trust.xsh -- update --url $url --root $root ?
  time.sleep(2s)
  process.kill(child.pid, signal: "KILL")
  let _ = wait [child]?

  assert ! fp"{root}/var/lib/laputa/trust/generations".exists()?
  assert ! fp"{root}/var/lib/laputa/trust/journal.json".exists()?

  let out = test.temp_path(ctx, name: "trust-update-resume.out")
  let err = test.temp_path(ctx, name: "trust-update-resume.err")
  let resume_command = process.command_argv(
    xsh,
    [xsh, fp"{modules}/trust.xsh", "--", "update", "--url", url, "--root", root],
    modules,
    {XSH_MODULE_PATH: modules, XSH_HOST: xsh, SSL_CERT_FILE: bundle},
    stdout: out,
    stderr: err,
  )
  let second_try = process.run(resume_command)?
  assert second_try.ok, err.read_text()?
  assert trust_update.trust_status(root)?.generation == "2"
}

proc assert_killed_update_recovers(ctx: TestContext, name: Str, delay_ms: Int) {
  let root = stage_system(ctx, name, "signing-key")?
  let source = stage_release(ctx, f"{name}-source", "release-b")?
  let xsh = runner()?
  let modules = module_root()?
  let child = spawn run XSH_MODULE_PATH=$modules XSH_HOST=$xsh $xsh trust.xsh -- update --from $source --root $root ?
  time.sleep(time.millis(delay_ms))
  process.kill(child.pid, signal: "KILL")
  let _ = wait [child]?

  let active = if let Ok(generation) = trust_store.trust_store_read_active(
    trust_store.trust_store_paths(root),
  ) {
    generation
  } else {
    "none"
  }
  if active == "none" {
    assert ! fp"{root}/var/lib/laputa/trust/generations/2".exists()?
  } else {
    assert active == "1" or active == "2"
    if active == "1" {
      assert active_bundle(root)? == fixture("release-a-stale/ca-certificates.crt").read_bytes()?
    } else {
      assert active_bundle(root)? == fixture("release-b/ca-certificates.crt").read_bytes()?
    }
  }

  let resumed = trust_update.trust_update_from_dir(root, source)?
  assert resumed.generation == "2"
  assert trust_store.trust_store_read_journal(trust_store.trust_store_paths(root))?.present == false
}

test trust_update_killed_mid_transaction_recovers_cleanly [fs, process, env, time, error] { |ctx|
  for delay_ms in [5, 15, 30, 60, 120, 250] {
    assert_killed_update_recovers(ctx, f"trust-update-kill-{delay_ms}", delay_ms)
  }
  for iteration in range(12) {
    assert_killed_update_recovers(ctx, f"trust-update-kill-point-5-{iteration}", 4 + iteration % 3)
  }
}

test trust_update_killed_while_writing_the_seed_generation_recovers [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-update-seed-cut", "signing-key")?
  let source = stage_release(ctx, "trust-update-seed-cut-source", "release-b")?
  let xsh = runner()?
  let modules = module_root()?
  let update = [f"{xsh}", "trust.xsh", "--", "update", "--from", f"{source}", "--root", f"{root}"]
  # Turn off XSH's prepared program cache, which the file-size limit below could cut instead.
  let overlay = {XSH_MODULE_PATH: modules, XSH_HOST: xsh, XSH_PREPARED_CACHE: "off"}
  # The file-size limit is one block less than the seed bundle needs, so the run dies inside its write.
  # POSIX sh counts 512-byte blocks, but macOS /bin/sh counts 1024-byte blocks.
  let block_bytes = if system.uname()?.sysname == "Darwin" { 1024 } else { 512 }
  let blocks = (trust_store.seed_bundle_path(root).metadata()?.size - 1) / block_bytes
  let err = test.temp_path(ctx, name: "trust-update-seed-cut.err")
  let cut = process.run(
    process.command_argv("sh", ["sh", "-c", f"ulimit -f {blocks}; exec \"$@\"", "sh", @update], modules, overlay,
      stdout: test.temp_path(ctx, name: "trust-update-seed-cut.out"), stderr: err),
  )?
  assert ! cut.ok
  let paths = trust_store.trust_store_paths(root)
  assert ! trust_store.trust_store_generation_dir(paths, "1").exists()?
  let torn = [entry.size for entry in fs.walk(paths.store, hidden: true)? if entry.name == trust_store.TRUST_BUNDLE_NAME]
  assert torn == [blocks * block_bytes], err.read_text()?

  assert trust_update.trust_update_from_dir(root, source)?.generation == "2"
  let left = [entry.name for entry in fs.children(paths.staging)?]
  assert left.is_empty(), left.join(" ")
}

test trust_generations_are_readable_by_every_user [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-update-modes", "signing-key")?
  let source = stage_release(ctx, "trust-update-modes-source", "release-b")?
  let _ = trust_update.trust_update_from_dir(root, source)?
  let paths = trust_store.trust_store_paths(root)
  for generation in ["1", "2"] {
    let dir = trust_store.trust_store_generation_dir(paths, generation)
    assert dir.metadata()?.mode % 0o1000 == 0o755, generation
    assert fp"{dir}/{trust_store.TRUST_BUNDLE_NAME}".metadata()?.mode % 0o1000 == 0o644, generation
  }
}

proc store_snapshot(root: Path) -> Result[Str, Error] {
  let entries = collect {
    for entry in fs.walk(fp"{root}/var/lib/laputa/trust", hidden: true)? {
      let rel = entry.path.strip_prefix(root)?
      yield f"{rel.display()} {entry.kind} {entry.size}"
    }
  }

  entries.join("\n")
}

test trust_update_changes_admissions_without_restarting_services [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-update-no-cutover", "signing-key")?
  let source = stage_release(ctx, "trust-update-no-cutover-source", "release-b")?
  let fake_path = test.temp_dir(ctx, name: "trust-update-no-cutover-path")?
  let sentinel = fp"{fake_path}/service-restarted"
  for name in ["xinit", "systemctl", "service"] {
    let launcher = fp"{fake_path}/{name}"
    launcher.write(bytes.from_text(f"#!/bin/sh\ntouch {sentinel}\n"), mode: 0o755)
  }
  let xsh = runner()?
  let modules = module_root()?
  let out = test.temp_path(ctx, name: "trust-update-no-cutover.out")
  let err = test.temp_path(ctx, name: "trust-update-no-cutover.err")
  let command = process.command_argv(
    xsh,
    [xsh, fp"{modules}/trust.xsh", "--", "update", "--from", source, "--root", root],
    modules,
    {PATH: fake_path, XSH_MODULE_PATH: modules, XSH_HOST: xsh},
    stdout: out,
    stderr: err,
  )
  let status = process.run(command)?
  assert status.ok, err.read_text()?
  assert ! sentinel.exists()?
  assert "restart TLS-caching services" in out.read_text()?
  assert trust_update.trust_status(root)?.generation == "2"
  assert active_bundle(root)? == fixture("release-b/ca-certificates.crt").read_bytes()?
}

test trust_cli_status_is_read_only_under_concurrency [fs, process, env, time, error] { |ctx|
  let root = stage_system(ctx, "trust-cli-status-race", "signing-key")?
  let source = stage_release(ctx, "trust-cli-status-race-source", "release-b")?
  let _ = trust_update.trust_update_from_dir(root, source)?

  fp"{root}/var/lib/laputa/trust/sentinel-keep".write("keep\n")
  fp"{root}/var/lib/laputa/trust/generations/2/sentinel-keep".write("keep\n")
  let before = store_snapshot(root)?

  let xsh = runner()?
  let modules = module_root()?
  let iodir = test.temp_dir(ctx, name: "trust-status-race-io")?
  let script = fp"{modules}/trust.xsh"
  var outputs = []
  var handles = []
  for index in range(8) {
    let err = fp"{iodir}/status-{index}.err"
    let out = fp"{iodir}/status-{index}.out"
    outputs += [out]
    handles += [spawn run XSH_MODULE_PATH=$modules XSH_HOST=$xsh $xsh $script -- status --root $root > $out 2> $err ?]
  }

  for _ in range(20) {
    let status = trust_update.trust_status(root)?
    assert status.generation == "2"
  }

  for handle in handles {
    let _ = process.wait_any([handle])?
  }

  for out in outputs {
    assert "generation 2" in out.read_text()?
  }

  assert store_snapshot(root)? == before
  assert fp"{root}/var/lib/laputa/trust/sentinel-keep".read_text()? == "keep\n"
  assert fp"{root}/var/lib/laputa/trust/generations/2/sentinel-keep".read_text()? == "keep\n"
  assert ! fp"{root}/var/lib/laputa/trust/.probe-target".exists()?
  assert trust_store.trust_store_read_active(trust_store.trust_store_paths(root))? == "2"
}
