#!/bin/xsh
##! Decide whether the password on standard input unlocks the desktop of the user who asks. Tinyland runs it through doas, because only root reads /etc/shadow.
##! An account that never had a password has none to ask for, so this accepts anything, and Tinyland then refuses to lock.
proc main() [fs, env, process, io, error] {
  let asking = env.get("DOAS_USER")?
  let password = io.stdin_text()?
  for line in p"/etc/shadow".read_text()?.lines() {
    let fields = line.split(":")
    if fields.len() > 1 and fields[0] == asking {
      let hash = fields[1]
      exit if hash == "" or hash == "*" or applet.verify_password(password, hash) { 0 } else { 1 }
    }
  }

  exit 1
}
main()
