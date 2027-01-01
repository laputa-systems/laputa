##! Generate timeconst.h from a pinned Linux source and a kernel configuration.
use timeconst

# Refuse a changed upstream generator until this port has been reviewed against it.
const upstream_sha256 = "f27a270da894e3019711dda7e44730537db01e94f4838ad56a5cfe6a9ea88000"

cli main(source: Path, config: Path, output: Path) [fs, error] {
  let generator = fp"{source}/kernel/time/timeconst.bc"
  let digest = hash.sha256(generator)?.hex()

  if digest != upstream_sha256 {
    return Err(error.failure(f"upstream timeconst generator changed: {generator} ({digest})"))?
  }

  var values: List[Str] = []
  for line in config.read_text()?.lines() {
    if line.starts_with("CONFIG_HZ=") {
      values += [line.split("=")[1]]
    }
  }

  if values.len() != 1 {
    return Err(error.failure(f"expected exactly one CONFIG_HZ in {config}"))?
  }

  let hz = values[0].parse_int()?
  output.write_atomic(timeconst.linux_timeconst(hz)?)?
}
