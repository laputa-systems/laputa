##! Behavior coverage for preflighted immutable roots composed from artifact-store receipts.
use packages.oxish-client.PKGBUILD as oxish_client
use packages.oxish.PKGBUILD as oxish
use packages.xnet.PKGBUILD as xnet
use pm.elfdeps
use pm.local
use pm.root
use pm.store
use pm.types
use pm.util

type EntrySpec = {path: Str, kind: types.FileKind, content: Bytes, mode: Int, target: Str}

type PreparedArtifact = {node: types.PlanNode, staged: types.StagedArtifact}

pure digest(value: Str) -> Str {
  bytes.from_text(value).sha256().hex()
}

pure payload_file(rel: Str, content: Str, mode = 0o644) -> EntrySpec {
  {path: rel, kind: types.File, content: bytes.from_text(content), mode, target: ""}
}

pure payload_tree(rel: Str, mode = 0o755) -> EntrySpec {
  {path: rel, kind: types.Tree, content: b"", mode, target: ""}
}

pure payload_symlink(rel: Str, target: Str) -> EntrySpec {
  {path: rel, kind: types.Symlink, content: b"", mode: 0o777, target}
}

pure metadata_rows(entries: List[EntrySpec]) -> List[Record] {
  [{
    path: entry.path,
    kind: types.file_kind_text(entry.kind),
    mode: entry.mode,
    sha256: if entry.kind == .File or entry.kind == .Binary { entry.content.sha256().hex() } else { "" },
    target: entry.target,
  } for entry in entries]
}

proc write_payload_entry(root: Path, entry: EntrySpec) {
  let output = fp"{root}/{entry.path}"
  output.parent.mkdir()

  if entry.kind == .File or entry.kind == .Binary {
    output.write(entry.content, mode: entry.mode)
  } else if entry.kind == .Tree {
    output.mkdir()
    output.chmod(entry.mode)
  } else if entry.kind == .Symlink {
    output.symlink(to: fp"{entry.target}")
  }
}

proc stage_artifact(
  ctx: TestContext,
  name: Str,
  kind: types.PackageKind,
  entries: List[EntrySpec],
  dependencies: List[types.PlanDependency] = [],
) -> Result[PreparedArtifact] {
  let stage = test.temp_dir(ctx, name: f"root-stage-{name}")?
  let contents = fp"{stage}/contents"
  let payload = fp"{stage}/payload.tar.gz"
  let metadata = fp"{stage}/metadata.json"
  let proof = fp"{stage}/proof.json"
  contents.mkdir()

  for entry in entries {
    write_payload_entry(contents, entry)
  }

  if kind == .Meta {
    payload.write("metapackages have no root payload")
  } else {
    archive.create(payload, contents, [p"."], .Tar, compression: .Gzip)
  }

  metadata.write(
    json.encode({
      name,
      ver: "1.0.0",
      rel: "1",
      package_kind: types.package_kind_text(kind),
      files: metadata_rows(entries),
    })? + "\n",
  )
  proof.write(f"proof {name}\n")
  let key = digest(f"artifact {name} {dependencies.len()}")
  {
    node: {
      name,
      ver: "1.0.0",
      rel: "1",
      package_id: f"{name}-1.0.0-1",
      recipe_dir: p"packages/test",
      recipe_sha256: digest(f"recipe {name}"),
      proof_sha256: digest(f"proof input {name}"),
      artifact_key: key,
      proof_key: digest(f"proof key {name}"),
      action: .Build("root test"),
      level: 0,
      dependencies,
      remote: null,
    },
    staged: {
      payload,
      payload_sha256: hash.sha256(payload)?.hex(),
      metadata,
      proof,
      executor_sha256: digest("root executor"),
    },
  }
}

proc rehashed(staged: types.StagedArtifact) [fs, error] -> Result[types.StagedArtifact] {
  {...staged, payload_sha256: hash.sha256(staged.payload)?.hex()}
}

proc write_legacy_sidecar_metadata(staged: types.StagedArtifact, name: Str, entries: List[EntrySpec]) {
  staged.metadata.write(
    json.encode({
      arch: "aarch64",
      name,
      ver: "1.0.0",
      rel: "1",
      deps: [],
      mkdeps_host: [],
      mkdeps_target: [],
      filetree: [{path: entry.path, kind: types.file_kind_text(entry.kind)} for entry in entries],
      manifest: [entry.path for entry in entries],
      files: metadata_rows(entries),
    })? + "\n",
  )
}

