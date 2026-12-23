#!/bin/xsh
##! Play gpu-next proof for qemu-tinyland-venus. Runs as laputa against the
##! live tinyland session: the packaged FFmpeg writes a PNG-in-Matroska test
##! pattern, then Play renders it through Vulkan on Mesa's Venus virtio driver
##! and Wayland and exits at end of file. The host GPU executes the
##! work and every frame reaches Tinyland as a dma-buf, which the client's own
##! protocol trace shows. The outer guest proof owns the markers.
error PlayProofError = Failed(phase: Str, message: Str)

const fixture_frames = 10
const text_seconds = 14
const black_frame_png = "iVBORw0KGgoAAAANSUhEUgAAAUAAAADwCAIAAAD+Tyo8AAAA9UlEQVR42u3BAQEAAACCIP+vbkhAAQAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAPBohR0AAeRzGuEAAAAASUVORK5CYII="

proc require(condition: Bool, phase: Str, message: Str) {
  return when condition
  Err(PlayProofError.Failed(phase:, message:))?
}

type TracedBuffers = {imported: List[Str], attached: List[Str]}

# The wl_buffer ids a protocol trace creates from dma-bufs, and those it attaches to a surface.
pure trace_buffers(trace: Str) -> TracedBuffers {
  var imported = []
  var attached = []
  for line in trace.lines() {
    if "zwp_linux_buffer_params_v1" in line and ".create_immed(new id wl_buffer" in line {
      imported += [line.split("new id wl_buffer")[1].split(",")[0]]
    }
    if "wl_surface" in line and ".attach(wl_buffer" in line {
      attached += [line.split(".attach(wl_buffer")[1].split(",")[0]]
    }
  }
  {imported, attached}
}

proc main() [fs, process, env, time, error] {
  let account = user.lookup("laputa")?
  let identity = unix.id()?
  require(identity.uid == account.uid, "play-identity", "Play proof is not running as laputa")
  let runtime = fp"/run/user/{account.uid}"
  let icds = [entry.name for entry in fs.children(p"/usr/share/vulkan/icd.d")?]
  require(icds == ["virtio_icd.json"], "play-icd", f"expected only the Venus ICD, found {icds.join(" ")}")

  let fixture = fp"{runtime}/laputa-play-fixture.mkv"
  fixture.remove()
  let ffmpeg = p"/usr/bin/ffmpeg"
  run $ffmpeg "-hide_banner" "-loglevel" "error" "-filter_complex" "testsrc2=size=320x240:rate=10,format=rgb24" "-frames:v" $fixture_frames "-c:v" "png" $fixture

  let player = p"/usr/bin/player"
  let output = fp"{runtime}/laputa-play-fixture.log"
  output.remove()
  let launched = spawn process.command_argv(
    player,
    ["player", "--no-config", "--vo=gpu-next", "--gpu-context=waylandvk", "--ao=null", "--hwdec=no", "--keep-open=no", "--msg-level=all=info,vo=v", r"--term-playing-msg=PLAY_FIXTURE ${width}x${height} ${video-codec}", fixture],
    stdout: output,
    stderr: output,
    env: {XDG_RUNTIME_DIR: runtime, WAYLAND_DISPLAY: "wayland-0", VK_LOADER_DEBUG: "driver", WAYLAND_DEBUG: "client"},
    timeout: 40s,
  )?
  let result = wait launched
  fixture.remove()
  let log = output.read_text()?
  p"/dev/console".write(f"{log}\n")
  let status = result?
  require(status.ok, "play-exit", "player did not exit cleanly on the fixture")

  require("libvulkan_virtio.so" in log, "play-driver", "the Vulkan loader did not load Mesa's Venus driver")
  require("libvulkan_lvp" not in log and "llvmpipe" not in log and "lavapipe" not in log, "play-software", "a software Vulkan device appeared")
  require("libplacebo: GPU 0: Vulkan device" in log, "play-vulkan", "Play created no Vulkan device")
  require("Virtio-GPU Venus" in log, "play-venus", "Play's Vulkan device is not a Venus device")
  require("vo/gpu-next/wayland: Registered output" in log, "play-wayland", "Play registered no Wayland output")
  require("PLAY_FIXTURE 320x240 png" in log, "play-fixture", "Play did not load the fixture")
  let buffers = trace_buffers(log)
  let presented = [id for id in buffers.attached if id in buffers.imported]
  p"/dev/console".write(f"LAPUTA_TINYLAND_DMABUF_CLIENT imported={buffers.imported.len()} attached={presented.len()} other={buffers.attached.len() - presented.len()}\n")
  require(presented.len() >= fixture_frames, "play-dmabuf", f"Play presented {presented.len()} frames as dma-bufs, expected at least {fixture_frames}")
  play_international_text(runtime)
}

proc play_international_text(runtime: Path) [fs, process, env, time, error] {
  let ffmpeg = p"/usr/bin/ffmpeg"
  let player = p"/usr/bin/player"
  let video = fp"{runtime}/laputa-play-text.mkv"
  let subtitles = fp"{runtime}/laputa-play-text.srt"
  let output = fp"{runtime}/laputa-play-text.log"
  let frame = fp"{runtime}/laputa-play-text.png"
  video.remove()
  frame.write(black_frame_png.base64_decode()?)
  run $ffmpeg "-hide_banner" "-loglevel" "error" "-loop" "1" "-framerate" "1" "-i" $frame "-frames:v" $text_seconds "-c:v" "png" $video
  frame.remove()
  subtitles.write(
    """1
00:00:00,000 --> 00:00:13,000
مرحبا بالعالم
नमस्ते दुनिया
日本語 漢字 中文
👨‍👩‍👧‍👦 🎉
𓀀 𓀁 𓀂
""",
  )
  let launched = spawn process.command_argv(
    player,
    ["player", "--no-config", "--vo=gpu-next", "--gpu-context=waylandvk", "--ao=null", "--hwdec=no", "--keep-open=no", f"--sub-file={subtitles}", "--term-playing-msg=PLAY_TEXT_PLAYING", video],
    stdout: output,
    stderr: output,
    env: {XDG_RUNTIME_DIR: runtime, WAYLAND_DISPLAY: "wayland-0"},
    timeout: 60s,
  )?
  var waited = 0
  while ! output.exists() or ! ("PLAY_TEXT_PLAYING" in output.read_text()?) {
    require(waited < 40, "play-text-start", "Play did not start the subtitle fixture")
    time.sleep(500ms)
    waited += 1
  }
  time.sleep(3s)
  p"/dev/console".write("LAPUTA_PROOF_SCREENSHOT play-text\n")
  let status = wait launched?
  p"/dev/console".write(f"{output.read_text()?}\nuptime {p"/proc/uptime".read_text()?}")
  video.remove()
  subtitles.remove()
  require(status.ok, "play-text-exit", "Play failed on the subtitle fixture")
}

main()
