#!/bin/xsh
##! less: page through files and pipes on a terminal. Laputa's own, for people, mandoc, git and gh. It is not a port of GNU less.
use document as documents
use text as texts

const USAGE = """Usage: less [-FiRX] [+COMMAND] [-T TAGS -t TAG] [FILE]...

Shows files, or standard input, one screen at a time. If standard output is not
a terminal, it copies its input unchanged.

  -F  exit at once if everything fits on one screen
  -i  ignore case in searches
  -T TAGS -t TAG  start at TAG of a ctags file, as mandoc asks for
  +COMMAND  type COMMAND first, such as +G or +/error
  -R, -X  accepted: colors always show, and quitting always restores the screen

Keys, with an optional count before them:
  Space f PgDn    b PgUp       a screen forward, back
  d  u                         half a screen forward, back
  j Enter Down    k Up         a line forward, back
  g Home          G End        the start, the end; 20g goes to line 20
  /TEXT  ?TEXT    n  N         search forward, back; repeat, repeat backward
  :n  :p                       the next file, the previous one
  r  Ctrl-Z  q                 repaint, suspend, quit; Ctrl-C stops a search

Searches are regular expressions. Only colors take effect: other control
characters in a file are shown as text such as ^[. LESS may hold F and i."""
const HELP = "Space/b screen  d/u half  j/k line  g/G ends  / ? search  n/N again  :n/:p file  q quit"

const SCAN = 262144
const MANY = 1000000
const ESCAPE_WAIT = 50ms
const PATIENCE = 100ms
const CONTROL_C = "\u{3}"
const ESC = "\u{1b}"
const CLEAN_NAME = rx"[\x00-\x1f\x7f-\x9f]"
const SEQUENCE = rx"^\x1b(?:\[[0-?]*[ -/]*[@-~]|O[@-~])"
const NAMED: Map[Str] = {
  "\u{1b}[A": "up", "\u{1b}OA": "up", "\u{1b}[B": "down", "\u{1b}OB": "down",
  "\u{1b}[5~": "pageup", "\u{1b}[6~": "pagedown",
  "\u{1b}[H": "home", "\u{1b}OH": "home", "\u{1b}[1~": "home", "\u{1b}[7~": "home",
  "\u{1b}[F": "end", "\u{1b}OF": "end", "\u{1b}[4~": "end", "\u{1b}[8~": "end",
}

type Options = {once: Bool, ignore_case: Bool, commands: Str, tags: Str, tag: Str, files: List[Str]}

# The first row on the screen: a line, and which of its rows.
type Place = {line: Int, row: Int}

type Search = {pattern: Regex, backward: Bool}

# What someone asked for: go on, leave this file for another one, or leave.
enum Wish: Str { Stay = "stay", Next = "next", Previous = "previous", Quit = "quit" }

type State = {
  doc: documents.Document,
  tty: Int,
  rows: Int,
  cols: Int,
  top: Place,
  search: Search?,
  found: Int,
  typed: Bytes,
  message: Str,
  interrupted: Bool,
  wish: Wish,
  signal: Str,
  gone: Bool,
}

type Screen = {rows: List[Str], after: Place, shown: Int, complete: Bool}

type Press = {key: Str, rest: Bytes}

# The first key in what was typed, or null while a sequence is incomplete.
pure first_key(typed: Bytes, settled: Bool) -> Press? {
  return null when typed.is_empty()
  let head = typed.byte_at(0) ?? 0
  if head == 27 {
    let text = typed.slice(0, length: if typed.len() < 32 { typed.len() } else { 32 }).decode_lossy()
    let sequences = SEQUENCE.find(text)
    if ! sequences.is_empty() {
      let sequence = sequences[0].text
      return {key: NAMED.get(sequence) ?? "unknown", rest: typed.slice(sequence.byte_len())}
    }
    return null when ! settled and typed.len() < 32
    return {key: ESC, rest: typed.slice(1)}
  }

  let length = if head < 192 { 1 } else if head < 224 { 2 } else if head < 240 { 3 } else { 4 }
  if typed.len() < length {
    return if settled { {key: "unknown", rest: b""} } else { null }
  }
  {key: typed.slice(0, length:).utf8() ?? "unknown", rest: typed.slice(length)}
}

