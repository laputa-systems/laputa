##! Prove the Workstation session in a guest: what a person copies, captures, starts and locks.
##!   xsh tests/integration/workstation_session.xsh -- [--minutes 15]
##! It boots the published qemu-workstation image afresh and discards what the guest writes.
##! The guest asks for the captures that show what its display holds; this side takes and checks them.
use system.build
use system.profile
use system.qemu
use system.types
use vmlib.vm

const CAPTURE = "LAPUTA_PROOF_SCREENSHOT "
const PICTURE = "LAPUTA_SESSION_PICTURE "
# The colors 1a1c20, 81a1c1 and bf616a of Tinyland's lock, the first of which is also behind the launcher's text, and 33cc66 of the page that is open behind it, as numbers.
const CURTAIN = 1711136
const TYPING = 8495553
const REFUSED = 12542314
const PAGE = 3394662
const LAUNCHER_PIXELS = 520 * 328

type Shown = {total: Int, page: Int, curtain: Int, typing: Int, refused: Int}

proc system_of(root: Path) -> Result[types.SystemProfile, Error] {
  let declared = profile.load_system_profile("qemu-workstation", fp"{root}/profiles")?
  {
    ...declared,
    proof.cmdline_flag: "LAPUTA_WORKSTATION_SESSION",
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
    "launcher" => seen.curtain * 2 > LAUNCHER_PIXELS and seen.curtain < LAUNCHER_PIXELS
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
    let _ = qemu.run_until_ready(vm.qemu_config(vm.host_target()?)?, system_of(root)?, outputs, minutes * 60)?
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
  for name in taken { ok = check(outputs, name, console_words(console, PICTURE))? and ok }
  guard ok and taken.len() == 11 else { fail f"the session proof failed with {taken.len()} captures; inspect {outputs.console_log}" }
}