proc rewrite_legacy_database_payload(
  ctx: TestContext,
  staged: types.StagedArtifact,
  name: Str,
  entries: List[EntrySpec],
  unexpected = false,
) {
  let contents = test.temp_dir(ctx, name: f"root-legacy-payload-{name}")?

  for entry in entries {
    write_payload_entry(contents, entry)
  }

  let database = fp"{contents}/var/lib/xsh-pm/packages/{name}"
  database.mkdir()
  fp"{database}/manifest.json".write(json.encode([entry.path for entry in entries])?, mode: 0o644)
  let etcsums = [
    {path: entry.path, sha256: entry.content.sha256().hex()}
    for entry in entries
    if (entry.kind == .File or entry.kind == .Binary) and entry.path.starts_with(
      "etc/",
    )
  ]
  fp"{database}/etcsums.json".write(json.encode(etcsums)?, mode: 0o644)
  fp"{database}/metadata.json".write(
    json.encode({
      name,
      ver: "1.0.0",
      rel: "1",
      deps: [],
      mkdeps_host: [],
      mkdeps_target: [],
      filetree: [{path: entry.path, kind: types.file_kind_text(entry.kind)} for entry in entries],
      nostrip: false,
      dir: f"/var/tmp/pm-build/{name}-1.0.0-1/pkg",
      extract_install: true,
    })?,
    mode: 0o644,
  )

  if unexpected {
    fp"{database}/unexpected.json".write("not a known legacy package database record", mode: 0o644)
  }

  archive.create(staged.payload, contents, [p"."], .Tar, compression: .Gzip, collision: .Replace)
}

proc commit_artifact(
  ctx: TestContext,
  store_root: Path,
  name: Str,
  kind: types.PackageKind,
  entries: List[EntrySpec],
  dependencies: List[types.PlanDependency] = [],
) -> Result[types.ArtifactReceipt] {
  let prepared = stage_artifact(ctx, name, kind, entries, dependencies)?
  store.commit(types.Aarch64LinuxMusl, store_root, prepared.node, prepared.staged)?
}

proc expect_root_error(_: TestContext, result: Result[types.RootPlan], expected: Str) {
  match result {
    Ok(_) => test.fail(f"{expected}: root preflight unexpectedly succeeded")
    Err(problem) => assert expected in problem.message
  }
}

test test_root_composes_empty_and_metapackage_roots [fs, error] { |ctx|
  let empty = root.preflight(types.Aarch64LinuxMusl, [])?
  assert empty.artifacts == []
  let empty_output = fp"{test.temp_dir(ctx, name: "root-empty-output")?}/root"
  let empty_receipt = root.compose_artifacts(empty_output, empty, [])?
  assert empty_receipt.entries == []
  root.verify(empty_output, empty_receipt)

  let store_root = test.temp_dir(ctx, name: "root-meta-store")?
  let meta = commit_artifact(ctx, store_root, "meta", types.Meta, [])?
  let meta_plan = root.preflight(types.Aarch64LinuxMusl, [meta])?
  assert meta_plan.artifacts[0].payload == false
  assert meta_plan.entries == []
  let output = fp"{test.temp_dir(ctx, name: "root-meta-output")?}/root"
  test.eq(root.compose_artifacts(output, meta_plan, [meta])?.artifacts[0].package_name, "meta")
}

test test_root_preflight_preserves_x86_64_target_and_rejects_mixed_receipts [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-target-store")?
  let x86_stage = stage_artifact(ctx, "x86-payload", types.Payload, [payload_file("usr/share/x86.txt", "x86")])?
  let x86 = store.commit(types.X86_64LinuxMusl, store_root, x86_stage.node, x86_stage.staged)?
  let plan = root.preflight(types.X86_64LinuxMusl, [x86])?
  assert types.target_text(plan.target) == "x86_64-linux-musl"
  let output = fp"{test.temp_dir(ctx, name: "root-x86-output")?}/root"
  let receipt = root.compose_artifacts(output, plan, [x86])?
  assert types.target_text(receipt.target) == "x86_64-linux-musl"
  assert fp"{output}/usr/share/x86.txt".read_text()? == "x86"
  root.verify(output, receipt)

  let empty = root.preflight(types.X86_64LinuxMusl, [])?
  assert types.target_text(empty.target) == "x86_64-linux-musl"

  let arm_stage = stage_artifact(ctx, "arm-meta", types.Meta, [])?
  let arm = store.commit(types.Aarch64LinuxMusl, store_root, arm_stage.node, arm_stage.staged)?
  expect_root_error(ctx, root.preflight(types.X86_64LinuxMusl, [x86, arm]), "target does not match")
}

