#!/bin/xsh
##! Run a command as another user. This program has no privileges: it asks the doas service, answers for the terminal, and passes on how the command ends.
use policy
use wire

const LONGEST_ANSWER = 65536
const CHUNK = 16384
# A terminal that has room takes at least this much at once.
const TYPED_CHUNK = 256
const PATIENCE = 5m
const REFUSED = 1
const SIGNALED = 128
const EACCES = 13
# The flag of a terminal that shows what is typed.
const ECHO = 8

const USAGE = """usage: doas [-n] [-u user] command [argument ...]
       doas [-n] [-u user] -s
       doas -C file [command [argument ...]]

Runs a command as root, or as another user, when /etc/doas.conf permits it.

  -u user  become this user instead of root
  -s       run a shell: $SHELL, or that of your account
  -n       fail instead of asking for a password
  -C file  check a policy, and say what it answers for the command
"""

type Options = {quiet: Bool, shell: Bool, target: Str, check: Str?, argv: List[Str]}

pure parse_options(words: List[Str]) -> Result[Options, Error] {
  var options = Options(quiet: false, shell: false, target: "root", check: null, argv: [])
  var index = 0
  while index < words.len() and words[index].starts_with("-") and words[index] != "-" {
    let word = words[index]
    index += 1
    break when word == "--"
    let letters = word.byte_slice(1)
    for letter in letters {
      match letter {
        "n" => { options = {...options, quiet: true} }
        "s" => { options = {...options, shell: true} }
        "u" | "C" => {
          guard letters == letter else { fail f"-{letter} takes a separate value" }
          guard index < words.len() else { fail f"-{letter} needs a value" }
          options = if letter == "u" { {...options, target: words[index]} } else { {...options, check: words[index]} }
          index += 1
        }
        else => { fail f"-{letter} is not an option" }
      }
    }
  }
  Ok({...options, argv: words[index..]})
}

# What the caller is called in a policy.
proc own_names() -> Result[List[Str], Error] {
  let own = unix.id()?
  Ok([user.by_uid(own.uid)?.name, f"{own.uid}", @[f":{known.gid}" for known in own.groups], @[f":{known.name}" for known in own.groups]])
}

proc check_policy(file: Path, options: Options) -> Result[Int, Error] {
  let rules = policy.parse(file.read_text()?)?
  return Ok(0) when options.argv.is_empty()
  let target = user.lookup(options.target)?
  let answer = policy.decide(rules, own_names()?, [target.name, f"{target.uid}"], options.argv)
  print (if answer == .Free { "permit nopass" } else if answer == .Password { "permit" } else { "deny" })
  Ok(if answer == .No { REFUSED } else { 0 })
}

# Ask in the terminal of this session, whatever the standard streams are.
proc read_password(prompt: Str) -> Result[Str?, Error] {
  let terminal = match unix.open_fd(p"/dev/tty", write: true) {
    Ok(fd) => fd
    Err(_) => { fail "a password is needed, and there is no terminal to ask in" }
  }
  defer unix.close_fd(terminal)
  let attrs = unix.tty_attrs(terminal)?
  unix.set_tty_attrs({...attrs, lflag: attrs.lflag - attrs.lflag.bit_and(ECHO)}, fd: terminal, when: "flush")
  defer {
    unix.set_tty_attrs(attrs, fd: terminal)
    unix.write_all_fd(terminal, b"\n")
  }
  unix.write_all_fd(terminal, bytes.from_text(prompt))
  # A signal ends the wait without input.
  return Ok(null) when unix.poll_fds([{fd: terminal, events: ["readable"]}], PATIENCE)?.is_empty()
  let line = unix.read_fd(terminal, LONGEST_ANSWER)?
  return Ok(null) unless line.ends_with(b"\n")
  Ok(line[0..line.len() - 1].utf8()?)
}

type Terminal = {master: Int, replica: Int, attrs: UnixTtyAttrs}

# A terminal for the command that looks like this one. The command gets it instead of the real one, which stays with the caller's session.
proc new_terminal() -> Result[Terminal, Error] {
  let pair = unix.open_pty()?
  let attrs = unix.tty_attrs(0)?
  unix.set_tty_attrs(attrs, fd: pair.replica)
  let size = unix.window_size(0)?
  unix.set_window_size(size.rows, size.cols, xpixel: size.xpixel, ypixel: size.ypixel, fd: pair.replica)
  Ok(Terminal(master: pair.master, replica: pair.replica, attrs:))
}

# Only a command at the front of a terminal gets one of its own. In the background or in a pipeline it uses the streams as they are.
proc wants_terminal() -> Result[Bool, Error] {
  Ok(unix.isatty(0) and unix.isatty(1) and (unix.foreground_group(0) ?? 0) == process.group_id()?)
}

proc end_as(ended: Bytes) {
  let number = bytes.unpack_le(ended, 1, 1)?
  exit number when bytes.unpack_le(ended, 1, 0)? == 0
  let name = process.signal(f"{number}")?.name
  process.set_signal_action(name, "default") ?? { |_| () }
  process.kill(process.current_pid()?, signal: name)
  exit SIGNALED + number
}

