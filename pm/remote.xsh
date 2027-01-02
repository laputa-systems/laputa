##! PM remote operations and shared package-manager policy.
use repo_snapshot
use types
use util

## The package repository PM reads indexes and artifacts from and publishes to:
## XSH_PM_REPO, a `file://` tree or an HTTP(S) read-only repository.
## Empty means offline; there is no default remote.
export proc repo_url() [env] -> Str {
  (e"XSH_PM_REPO" ?? "").trim()
}

## Copies one repository object to `dest`; returns the failure text, or "" on success.
export proc try_fetch_repo_file(
  repo: Str,
  rel: Path,
  dest: Path,
  timeout = 1800s,
) [fs, net, error] -> Result[Str, Error] {
  util.download_file(util.repo_url_for(repo, rel)?, dest, timeout)?
}

## Publishes one immutable repository object. A file remote receives a temporary copy and no-replace rename;
## an existing object is accepted only when its exact bytes already match the requested source.
export proc upload_immutable_repo_file(
  repo: Str,
  rel: Path,
  source: Path,
) [fs, error] -> Result[Bool, Error] {
  guard util.is_file_url(repo) else {
    return Err(types.PmError.RemoteRepo("publication requires a file:// repository"))
  }

  let dest = util.repo_file_path(repo, rel)?

  dest.parent.mkdir()
  if dest.exists() {
    return false when dest.metadata()?.size == source.metadata()?.size and hash.sha256(dest)? == hash.sha256(source)?
    return Err(types.PmError.PackageConflict(f"immutable remote object {rel} already exists with different bytes"))
  }
  let parent = fs.open_root(dest.parent)?
  let staging = parent.tempdir(prefix: ".publish-")?
  let staging_path = staging.host_path()?
  defer staging_path.remove()
  let temporary = fp"{staging_path}/object"
  source.copy(to: temporary)
  match fs.rename_noreplace(temporary, dest) {
    Ok(_) => true
    Err(problem) => {
      return Err(problem) unless dest.exists()
      return false when dest.metadata()?.size == temporary.metadata()?.size and hash.sha256(dest)? == hash.sha256(temporary)?
      Err(types.PmError.PackageConflict(f"immutable remote object {rel} already exists with different bytes"))
    }
  }
}

## Exported PM declaration `load_remote_index_from`.
export proc load_remote_index_from(index_path: Path) [fs, error] -> Result[List[types.RemotePackage], Error] {
  if index_path.exists() {
    let rows: List[Record] = json.read(index_path)?.require()?
    return decode_remote_index(rows)
  }

  let empty = []
  empty
}

proc try_load_remote_index_from_repo(repo: Str, out: Path) -> Result[List[types.RemotePackage]] {
  if util.is_file_url(repo) {
    return load_remote_index_from(util.repo_file_path(repo, p"index.json")?)?
  }

  let response = net.request({
    method: "GET",
    url: util.repo_url_for(repo, p"index.json")?,
    headers: [{name: "Cache-Control", value: "no-cache"}, {name: "Pragma", value: "no-cache"}],
    pool: "pm",
    timeout: 15s,
    connect_timeout: 5s,
    max_body_bytes: 10485760,
  })?

  if response.status == 404 {
    out.mkdir()
    util.remote_index_cache_path(out).write("[]")
    let empty = []
    return empty
  }

  if response.status < 200 or response.status >= 300 {
    return Err(types.PmError.RemoteIndex(f"failed to fetch remote index: HTTP {response.status}"))
  }

  let body = response.body as Str
  let rows: List[Record] = json.decode(body)?.require()?
  let items = decode_remote_index(rows)?
  out.mkdir()
  util.remote_index_cache_path(out).write_atomic(body)
  items
}