proc helper_elf(loader: Str) -> Result[Bytes] {
  let interpreter = bytes.from_text(loader + "\0")
  let size = 176 + interpreter.len()
  # ELF64 AArch64 ET_EXEC with PT_LOAD and PT_INTERP.
  bytes.concat([
    b"\x7fELF\x02\x01\x01", bytes.zero(9)?, b"\x02\0\xb7\0\x01", bytes.zero(11)?,
    bytes.pack_le(64, 8)?, bytes.zero(12)?, b"\x40\0\x38\0\x02", bytes.zero(7)?,
    b"\x01\0\0\0\x05", bytes.zero(27)?, bytes.pack_le(size, 8)?, bytes.pack_le(size, 8)?, bytes.zero(8)?,
    b"\x03\0\0\0\x04\0\0\0", bytes.pack_le(176, 8)?, bytes.zero(16)?,
    bytes.pack_le(interpreter.len(), 8)?, bytes.pack_le(interpreter.len(), 8)?, bytes.zero(8)?, interpreter,
  ])
}

test test_root_preserves_setuid_mode_from_verified_artifact [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-setuid-store")?
  let helper = payload_file("usr/bin/unix_chkpwd", "", 0o4755)
  let privileged = commit_artifact(
    ctx,
    store_root,
    "linux-pam",
    types.Payload,
    [payload_tree("usr"), payload_tree("usr/bin"), {...helper, content: helper_elf("/lib/ld-musl-aarch64.so.1")?}],
  )?
  let plan = root.preflight(types.Aarch64LinuxMusl, [privileged])?
  let output = fp"{test.temp_dir(ctx, name: "root-setuid-output")?}/root"
  let receipt = root.compose_artifacts(output, plan, [privileged])?
  assert fp"{output}/usr/bin/unix_chkpwd".metadata()?.mode % 4096 == 0o4755
  root.verify(output, receipt)
  fp"{output}/usr/bin/unix_chkpwd".write("changed", mode: 0o4755)
  assert root.verify_runtime_files(fs.open_root(output)?, receipt) is Err(_)
}

test test_root_rejects_foreign_interpreter_and_unknown_static_producer [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "linkage-store")?
  let file = store_root / "program"
  file.write(helper_elf("/lib/ld-crabc-aarch64.so.1")?)
  assert elfdeps.verify_runtime_elf(file, "aarch64")? == .Dynamic
  file.write(helper_elf("/lib/ld-linux-aarch64.so.1")?)
  assert elfdeps.verify_runtime_elf(file, "aarch64") is Err(_)
  file.write(helper_elf("/lib/ld-musl-x86_64.so.1")?)
  assert elfdeps.verify_runtime_elf(file, "aarch64") is Err(_)
  let _ = bytes.write_at(file, 56, bytes.pack_le(1, 2)?)?
  assert elfdeps.verify_runtime_elf(file, "aarch64")? == .SelfContained
  let entry = payload_file("usr/lib/private.so", "")
  let artifact = commit_artifact(ctx, store_root, "bundle", types.Payload, [{...entry, kind: types.Binary, content: file.read_bytes()?}])?
  let plan = root.preflight(types.Aarch64LinuxMusl, [artifact])?
  let output = store_root / "out"
  assert root.compose_artifacts(output, plan, [artifact]) is Err(_)
  assert ! output.exists()?
  let changed = {...artifact, package_id: "xsh-0.0.0-20", package_name: "xsh"}
  expect_root_error(ctx, root.trusted_preflight(types.Aarch64LinuxMusl, [changed]), "unapproved static recipe")
  let adapter = {...artifact, package_id: util.package_id(xnet.name, xnet.ver, xnet.rel), package_name: xnet.name}
  expect_root_error(ctx, root.trusted_preflight(types.Aarch64LinuxMusl, [adapter]), "unapproved static recipe")
  let server = {...artifact, package_id: util.package_id(oxish.name, oxish.ver, oxish.rel), package_name: oxish.name}
  let client = {...artifact, package_id: util.package_id(oxish_client.name, oxish_client.ver, oxish_client.rel), package_name: oxish_client.name}
  for impostor in [server, client] {
    expect_root_error(ctx, root.trusted_preflight(types.Aarch64LinuxMusl, [impostor]), "unapproved static recipe")
  }
}

test test_root_refuses_setuid_impostors_before_publication [fs, error] { |ctx|
  for name in ["privileged", "linux-pam"] {
    let store_root = test.temp_dir(ctx, name: f"setuid-{name}")?
    let helper = payload_file("usr/bin/unix_chkpwd", "helper", 0o4755)
    let artifact = commit_artifact(ctx, store_root, name, types.Payload, [{...helper, kind: types.Binary}])?
    let plan = root.preflight(types.Aarch64LinuxMusl, [artifact])?
    let output = fp"{store_root}/root"
    assert root.compose_artifacts(output, plan, [artifact]) is Err(_)
    assert ! output.exists()?
  }
}