# Carry what is typed to the command and what it writes to the screen, until the service says how it ended.
proc relay(connection: Int, terminal: Terminal?) -> Result[wire.Message?, Error] {
  var typed = b""
  var listening = terminal != null
  var leaving = false
  var ended: wire.Message? = null
  while true {
    var watched = if ended == null { [{fd: connection, events: ["readable"]}] } else { [] }
    if terminal != null {
      if listening { watched += [{fd: terminal.master, events: if typed.is_empty() { ["readable"] } else { ["readable", "writable"] }}] }
      if ended == null and !leaving and typed.is_empty() { watched += [{fd: 0, events: ["readable"]}] }
    }
    # What is left on the terminal after the command ended is there already.
    let ready = if watched.is_empty() { [] } else { unix.poll_fds(watched, if ended == null { null } else { 0ms })? }
    return Ok(ended) when ready.is_empty() and ended != null
    for signal in unix.take_signals()? {
      if signal == "WINCH" {
        if terminal != null {
          let size = unix.window_size(0)?
          unix.set_window_size(size.rows, size.cols, xpixel: size.xpixel, ypixel: size.ypixel, fd: terminal.master)
        }
      } else {
        # The service ends the command now, and says how. A second signal does not wait for that.
        return Ok(null) when leaving
        leaving = true
        linux.shutdown(connection, linux.net_constants().SHUT_WR)
      }
    }
    for entry in ready {
      if entry.fd == connection {
        ended = wire.receive(connection, LONGEST_ANSWER, PATIENCE)?
        return Ok(null) when ended == null
      } else if entry.fd == 0 {
        typed = unix.read_fd(0, CHUNK) ?? b""
        if typed.is_empty() {
          leaving = true
          linux.shutdown(connection, linux.net_constants().SHUT_WR)
        }
      } else if terminal != null {
        if "writable" in entry.events and !typed.is_empty() {
          let count = unix.write_fd(terminal.master, typed.chunks(TYPED_CHUNK)[0])?
          typed = typed[count..]
        }
        if "readable" in entry.events or "hangup" in entry.events {
          # A terminal that no program has open any more answers with an error.
          let output = unix.read_fd(terminal.master, CHUNK) ?? b""
          listening = !output.is_empty()
          unix.write_all_fd(1, output)
        }
      }
    }
  }
}

proc request(options: Options) -> Result[wire.Message?, Error] {
  let connection = match unix.connect_stream(wire.SOCKET, PATIENCE) {
    Ok(fd) => fd
    Err(problem) => {
      fail (if problem.errno == EACCES { "only members of the group wheel may ask" } else { f"the doas service does not answer: {problem.message}" })
    }
  }
  defer unix.close_fd(connection)
  let terminal = if wants_terminal()? { new_terminal()? } else { null }
  let directory = unix.open_fd(p".")?
  let streams = if terminal == null { [0, 1, 2] } else { [terminal.replica, terminal.replica, if unix.isatty(2) { terminal.replica } else { 2 }] }
  let words = [if options.quiet { "n" } else { "" }, options.target, e"TERM" ?? "", @options.argv, ""]
  # A service that refuses at once does not read this. Its answer says why.
  let _ = wire.send(connection, wire.REQUEST, bytes.from_text(words.join("\0")), if terminal == null { [@streams, directory] } else { [@streams, directory, terminal.replica] })
  unix.close_fd(directory)
  if terminal != null { unix.close_fd(terminal.replica) }
  while true {
    let message = wire.receive(connection, LONGEST_ANSWER, PATIENCE)?
    return Ok(message) when message == null
    if message.kind == wire.ASK {
      let password = read_password(f"doas ({user.by_uid(unix.id()?.uid)?.name}@{system.uname()?.nodename}) password: ")?
      guard password != null else { fail "no password was given" }
      wire.send(connection, wire.PASSWORD, bytes.from_text(password))
    } else if message.kind == wire.STARTED {
      return relay(connection, null) when terminal == null
      unix.set_tty_attrs(unix.tty_mode(terminal.attrs, "raw")?, fd: 0)
      defer unix.set_tty_attrs(terminal.attrs, fd: 0, when: "drain")
      return relay(connection, terminal)
    } else {
      return Ok(message)
    }
  }
}

proc main(...words: List[Str]) [fs, net, process, env, time, io, error] {
  if words.is_empty() or words[0] in ["-h", "--help"] {
    print USAGE.trim_end()
    exit if words.is_empty() { REFUSED } else { 0 }
  }
  let parsed = match parse_options(words) {
    Ok(options) => options
    Err(problem) => {
      eprint f"doas: {problem.message}\n{USAGE.trim_end()}"
      exit REFUSED
    }
  }
  if let file = parsed.check {
    match check_policy(fp"{file}", parsed) {
      Ok(status) => { exit status }
      Err(problem) => {
        eprint f"doas: {file}: {problem.message}"
        exit REFUSED
      }
    }
  }
  guard parsed.shell == parsed.argv.is_empty() else {
    eprint f"doas: {if parsed.shell { "-s takes no command" } else { "no command is given" }}"
    exit REFUSED
  }
  let options = if parsed.shell { {...parsed, argv: [e"SHELL" ?? user.by_uid(unix.id()?.uid)?.shell]} } else { parsed }
  unix.signal_setup(["HUP", "INT", "QUIT", "TERM", "WINCH"])
  match request(options) {
    Err(problem) => {
      eprint f"doas: {problem.message}"
      exit REFUSED
    }
    Ok(message) => {
      if message == null {
        eprint "doas: the service did not say how the command ended"
        exit REFUSED
      }
      end_as(message.body) when message.kind == wire.ENDED
      eprint f"doas: {message.body[1..].utf8()?}"
      exit bytes.unpack_le(message.body, 1, 0)?
    }
  }
}