proc layout(state: State, line: documents.Line) -> List[Str] {
  let pattern = if let search = state.search { search.pattern } else { null }
  texts.rows(line.data.decode_lossy(), state.cols, search: pattern)
}

proc page_rows(state: State) -> Int {
  if state.rows > 1 { state.rows - 1 } else { 1 }
}

proc screen_at(state: State, top: Place) -> Result[Screen, Error] {
  let page = page_rows(state)
  var shown: List[Str] = []
  var at = top
  while shown.len() < page {
    guard let line = documents.line_at(state.doc, at.line)? else { break }
    let laid = layout(state, line)
    let from = if at.row < laid.len() { at.row } else { laid.len() - 1 }
    let room = page - shown.len()
    if laid.len() - from > room {
      shown += laid[from..from + room]
      return {rows: shown, after: {line: at.line, row: from + room}, shown: line.start + line.data.len(), complete: false}
    }
    shown += laid[from..]
    at = {line: line.next, row: 0}
  }
  Ok({rows: shown, after: at, shown: at.line, complete: at.line >= state.doc.size and state.doc.ended})
}

proc back(state: State, from: Place, count: Int) -> Result[Place, Error] {
  var at = from
  var left = count
  while left > 0 {
    if at.row >= left {
      return {line: at.line, row: at.row - left}
    }
    left -= at.row
    break when at.line == 0
    let before = documents.line_before(state.doc, at.line)?
    guard let line = documents.line_at(state.doc, before)? else { break }
    at = {line: before, row: layout(state, line).len()}
  }
  Ok({line: at.line, row: 0})
}

proc last_page(state: State) -> Result[Place, Error] {
  back(state, {line: state.doc.size, row: 0}, page_rows(state))?
}

proc forward(state: State, from: Place, count: Int) -> Result[Place, Error] {
  var at = from
  var left = count
  while left > 0 {
    guard let line = documents.line_at(state.doc, at.line)? else { break }
    let height = layout(state, line).len()
    if at.row + left < height {
      return {line: at.line, row: at.row + left}
    }
    left -= height - at.row
    at = {line: line.next, row: 0}
  }
  Ok(at)
}

type Size = {rows: Int, cols: Int}

proc size_of(tty: Int) -> Size {
  if let Ok(size) = unix.window_size(tty) {
    if size.rows > 0 and size.cols > 0 {
      return {rows: size.rows, cols: size.cols}
    }
  }
  {rows: 24, cols: 80}
}

# Waits for a key, for more of a pipe, or for a signal, and takes in whatever came.
proc listen(state: State, reading: Bool, timeout: Duration?) -> Result[State, Error] {
  var next = state
  let from_pipe = reading and ! state.doc.ended
  let entries = if from_pipe {
    [{fd: state.tty, events: ["readable"]}, {fd: state.doc.fd, events: ["readable"]}]
  } else {
    [{fd: state.tty, events: ["readable"]}]
  }
  let events = unix.poll_fds(entries, timeout:)?
  for signal in unix.take_signals()? {
    if signal == "WINCH" {
      let size = size_of(next.tty)
      let row = next.top.row * next.cols / size.cols
      next = {...next, rows: size.rows, cols: size.cols, top: {line: next.top.line, row}}
    } else {
      next = {...next, signal, wish: .Quit}
    }
  }
  for event in events {
    if event.fd == state.tty {
      let part = if "readable" in event.events { unix.read_fd(state.tty, 4096) ?? b"" } else { b"" }
      if part.is_empty() {
        next = {...next, gone: true, wish: .Quit}
      } else {
        next.typed = bytes.concat([next.typed, part])
      }
    } else {
      next.doc = documents.more(next.doc)?
    }
  }
  Ok(next)
}

# The same during long work, which Ctrl-C ends; other keys wait their turn.
proc busy(state: State, reading: Bool, timeout: Duration?) -> Result[State, Error] {
  var next = listen(state, reading, timeout)?
  if b"\x03" in next.typed {
    next = {...next, typed: b"", message: "Interrupted", interrupted: true}
  }
  Ok(next)
}