proc fetch_snapshot_bytes(repo: Str, rel: Path, bound: Int, label: Str) -> Result[Bytes, Error] {
  if util.is_file_url(repo) {
    let source = util.repo_file_path(repo, rel)?
    guard source.exists() else {
      return Err(types.PmError.RemoteIndex(f"failed to fetch {label}: missing {source}"))
    }

    guard source.metadata()?.size <= bound else {
      return Err(types.PmError.RemoteIndex(f"failed to fetch {label}: {source} exceeds {bound} bytes"))
    }

    return source.read_bytes()?
  }

  let response = net.request({
    method: "GET",
    url: util.repo_url_for(repo, rel)?,
    headers: [{name: "Cache-Control", value: "no-cache"}, {name: "Pragma", value: "no-cache"}],
    pool: "pm",
    timeout: 15s,
    connect_timeout: 5s,
    max_body_bytes: bound,
  })?

  if response.status < 200 or response.status >= 300 {
    return Err(types.PmError.RemoteIndex(f"failed to fetch {label}: HTTP {response.status}"))
  }

  response.body
}

## Fetches the signed snapshot and the digest-named immutable index it binds,
## verifies the snapshot against the provisioned keys and the accepted floor,
## and caches the verified index bytes. Supports both network and file:// repositories
## when verification keys are configured. Any verification failure fails
## closed without falling back to unsigned content.
export proc load_verified_remote_index(
  repo: Str,
  out: Path,
  keys: List[Bytes],
  now_epoch_seconds: Int,
  state_dir: Str,
) [fs, net, time, error] -> Result[List[types.RemotePackage], Error] {
  guard state_dir.trim() != "" else {
    return Err(types.PmError.RemoteIndex("signed repository verification needs an accepted state directory; set XSH_PM_REPO_STATE_DIR"))
  }
  let metadata = fetch_snapshot_bytes(repo, util.remote_snapshot_rel(), 8192, f"repository snapshot {util.remote_snapshot_rel()}")?
  let signature = fetch_snapshot_bytes(repo, util.remote_snapshot_signature_rel(), 256, f"repository snapshot {util.remote_snapshot_signature_rel()}")?
  repo_snapshot.snapshot_verify_signature(metadata, signature, keys)
  let signed = repo_snapshot.snapshot_parse_metadata(metadata)?
  let index_rel = util.remote_signed_index_rel(signed.index_sha256)
  let index_bytes = fetch_snapshot_bytes(repo, index_rel, 10485760, f"signed repository index {index_rel}")?
  let state = repo_snapshot.snapshot_state_paths(fp"{state_dir}", repo)
  let accepted = repo_snapshot.snapshot_read_accepted(state)?
  let verified = repo_snapshot.snapshot_verify({
    metadata,
    signature,
    keys,
    index_bytes,
    accepted,
    now_epoch_seconds,
  })?

  let rows: List[Record] = json.decode(index_bytes as Str)?.require()?
  let items = decode_remote_index(rows)?
  repo_snapshot.snapshot_validate_index(items)
  repo_snapshot.snapshot_persist_accepted(state, verified)
  out.mkdir()
  util.remote_index_cache_path(out).write_atomic(index_bytes)

  items
}

## Exported PM declaration `load_remote_index_from_repo`.
export proc load_remote_index_from_repo(
  repo: Str,
  out: Path,
) [fs, net, time, error] -> Result[List[types.RemotePackage], Error] {
  return try_load_remote_index_from_repo(repo, out)? when util.is_file_url(repo)

  retry [1s, 2s, 4s, 15s, 60s] {
    try_load_remote_index_from_repo(repo, out)?
  }?
}

## Exported PM declaration `decode_remote_index`.
export proc decode_remote_index(rows: List[Record]) [error] -> Result[List[types.RemotePackage], Error] {
  var items = [decode_remote_package(row)? for row in rows]
  items
}