test test_root_legacy_metadata_defaults_only_omitted_package_kind_to_payload [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-legacy-metadata-store")?
  let entries = [payload_file("usr/bin/legacy", "legacy", mode: 0o755)]
  let legacy = stage_artifact(ctx, "legacy", types.Payload, entries)?
  write_legacy_sidecar_metadata(legacy.staged, "legacy", entries)
  rewrite_legacy_database_payload(ctx, legacy.staged, "legacy", entries)
  let receipt = store.commit(types.Aarch64LinuxMusl, store_root, legacy.node, rehashed(legacy.staged)?)?
  let plan = root.preflight(types.Aarch64LinuxMusl, [receipt])?
  assert plan.artifacts[0].payload == true
  assert plan.entries[0].path == "usr/bin/legacy"
  assert plan.entries.len() == 4
  let output = fp"{test.temp_dir(ctx, name: "root-legacy-metadata-output")?}/root"
  let composed = root.compose_artifacts(output, plan, [receipt])?
  assert fp"{output}/var/lib/xsh-pm/packages/legacy/metadata.json".exists()?
  root.verify(output, composed)

  let unexpected = stage_artifact(ctx, "legacy-extra", types.Payload, entries)?
  write_legacy_sidecar_metadata(unexpected.staged, "legacy-extra", entries)
  rewrite_legacy_database_payload(ctx, unexpected.staged, "legacy-extra", entries, unexpected: true)
  let unexpected_receipt = store.commit(
    types.Aarch64LinuxMusl,
    store_root,
    unexpected.node,
    rehashed(unexpected.staged)?,
  )?
  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [unexpected_receipt]),
    "payload contains undeclared var/lib/xsh-pm/packages/legacy-extra/unexpected.json",
  )

  let invalid = stage_artifact(ctx, "invalid-kind", types.Payload, entries)?
  invalid.staged.metadata.write(
    json.encode({
      name: "invalid-kind",
      ver: "1.0.0",
      rel: "1",
      package_kind: "",
      files: metadata_rows(entries),
    })? + "\n",
  )
  let invalid_receipt = store.commit(types.Aarch64LinuxMusl, store_root, invalid.node, invalid.staged)?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [invalid_receipt]), "invalid package kind")
}

test test_root_preserves_file_mode_symlink_and_empty_directory [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-single-store")?
  let receipt = commit_artifact(
    ctx,
    store_root,
    "single",
    types.Payload,
    [
      payload_file("usr/bin/tool", "tool", mode: 0o755),
      payload_tree("usr/share/empty", mode: 0o700),
      payload_symlink("bin/tool", "../usr/bin/tool"),
      payload_symlink("usr/lib/late-link", "late-target"),
    ],
  )?
  let plan = root.preflight(types.Aarch64LinuxMusl, [receipt])?
  let output = fp"{test.temp_dir(ctx, name: "root-single-output")?}/root"
  let composed = root.compose_artifacts(output, plan, [receipt])?
  assert fp"{output}/usr/bin/tool".metadata()?.mode % 512 == 0o755
  assert fp"{output}/bin/tool".readlink()?.display() == "../usr/bin/tool"
  let empty_metadata = fp"{output}/usr/share/empty".metadata()?
  assert empty_metadata.kind == "dir"
  assert empty_metadata.mode % 512 == 0o700
  root.verify(output, composed)
}

test test_a_program_that_an_upgrade_turns_into_a_link_installs_and_verifies [fs, error] { |ctx|
  let program = payload_file("usr/bin/tool", "tool", mode: 0o755)
  let releases = [payload_file("usr/bin/shell", "shell", mode: 0o755), payload_symlink("usr/bin/shell", "tool")]
  var outputs: List[Path] = []
  var receipts: List[types.RootReceipt] = []

  for shell in releases {
    let store_root = test.temp_dir(ctx, name: "root-link-upgrade-store")?
    let receipt = commit_artifact(ctx, store_root, "tools", types.Payload, [program, shell])?
    let plan = root.preflight(types.Aarch64LinuxMusl, [receipt])?
    let output = fp"{test.temp_dir(ctx, name: "root-link-upgrade-output")?}/root"
    receipts += [root.compose_artifacts(output, plan, [receipt])?]
    outputs += [output]
    root.verify(output, receipts[-1])
  }

  let upgraded = fp"{outputs[1]}/usr/bin/shell"
  assert upgraded.readlink()? == p"tool"
  assert upgraded.read_text()? == "tool"
  assert root.verify(outputs[0], receipts[1]) is Err(_), "the previous program verified as the link"

  upgraded.remove()
  upgraded.write("tool", mode: 0o755)
  assert root.verify(outputs[1], receipts[1]) is Err(_), "a copy of the program verified as the link"
}