pure stopped(state: State) -> Bool {
  state.interrupted or state.wish == .Quit
}

proc draw(state: State, screen: Screen, prompt: Str) -> Result[Unit, Error] {
  let page = page_rows(state)
  let body: List[Str] = collect {
    for index in range(page) {
      yield f"{ESC}[{index + 1};1H{ESC}[0m{ESC}[2K{if index < screen.rows.len() { screen.rows[index] } else { "~" }}"
    }
  }
  let status = if prompt != "" {
    tui.cell_clip(prompt, state.cols - 1)
  } else {
    let text = if state.message != "" { state.message } else { progress(state, screen) }
    f"{ESC}[7m{tui.cell_clip(text, state.cols - 1)}{ESC}[0m"
  }
  let frame = f"{ESC}[?2026h{body.join("")}{ESC}[{state.rows};1H{ESC}[0m{ESC}[2K{status}{ESC}[?2026l"
  unix.write_all_fd(1, bytes.from_text(frame))
}

pure progress(state: State, screen: Screen) -> Str {
  let place = if screen.complete {
    if state.doc.size >= documents.KEPT and ! state.doc.seekable { "(END, only the first 256 MiB are kept)" } else { "(END)" }
  } else if state.doc.ended {
    f"{screen.shown * 100 / state.doc.size}%"
  } else {
    ":"
  }
  let room = state.cols - place.byte_len() - 2
  if state.doc.name == "" or room < 1 { place } else { f"{tui.cell_clip(CLEAN_NAME.replace(state.doc.name, with: "?"), room)} {place}" }
}

proc say(state: State, text: Str) -> Result[Unit, Error] {
  unix.write_all_fd(1, bytes.from_text(f"{ESC}[{state.rows};1H{ESC}[0m{ESC}[2K{ESC}[7m{tui.cell_clip(text, state.cols - 1)}{ESC}[0m"))
}

# Reads a pipe to its end, or until Ctrl-C.
proc read_all(state: State) -> Result[State, Error] {
  var next = state
  var told = 0
  while ! next.doc.ended {
    next = busy(next, true, null)?
    return next when stopped(next)
    if next.doc.size - told >= 4194304 {
      told = next.doc.size
      say(next, f"Reading, {told / 1048576} MiB. Ctrl-C stops")
    }
  }
  Ok(next)
}

proc compiled(source: Str, ignore_case: Bool) -> Result[Regex, Error] {
  regex.compile(f"(?m{if ignore_case { "i" } else { "" }}){source}")?
}

type Hit = {state: State, at: Int?}

# The first line of these whole lines that matches, or the last one when looking backward.
proc hit_within(state: State, pattern: Regex, from: Int, data: Bytes, backward: Bool) -> Result[Int?, Error] {
  let text = texts.searchable(data.decode_lossy())
  return null when ! pattern.matches(text)
  let lines = text.split("\n")
  let raw = data.split(b"\n")
  var hit: Int? = null
  var at = from
  for index in range(lines.len()) {
    if pattern.matches(lines[index]) and at < from + data.len() {
      hit = at
      var part = documents.line_holding(state.doc, at)?
      while part < at + raw[index].len() {
        guard let line = documents.line_at(state.doc, part)? else { break }
        if pattern.matches(texts.searchable(line.data.decode_lossy())) {
          hit = part
          break when ! backward
        }
        part = line.next
      }
      return hit when ! backward
    }
    at += raw[index].len() + 1
  }
  hit
}

proc look_forward(state: State, pattern: Regex, from: Int) -> Result[Hit, Error] {
  var next = state
  var at = from
  while true {
    next = busy(next, false, 0ms)?
    return {state: next, at: null} when stopped(next)
    while ! next.doc.ended and next.doc.size - at < SCAN {
      next = busy(next, true, null)?
      return {state: next, at: null} when stopped(next)
      break when next.doc.size > at and b"\n" in documents.read(next.doc, at, next.doc.size - at)?
    }
    var data = documents.read(next.doc, at, SCAN)?
    return {state: next, at: null} when data.is_empty()
    let whole = data.split(b"\n")
    let tail = whole[-1].len()
    if at + data.len() < next.doc.size or ! next.doc.ended {
      data = data.slice(0, length: data.len() - tail) when tail < data.len()
    }
    let hit = hit_within(next, pattern, at, data, false)?
    return {state: next, at: hit} when hit != null
    at += data.len()
  }

  Ok({state: next, at: null})
}

