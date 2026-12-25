##! Prove the Workstation session in a guest: what a person copies, captures, starts and locks, and what the status bar shows.
##!   xsh tests/integration/workstation_session.xsh -- [--minutes 15]
##! It boots the published qemu-workstation image afresh and discards what the guest writes.
##! The guest asks for the captures that show what its display holds; this side takes and checks them.
use system.build
use system.profile
use system.qemu
use system.types
use system.workstation_proof
use vmlib.vm

const CAPTURE = "LAPUTA_PROOF_SCREENSHOT "
const PICTURE = "LAPUTA_SESSION_PICTURE "
# The colors 1a1c20, 81a1c1 and bf616a of Tinyland's lock, the first of which is also behind the text of the launcher and the bar, and 33cc66 of the page that is open behind it, as numbers.
const CURTAIN = 1711136
const TYPING = 8495553
const REFUSED = 12542314
const PAGE = 3394662
const LAUNCHER_PIXELS = 520 * 328
# The bar's rows at the top of the output, and the columns at their right end that hold its clock.
const BAR_HEIGHT = 28
const CLOCK_WIDTH = 100
# The captures of the bar, in each of which it says something else, the clock left aside.
const BAR_STATES = ["bar", "bar-notified", "bar-muted", "bar-offline", "bar-workspace"]
const CAPTURES = 20

# A bar without its clock, the clock, and how many of its pixels have its background color, the color of the page and the one behind a notification.
type Strip = {text: Bytes, clock: Bytes, background: Int, page: Int, accent: Int}

type Shown = {total: Int, page: Int, curtain: Int, typing: Int, refused: Int}

proc system_of(root: Path) -> Result[types.SystemProfile, Error] {
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  {
    ...declared,
    proof.ready_marker: "LAPUTA_SESSION_OK",
    proof.failure_marker: "LAPUTA_SESSION_FAILED",
  }
}

proc outputs_of(root: Path) -> Result[build.ProfileOutputs, Error] {
  let image = build.outputs(fp"{root}/target/laputa/qemu-workstation")
  {...build.outputs(fp"{root}/target/laputa/qemu-workstation/session"), disk: image.disk, kernel: image.kernel}
}

pure console_words(console: Str, prefix: Str) -> List[List[Str]] {
  [line[prefix.byte_len()..].words() for line in console.replace("\r", with: "").lines() if line.starts_with(prefix)]
}

# The pixels of a P6 image, whose header has three lines.
proc rgb(image: Path) -> Result[Bytes, Error] {
  let data = image.read_bytes()?
  var at = 0
  for _ in range(3) {
    while data.byte_at(at) != 10 { at += 1 }
    at += 1
  }
  data[at..]
}

proc shown(image: Path) -> Result[Shown, Error] {
  let pixels = rgb(image)?
  var seen = {total: pixels.len() / 3, page: 0, curtain: 0, typing: 0, refused: 0}
  for index in range(seen.total) {
    let color = (pixels.byte_at(index * 3) ?? 0) * 65536 + (pixels.byte_at(index * 3 + 1) ?? 0) * 256 + (pixels.byte_at(index * 3 + 2) ?? 0)
    if color == CURTAIN { seen.curtain += 1 } else if color == TYPING { seen.typing += 1 } else if color == REFUSED { seen.refused += 1 } else if color == PAGE { seen.page += 1 }
  }
  seen
}

pure count(pixels: Bytes, color: Bytes) -> Int {
  [at for at in range(pixels.len() / 3) if pixels[at * 3..at * 3 + 3] == color].len()
}

proc strip(image: Path) -> Result[Strip, Error] {
  let data = image.read_bytes()?
  let pixels = rgb(image)?
  let header = data[..data.len() - pixels.len()] as Str
  let width = header.split("\n")[1].words()[0] as Int
  let ends = (width - CLOCK_WIDTH) * 3
  let rows = [pixels[row * width * 3..(row + 1) * width * 3] for row in range(BAR_HEIGHT)]
  let all = bytes.concat(rows)
  {text: bytes.concat([row[..ends] for row in rows]), clock: bytes.concat([row[ends..] for row in rows]), background: count(all, b"\x1a\x1c\x20"), page: count(all, b"\x33\xcc\x66"), accent: count(all, b"\x81\xa1\xc1")}
}