test test_root_verifies_every_byte_of_a_large_payload_file [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-large-store")?
  let content = "0123456789abcdef".repeat(12800)? + "end"
  let receipt = commit_artifact(ctx, store_root, "large", types.Payload, [payload_file("usr/share/large", content)])?
  let plan = root.preflight(types.Aarch64LinuxMusl, [receipt])?
  let output = fp"{test.temp_dir(ctx, name: "root-large-output")?}/root"
  let composed = root.compose_artifacts(output, plan, [receipt])?
  root.verify(output, composed)

  let installed = fp"{output}/usr/share/large"
  let recorded = local.collect_metadata_files(output, [p"usr/share/large"])?
  assert recorded[0].sha256 == digest(content)

  for damaged in ["X" + content[1..], content[..content.byte_len() - 1] + "X", content[..content.byte_len() - 1]] {
    installed.write(damaged, mode: 0o644)
    match root.verify(output, composed) {
      Ok(_) => fail "a damaged payload file verified"
      Err(problem) => assert problem == types.PmError.PackageContract("root file usr/share/large does not match metadata")
    }
  }
}

test test_root_rejects_cyclic_payload_link_that_differs_from_receipt [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-symlink-loop-store")?
  let prepared = stage_artifact(
    ctx,
    "loop-link",
    types.Payload,
    [payload_symlink("usr/lib/link", "expected-target")],
  )?
  let payload_root = test.temp_dir(ctx, name: "root-symlink-loop-payload")?
  fp"{payload_root}/usr/lib".mkdir()
  fp"{payload_root}/usr/lib/link".symlink(to: p"link")
  archive.create(prepared.staged.payload, payload_root, [p"."], .Tar, compression: .Gzip, collision: .Replace)
  let receipt = store.commit(types.Aarch64LinuxMusl, store_root, prepared.node, rehashed(prepared.staged)?)?

  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [receipt]),
    "root symlink usr/lib/link does not match metadata",
  )
}

test test_root_plan_and_receipt_are_deterministic_for_multiple_artifacts [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-multiple-store")?
  let alpha = commit_artifact(ctx, store_root, "alpha", types.Payload, [payload_file("usr/share/alpha", "a")])?
  let beta = commit_artifact(ctx, store_root, "beta", types.Payload, [payload_file("usr/share/beta", "b")])?
  let first = root.preflight(types.Aarch64LinuxMusl, [beta, alpha])?
  let second = root.preflight(types.Aarch64LinuxMusl, [alpha, beta])?
  assert first == second
  assert [artifact.package_name for artifact in first.artifacts] == ["alpha", "beta"]
  let first_output = fp"{test.temp_dir(ctx, name: "root-multiple-first")?}/root"
  let second_output = fp"{test.temp_dir(ctx, name: "root-multiple-second")?}/root"
  test.eq(
    root.compose_artifacts(first_output, first, [alpha, beta])?,
    root.compose_artifacts(second_output, second, [beta, alpha])?,
  )
}

test test_root_coalesces_identical_nested_directories_with_a_canonical_owner [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-shared-directories-store")?
  let alpha = commit_artifact(
    ctx,
    store_root,
    "alpha",
    types.Payload,
    [payload_tree("usr", mode: 0o755), payload_tree("usr/share", mode: 0o755), payload_file("usr/share/alpha", "alpha")],
  )?
  let beta = commit_artifact(
    ctx,
    store_root,
    "beta",
    types.Payload,
    [payload_tree("usr", mode: 0o755), payload_tree("usr/share", mode: 0o755), payload_file("usr/share/beta", "beta")],
  )?
  let first = root.preflight(types.Aarch64LinuxMusl, [beta, alpha])?
  let second = root.preflight(types.Aarch64LinuxMusl, [alpha, beta])?
  assert first == second
  assert first.entries.len() == 4
  assert [entry.path for entry in first.entries] == ["usr", "usr/share", "usr/share/alpha", "usr/share/beta"]
  assert [entry.package_name for entry in first.entries if entry.kind == .Tree] == ["alpha", "alpha"]

  let output = fp"{test.temp_dir(ctx, name: "root-shared-directories-output")?}/root"
  let receipt = root.compose_artifacts(output, first, [beta, alpha])?
  assert receipt.entries == first.entries
  assert fp"{output}/usr/share/alpha".read_text()? == "alpha"
  assert fp"{output}/usr/share/beta".read_text()? == "beta"
  root.verify(output, receipt)
}