## Exported PM declaration `decode_remote_package`.
export proc decode_remote_package(row: Record) [error] -> Result[types.RemotePackage, Error] {
  var arch = "aarch64"
  let empty_dependencies = []
  let mkdeps_host = if "mkdeps_host" in row {
    row.get("mkdeps_host")?.require(List[Str])?
  } else {
    row.get("mkdeps")?.require(List[Str])?
  }

  let mkdeps_target = if "mkdeps_target" in row {
    row.get("mkdeps_target")?.require(List[Str])?
  } else if "target_build_deps" in row {
    row.get("target_build_deps")?.require(List[Str])?
  } else {
    empty_dependencies
  }

  if "arch" in row {
    let stored_arch: Str = row.get("arch")?.require()?
    arch = util.normalize_arch(stored_arch)
  }

  let sha256: Str = row.get("sha256")?.require()?
  let tarball: Str = row.get("tarball")?.require()?
  let size: Int = row.get("size")?.require()?
  let metapackage: Bool = row.get("metapackage")?.require()?

  if metapackage {
    if tarball != "" or sha256 != "" or size != 0 {
      return Err(types.PmError.PackageContract("remote metapackage must not declare an archive payload"))
    }
  } else if tarball.is_empty() != sha256.is_empty() {
    return Err(types.PmError.PackageContract("remote archive path and SHA-256 must be declared together"))
  }

  {
    arch,
    name: row.get("name")?.require()?,
    ver: row.get("ver")?.require()?,
    rel: row.get("rel")?.require()?,
    deps: row.get("deps")?.require()?,
    runtime_only_deps: if "runtime_only_deps" in row { row.get("runtime_only_deps")?.require()? } else { empty_dependencies },
    mkdeps_host,
    mkdeps_target,
    sha256,
    size,
    tarball,
    metadata: if "metadata" in row { row.get("metadata")?.require()? } else { "" },
    metadata_sha256: if "metadata_sha256" in row { row.get("metadata_sha256")?.require()? } else { "" },
    artifact_key: if "artifact_key" in row { row.get("artifact_key")?.require()? } else { "" },
    recipe_sha256: if "recipe_sha256" in row { row.get("recipe_sha256")?.require()? } else { "" },
    executor_sha256: if "executor_sha256" in row { row.get("executor_sha256")?.require()? } else { "" },
    proof_key: if "proof_key" in row { row.get("proof_key")?.require()? } else { "" },
    proof_sha256: if "proof_sha256" in row { row.get("proof_sha256")?.require()? } else { "" },
    proof: if "proof" in row { row.get("proof")?.require()? } else { "" },
    proof_receipt_sha256: if "proof_receipt_sha256" in row { row.get("proof_receipt_sha256")?.require()? } else { "" },
    source_sha256: row.get("source_sha256")?.require()?,
    metapackage,
  }
}

## Exported PM declaration `write_remote_index_cache`.
export proc write_remote_index_cache(out: Path, index: List[types.RemotePackage]) [fs, error] -> Result[Unit, Error] {
  out.mkdir()
  json.write(util.remote_index_cache_path(out), index)
}

## Exported PM declaration `write_remote_index_to_repo`.
export proc write_remote_index_to_repo(
  repo: Str,
  out: Path,
  index: List[types.RemotePackage],
) [fs, error] -> Result[Unit, Error] {
  guard util.is_file_url(repo) else {
    return Err(types.PmError.RemoteRepo("publication requires a file:// repository"))
  }
  write_remote_index_cache(out, index)
  let dest = util.repo_file_path(repo, p"index.json")?
  dest.parent.mkdir()
  atomically replace dest as temporary {
    util.remote_index_cache_path(out).copy(to: temporary, overwrite: true)
  }
}

## Exported PM declaration `upsert_remote_package`.
export proc upsert_remote_package(
  index: List[types.RemotePackage],
  entry: types.RemotePackage,
) [error] -> Result[List[types.RemotePackage], Error] {
  var replaced = false

  let updated = collect {
    for existing in index {
      if existing.arch == entry.arch and existing.name == entry.name {
        yield entry
        replaced = true
      } else {
        yield existing
      }
    }

    yield entry unless replaced
  }

  let sorted = updated |> sort-by .name
  sorted
}