# Whether the captures of the bar differ where they should.
proc check_bar(outputs: build.ProfileOutputs) -> Result[Bool, Error] {
  let states = [strip(qemu.capture_path(outputs, name))? for name in BAR_STATES]
  let later = strip(qemu.capture_path(outputs, "bar-later"))?
  let online = strip(qemu.capture_path(outputs, "bar-online"))?
  let gone = strip(qemu.capture_path(outputs, "bar-gone"))?
  let pixels = states[0].text.len() / 3 + states[0].clock.len() / 3
  let drawn = [state for state in [@states, later] if state.background * 4 > pixels * 3 and state.background < pixels]
  let different = [state.text.sha256().hex() for state in states] |> unique-by .
  let last = states[states.len() - 1]
  let results = [
    {name: "drawn", ok: drawn.len() == states.len() + 1},
    {name: "changes", ok: different.len() == states.len()},
    {name: "notified", ok: states[1].accent > states[0].accent + BAR_HEIGHT * 100},
    {name: "online-again", ok: online.text == states[0].text},
    {name: "clock", ok: later.text == last.text and later.clock != last.clock},
    {name: "gone", ok: gone.background == 0},
  ]
  for result in results { print f"LAPUTA_SESSION_BAR {result.name} {if result.ok { "ok" } else { "FAILED" }}" }
  [result for result in results if ! result.ok].is_empty()
}

proc check(outputs: build.ProfileOutputs, name: Str, digests: List[List[Str]]) -> Result[Bool, Error] {
  let image = qemu.capture_path(outputs, name)
  if name == "picture" {
    let digest = rgb(image)?.sha256().hex()
    let reported = [words[1] for words in digests if words[0] == name]
    let ok = reported == [digest]
    print f"LAPUTA_SESSION_DISPLAY {name} {if ok { "ok" } else { "FAILED" }} display={digest} screenshot={reported.join(" ")}"
    return ok
  }
  let seen = shown(image)?
  let only_lock = seen.curtain + seen.typing + seen.refused == seen.total and seen.curtain * 10 > seen.total * 9
  let ok = match name {
    "switched-away" => seen.page == 0
    "launcher" => {
      let above = strip(image)?.background
      (seen.curtain - above) * 2 > LAUNCHER_PIXELS and seen.curtain - above < LAUNCHER_PIXELS
    }
    # The browser's own notice about full screen lies below the bar's rows.
    "bar-fullscreen" => {
      let top = strip(image)?
      top.page * 3 == top.text.len() + top.clock.len() and seen.page * 100 > seen.total * 95 and seen.curtain == 0
    }
    "locked-refused" => only_lock and seen.refused > 0 and seen.typing == 0
    else => only_lock and seen.typing + seen.refused > 0
  }
  print f"LAPUTA_SESSION_DISPLAY {name} {if ok { "ok" } else { "FAILED" }} pixels={seen.total} curtain={seen.curtain} box={seen.typing + seen.refused} page={seen.page} other={seen.total - seen.page - seen.curtain - seen.typing - seen.refused}"
  ok
}

cli main(minutes = 15, guest = false) [fs, process, net, env, time, io, error] {
  guard minutes > 0 else { fail "--minutes must be positive" }
  let script = path.absolute(process.script_path()?)?.resolve()?
  let root = script.parent().parent().parent()
  let outputs = outputs_of(root)?
  if guest {
    let system = system_of(root)?
    let proof = workstation_proof.proof_disk(system, root, outputs.root, ["qemu-workstation-session.xsh"])?
    let _ = qemu.run_until_ready(vm.qemu_config(vm.host_target()?)?, system, outputs, minutes * 60, proof_disk: proof)?
    return
  }

  outputs.root.mkdir()
  outputs.console_log.remove()
  let running = spawn process.command_argv(p"/proc/self/exe".readlink()?, ["xsh", script, "--", "--guest", "--minutes", f"{minutes}"], cwd: root)?
  var taken: List[Str] = []
  var ended: Status? = null
  while ended == null {
    if let event = process.wait_timeout([running], 500ms)? { ended = event.status }
    let console = if outputs.console_log.exists() { outputs.console_log.read_text()? } else { "" }
    for words in console_words(console, CAPTURE) {
      if words[0] not in taken and ended == null {
        qemu.qmp_screenshot(outputs.qmp_socket, qemu.capture_path(outputs, words[0]), 10000)
        taken += [words[0]]
      }
    }
  }

  let console = outputs.console_log.read_text()?
  for line in console.replace("\r", with: "").lines() {
    print $line when line.starts_with("LAPUTA_SESSION_")
  }
  var ok = ended?.ok ?? false
  let bar_captures = [@BAR_STATES, "bar-online", "bar-later", "bar-gone"]
  for name in taken { ok = check(outputs, name, console_words(console, PICTURE))? and ok when name not in bar_captures }
  ok = check_bar(outputs)? and ok when [name for name in bar_captures if name not in taken].is_empty()
  guard ok and taken.len() == CAPTURES else { fail f"the session proof failed with {taken.len()} captures; inspect {outputs.console_log}" }
}
