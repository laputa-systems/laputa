##! Generate tty-term-builtin.h: tmux's built-in terminfo entries.
##!
##! Laputa ships no ncurses, so tmux cannot read a terminfo database for the
##! outer terminal. This compiles the entries Laputa users meet from ncurses'
##! terminfo.src into C tables in tmux's own "name=value" capability format
##! (the format tty_term_read_list produced from tigetstr), keeping only the
##! capabilities tmux's tty_term_codes table knows.
##!
##! Regenerate on the host when ncurses or the tmux release changes:
##!
##!     curl -fsSLO https://ftp.gnu.org/gnu/ncurses/ncurses-6.6.tar.gz
##!     echo '355b4cbbed880b0381a04c46617b7656e362585d52e9cf84a67e2009b749ff11  ncurses-6.6.tar.gz' | sha256sum -c
##!     tar xzf ncurses-6.6.tar.gz ncurses-6.6/misc/terminfo.src
##!     tar xzf tmux-3.7c.tar.gz tmux-3.7c/tty-term.c
##!     xsh gen-tty-term-builtin.xsh -- ncurses-6.6/misc/terminfo.src \
##!         tmux-3.7c/tty-term.c > tty-term-builtin.h

enum Capability { Flag, Number(Str), Sequence(Str), Cancelled }

## The outer terminals tmux must start in on Laputa: its own inner terminal
## (nested tmux), screen, foot (the profile's terminal), xterm and its
## derivatives, and the Linux console or a serial line.
const TERMINALS = [
  "tmux-256color",
  "tmux",
  "screen-256color",
  "screen",
  "foot",
  "foot-direct",
  "xterm-256color",
  "xterm",
  "xterm-direct",
  "alacritty",
  "linux",
  "vt220",
  "vt100",
]

const PRINTABLE = r""" !"#$%&'()*+,-./0123456789:;<=>?@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\]^_`abcdefghijklmnopqrstuvwxyz{|}~"""

pure escapes_next(text: Str) -> Bool {
  var end = text.byte_len()
  var count = 0
  while end > 0 and (text.byte_at(end - 1) ?? 0) == 92 {
    count += 1
    end -= 1
  }

  count % 2 == 1
}

## Split on unescaped commas; terminfo.src escapes a literal comma as \,.
pure split_fields(line: Str) -> List[Str] {
  var current = ""
  var open = false
  let fields: List[Str] = collect {
    for piece in line.split(",") {
      current = if open { current + "," + piece } else { piece }
      open = escapes_next(current)
      yield current.trim() unless open
    }

    yield current.trim() when open
  }
  [field for field in fields if field != ""]
}

## Map every name of every entry to its raw field list, in order.
proc read_entries(source: Path) -> Result[Map[List[Str]]] {
  var lines = []
  var current = ""
  for raw in source.read_bytes()?.lines() {
    continue when raw.starts_with(b"#")
    let line = raw as Str
    continue when line.trim() == ""
    if line.starts_with(" ") or line.starts_with("\t") {
      assert current != "", "continuation line before any entry"
      current += line.trim()
    } else {
      if current != "" {
        lines += [current]
      }

      current = line
    }
  }

  if current != "" {
    lines += [current]
  }

  var entries: Map[List[Str]] = {}
  for line in lines {
    let fields = split_fields(line)
    let names = fields[0].split("|")
    let aliases = if names.len() > 1 { names[..names.len() - 1] } else { names }
    for name in aliases {
      entries[name] = fields[1..]
    }
  }

  entries
}

proc number_text(value: Str) -> Result[Str] {
  let lower = value.lower()
  if lower.starts_with("0x") and value.byte_len() > 2 {
    var number = 0
    for index in range(2, value.byte_len()) {
      let digit = "0123456789abcdef".find(lower.byte_slice(index, 1))
      fail f"invalid terminfo number {value}" when digit == null
      number = number * 16 + digit
    }

    return f"{number}"
  }

  let number = value.parse_int_decimal()?
  if value.starts_with("0") and number != 0 {
    fail f"invalid terminfo number {value}"
  }

  f"{number}"
}

## Capabilities of an entry after use= expansion: the first definition of
## a capability wins, and name@ cancels it for every later use=.
proc resolve(entries: Map[List[Str]], name: Str, seen: List[Str]) -> Result[Map[Capability]] {
  fail f"use= loop at {name}" when name in seen
  if ! (name in entries) {
    fail f"no terminfo entry named {name}"
  }

  var caps: Map[Capability] = {}
  for field in entries.get(name)? {
    var key = field
    var found: Capability = .Flag
    if field.starts_with("use=") {
      let used = resolve(entries, field.byte_slice(4), [@seen, name])?
      for {key: inherited, value: capability} in used {
        if ! (inherited in caps) {
          caps[inherited] = capability
        }
      }

      continue
    } else if field.ends_with("@") {
      key = field.byte_slice(0, field.byte_len() - 1)
      found = .Cancelled
    } else if "=" in field {
      let parts = field.split("=", 1)
      key = parts[0]
      found = Sequence(parts[1])
    } else if "#" in field {
      let parts = field.split("#", 1)
      key = parts[0]
      found = Number(number_text(parts[1])?)
    }

    if ! (key in caps) {
      caps[key] = found
    }
  }

  caps
}