test test_root_applies_a_declared_directory_mode_after_an_earlier_package_created_it [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-late-directory-store")?
  let alpha = commit_artifact(ctx, store_root, "alpha", types.Payload, [payload_file("usr/include/alpha.h", "alpha")])?
  let base = commit_artifact(ctx, store_root, "base", types.Payload, [payload_tree("usr/include", mode: 0o700)])?
  let plan = root.preflight(types.Aarch64LinuxMusl, [alpha, base])?
  let output = fp"{test.temp_dir(ctx, name: "root-late-directory-output")?}/root"
  let receipt = root.compose_artifacts(output, plan, [alpha, base])?
  assert fp"{output}/usr/include".metadata()?.mode % 512 == 0o700
  assert fp"{output}/usr/include/alpha.h".read_text()? == "alpha"
  root.verify(output, receipt)
}

test test_root_rejects_collisions_and_same_owner_duplicate_entries_before_mutation [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-collision-store")?
  let left = commit_artifact(ctx, store_root, "left", types.Payload, [payload_file("usr/bin/shared", "left")])?
  let right = commit_artifact(ctx, store_root, "right", types.Payload, [payload_file("usr/bin/shared", "right")])?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [left, right]), "owned by both")
  let collision_output = fp"{test.temp_dir(ctx, name: "root-collision-output")?}/root"
  let empty_plan = root.preflight(types.Aarch64LinuxMusl, [])?

  match root.compose_artifacts(collision_output, empty_plan, [left, right]) {
    Ok(_) => test.fail("colliding artifacts unexpectedly composed")
    Err(problem) => assert "owned by both" in problem.message
  }

  assert collision_output.exists()? == false

  let linked_left = commit_artifact(
    ctx,
    store_root,
    "linked-left",
    types.Payload,
    [payload_symlink("usr/bin/shared-link", "tool")],
  )?
  let linked_right = commit_artifact(
    ctx,
    store_root,
    "linked-right",
    types.Payload,
    [payload_symlink("usr/bin/shared-link", "tool")],
  )?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [linked_left, linked_right]), "owned by both")

  let directory_left = commit_artifact(
    ctx,
    store_root,
    "directory-left",
    types.Payload,
    [payload_tree("usr/share/incompatible", mode: 0o755)],
  )?
  let directory_right = commit_artifact(
    ctx,
    store_root,
    "directory-right",
    types.Payload,
    [payload_tree("usr/share/incompatible", mode: 0o700)],
  )?
  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [directory_left, directory_right]),
    "incompatible metadata",
  )

  let duplicate = stage_artifact(ctx, "duplicate", types.Payload, [payload_file("usr/bin/duplicate", "one")])?
  duplicate.staged.metadata.write(
    json.encode({
      name: "duplicate",
      ver: "1.0.0",
      rel: "1",
      package_kind: "payload",
      files: metadata_rows([payload_file("usr/bin/duplicate", "one"), payload_file("usr/bin/duplicate", "one")]),
    })? + "\n",
  )
  let same_owner = store.commit(types.Aarch64LinuxMusl, store_root, duplicate.node, duplicate.staged)?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [same_owner]), "repeats usr/bin/duplicate")
}

test test_root_rejects_file_ownership_across_parent_and_child_paths [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-parent-child-store")?
  let parent = commit_artifact(
    ctx,
    store_root,
    "alpha-parent",
    types.Payload,
    [payload_file("usr/share/item", "parent")],
  )?
  let child = commit_artifact(
    ctx,
    store_root,
    "beta-child",
    types.Payload,
    [payload_file("usr/share/item/child", "child")],
  )?

  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [parent, child]),
    "root non-directory usr/share/item owned by alpha-parent conflicts with usr/share/item/child",
  )

  let later_parent = commit_artifact(
    ctx,
    store_root,
    "beta-parent",
    types.Payload,
    [payload_file("usr/share/other", "parent")],
  )?
  let earlier_child = commit_artifact(
    ctx,
    store_root,
    "alpha-child",
    types.Payload,
    [payload_file("usr/share/other/child", "child")],
  )?
  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [earlier_child, later_parent]),
    "root non-directory usr/share/other conflicts with usr/share/other/child owned by alpha-child",
  )
}