proc look_back(state: State, pattern: Regex, before: Int) -> Result[Hit, Error] {
  var next = state
  var end = before
  while end > 0 {
    next = busy(next, false, 0ms)?
    return {state: next, at: null} when stopped(next)
    var from = if end > SCAN { end - SCAN } else { 0 }
    var data = documents.read(next.doc, from, end - from)?
    if from > 0 {
      if let newline = data.find(b"\n") {
        if newline + 1 < data.len() {
          from += newline + 1
          data = data.slice(newline + 1)
        }
      }
    }
    let hit = hit_within(next, pattern, from, data, true)?
    return {state: next, at: hit} when hit != null
    end = from
  }
  Ok({state: next, at: null})
}

# Repeats the search from the last hit if it is on the screen, else from the top of the screen.
proc search_on(state: State, reverse: Bool, fresh: Bool) -> Result[State, Error] {
  guard let search = state.search else { return {...state, message: "No previous search"} }
  let backward = search.backward != reverse
  let screen = screen_at(state, state.top)?
  let origin = if state.found >= state.top.line and state.found < screen.after.line { state.found } else { state.top.line }
  var from = origin
  if ! backward and ! fresh {
    from = if let line = documents.line_at(state.doc, origin)? { line.next } else { origin }
  }
  let hit = if backward { look_back(state, search.pattern, from)? } else { look_forward(state, search.pattern, from)? }
  return hit.state when stopped(hit.state)
  if let at = hit.at {
    return {...hit.state, found: at, top: {line: at, row: 0}}
  }
  Ok({...hit.state, message: "Pattern not found"})
}

# A line of text typed at the bottom of the screen, or null if it was given up.
type Answer = {state: State, text: Str?}

proc ask(state: State, mark: Str) -> Result[Answer, Error] {
  var next = state
  var text = ""
  while true {
    draw(next, screen_at(next, next.top)?, mark + text)
    let press = first_key(next.typed, false)
    guard let pressed = press else {
      let had = next.typed.len()
      next = listen(next, false, if had > 0 { ESCAPE_WAIT } else { null })?
      return {state: next, text: null} when next.wish == .Quit
      if had > 0 and next.typed.len() == had {
        return {state: {...next, typed: b""}, text: null}
      }
      continue
    }
    next.typed = pressed.rest
    let key = pressed.key
    if key == "\r" or key == "\n" {
      return {state: next, text}
    } else if key == CONTROL_C or key == ESC {
      return {state: next, text: null}
    } else if key == "\u{7f}" or key == "\u{8}" {
      return {state: next, text: null} when text == ""
      let letters = [letter for letter in text]
      text = letters[..letters.len() - 1].join("")
    } else if key == "\u{15}" {
      text = ""
    } else if key.count_chars() == 1 and ! CLEAN_NAME.matches(key) {
      text += key
    }
  }

  Ok({state: next, text: null})
}

proc search_for(state: State, backward: Bool, ignore_case: Bool) -> Result[State, Error] {
  let answer = ask(state, if backward { "?" } else { "/" })?
  guard let text = answer.text else { return answer.state }
  let pattern = if text != "" {
    compiled(text, ignore_case)
  } else if let search = answer.state.search {
    Ok(search.pattern)
  } else {
    return {...answer.state, message: "No previous search"}
  }
  match pattern {
    Ok(ready) => search_on({...answer.state, search: Search(pattern: ready, backward:)}, false, text != "")?
    Err(_) => {...answer.state, message: f"Not a regular expression: {text}"}
  }
}

