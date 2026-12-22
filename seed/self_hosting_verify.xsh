##! Local successor bundle validation for disposable self-hosting guests.
use pm.generation
use pm.types as pm_types
use system.build_store
use system.image

## Validate the local successor identity, selected kernel, actual root receipt, and disk payload before boot.
export proc self_hosting_verify_bundle(
  bundle: Path,
  expected_generation: Str,
  selected_kernel: Path,
  tools_image: Str,
  expected_receipt: pm_types.GenerationReceipt? = null,
) [fs, process, env, error] -> Result[Unit, Error] {
  let lease = build_store.lease_bundle(bundle)?
  defer {
    if let held = lease {
      let _ = build_store.release_build(held)
    }
  }
  let receipt = generation.read_generation_receipt_file(fp"{bundle}/generation.json")?
  fail "self-hosting bundle receipt differs from the expected receipt" when expected_receipt != null and receipt != expected_receipt
  fail "successor generation differs from the expected generation" unless receipt.generation_sha256 == expected_generation
  let disk = fp"{bundle}/disk.img"
  match image.root_partition(disk) {
    Ok(_) => {}
    Err(_) => { fail "successor disk image is invalid" }
  }
  let handle = fs.tempdir()?
  let extracted = handle.host_path()?
  let rootfs = fp"{extracted}/rootfs.ext4"
  image.extract_root_partition(disk, rootfs)?
  let docker = process.which("docker")?
  let extraction = process.run(process.command_argv(docker, [
    docker, "run", "--rm", "--network", "none", "--memory", "128m",
    "--mount", f"type=bind,src={rootfs},dst=/rootfs.ext4,readonly",
    "--mount", f"type=bind,src={extracted},dst=/extract",
    tools_image, "/usr/sbin/debugfs", "-R", "dump /var/lib/laputa/generation.json /extract/embedded.json", "/rootfs.ext4",
  ], timeout: 10s))?
  fail "cannot read successor root receipt" unless extraction.ok
  fail "successor root receipt differs from its bundle" unless generation.read_generation_receipt_file(fp"{extracted}/embedded.json")? == receipt
  fail "successor kernel differs from the selected PM kernel" unless hash.sha256(fp"{bundle}/vmlinuz")? == hash.sha256(selected_kernel)?
}

proc main(bundle: Path, expected_generation: Str, selected_kernel: Path, tools_image: Str) [fs, process, env, error] {
  self_hosting_verify_bundle(bundle, expected_generation, selected_kernel, tools_image)
}
