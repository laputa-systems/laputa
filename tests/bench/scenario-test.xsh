use bench.scenario_lib

type Row = {
  artifact_key: Str,
  proof_key: Str,
  tarball: Str,
  metadata: Str,
  proof: Str,
  sha256: Str,
  metadata_sha256: Str,
  proof_receipt_sha256: Str,
}

type Node = {artifact_key: Str, proof_key: Str}

test test_scenario_boot_oracle [error] {
  assert scenario_lib.boot_oracle(b"LAPUTA_TINYLAND_GHOSTTY_PROOF_READY")
  assert ! scenario_lib.boot_oracle(b"starting")
  assert ! scenario_lib.boot_oracle(b"LAPUTA_TINYLAND_GHOSTTY_PROOF_FAILED LAPUTA_TINYLAND_GHOSTTY_PROOF_READY")
  assert scenario_lib.boot_oracle(b"\0\xff LAPUTA_TINYLAND_GHOSTTY_PROOF_READY\r\n")
}

test test_scenario_service_oracle [error] {
  let before = scenario_lib.service_state({pid: 0, desired: "down"})
  let after = scenario_lib.service_state({pid: 42, state: "running", ready: true})
  let unready = scenario_lib.service_state({pid: 42, state: "running", ready: false})
  let occupied = scenario_lib.service_state({pid: 9, desired: "down"})
  assert scenario_lib.service_oracle(before, after, 42)
  assert ! scenario_lib.service_oracle(before, unready, 42)
  assert ! scenario_lib.service_oracle(before, after, 41)
  assert ! scenario_lib.service_oracle(occupied, after, 42)
}

test test_scenario_service_image [fs, process, env, error] { |ctx|
  let root = test.temp_dir(ctx, name: "scenario-image")?
  fp"{root}/Dockerfile.test".write("test image")
  let expected = f"xsh-test:{hash.sha256(b"test image").hex()[..16]}"
  let docker = fp"{root}/docker"
  docker.write("#!/bin/sh\nprintf '%s\\n' \"$@\" > \"$FAKE_DOCKER_ARGV\"\nexit \"$FAKE_DOCKER_STATUS\"\n", mode: 0o755)
  let recorded = fp"{root}/argv"
  let search = f"{root}:{e"PATH"?}"
  env ({PATH: search, FAKE_DOCKER_ARGV: recorded.display(), FAKE_DOCKER_STATUS: "0"}) {
    assert scenario_lib.service_image(root)? == expected
    assert recorded.read_lines()? == ["image", "inspect", expected]
  }
  env ({PATH: search, FAKE_DOCKER_ARGV: recorded.display(), FAKE_DOCKER_STATUS: "1"}) {
    match scenario_lib.service_image(root) {
      Ok(_) => test.fail("missing pinned image accepted")
      Err(problem) => assert expected in problem.message
    }
  }?
}

proc respond(ctx: TestContext, url: Str, body: Bytes) [net, error] {
  test.mock(
    ctx,
    "net.request",
    {url},
    Ok({status: 200, reason: "OK", bytes: body.len(), headers: [], url, effective_url: url, redirect_count: 0, truncated: false, body}),
  )
}

proc mirror(ctx: TestContext, name: Str, rows: List[Row], objects: Map[Bytes]) -> Result[Str] {
  let base = f"http://{name}"
  respond(ctx, f"{base}/index.json", bytes.from_text(json.encode(rows)?))
  for {key: object, value: body} in objects {
    respond(ctx, f"{base}/{object}", body)
  }

  base
}

test test_scenario_publish_oracle [fs, net, error] { |ctx|
  let store = test.temp_dir(ctx, name: "scenario-store")?
  var objects: Map[Bytes] = {}
  var nodes: List[Node] = []
  var rows: List[Row] = []
  for key in ["a", "b"] {
    let artifact = fp"{store}/v2/sha256/{key}"
    artifact.mkdir()
    let payload = bytes.from_text(f"payload-{key}")
    let metadata = bytes.from_text(f"metadata-{key}")
    let proof = bytes.from_text(f"proof-{key}")
    fp"{artifact}/payload.tar.gz".write(payload)
    fp"{artifact}/artifact.json".write(json.encode({proof_key: f"proof-{key}"})?)
    fp"{artifact}/proof.json".write(proof)
    objects[f"packages/{key}"] = payload
    objects[f"metadata/{key}"] = metadata
    objects[f"proof/{key}"] = proof
    nodes += [{artifact_key: key, proof_key: f"proof-{key}"}]
    rows += [
      Row(
        artifact_key: key,
        proof_key: f"proof-{key}",
        tarball: f"packages/{key}",
        metadata: f"metadata/{key}",
        proof: f"proof/{key}",
        sha256: hash.sha256(payload).hex(),
        metadata_sha256: hash.sha256(metadata).hex(),
        proof_receipt_sha256: hash.sha256(proof).hex(),
      ),
    ]
  }

  let plan = {nodes: nodes}
  let good = mirror(ctx, "good", rows, objects)?
  assert scenario_lib.publish_oracle(plan, store, good)?
  let files = test.temp_dir(ctx, name: "scenario-file-repo")?
  fp"{files}/index.json".write(json.encode(rows)?)
  for {key: object, value: body} in objects {
    let dest = fp"{files}/{object}"
    dest.parent.mkdir()
    dest.write(body)
  }
  assert scenario_lib.publish_oracle(plan, store, f"file://{files}")?
  fp"{files}/proof/b".write(b"corrupt")
  assert ! scenario_lib.publish_oracle(plan, store, f"file://{files}")?

  var bad_proof = objects
  bad_proof["proof/b"] = b"corrupt"
  let proof_mirror = mirror(ctx, "corrupt-proof", rows, bad_proof)?
  assert ! scenario_lib.publish_oracle(plan, store, proof_mirror)?

  var bad_payload = objects
  bad_payload["packages/b"] = b"corrupt"
  let payload_mirror = mirror(ctx, "corrupt-payload", rows, bad_payload)?
  assert ! scenario_lib.publish_oracle(plan, store, payload_mirror)?

  let short = mirror(ctx, "missing-row", rows[..1], objects)?
  assert ! scenario_lib.publish_oracle(plan, store, short)?

  let empty = mirror(ctx, "empty-plan", rows[..1], objects)?
  assert ! scenario_lib.publish_oracle({nodes: []}, store, empty)?
}
