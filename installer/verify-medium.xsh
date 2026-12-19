##! Hash the payload partition of the install media against its manifest, as one background phase of an install.
use phase

proc main(device: Str, image_bytes: Str, image_sha256: Str) [fs, io, time, error] {
  let started = time.monotonic()?
  let bytes_to_hash = image_bytes as Int
  let digest = hash.digest_file(fp"{device}", "sha256", bytes_to_hash)?
  let ms = (time.monotonic()? - started) / 1000000
  let actual = digest.hex()

  if actual != image_sha256 {
    phase.phase_emit(.Medium, .Failed, ms, {bytes: bytes_to_hash, sha256: actual, expected: image_sha256})
    return Err(error.failure(f"the payload partition {device} does not match its manifest"))
  }

  phase.phase_emit(.Medium, .Passed, ms, {bytes: bytes_to_hash, sha256: actual, expected: image_sha256})
}
