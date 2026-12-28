#!/bin/xsh
##! Shows and changes the volume of the desktop's sound, which every program shares.
use levels
use sound

const USAGE = """Usage: volume [LEVEL | mute | save]

Without an argument, print the volume.

  35%     set it
  +5%     raise it
  -5%     lower it
  mute    mute it, or end that
  save    save the levels of every sound card now"""

# What WORD makes of the volume BEFORE, or null if it says nothing of the kind.
pure changed(before: levels.Volume, word: Str) -> levels.Volume? {
  return {...before, on: !before.on} when word == "mute"
  return null unless word.ends_with("%")
  let number = word.byte_slice(0, length: word.byte_len() - 1)
  let digits = if number.starts_with("+") or number.starts_with("-") { number.byte_slice(1) } else { number }
  let amount = digits.parse_int()
  match amount {
    Ok(value) => {
      return null when value < 0
      if number.starts_with("+") { {...before, percent: before.percent + value} } else if number.starts_with("-") { {...before, percent: before.percent - value} } else { {...before, percent: value} }
    }
    Err(_) => null
  }
}

proc main(...words: List[Str]) [fs, net, env, process, io, error] {
  if words == ["save"] {
    levels.save()
    return
  }
  if words in [["-h"], ["--help"]] {
    print $USAGE
    return
  }
  let fd = sound.open_card(levels.card_number(levels.LOOPBACK)?)?
  defer unix.close_fd(fd)
  let now = levels.volume(fd)?
  if words.is_empty() {
    print f"{now.percent}% {if now.on { "on" } else { "muted" }}"
    return
  }
  let wanted = if words.len() == 1 { changed(now, words[0]) } else { null }
  if wanted == null {
    eprint $USAGE
    exit 2
  }
  levels.set_volume(fd, wanted)
}

main(@args)
