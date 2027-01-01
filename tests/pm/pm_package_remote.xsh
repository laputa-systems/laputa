use pm.distribution
use pm.package_catalog as catalog
use pm.package_head
use pm.package_remote
use pm.package_state
use pm.types
use pm.signed_head

pure digest(value: Str) -> Str { bytes.from_text(value).sha256().hex() }
pure object(value: Str) -> distribution.StoredObject { {size: value.byte_len(), sha256: digest(value)} }
pure seed(fill: Int) -> Result[Bytes, Error] { bytes.from_ints([fill for _ in range(32)]) }

pure example() -> catalog.PackageCatalog {
  let row: catalog.PackageRow = {
    name: "fixture", ver: "1", rel: "1", artifact_key: digest("key"),
    recipe_sha256: digest("recipe"), executor_sha256: digest("executor"),
    proof_key: digest("proof-key"), proof_sha256: digest("proof-input"),
    legacy_payload_sha256: digest("legacy"), tar_sha256: digest("tar"),
    payload: object("payload"), metadata: object("metadata"), proof: object("proof"),
    dependency_keys: [], runtime_dependency_keys: [],
  }
  {format: catalog.format, target: "x86_64-linux-musl", packages: [row]}
}

proc head(packed: package_head.PackedCatalog, serial: Int, root_seed: Bytes) -> Result[Bytes, Error] {
  let release = seed(2)?
  let statement = signed_head.sign_statement(distribution.repository, 1, signed_head.public_key(release)?, root_seed)?
  let label: signed_head.HeadLabel = {format: package_head.package_head_format, repository: distribution.repository, name: "packages", arch: "x86_64", epoch: 1, serial, issued_at: 1000, expires_at: 2000}
  signed_head.seal(statement, package_head.package_head_payload(label, packed.object)?, release)
}

proc oversized_catalog_head() -> Result[Bytes, Error] {
  let release = seed(2)?
  let statement = signed_head.sign_statement(distribution.repository, 1, signed_head.public_key(release)?, seed(1)?)?
  let payload = json.encode({format: package_head.package_head_format, repository: distribution.repository, name: "packages", arch: "x86_64", epoch: 1, serial: 1, issued_at: 1000, expires_at: 2000, catalog: {sha256: digest("oversized"), size: 256MiB + 1}})?
  signed_head.seal(statement, payload, release)
}

