##! The password of an installed desktop, which starts locked.
use phase

const USER = "laputa"
const DESKTOP_CONFIG = "etc/tinyland/desktop.conf"
const DOAS_POLICY = """# The installer wrote this policy because the desktop user has a password.
# Wheel members act as root after they type theirs. Root needs none.
permit :wheel
permit nopass root
# The drives command mounts and ejects USB drives through this program, which reads one request and takes no arguments.
permit nopass :wheel as root cmd /usr/lib/laputa/drives-root.xsh args
# The wifi command joins and forgets networks through this program, which reads one request, the password included, and takes no arguments.
permit nopass :wheel as root cmd /usr/lib/laputa/wifi-root.xsh args
# The launcher turns the machine off and restarts it through this program, which reads one word, takes no arguments and serves only the user at the screen.
permit nopass :wheel as root cmd /usr/lib/laputa/power-root.xsh args
"""

## Whether the system at ROOT has a desktop.
export proc has_desktop(root: Path) [fs, error] -> Result[Bool, Error] {
  fp"{root}/{DESKTOP_CONFIG}".exists()?
}

## Ask for the desktop user's password twice, without showing it, until both answers are the same and not empty. Returns its hash.
export proc ask_password() [fs, process, error, io] -> Result[Str, Error] {
  while true {
    let password = tui.read_secret(f"Password for {USER}: ")?
    if password == "" {
      phase.phase_write_line("The password can't be empty.")
    } else if tui.read_secret("Again: ")? != password {
      phase.phase_write_line("The passwords differ.")
    } else {
      return applet.hash_password(password, "sha512")
    }
  }

  fail "no password was given"
}

## Give the desktop user of the system tree at ROOT the password with HASH, make its desktop start locked, and make doas ask for the password.
export proc set_password(root: Path, hash: Str) [fs, error] -> Result[Unit, Error] {
  let shadow = fp"{root}/etc/shadow"
  let lines = shadow.read_text()?.lines()
  guard [line for line in lines if line.starts_with(f"{USER}:")].len() == 1 else { fail f"{shadow} has no single entry for {USER}" }
  let changed: List[Str] = collect {
    for line in lines {
      let fields = line.split(":")
      yield if fields[0] == USER { [USER, hash, @fields[2..]].join(":") } else { line }
    }
  }
  shadow.write(f"{changed.join("\n")}\n")
  let config = fp"{root}/{DESKTOP_CONFIG}"
  config.write(f"{config.read_text()?}lock-at-start yes\n")
  fp"{root}/etc/doas.conf".write(DOAS_POLICY)
}
