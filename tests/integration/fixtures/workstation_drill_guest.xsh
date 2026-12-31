##! What the drills in a Workstation guest share: checks the host prints, requests to the host, and the desktop user at the keyboard.
use qemu-workstation-input as input
use qemu-workstation-proof as desk

const KEY_A = 30
const KEY_B = 48
const KEY_3 = 4
const KEY_LEFTSHIFT = 42
const KEY_ENTER = 28

## How a program ended, and everything it printed.
export type Answer = {code: Int, said: Str}

## Report the check NAME to the host, and end the drill when it did not hold.
export proc expect(name: Str, held: Bool, detail: Str) {
  let shown = detail.trim().replace("\n", with: " | ")
  desk.say(f"LAPUTA_DRILL_CHECK {name} {if held { "ok" } else { "FAILED" }}: {shown}")
  guard held else { fail f"{name}: {shown}" }
}

## Ask the host to change the machine. The time keeps two equal requests apart.
export proc host(request: Str) {
  desk.say(f"LAPUTA_DRILL_HOST {time.monotonic()?} {request}")
}

## Run the XSH program ARGV as the desktop user, with the environment of the session.
export proc as_user(argv: List[Str], input_text: Str = "") -> Result[Answer, Error] {
  let output = p"/run/laputa-drill-output"
  let environment = {HOME: "/home/laputa", USER: "laputa", LOGNAME: "laputa", SHELL: "/bin/xshi", PATH: "/usr/bin:/bin", LANG: "C.UTF-8", TERM: "linux", TINYLAND_CONTROL: f"{desk.session()?.socket}"}
  let status = process.run(process.command_argv(p"/usr/bin/su", ["su", "-p", "laputa", "-s", "/usr/bin/xsh", @argv], p"/home/laputa", environment, stdin: bytes.from_text(input_text), stdout: output, stderr: output))?
  Answer(code: status.shell_code()?, said: output.read_bytes()?.decode_lossy())
}

## Whether the session is locked.
export proc is_locked(session: desk.Session) -> Result[Bool, Error] {
  json.get(desk.request(session.socket, {request: "state"})?, ["state", "locked"])?.require(Bool)?
}

## Type the password that the drill's setup gave the desktop user.
export proc unlock(session: desk.Session, keyboard: Int) {
  input.chord(keyboard, [KEY_A])
  input.chord(keyboard, [KEY_LEFTSHIFT, KEY_B])
  input.chord(keyboard, [KEY_3])
  input.chord(keyboard, [KEY_ENTER])
  time.sleep(3s)
  expect("unlocked", ! is_locked(session)?, "with the password")
}

## Start the launcher entry ENTRY as the launcher does, in a terminal, and return how many windows there were before.
export proc start_entry(session: desk.Session, entry: Str) -> Result[Int, Error] {
  let command = [line for line in fp"/usr/share/applications/{entry}.desktop".read_text()?.lines() if line.starts_with("Exec=")][0][5..]
  let count = desk.desktop(session.socket)?.windows.len()
  desk.act(session.socket, ["spawn", "/usr/bin/xtty", "--windowed", "--", @command.words()])
  count
}

## Wait for the window that ENTRY opens beside COUNT others.
export proc wait_entry(session: desk.Session, entry: Str, count: Int) {
  let _ = desk.wait_windows(session.socket, count + 1, f"{entry} opened no window", 30)?
}

## Press Enter in the terminal of ENTRY, which closes it and leaves COUNT windows.
export proc close_entry(session: desk.Session, keyboard: Int, entry: Str, count: Int) {
  input.chord(keyboard, [KEY_ENTER])
  let _ = desk.wait_windows(session.socket, count, f"{entry} stayed after Enter", 20)?
}

## Tell the host how the drill ended.
export proc finish(outcome: Result[Unit, Error]) [fs, error] {
  match outcome {
    Ok(_) => desk.say("LAPUTA_DRILL_OK")
    Err(problem) => desk.say(f"LAPUTA_DRILL_FAILED {problem.message.replace("\n", with: " | ")}")
  }
}
