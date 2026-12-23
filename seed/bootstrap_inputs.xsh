##! The built artifacts an installed system starts from when it builds its successor: exported from a store that has them, and admitted by digest into the store of a checkout that has none.

## One file of an input directory.
export type BootstrapFile = {name: Str, sha256: Str, bytes: Int}

## One directory of the artifact store, and the package it belongs to.
export type BootstrapEntry = {package: Str, path: Str, files: List[BootstrapFile]}

## Everything the inputs hold. Its own digest is what the operator declares.
export type BootstrapManifest = {format: Str, entries: List[BootstrapEntry]}

type PlannedArtifact = {name: Str, artifact_key: Str}

const manifest_format = "laputa-bootstrap-inputs-1"
const ENTRY_PATH = rx"^v2/(sha256|proofs)/[0-9a-f]{64}$"
const FILE_NAME = rx"^[A-Za-z0-9][A-Za-z0-9._-]*$"

## The manifest of the inputs in ROOT.
export pure bootstrap_manifest_path(root: Path) -> Path {
  fp"{root}/bootstrap-inputs.json"
}

proc planned_artifacts(plan: Path) -> Result[List[PlannedArtifact], Error] {
  let nodes = json.read(plan)?.require(Record)?.get("nodes")?.require(List[Record])?
  [{name: node.get("name")?.require(Str)?, artifact_key: node.get("artifact_key")?.require(Str)?} for node in nodes]
}

proc export_entry(package: Str, relative: Str, store: Path, output: Path) -> Result[BootstrapEntry, Error] {
  let target = fp"{output}/{relative}"
  target.mkdir(parents: true)
  let files = collect {
    for entry in fs.children(fp"{store}/{relative}")? |> sort-by .name {
      continue when entry.name.ends_with(".lock")
      let copy = fp"{target}/{entry.name}"
      let _ = fs.copy_file(entry.path, copy)?
      yield BootstrapFile(name: entry.name, sha256: hash.sha256(copy)?.hex(), bytes: copy.metadata()?.size)
    }
  }
  BootstrapEntry(package:, path: relative, files:)
}

## Copy the artifacts PLAN names from STORE to the new directory OUTPUT, without those of the packages in REBUILD, and return the digest of the manifest.
export proc export_bootstrap_inputs(plan: Path, store: Path, output: Path, rebuild: List[Str]) [fs, error] -> Result[Str, Error] {
  let planned = planned_artifacts(plan)?
  for name in rebuild {
    guard planned |> any .name == name else { fail f"{plan} has no package {name}" }
  }

  guard ! output.exists()? else { fail f"{output} already exists" }
  let entries = collect {
    for artifact in planned {
      continue when artifact.name in rebuild
      yield export_entry(artifact.name, f"v2/sha256/{artifact.artifact_key}", store, output)?
      let proofs = f"v2/proofs/{artifact.artifact_key}"
      yield export_entry(artifact.name, proofs, store, output)? when fp"{store}/{proofs}".exists()?
    }
  }
  let manifest = bootstrap_manifest_path(output)
  json.write(manifest, BootstrapManifest(format: manifest_format, entries:))
  hash.sha256(manifest)?.hex()
}

proc admit_entry(source: Path, entry: BootstrapEntry, store: Path) {
  guard ENTRY_PATH.matches(entry.path) else { fail f"{entry.path} is not a store path" }
  let target = fp"{store}/{entry.path}"
  return when target.exists()?

  target.parent.mkdir(parents: true)
  let handle = fs.tempdir_in(fp"{store}/v2")?
  let staged = fp"{handle.host_path()?}/entry"
  staged.mkdir()
  for file in entry.files {
    guard FILE_NAME.matches(file.name) else { fail f"{entry.path} has a file with the unsafe name {file.name}" }
    let copy = fp"{staged}/{file.name}"
    let _ = fs.copy_file(fp"{source}/{entry.path}/{file.name}", copy)?
    guard copy.metadata()?.size == file.bytes and hash.sha256(copy)?.hex() == file.sha256 else {
      fail f"{entry.package}: {entry.path}/{file.name} is not the file the manifest names"
    }
  }
  staged.rename(to: target)
}

## Copy the inputs in SOURCE to STORE when their manifest has the digest SHA256, checking every copied file, and return the packages they hold.
export proc admit_bootstrap_inputs(source: Path, sha256: Str, store: Path) [fs, error] -> Result[List[Str], Error] {
  let text = bootstrap_manifest_path(source).read_bytes()?
  guard text.sha256().hex() == sha256 else { fail f"{bootstrap_manifest_path(source)} does not have the declared sha256 {sha256}" }
  let manifest = json.decode(text.utf8()?)?.require(BootstrapManifest)?
  guard manifest.format == manifest_format else { fail f"unsupported bootstrap inputs {manifest.format}" }
  for entry in manifest.entries {
    admit_entry(source, entry, store)
  }
  [entry.package for entry in manifest.entries if entry.path.starts_with("v2/sha256/")]
}