test test_root_rejects_traversal_and_corrupt_payloads [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-invalid-store")?
  let traversal = stage_artifact(ctx, "traversal", types.Payload, [payload_file("usr/bin/safe", "safe")])?
  traversal.staged.metadata.write(
    json.encode({
      name: "traversal",
      ver: "1.0.0",
      rel: "1",
      package_kind: "payload",
      files: [{path: "../escape", kind: "file", mode: 0o644, sha256: digest("safe"), target: ""}],
    })? + "\n",
  )
  let traversal_receipt = store.commit(types.Aarch64LinuxMusl, store_root, traversal.node, traversal.staged)?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [traversal_receipt]), "must stay relative")

  let invalid_link = stage_artifact(ctx, "invalid-link", types.Payload, [payload_file("usr/bin/unused", "unused")])?
  invalid_link.staged.metadata.write(
    json.encode({
      name: "invalid-link",
      ver: "1.0.0",
      rel: "1",
      package_kind: "payload",
      files: [{path: "bin/invalid", kind: "symlink", mode: 0o777, sha256: "", target: "../../outside"}],
    })? + "\n",
  )
  let invalid_link_receipt = store.commit(types.Aarch64LinuxMusl, store_root, invalid_link.node, invalid_link.staged)?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [invalid_link_receipt]), "escapes the root")

  let receipt = commit_artifact(ctx, store_root, "corrupt", types.Payload, [payload_file("usr/bin/corrupt", "clean")])?
  fp"{receipt.artifact_dir}/payload.tar.gz".write("corrupt payload")
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [receipt]), "payload SHA-256 does not match receipt")
}

test test_root_identifies_the_missing_payload_inventory_entry [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-missing-entry-store")?
  let staged = stage_artifact(
    ctx,
    "missing-entry",
    types.Payload,
    [payload_file("usr/bin/present", "present"), payload_tree("usr/share")],
  )?
  let archive_root = test.temp_dir(ctx, name: "root-missing-entry-archive")?
  fp"{archive_root}/usr/bin".mkdir()
  fp"{archive_root}/usr/bin/present".write("present", mode: 0o644)
  archive.create(staged.staged.payload, archive_root, [p"."], .Tar, compression: .Gzip, collision: .Replace)
  let receipt = store.commit(types.Aarch64LinuxMusl, store_root, staged.node, rehashed(staged.staged)?)?

  expect_root_error(
    ctx,
    root.preflight(types.Aarch64LinuxMusl, [receipt]),
    "artifact missing-entry payload entry usr/share failed verification: root entry usr/share is absent or unreadable",
  )
}

test test_root_runtime_closure_ignores_build_only_dependency [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-runtime-store")?
  let runtime = commit_artifact(ctx, store_root, "runtime", types.Payload, [payload_file("usr/lib/runtime", "runtime")])?
  let toolchain = commit_artifact(
    ctx,
    store_root,
    "toolchain",
    types.Payload,
    [payload_file("usr/bin/compiler", "compiler")],
  )?
  let app = commit_artifact(
    ctx,
    store_root,
    "app",
    types.Payload,
    [payload_file("usr/bin/app", "app")],
    [
      {name: "runtime", kind: types.Runtime, artifact_key: runtime.key},
      {name: "toolchain", kind: types.BuildHost, artifact_key: toolchain.key},
    ],
  )?
  assert app.runtime_dependency_keys == [runtime.key]
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [app]), "runtime dependency artifact")
  let plan = root.preflight(types.Aarch64LinuxMusl, [app, runtime])?
  let output = fp"{test.temp_dir(ctx, name: "root-runtime-output")?}/root"
  let _ = root.compose_artifacts(output, plan, [app, runtime])?
  assert fp"{output}/usr/bin/app".exists()?
  assert fp"{output}/usr/lib/runtime".exists()?
  assert fp"{output}/usr/bin/compiler".exists()? == false
}

test test_root_creates_implicit_parent_directories_without_world_write [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-implicit-parent-store")?
  let artifact = commit_artifact(
    ctx,
    store_root,
    "implicit",
    types.Payload,
    [payload_file("usr/bin/app", "app"), payload_file("etc/ssl/certs/ca.pem", "pem")],
  )?
  let plan = root.preflight(types.Aarch64LinuxMusl, [artifact])?
  let output = fp"{test.temp_dir(ctx, name: "root-implicit-parent-output")?}/root"
  let _ = root.compose_artifacts(output, plan, [artifact])?
  for directory in ["usr", "usr/bin", "etc", "etc/ssl", "etc/ssl/certs"] {
    assert fp"{output}/{directory}".metadata()?.mode.bit_and(0o7777) == 0o755
  }
}

