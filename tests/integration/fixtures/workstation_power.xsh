#!/usr/bin/xsh
##! The power drill inside a Workstation guest, as root: tests/integration/workstation_power.xsh starts it. LAPUTA_POWER_STEP on the kernel command line says what this boot does before it ends.
use drill-guest as guest
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const SCRIPT = "/usr/lib/laputa-drill/drill.xsh"
const KEY_LEFTSHIFT = 42
const KEY_ENTER = 28
const KEYS: Map[Int] = {
  a: 30, b: 48, d: 32, e: 18, f: 33, o: 24, p: 25, r: 19, s: 31, t: 20, w: 17, "3": 4, " ": 57,
}
const KEPT = p"/home/laputa/kept.bin"
# What ext4, with and without a journal, and XFS say when they were not unmounted.
const REPAIRED = rx"mounting unchecked fs|recovery complete|recovering journal|Starting recovery|orphan cleanup"

proc step() -> Result[Str, Error] {
  [word for word in p"/proc/cmdline".read_text()?.words() if word.starts_with("LAPUTA_POWER_STEP=")][0].split("=")[1]
}

pure content(name: Str) -> Bytes {
  bytes.concat([bytes.from_text(f"{name} {line}\n") for line in range(400000)])
}

# What the last boot left: a file that nobody told the kernel to write out, and a filesystem that the kernel mounts as it is or repairs first.
proc look(last: Str, clean: Bool) {
  let repairs = [line for line in linux.dmesg()? if REPAIRED.matches(line)]
  guest.expect(f"filesystem-after-{last}", repairs.is_empty() == clean, if repairs.is_empty() { "nothing to repair" } else { repairs.join("; ") })
  guest.expect(f"file-after-{last}", KEPT.read_bytes() == Ok(content(last)), f"{KEPT}") when clean
}

proc type_line(keyboard: Int, text: Str) {
  for letter in text {
    let key = KEYS.get(letter.lower())?
    input.chord(keyboard, if letter.lower() == letter { [key] } else { [KEY_LEFTSHIFT, key] })
    time.sleep(100ms)
  }
  input.chord(keyboard, [KEY_ENTER])
}

# What the root step behind the launcher's entries says to USER_NAME, who asks it for REQUEST.
proc refused(user_name: Str, request: Str) -> Result[Str, Error] {
  let output = p"/run/laputa-drill-power"
  let status = process.run(process.command_argv(p"/usr/lib/laputa/power-root.xsh", ["power-root.xsh"], env: {DOAS_USER: user_name}, stdin: bytes.from_text(request), stdout: output, stderr: output))?
  guard status.shell_code()? == 1 else { fail f"power-root.xsh served {user_name}" }
  output.read_text()?.trim()
}

# The launcher's entry turns the machine off without a password, but only after the word is typed.
proc leave_from_launcher(session: desk.Session) {
  let stranger = refused("root", "poweroff")?
  guest.expect("power-needs-the-seat", stranger == "power: root is not at the screen", stranger)
  let other = refused("laputa", "halt")?
  guest.expect("power-knows-two-requests", other == "power: the request is poweroff or reboot", other)
  KEPT.write(content("poweroff"))
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  defer unix.close_fd(keyboard)
  time.sleep(3s)
  if guest.is_locked(session) { guest.unlock(session, keyboard) }
  let count = guest.start_entry(session, "poweroff")?
  guest.wait_entry(session, "poweroff", count)
  time.sleep(3s)
  guest.close_entry(session, keyboard, "poweroff", count)
  guest.expect("a-mistaken-enter-changes-nothing", true, "the entry closed and the session went on")
  let again = guest.start_entry(session, "poweroff")?
  guest.wait_entry(session, "poweroff", again)
  time.sleep(3s)
  type_line(keyboard, "off")
}

# What a person meets who wants the machine to do NAME: without doas it says what to type, doas wants the password, and with it, typed in the terminal, the machine goes down.
proc leave(session: desk.Session, name: Str) {
  let plain = guest.as_user([SCRIPT, "plain", name])?
  guest.expect(f"{name}-needs-root", plain.code == 1 and plain.said == f"{name}: only root can do this, and nothing has changed. Type: doas {name}\n", plain.said)
  KEPT.write(content(name))
  let asked = guest.as_user([SCRIPT, "asked", name])?
  guest.expect(f"{name}-needs-the-password", asked.code == 1 and "a password is needed" in asked.said, asked.said)
  let keyboard = input.open_device("QEMU Virtio Keyboard")?
  defer unix.close_fd(keyboard)
  time.sleep(3s)
  if guest.is_locked(session) { guest.unlock(session, keyboard) }
  type_line(keyboard, f"doas {name}")
  for _ in range(100) {
    break when ! [entry for entry in process.list()? if entry.command == "doas"].is_empty()
    time.sleep(100ms)
  }
  time.sleep(2s)
  type_line(keyboard, "aB3")
}

proc drill() -> Result[Unit, Error] {
  let session = desk.session()?
  desk.wait_file(session.socket, "the desktop did not start", 120)
  let _ = desk.wait_windows(session.socket, 1, "the session did not start with one terminal", 120)?
  match step()? {
    "poweroff" => leave_from_launcher(session)
    "reboot" => {
      look("poweroff", true)
      leave(session, "reboot")
    }
    "cut" => {
      look("reboot", true)
      KEPT.write(content("cut"))
      fs.sync()
      desk.say("LAPUTA_DRILL_OK")
    }
    # Without this boot the checks before could pass only because the kernel never prints those words.
    "after-cut" => {
      look("cut", false)
      desk.say("LAPUTA_DRILL_OK")
    }
    else => { fail "unknown step" }
  }
}

proc main(...argv: List[Str]) [fs, process, env, net, time, io, error] {
  match argv {
    ["plain", name] => unix.exec(process.command_argv(fp"/usr/bin/{name}", [name]))
    ["asked", name] => unix.exec(process.command_argv(p"/usr/bin/doas", ["doas", "-n", name]))
    else => {
      if let Err(problem) = drill() { desk.say(f"LAPUTA_DRILL_FAILED {problem.message.replace("\n", with: " | ")}") }
    }
  }
}