pure simple_escape(byte: Int) -> Int {
  match byte {
    69 | 101 => 27
    110 | 108 => 10
    114 => 13
    116 => 9
    98 => 8
    102 => 12
    115 => 32
    97 => 7
    else => byte
  }
}

pure is_octal(byte: Int) -> Bool {
  byte >= 48 and byte <= 55
}

## terminfo.src string escapes to the bytes tigetstr returns.
pure decode(value: Str) -> List[Int] {
  var index = 0
  let length = value.byte_len()
  let out: List[Int] = collect {
    while index < length {
      let byte = value.byte_at(index) ?? 0
      if byte == 92 and index + 1 < length {
        let next = value.byte_at(index + 1) ?? 0
        index += 2
        if is_octal(next) {
          var code = next - 48
          var digits = 1
          while index < length and digits < 3 and is_octal(value.byte_at(index) ?? 0) {
            code = code * 8 + (value.byte_at(index) ?? 0) - 48
            digits += 1
            index += 1
          }

          yield if code == 0 { 128 } else { code }
        } else {
          yield simple_escape(next)
        }
      } else if byte == 94 and index + 1 < length {
        let next = value.byte_at(index + 1) ?? 0
        index += 2
        yield if next == 63 { 127 } else { next.bit_and(31) }
      } else {
        yield byte
        index += 1
      }
    }
  }
  out
}

proc c_literal(data: List[Int]) -> Result[Str] {
  var out = ""
  for byte in data {
    if byte > 255 {
      fail f"octal escape out of byte range: {byte}"
    }

    if byte == 92 {
      out += r"\\"
    } else if byte == 34 {
      out += "\\\""
    } else if byte == 63 {
      # Avoid C trigraphs.
      out += r"\?"
    } else if byte >= 32 and byte < 127 {
      out += PRINTABLE.byte_slice(byte - 32, 1)
    } else {
      out += f"\\{byte / 64}{byte / 8 % 8}{byte % 8}"
    }
  }

  out
}

proc tmux_codes(source: Path) -> Result[Set[Str]] {
  let code = rx"""\{\s*TTYCODE_\w+,\s*"(\w+)"\s*\}"""
  let names = [code.captures(found.text)[1] for found in code.find(source.read_text()?)]
  set.from(names)
}

proc generate(terminfo: Path, tty_term: Path) {
  let entries = read_entries(terminfo)?
  let known = tmux_codes(tty_term)?
  print "/* Generated by gen-tty-term-builtin.xsh from ncurses 6.6 terminfo.src. */"
  print "/* Do not edit: see that script for the regeneration command. */"
  print ""
  let rows: List[Str] = collect {
    for term in TERMINALS {
      let ident = "tty_term_builtin_" + rx"[^a-z0-9]".replace(term, with: "_")
      let caps = resolve(entries, term, [])?
      print ("static const char *" + ident + "[] = {")
      for {key, value} in caps {
        continue when ! (key in known)
        let data = match value {
          Cancelled => { continue },
          Flag => decode_plain("1"),
          Number(digits) => decode_plain(digits),
          Sequence(source) => decode(source),
        }
        let literal = c_literal(data)?
        print ("\t\"" + key + "=" + literal + "\",")
      }

      print "\tNULL"
      print "};"
      print ""
      yield "\t{ \"" + term + "\", " + ident + " },"
    }
  }
  print "static const struct {"
  print "\tconst char\t *name;"
  print "\tconst char\t**caps;"
  print "} tty_term_builtins[] = {"
  for row in rows {
    print $row
  }

  print "};"
}

pure decode_plain(text: Str) -> List[Int] {
  [text.byte_at(index) ?? 0 for index in range(text.byte_len())]
}

proc main(...argv: List[Str]) {
  guard argv.len() >= 2 else {
    eprint "usage: gen-tty-term-builtin.xsh TERMINFO_SRC TTY_TERM_C > tty-term-builtin.h"
    exit 1
  }
  match generate(fp"{argv[0]}", fp"{argv[1]}") {
    Ok(_) => {}
    Err(failure) => {
      eprint f"gen-tty-term-builtin: {failure.message}"
      exit 1
    }
  }
}