pure legacy_snapshot_digest(value: types.RemotePackage) -> Str {
  var lines = [
    "format\tlaputa-legacy-remote-entry-1",
    f"arch\t{value.arch}",
    f"name\t{value.name}",
    f"ver\t{value.ver}",
    f"rel\t{value.rel}",
    f"sha256\t{value.sha256}",
    f"tarball\t{value.tarball}",
    f"metadata\t{value.metadata}",
    f"source-sha256\t{value.source_sha256}",
    f"metapackage\t{value.metapackage}",
  ]

  for dependency in value.deps |> sort {
    lines += [f"runtime\t{dependency}"]
  }

  for dependency in value.mkdeps_host |> sort {
    lines += [f"build-host\t{dependency}"]
  }

  for dependency in value.mkdeps_target |> sort {
    lines += [f"build-target\t{dependency}"]
  }

  bytes.from_text(lines.join("\n") + "\n").sha256().hex()
}

## Decodes new immutable index identities while retaining the legacy empty-identity fallback.
export proc plan_artifact_from_package(value: types.RemotePackage) [error] -> Result[types.RemotePlanArtifact, Error] {
  let fields = [value.artifact_key, value.recipe_sha256, value.executor_sha256, value.proof_key, value.proof_sha256]
  let populated = [field for field in fields if field != ""]

  if ! populated.is_empty() and populated.len() != fields.len() {
    return Err(types.PmError.PackageContract(f"remote package {value.name} has a partial immutable identity"))
  }

  let fallback = legacy_snapshot_digest(value)
  let payload: types.RemotePayload = if value.metapackage {
    if value.tarball != "" or value.sha256 != "" or value.size != 0 {
      return Err(types.PmError.PackageContract("remote metapackage must not declare an archive payload"))
    }

    .MetadataOnly
  } else if value.tarball == "" and value.sha256 == "" {
    .RemoteArchive(
      types.RemoteArchiveCoordinates(
        tarball: util.legacy_remote_binary_rel(value.arch, value.name, value.ver, value.rel).display(),
        sha256: fallback,
      ),
    )
  } else if value.tarball != "" and value.sha256 != "" {
    .RemoteArchive(types.RemoteArchiveCoordinates(tarball: value.tarball, sha256: value.sha256))
  } else {
    return Err(types.PmError.PackageContract("remote archive path and SHA-256 must be declared together"))
  }
  let metadata = if value.metadata == "" {
    util.legacy_remote_metadata_rel(value.arch, value.name, value.ver, value.rel).display()
  } else {
    value.metadata
  }

  {
    name: value.name,
    ver: value.ver,
    rel: value.rel,
    retrieval: {
      arch: value.arch,
      payload,
      metadata,
      metadata_sha256: if value.metadata_sha256 == "" { fallback } else { value.metadata_sha256 },
    },
    artifact_key: value.artifact_key,
    recipe_sha256: value.recipe_sha256,
    executor_sha256: value.executor_sha256,
    proof_key: value.proof_key,
    proof_sha256: value.proof_sha256,
  }
}

proc remote_legacy_metadata_rel(value: types.RemotePackage) -> Result[Path] {
  let raw = if value.metadata == "" {
    util.legacy_remote_metadata_rel(value.arch, value.name, value.ver, value.rel).display()
  } else {
    value.metadata
  }

  util.ensure_relative_path(fp"{raw}", f"remote metadata for {value.name}")?
}

## Resolves the omitted metadata hash in a legacy index into the exact retrieval bytes recorded in a BuildPlan.
## Modern rows already carry that digest and require no additional request.
export proc plan_artifact_from_package_at_repo(
  value: types.RemotePackage,
  repo: Str,
  cache: Path,
) [fs, net, error] -> Result[types.RemotePlanArtifact, Error] {
  guard value.metadata_sha256 == "" else {
    return plan_artifact_from_package(value)?
  }

  if repo == "" {
    return Err(
      types.PmError.RemoteRepo(f"legacy remote package {value.name} needs a repository URL to hash its metadata"),
    )
  }

  let rel = remote_legacy_metadata_rel(value)?
  let cache_path = fp"{cache}/legacy-metadata/{rel.bytes().sha256().hex()}.json"
  let failure = try_fetch_repo_file(repo, rel, cache_path)?

  return Err(types.PmError.RemoteFetch(failure)) when failure != ""

  let metadata_sha256 = hash.sha256(cache_path)?.hex()
  plan_artifact_from_package({...value, metadata: rel.display(), metadata_sha256})?
}
