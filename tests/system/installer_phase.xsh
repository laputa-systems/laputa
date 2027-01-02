##! The installer reports one JSON line per phase, and the payload manifest and media lookup the install reads.
use installer.disk_selection
use installer.payload
use installer.phase

test test_every_phase_line_parses_back_to_the_phase_that_wrote_it [error] {
  for reported in phase.phase_all() {
    let line = phase.phase_line(reported, .Passed, 12, {bytes: 5, sha256: "ab", expected: "cd"})?
    assert line.starts_with("LAPUTA_INSTALL_PHASE {")
    assert phase.phase_is_report(line)
    let report = phase.phase_parse(f"[    1.0] {line}\r")?
    assert report.phase == reported
    assert report.ok
    assert report.ms == 12
    assert report.detail == {bytes: 5, sha256: "ab", expected: "cd"}
  }
}

test test_a_failed_phase_is_not_ok [error] {
  let line = phase.phase_line(.Medium, .Failed, 3, {bytes: 0, sha256: "aa", expected: "bb"})?
  let report = phase.phase_parse(line)?
  assert report.phase == .Medium
  assert ! report.ok
}

test test_a_kernel_message_after_a_report_does_not_hide_it [error] {
  let line = phase.phase_line(.Medium, .Passed, 3826, {bytes: 5, sha256: "ab", expected: "ab"})?
  let report = phase.phase_parse(f"{line}clocksource: Marking clocksource tsc unstable due to frequency skew")?
  assert report.phase == .Medium
  assert report.ok
  assert report.ms == 3826
  assert report.detail == {bytes: 5, sha256: "ab", expected: "ab"}
}

test test_a_report_a_kernel_message_cuts_into_is_an_error [error] {
  let line = phase.phase_line(.Medium, .Passed, 3826, {bytes: 5, sha256: "ab", expected: "ab"})?
  let cut = line.byte_slice(0, 40)
  for broken in [cut, f"{cut}clocksource: Marking clocksource tsc unstable", f"{cut}clocksource: tsc{line.byte_slice(40)}"] {
    match phase.phase_parse(broken) {
      Ok(_) => fail f"a report that was cut into must not parse: {broken}"
      Err(_) => {}
    }
  }
}

test test_console_noise_and_unknown_phases_are_not_reports [error] {
  assert ! phase.phase_is_report("Laputa install complete.")
  match phase.phase_parse("Laputa install complete.") {
    Ok(_) => fail "console noise must not parse"
    Err(_) => {}
  }

  match phase.phase_parse("LAPUTA_INSTALL_PHASE {\"phase\":\"reboot\",\"status\":\"ok\",\"ms\":1,\"bytes\":0,\"sha256\":\"\",\"expected\":\"\"}") {
    Ok(_) => fail "an unknown phase must not parse"
    Err(_) => {}
  }

  match phase.phase_parse("LAPUTA_INSTALL_PHASE {\"phase\":\"image\",\"status\":\"maybe\",\"ms\":1,\"bytes\":0,\"sha256\":\"\",\"expected\":\"\"}") {
    Ok(_) => fail "an unknown status must not parse"
    Err(_) => {}
  }
}

test test_payload_manifest_round_trips_and_checks_its_format [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "installer-payload")?
  let manifest_path = fp"{root}/payload.json"
  let manifest: payload.PayloadManifest = {format: payload.payload_format, profile: "qemu-tinyland-ghostty", image_bytes: 4096, image_sha256: "aa", receipt_sha256: "bb", pack: null}
  payload.payload_write(manifest_path, manifest)
  assert payload.payload_read(manifest_path)? == manifest

  assert payload.payload_format == "laputa-installer-payload-2"
  for format in ["laputa-installer-payload-1", "other"] {
    # Even a document of a different shape must report the unsupported format.
    manifest_path.write(json.encode({format})?)
    match payload.payload_read(manifest_path) {
      Ok(_) => fail "a manifest of another format must not load"
      Err(problem) => {
        assert format in problem.message
        assert payload.payload_format in problem.message
      }
    }
  }
  manifest_path.write("{\"format\":\"laputa-installer-payload-1\",\"profile\":\"p\",\"image_bytes\":1,\"image_sha256\":\"a\",\"receipt_sha256\":\"b\"}")
  assert payload.payload_read(manifest_path) is Err(_)
}

test test_media_partition_is_found_by_partuuid_across_disks [fs, error] { |ctx|
  let root = test.temp_dir(ctx, name: "installer-media-sys-block")?

  for disk in ["vda", "vdb"] {
    fp"{root}/{disk}/{disk}1".mkdir()
    fp"{root}/{disk}/{disk}1/partition".write("1\n")
  }

  fp"{root}/vda/vda1/uevent".write("PARTUUID=55555555-5555-5555-5555-555555555555\n")
  fp"{root}/vdb/vdb1/uevent".write("PARTUUID=" + payload.payload_image_partuuid() + "\n")

  assert disk_selection.partition_device(root, payload.payload_image_partuuid())? == p"/dev/vdb1"
  match disk_selection.partition_device(root, "77777777-7777-7777-7777-777777777777") {
    Ok(_) => fail "an absent PARTUUID must be an error"
    Err(_) => {}
  }
}