proc line_number(state: State, number: Int) -> Result[State, Error] {
  var next = state
  var at = 0
  var left = number - 1
  while left > 0 {
    next = busy(next, false, 0ms)?
    return next when stopped(next)
    if ! next.doc.ended and next.doc.size <= at {
      next = busy(next, true, null)?
      continue
    }
    let data = documents.read(next.doc, at, SCAN)?
    break when data.is_empty()
    let newlines = data.split(b"\n")
    if newlines.len() - 1 < left {
      left -= newlines.len() - 1
      at += data.len()
      continue
    }
    for line in newlines[..left] { at += line.len() + 1 }
    left = 0
  }
  Ok({...next, top: {line: at, row: 0}})
}

proc raw_mode(tty: Int, attrs: UnixTtyAttrs) [process, net, error] -> Result[Unit, Error] {
  unix.set_tty_attrs(unix.tty_mode(attrs, "raw")?, fd: tty)
}

proc enter_screen() -> Result[Unit, Error] {
  unix.write_all_fd(1, bytes.from_text(f"{ESC}[?1049h{ESC}[?25l{ESC}[2J"))
}

# Every step is tried: the terminal may be gone, and then there is nothing to restore.
proc restore(tty: Int, attrs: UnixTtyAttrs, screen: Bool) {
  if screen {
    let _ = unix.write_all_fd(1, bytes.from_text(f"{ESC}[?2026l{ESC}[0m{ESC}[?25h{ESC}[?1049l"))
  }
  let _ = unix.set_tty_attrs(attrs, fd: tty)
}

# Stops the whole job, as a shell expects. A job without a shell ignores the signal and goes on.
proc suspend(state: State, attrs: UnixTtyAttrs) -> Result[State, Error] {
  restore(state.tty, attrs, true)
  unix.kill_process_group(unix.foreground_group(state.tty)?, "TSTP")
  raw_mode(state.tty, attrs)
  enter_screen()
  let size = size_of(state.tty)
  Ok({...state, rows: size.rows, cols: size.cols})
}

proc obey(before: State, key: Str, count: Int?, options: Options, attrs: UnixTtyAttrs) -> Result[State, Error] {
  let state = {...before, message: "", interrupted: false}
  let page = page_rows(state)
  let times = if let given = count { if given < MANY { given } else { MANY } } else { 1 }
  let half = if page > 1 { page / 2 } else { 1 }
  match key {
    "q" | "Q" => {...state, wish: .Quit}
    " " | "f" | "pagedown" | "\u{6}" | "\u{16}" => {...state, top: forward(state, state.top, page * times)?}
    "b" | "pageup" | "\u{2}" => {...state, top: back(state, state.top, page * times)?}
    "d" | "\u{4}" => {...state, top: forward(state, state.top, count ?? half)?}
    "u" | "\u{15}" => {...state, top: back(state, state.top, count ?? half)?}
    "j" | "e" | "\r" | "\n" | "down" | "\u{5}" => {...state, top: forward(state, state.top, times)?}
    "k" | "y" | "up" | "\u{10}" | "\u{19}" => {...state, top: back(state, state.top, times)?}
    "g" | "<" | "home" => if let number = count { line_number(state, number)? } else { {...state, top: Place(line: 0, row: 0)} }
    "G" | ">" | "end" => {
      if let number = count {
        line_number(state, number)?
      } else {
        let all = read_all(state)?
        {...all, top: last_page(all)?}
      }
    }
    "/" | "?" => search_for(state, key == "?", options.ignore_case)?
    "n" | "N" => search_on(state, key == "N", false)?
    ":" => {
      let answer = ask(state, ":")?
      match answer.text {
        "n" => {...answer.state, wish: .Next}
        "p" => {...answer.state, wish: .Previous}
        "q" => {...answer.state, wish: .Quit}
        else => answer.state
      }
    }
    "h" => {...state, message: HELP}
    "\u{1a}" => suspend(state, attrs)?
    else => state
  }
}

