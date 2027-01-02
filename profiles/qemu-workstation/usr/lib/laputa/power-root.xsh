#!/bin/xsh
##! The root step of the launcher's power entries, which power.xsh runs through doas. Its only input is one word on standard input: poweroff or reboot.
##! It serves the user who has the screen and the keyboard, as the seat service says, and nobody else.
const HOLDER = p"/run/seatd.sock.holder"
const REQUEST_BYTES = 16

proc read_request() -> Result[Str, Error] {
  var text = b""
  while text.len() <= REQUEST_BYTES {
    let part = unix.read_fd(0, REQUEST_BYTES + 1 - text.len())?
    break when part.is_empty()
    text = bytes.concat([text, part])
  }
  let request = text.utf8()?
  guard request in ["poweroff", "reboot"] else { fail "the request is poweroff or reboot" }
  request
}

proc require_seat(name: Str) {
  let pid = HOLDER.read_text() ?? ""
  guard pid != "" else { fail "nobody is at the screen" }
  let holder = fs.stat(fp"/proc/{pid.parse_int()?}")?.uid
  guard holder == user.lookup(name)?.uid else { fail f"{name} is not at the screen" }
}

proc serve() -> Result[Str, Error] {
  let request = read_request()?
  require_seat(env.get("DOAS_USER")?)?
  request
}

match serve() {
  Ok(request) => unix.exec(process.command_argv(fp"/usr/bin/{request}", [request]))
  Err(problem) => {
    eprint f"power: {problem.message}"
    exit 1
  }
}
