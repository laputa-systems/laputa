##! Negative controls for the serial release boundary.
test serial_rejects_corrupt_assets_before_upload [fs, process, env, error] { |ctx|
  let dir = test.temp_dir(ctx, name: "release")?
  let entry = path.absolute(p"ci/serial.xsh")?
  let xsh = e"XSH_HOST"?
  cd (dir) {
    p"dist".mkdir()
    for name in ["qemu-serial.tar.xz", "pm-tree.tar.xz", "manifest.json", "inputs.lock", "SHA256SUMS"] {
      fp"dist/{name}".write("damaged")
    }
    env ({GITHUB_SHA: "fixture", GITHUB_REF: "refs/heads/master", PATH: ""}) {
      let result = run.capture --text $xsh $entry -- publish
      assert !result.status.ok
      assert "serial release checksum mismatch" in result.stderr, result.stderr
    }
  }
}