test signed_catalog_from_loopback_with_failover [fs, process, net, time, error] { |ctx|
  test.timeout(ctx, 60s)
  let root = test.temp_dir(ctx, name: "package-remote")?
  let first = root / "first"
  let second = root / "second"
  let destination = root / "destination"
  destination.mkdir()?
  let value = example()
  let packed = package_head.package_head_pack_catalog(value)?
  let first_head = head(packed, 1, seed(1)?)?
  let second_head = head(packed, 2, seed(1)?)?
  for directory in [first, second] {
    (directory / "v3/heads").mkdir(parents: true)?
    (directory / "v3/objects").mkdir(parents: true)?
    (directory / "v3/heads/packages-x86_64").write(first_head)?
    (directory / "v3/objects" / packed.object.sha256).write(packed.bytes)?
  }
  let script = path.absolute(p"tests/system/fixtures/static_store.xsh")?
  let xsh = ctx.xsh_bin
  let first_server = spawn run $xsh $script -- $first ?
  defer { let _ = process.kill(first_server.pid, signal: "KILL"); let _ = process.wait_any([first_server]) }
  let second_server = spawn run $xsh $script -- $second ?
  defer { let _ = process.kill(second_server.pid, signal: "KILL"); let _ = process.wait_any([second_server]) }
  let first_url = fp"{first}.url"
  let second_url = fp"{second}.url"
  wait until first_url.exists() and second_url.exists() within 10s every 20ms
  let url = first_url.read_text()?
  let backup = second_url.read_text()?
  let origins: List[distribution.Origin] = [
    {heads: f"{url}/v3/heads/", objects: f"{url}/v3/objects/"},
    {heads: f"{backup}/v3/heads/", objects: f"{backup}/v3/objects/"},
  ]
  let roots = [signed_head.public_key(seed(1)?)?]
  let state = root / "state"
  with dest = fs.open_root(destination)? {
    let initial = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert initial.catalog == value and initial.head.label.serial == 1
    assert initial.object_origins == origins
    assert (fs.children(destination)? |> count()) == 0
    let removed = root / "removed"
    removed.mkdir()?
    with unavailable = fs.open_root(removed)? {
      removed.remove()?
      let local_failure = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, unavailable)
      assert local_failure is Err(_)
      assert ! (local_failure is Err(package_remote.PackageRemoteError.Refused {..}))
    }
    assert package_remote.package_remote_read(origins, .Aarch64LinuxMusl, roots, state, 1500, dest) is Err(_)
    assert package_remote.package_remote_read(origins, .X86_64LinuxMusl, [signed_head.public_key(seed(9)?)?], state, 1500, dest) is Err(_)
    assert package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 2000, dest) is Err(_)
    assert package_remote.package_remote_read([], .X86_64LinuxMusl, roots, state, 1500, dest) is Err(_)
    let first_faults = fp"{first}.faults"
    first_faults.mkdir()?
    (first_faults / "packages-x86_64").write("damage\n")?
    let fallback = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert fallback.catalog == value and fallback.head.label.serial == 1
    let primary_log = fp"{first}.log"
    let before = primary_log.read_lines()?.len()
    (first_faults / "packages-x86_64").write("status 503\n")?
    let unavailable = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert unavailable.catalog == value
    assert unavailable.object_origins == [origins[1], origins[0]]
    assert primary_log.read_lines()?[before..] == ["503 /v3/heads/packages-x86_64 "]
    let second_faults = fp"{second}.faults"
    second_faults.mkdir()
    (second_faults / packed.object.sha256).write("damage\n")
    (first_faults / "packages-x86_64").write("status 404\n")
    let split = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert split.catalog == value
    assert primary_log.read_lines()?[before + 1..] == ["404 /v3/heads/packages-x86_64 ", f"200 /v3/objects/{packed.object.sha256} "]
    (first_faults / packed.object.sha256).write("damage\n")?
    let recovered = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert recovered.catalog == value
    (second / "v3/heads/packages-x86_64").write(second_head)?
    let newer = package_remote.package_remote_read([origins[1]], .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert newer.head.label.serial == 2
    assert package_remote.package_remote_read([origins[0]], .X86_64LinuxMusl, roots, state, 1500, dest) is Err(signed_head.HeadError.Older {..})
    let stale_first = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert stale_first.head.label.serial == 2
    (first / "v3/heads/packages-x86_64").write(bytes.zero(signed_head.head_limit + 1)?)?
    let oversized = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, state, 1500, dest)?
    assert oversized.head.label.serial == 2
    (first / "v3/heads/packages-x86_64").write(oversized_catalog_head()?)?
    let bounded = package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, root / "bounded-state", 1500, dest)?
    assert bounded.head.label.serial == 2
    assert [line for line in fp"{first}.log".read_lines()? if f"/v3/objects/{digest("oversized")}" in line].is_empty()
    let changed: catalog.PackageCatalog = {...value, packages: [{...value.packages[0], artifact_key: digest("new key")} ]}
    let changed_packed = package_head.package_head_pack_catalog(changed)?
    (first / "v3/heads/packages-x86_64").write(head(changed_packed, 2, seed(1)?)?)?
    (second / "v3/heads/packages-x86_64").write(first_head)?
    let changed_state = root / "changed-state"
    assert package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, changed_state, 1500, dest) is Err(signed_head.HeadError.Older {..})
    let accepted_file = package_state.package_state_path(changed_state, .X86_64LinuxMusl)?
    assert json.read(accepted_file)?.require_exact(signed_head.AcceptedHead)?.serial == 2
    assert package_remote.package_remote_read([origins[1]], .X86_64LinuxMusl, roots, changed_state, 1500, dest) is Err(signed_head.HeadError.Older {..})
    (first / "v3/heads/packages-x86_64").write(first_head)?
    (first / "v3/objects" / packed.object.sha256).write(bytes.zero(packed.object.size)?)?
    (second / "v3/objects" / packed.object.sha256).write(bytes.zero(packed.object.size)?)?
    assert package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, root / "corrupt-state", 1500, dest) is Err(package_remote.PackageRemoteError.Refused {..})
    (first / "v3/objects" / packed.object.sha256).remove()?
    (second / "v3/objects" / packed.object.sha256).remove()?
    assert package_remote.package_remote_read(origins, .X86_64LinuxMusl, roots, root / "corrupt-state", 1500, dest) is Err(_)
    assert (fs.children(destination)? |> count()) == 0
  }
}