# Goes on until the reader leaves this document.
proc browse(start: State, options: Options, attrs: UnixTtyAttrs) -> Result[State, Error] {
  var state = start
  var count: Int? = null
  while state.wish == .Stay {
    var screen = screen_at(state, state.top)?
    if screen.complete and screen.rows.len() < page_rows(state) and state.top != {line: 0, row: 0} {
      state.top = last_page(state)?
      screen = screen_at(state, state.top)?
    }
    let waiting = screen.shown >= state.doc.size and ! state.doc.ended
    let press = first_key(state.typed, false)
    guard let pressed = press else {
      draw(state, screen, if let number = count { f":{number}" } else { "" })
      let had = state.typed.len()
      state = listen(state, waiting, if had > 0 { ESCAPE_WAIT } else { null })?
      if had > 0 and state.typed.len() == had {
        state.typed = b""
      }
      continue
    }
    state.typed = pressed.rest
    if pressed.key.byte_len() == 1 and pressed.key >= "0" and pressed.key <= "9" {
      let digits = (count ?? 0) * 10 + pressed.key as Int
      count = if digits < MANY * 1000 { digits } else { count }
      continue
    }
    state = obey(state, pressed.key, count, options, attrs)?
    count = null
  }
  Ok(state)
}

type Preview = {state: State, done: Bool}

# For -F: shows the text as it comes without taking the screen. Done when it ended before the screen was full.
proc preview(start: State) -> Result[Preview, Error] {
  var state = start
  var printed = Place(line: 0, row: 0)
  while true {
    let screen = screen_at(state, {line: 0, row: 0})?
    return {state, done: false} when ! screen.complete and screen.rows.len() >= page_rows(state)
    let known = state.doc.size
    if state.doc.ended {
      let rest = screen_at(state, printed)?
      unix.write_all_fd(1, bytes.from_text([row + "\r\n" for row in rest.rows].join("")))
      return {state, done: true}
    }
    state = listen(state, true, PATIENCE)?
    return {state, done: true} when state.wish == .Quit or CONTROL_C in state.typed.decode_lossy() or state.typed.starts_with(b"q")
    if state.doc.size == known and ! state.doc.ended {
      # Whole lines only: the last one may still grow.
      let fresh: List[Str] = collect {
        while true {
          guard let line = documents.line_at(state.doc, printed.line)? else { break }
          break when line.next >= state.doc.size and documents.read(state.doc, state.doc.size - 1, 1)? != b"\n"
          for row in layout(state, line) { yield row + "\r\n" }
          printed = {line: line.next, row: 0}
        }
      }
      unix.write_all_fd(1, bytes.from_text(fresh.join("")))
      state = listen(state, true, null)?
    }
  }

  Ok({state, done: false})
}

type Tagged = {file: Str, line: Int}

# The line number mandoc wrote for a tag: "NAME FILE LINE".
proc tagged(options: Options) -> Result[Tagged, Error] {
  for line in fp"{options.tags}".read_text()?.lines() {
    let fields = line.words()
    if fields.len() == 3 and fields[0] == options.tag {
      return {file: fields[1], line: fields[2] as UInt}
    }
  }

  fail f"no tag {options.tag} in {options.tags}"
}

proc parsed(argv: List[Str]) -> Result[Options, Error] {
  let habits = env.get("LESS") ?? ""
  var options = Options(once: "F" in habits, ignore_case: "i" in habits, commands: "", tags: "", tag: "", files: [])
  var only_files = false
  var index = 0
  while index < argv.len() {
    let word = argv[index]
    index += 1
    if only_files or word == "-" or ! (word.starts_with("-") or word.starts_with("+")) {
      options.files = [@options.files, word]
    } else if word == "--" {
      only_files = true
    } else if word.starts_with("+") {
      let command = word.byte_slice(1)
      let finished = if command.parse_uint() is Ok(_) { command + "g" } else if command.starts_with("/") or command.starts_with("?") { command + "\r" } else { command }
      options.commands = options.commands + finished
    } else if word == "-T" or word == "-t" {
      guard index < argv.len() else { fail f"{word} needs a value" }
      if word == "-T" { options.tags = argv[index] } else { options.tag = argv[index] }
      index += 1
    } else {
      for letter in word.byte_slice(1) {
        match letter {
          "F" => { options.once = true }
          "i" => { options.ignore_case = true }
          "R" | "X" => ()
          else => { fail f"unknown option {word}" }
        }
      }
    }
  }
  Ok(options)
}

proc open_named(name: Str) -> Result[documents.Document, Error] {
  if name == "-" { documents.open("", 0)? } else { documents.open(name, unix.open_fd(fp"{name}")?)? }
}

