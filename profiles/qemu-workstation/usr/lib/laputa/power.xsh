#!/bin/xsh
##! The launcher's entries for turning the machine off and restarting it. Each asks for a typed word, because a mistaken Enter would close every window at once.
const ROOT_STEP = "/usr/lib/laputa/power-root.xsh"

type Action = {word: Str, question: Str}

const ACTIONS: Map[Action] = {
  poweroff: {word: "off", question: "Turn the machine off?"},
  reboot: {word: "restart", question: "Restart the machine?"},
}

proc main(...argv: List[Str]) [process, io, error] {
  guard argv.len() == 1 and argv[0] in ACTIONS else {
    eprint "Usage: power.xsh poweroff|reboot"
    exit 2
  }
  let action = ACTIONS.get(argv[0])?
  print f"{action.question} Every window closes at once, and unsaved work is lost."
  io.write_stdout(f"Type {action.word} and press Enter, or only Enter to go back: ")
  io.flush_stdout()
  let typed = io.stdin_line() ?? ""
  return when typed.trim() != action.word
  let request = bytes.from_text(argv[0])
  let asked = process.run(process.command_argv(p"/usr/bin/doas", ["doas", "-n", ROOT_STEP], stdin: request))?
  return when asked.ok
  print "Nothing has changed. Press Enter to close."
  io.flush_stdout()
  let _ = io.stdin_line()
  exit asked.shell_code()?
}

main(@args)