test test_root_failed_composition_leaves_completed_output_untouched [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-immutable-store")?
  let artifact = commit_artifact(
    ctx,
    store_root,
    "immutable",
    types.Payload,
    [payload_file("usr/bin/immutable", "new")],
  )?
  let plan = root.preflight(types.Aarch64LinuxMusl, [artifact])?
  let output = fp"{test.temp_dir(ctx, name: "root-immutable-output")?}/root"
  output.mkdir()
  fp"{output}/marker".write("previous root")

  match root.compose_artifacts(output, plan, [artifact]) {
    Ok(_) => test.fail("completed root was overwritten")
    Err(problem) => assert "already exists" in problem.message
  }

  assert fp"{output}/marker".read_text()? == "previous root"

  let staged_output = test.temp_path(ctx, name: "root-staging-name-output")
  let fixed_stage = fp"{staged_output}.tmp"
  fixed_stage.mkdir()
  fp"{fixed_stage}/marker".write("unowned stage")
  let expected_mode = 0o777.clear_bits(fs.umask()?)
  let _ = root.compose_artifacts(staged_output, plan, [artifact])?
  assert staged_output.metadata()?.mode % 4096 == expected_mode
  assert fp"{fixed_stage}/marker".read_text()? == "unowned stage"

  let competing_output = test.temp_path(ctx, name: "root-competing-output")
  let missing_target = test.temp_path(ctx, name: "root-missing-output-target")
  competing_output.symlink(to: missing_target)
  match root.compose_artifacts(competing_output, plan, [artifact]) {
    Ok(_) => test.fail("root composition replaced a dangling destination symlink")
    Err(_) => {}
  }
  assert competing_output.is_symlink()?
  assert competing_output.readlink()? == missing_target
}


test test_root_receipt_requires_generated_entry_format [fs, error] { |ctx|
  let value = root.preflight(types.Aarch64LinuxMusl, [])?
  let output = fp"{test.temp_dir(ctx, name: "root-generated-entry-format")?}/root"
  let receipt = root.compose_artifacts(output, value, [])?
  assert receipt.format == "laputa-root-2"
  assert receipt.generated_entries.is_empty()
  let receipt_path = fp"{output}/var/lib/laputa/root.json"
  receipt_path.write(receipt_path.read_text()?.replace("laputa-root-2", with: "laputa-root-1"))
  match root.verify(output, receipt) {
    Ok(_) => test.fail("legacy root receipt was accepted")
    Err(problem) => assert "recompose the root" in problem.message
  }
}

test test_root_rejects_package_supplied_manual_index [fs, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-package-manual-index")?
  let artifact = commit_artifact(ctx, store_root, "manuals", types.Payload, [payload_file("usr/share/man/mandoc.db", "unverified index")])?
  expect_root_error(ctx, root.preflight(types.Aarch64LinuxMusl, [artifact]), "may not own generated root path usr/share/man/mandoc.db")
}

test test_manual_index_preconditions_do_not_follow_a_swapped_tool_out_of_the_root [fs, process, env, error] { |ctx|
  let store_root = test.temp_dir(ctx, name: "root-manual-index-store")?
  let entries = [
    payload_tree("usr"),
    payload_tree("usr/bin"),
    payload_tree("usr/lib"),
    payload_tree("usr/share"),
    payload_tree("usr/share/man"),
    payload_tree("usr/share/man/man1"),
    payload_file("usr/share/man/man1/laputa.1", ".TH LAPUTA 1\n"),
    payload_file("usr/bin/makewhatis", "not a program", 0o755),
    payload_file("usr/lib/ld-musl-aarch64.so.1", "not a loader", 0o755),
    payload_file("usr/lib/libz.so.1", "not a library", 0o755),
  ]
  let mandoc = commit_artifact(ctx, store_root, "mandoc", types.Payload, entries)?
  let plan = root.preflight(types.Aarch64LinuxMusl, [mandoc])?
  let output = fp"{test.temp_dir(ctx, name: "root-manual-index-output")?}/root"
  let composed = root.compose_artifacts(output, plan, [mandoc])?
  let outside = fp"{test.temp_dir(ctx, name: "root-manual-index-outside")?}/tool"
  outside.write("outside tool", mode: 0o755)
  fp"{output}/usr/bin/makewhatis".remove()
  fp"{output}/usr/bin/makewhatis".symlink(to: outside)

  match root.root_index_manual_pages(fs.open_root(output)?, composed) {
    Ok(_) => test.fail("manual index accepted a tool that resolves outside the root")
    Err(problem) => {
      assert "selected-root" in problem.message
      assert ! (outside.display() in problem.message)
    }
  }
}
