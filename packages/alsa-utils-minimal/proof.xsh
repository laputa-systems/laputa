##! XSH module `proof` package and build operations.
use pm.proof
use pm.util as pm_util

const square_wav = b"RIFFD\0\0\0WAVEfmt \x10\0\0\0\x01\0\x01\0@\x1f\0\0\x80>\0\0\x02\0\x10\0data \0\0\0\0\x10\0\x10\0\x10\0\x10\0\xf0\0\xf0\0\xf0\0\xf0\0\x10\0\x10\0\x10\0\x10\0\xf0\0\xf0\0\xf0\0\xf0"

const kind = "proof-alsa-utils-minimal"

type ToolRun = {code: Int, stdout: Str, stderr: Str}

proc tool(root: Path, name: Str, args: List[Str]) [fs, process, env, error] -> Result[ToolRun] {
  let os = system.uname()?
  let loader = fp"{root}/usr/lib/ld-musl-{os.machine}.so.1"
  let program = fp"{root}/usr/bin/{name}"

  let result = env ({
    LD_LIBRARY_PATH: fp"{root}/usr/lib".display(),
    ALSA_CONFIG_DIR: fp"{root}/usr/share/alsa".display(),
  }) {
    run.capture --text $loader $program @args
  }?

  {code: result.status.exit_code()?, stdout: result.stdout, stderr: result.stderr}
}

proc expect_ok(root: Path, name: Str, args: List[Str]) -> Result[ToolRun] {
  let result = tool(root, name, args)?
  proof.ensure(result.code == 0, kind, f"{name} {args.join(" ")} exited {result.code}: {result.stderr.trim()}")
  result
}

proc main(root = p"/rootfs") [fs, process, env, error] {
  proof.package_metadata(root, "alsa-utils-minimal")

  proof.target_elf(root, p"usr/bin/aplay", "alsa-utils-minimal")

  if pm_util.build_arch()? != pm_util.target_arch()? {
    print f"alsa-utils-minimal ok: cross-built {pm_util.target_arch()?}"
    return
  }

  let aplay = expect_ok(root, "aplay", ["--version"])?
  proof.ensure(
    aplay.stdout.trim() == "aplay: version 1.2.16 by Jaroslav Kysela <perex@perex.cz>",
    kind,
    f"unexpected aplay version: {aplay.stdout.trim()}",
  )

  let tmp = fp"{root}/var/tmp/proof-alsa-utils-minimal"
  tmp.remove()
  tmp.mkdir(true)
  defer tmp.remove()

  let wav = fp"{tmp}/square.wav"
  wav.write(square_wav)
  let played = expect_ok(root, "aplay", ["-D", "null", wav.display()])?
  let playing = f"Playing WAVE '{wav}' : Signed 16 bit Little Endian, Rate 8000 Hz, Mono"
  proof.ensure(played.stderr.trim() == playing, kind, f"unexpected aplay report: {played.stderr.trim()}")

  let recorded = fp"{tmp}/capture.wav"
  let capture = expect_ok(
    root,
    "arecord",
    ["-D", "null", "-d", "1", "-f", "S16_LE", "-r", "8000", "-c", "1", "-t", "wav", recorded.display()],
  )?
  proof.ensure(
    capture.stderr.trim() == f"Recording WAVE '{recorded}' : Signed 16 bit Little Endian, Rate 8000 Hz, Mono",
    kind,
    f"unexpected arecord report: {capture.stderr.trim()}",
  )
  let wave = recorded.read_bytes()?
  proof.ensure(wave.len() == 16044, kind, f"arecord wrote {wave.len()} bytes, expected 16044")
  proof.ensure(
    wave[0..4] == b"RIFF" and wave[8..16] == b"WAVEfmt " and wave[36..40] == b"data",
    kind,
    "arecord did not write a WAVE header",
  )
  let _ = expect_ok(root, "aplay", ["-D", "null", "-q", recorded.display()])?

  print "alsa-utils-minimal ok: WAVE playback and capture on the null PCM"
}
