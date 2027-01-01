##! Exercise catalog acquisitions through the updater's object transport over loopback.
use pm.distribution
use pm.package_catalog as catalog

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }

pure object(value: Str) -> distribution.StoredObject { {sha256: digest(value), size: value.byte_len()} }

pure row(key: Str, proof: Str) -> catalog.PackageRow {
  {
    name: "fixture", ver: "1", rel: "1", artifact_key: digest(key),
    recipe_sha256: digest("recipe"), executor_sha256: digest("executor"),
    proof_key: digest(f"proof-key-{key}"), proof_sha256: digest(f"proof-input-{key}"),
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest("same tar"),
    payload: object("fake package payload"), metadata: object("fake metadata"), proof: object(proof),
    dependency_keys: [], runtime_dependency_keys: [],
  }
}

proc fetch_all(origins: List[distribution.Origin], objects: List[distribution.StoredObject], cache: Path) -> Result[List[Str], Error] {
  var present: List[Str] = []
  for item in objects {
    let file = distribution.fetch_object(origins, item, cache)?
    catalog.verify_object(item, file)?
    present += [item.sha256]
  }
  present
}

test test_catalog_acquisition_over_updater_http [fs, process, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "package-download")?
  let store = root / "store"
  let mirror = root / "mirror"
  for dir in [store, mirror] {
    (dir / "v3/objects").mkdir(parents: true)?
    for value in ["fake package payload", "fake metadata", "first proof", "second proof"] {
      (dir / "v3/objects" / digest(value)).write(value)?
    }
  }
  let server_script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let first_server = spawn run $xsh $server_script -- $store ?
  defer {
    let _ = process.kill(first_server.pid, signal: "KILL")
    let _ = process.wait_any([first_server])
  }
  let second_server = spawn run $xsh $server_script -- $mirror ?
  defer {
    let _ = process.kill(second_server.pid, signal: "KILL")
    let _ = process.wait_any([second_server])
  }
  let first_url = fp"{store}.url"
  let second_url = fp"{mirror}.url"
  wait until first_url.exists() and second_url.exists() within 10s every 20ms
  let url = first_url.read_text()?
  let backup = second_url.read_text()?
  let origins: List[distribution.Origin] = [
    {heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"},
    {heads: f"{backup}/v3/heads/", objects: f"{backup}/v3/objects/"},
  ]
  let one = row("first", "first proof")
  let two = row("second", "second proof")
  let value: catalog.PackageCatalog = {format: catalog.format, target: "x86_64-linux-musl", packages: [one, two]}
  let cache = root / "cache"
  cache.mkdir()?
  let log = fp"{store}.log"
  let backup_log = fp"{mirror}.log"

  # The actual acquisition list must collapse repeated keys and shared objects.
  let cold = catalog.acquisition(value, [one.artifact_key, one.artifact_key], [])?
  assert cold == [one.payload, one.metadata, one.proof]
  let present = fetch_all(origins, cold, cache)?
  assert (cache / one.payload.sha256).read_text()? == "fake package payload"
  assert (cache / one.metadata.sha256).read_text()? == "fake metadata"
  assert (cache / one.proof.sha256).read_text()? == "first proof"
  assert log.read_lines()?.len() == 3
  assert backup_log.read_lines()?.len() == 0

  # A new artifact key reuses the unchanged payload and metadata, not its proof.
  let next = catalog.acquisition(value, [two.artifact_key], present)?
  assert next == [two.proof]
  let added = fetch_all(origins, next, cache)?
  assert (cache / two.proof.sha256).read_text()? == "second proof"
  assert log.read_lines()?.len() == 4
  let all_present = present + added
  assert catalog.acquisition(value, [one.artifact_key, two.artifact_key], all_present)? == []
  # Even if a caller asks the transport again, verified warm objects cause no GET.
  let _ = fetch_all(origins, [one.payload, one.metadata, one.proof, two.proof], cache)?
  assert log.read_lines()?.len() == 4
  assert backup_log.read_lines()?.len() == 0
  assert log.read_lines()? == [
    f"200 /v3/objects/{one.payload.sha256} ",
    f"200 /v3/objects/{one.metadata.sha256} ",
    f"200 /v3/objects/{one.proof.sha256} ",
    f"200 /v3/objects/{two.proof.sha256} ",
  ]

  # A same-length corrupt response is never admitted; the second origin can recover.
  let faults = fp"{store}.faults"
  faults.mkdir()?
  let fault = faults / one.payload.sha256
  let isolated = root / "isolated"
  isolated.mkdir()?
  fault.write("damage\n")?
  assert distribution.fetch_object([origins[0]], one.payload, isolated) is Err(_)
  assert ! (isolated / one.payload.sha256).exists()?
  assert ! (isolated / f"{one.payload.sha256}.part").exists()?
  fault.write("damage\n")?
  let recovered = distribution.fetch_object(origins, one.payload, isolated)?
  catalog.verify_object(one.payload, recovered)?
  assert recovered.read_text()? == "fake package payload"
  assert log.read_lines()?.len() == 6
  assert backup_log.read_lines()? == [f"200 /v3/objects/{one.payload.sha256} "]
}

test test_cancellation_stops_an_object_transfer [fs, process, net, time, error] { |ctx|
  test.timeout(ctx, 30s)
  let dir = test.temp_dir(ctx, name: "object-cancel")?
  let modules = path.absolute(p".")?
  let runner = ctx.xsh_bin
  let client = dir / "download.xsh"
  client.write(r"""
use pm.distribution

cli main(url: Str, directory: Path) {
  let origin = distribution.Origin(heads: url, objects: url)
  let expected = distribution.StoredObject(size: 4, sha256: b"test".sha256().hex())
  let _ = distribution.fetch_object([origin], expected, directory)?
}
""")?
  let done = dir / digest("test")
  let part = fp"{done}.part"
  for body in [false, true] {
    let listener = net.listen("127.0.0.1", 0)?
    defer listener.close()
    let url = f"http://127.0.0.1:{listener.port}/"
    let err = dir / "stderr"
    let child = spawn run XSH_MODULE_PATH=$modules $runner $client -- $url $dir 2> $err ?
    defer child.cancel(kill_after: 100ms)
    with connection = listener.accept(timeout: 5s)? {
      let _ = connection.recv(4096, timeout: 5s)?
      if body {
        connection.send(b"HTTP/1.1 200 OK\r\nContent-Length: 4\r\n\r\nte")
        wait until part.exists() and part.metadata()?.size == 2 within 5s every 10ms
      }
      process.kill(child.pid, signal: "TERM")?
      let stopped = process.wait_any([child])?
      assert stopped.status.exited_with(3), err.read_text()?
      assert "canceled" in err.read_text()?.lower(), err.read_text()?
      assert ! done.exists()?
      assert listener.accept(timeout: 100ms) is Err(_)
    }
  }
}