proc complain(name: Str, problem: Error) [io] {
  eprint f"less: {CLEAN_NAME.replace(name, with: "?")}: {problem.message}"
}

# Without a terminal, the input goes through unchanged.
proc copy(names: List[Str]) -> Result[Int, Error] {
  var status = 0
  for name in names {
    match open_named(name) {
      Ok(doc) => {
        while true {
          # A named pipe reads as ended until its first writer comes; polling waits for one.
          let _ = unix.poll_fd(doc.fd, ["readable"], timeout_ms: -1)?
          let part = unix.read_fd(doc.fd, SCAN)?
          break when part.is_empty()
          return 1 when unix.write_all_fd(1, part) is Err(_)
        }
        unix.close_fd(doc.fd) when doc.fd > 2
      }
      Err(problem) => {
        complain(name, problem)
        status = 1
      }
    }
  }
  Ok(status)
}

# How the pager ended: with an exit status, or by a signal it still has to die of.
type Ending = {status: Int, signal: Str}

# Shows the files on the terminal and leaves it as it was.
proc show(documents_open: List[documents.Document], tty: Int, options: Options) -> Result[Ending, Error] {
  let attrs = unix.tty_attrs(tty)?
  unix.signal_setup(["INT", "TERM", "HUP", "QUIT", "WINCH"])
  var screen = false
  defer restore(tty, attrs, screen)
  raw_mode(tty, attrs)
  let size = size_of(tty)
  var open = documents_open
  var places = [Place(line: 0, row: 0) for _ in open]
  var index = 0
  var state = State(
    doc: open[0], tty:, rows: size.rows, cols: size.cols, top: places[0], search: null, found: -1,
    typed: bytes.from_text(options.commands), message: "", interrupted: false, wish: .Stay, signal: "", gone: false,
  )
  if options.once and open.len() == 1 {
    let first = preview(state)?
    state = first.state
    if first.done {
      return {status: 0, signal: state.signal}
    }
  }
  screen = true
  enter_screen()
  while state.wish != .Quit {
    state = browse(state, options, attrs)?
    open[index] = state.doc
    places[index] = state.top
    let wanted = if state.wish == .Next { index + 1 } else if state.wish == .Previous { index - 1 } else { index }
    if state.wish != .Quit {
      let there = wanted >= 0 and wanted < open.len()
      index = wanted when there
      state = {...state, doc: open[index], top: places[index], found: -1, wish: .Stay, message: if there { "" } else { "No such file" }}
    }
  }
  {status: if state.gone { 1 } else { 0 }, signal: state.signal}
}

# Keys come from the terminal itself, because standard input may be the text.
proc terminal() -> Int? {
  return unix.open_fd(p"/dev/tty", write: true) ?? null
}

proc main(...argv: List[Str]) [fs, process, net, env, io, error] {
  if "--help" in argv or argv == ["-h"] {
    print $USAGE
    return
  }
  let asked = parsed(argv)
  if let Err(problem) = asked {
    eprint f"less: {problem.message}. See less --help"
    exit 2
  }
  var options = asked?
  if options.tag != "" and options.tags != "" {
    match tagged(options) {
      Ok(place) => { options = {...options, files: [place.file], commands: f"{place.line}g{options.commands}"} }
      Err(problem) => {
        complain(options.tags, problem)
        exit 1
      }
    }
  }
  if options.files.is_empty() {
    if unix.isatty(0) {
      eprint $USAGE
      exit 2
    }
    options.files = ["-"]
  }
  exit copy(options.files)? unless unix.isatty(1)
  guard let tty = terminal() else { exit copy(options.files)? }
  var open: List[documents.Document] = []
  for name in options.files {
    match open_named(name) {
      Ok(doc) => { open += [doc] }
      Err(problem) => complain(name, problem)
    }
  }
  exit 1 when open.is_empty()
  let ending = show(open, tty, options)?
  if ending.signal != "" {
    process.set_signal_action(ending.signal, "default")
    process.kill(process.current_pid()?, signal: ending.signal)
  }
  exit ending.status
}
