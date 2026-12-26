##! How the pager shows one line: colors stay, bold and underline by overstriking become colors' siblings, and every other control character is made visible.

const PLAIN = rx"^[ -~]*$"
const OVERSTRUCK = rx"(?:[^\x00-\x1f\x7f-\x9f]\x08)+[^\x00-\x1f\x7f-\x9f]"
const HIDDEN = rx"\x1b\[[0-9;:]*m|[^\x00-\x1f\x7f-\x9f]\x08"
const TOKEN = rx"\x1b\[[0-9;:]*m|[\x00-\x1f\x7f-\x9f]|[^\x00-\x1f\x7f-\x9f]+"
const RESET = "\u{1b}[0m"
const REVERSE = "\u{1b}[7m"
const CONTROL = rx"^[\x00-\x1f\x7f-\x9f]$"
const TAB = 8

## Text without control characters, and the color sequences in force where it stands.
export type Piece = {text: Str, style: Str}

# typewriter output overstrikes a letter with itself for bold and with "_" for underline.
pure overstrikes_as_style(line: Str) -> Str {
  var at = 0
  var out: List[Str] = []
  for found in OVERSTRUCK.find(line) {
    let struck = found.text.split("\u{8}")
    let letters = [one for one in struck if one != "_"]
    let shown = if letters.is_empty() { "_" } else { letters[-1] }
    let bold = letters.is_empty() or letters.len() > 1
    let underlined = ! letters.is_empty() and letters.len() < struck.len()
    let on = f"{if bold { "\u{1b}[1m" } else { "" }}{if underlined { "\u{1b}[4m" } else { "" }}"
    let off = f"{if bold { "\u{1b}[22m" } else { "" }}{if underlined { "\u{1b}[24m" } else { "" }}"
    out += [line.byte_slice(at, length: found.start - at), on, shown, off]
    at = found.end
  }
  out += [line.byte_slice(at)]
  out.join("")
}

pure caret(control: Str) -> Str {
  let code = control.ord() ?? 0
  return f"^{"@ABCDEFGHIJKLMNOPQRSTUVWXYZ[\\]^_".byte_slice(code, length: 1)}" when code < 32
  return "^?" when code == 127
  f"<{if code < 144 { "8" } else { "9" }}{"0123456789ABCDEF".byte_slice(code % 16, length: 1)}>"
}

## The line's text as it is searched: without colors and overstriking.
export pure searchable(line: Str) -> Str {
  if "\u{1b}" in line or "\u{8}" in line { HIDDEN.replace(line, with: "") } else { line }
}

## The line in pieces of one style each. A line starts without color, so any line can be shown without the ones before it.
export pure pieces(line: Str) -> List[Piece] {
  return [{text: line, style: ""}] when PLAIN.matches(line)

  let source = if "\u{8}" in line { overstrikes_as_style(line) } else { line }
  var out: List[Piece] = []
  var style = ""
  var column = 0
  for token in TOKEN.find(source) {
    let raw = token.text
    if raw.starts_with("\u{1b}[") and raw.byte_len() > 2 {
      style = if raw == "\u{1b}[m" or raw == RESET { "" } else if style.ends_with(raw) { style } else { style + raw }
      continue
    }
    let text = if raw == "\t" {
      " ".repeat(TAB - column % TAB)?
    } else if CONTROL.matches(raw) {
      caret(raw)
    } else if PLAIN.matches(raw) {
      raw
    } else {
      tui.safe_single_line(raw)
    }
    column += tui.cell_width(text)
    let last = out.len() - 1
    if last >= 0 and out[last].style == style {
      out[last].text = out[last].text + text
    } else {
      out += [{text, style}]
    }
  }
  out
}

pure highlighted(parts: List[Piece], search: Regex) -> List[Piece] {
  let found = [one for one in search.find([part.text for part in parts].join("")) if one.end > one.start]
  return parts when found.is_empty()

  collect {
    var base = 0
    for part in parts {
      let end = base + part.text.byte_len()
      var at = base
      for one in found {
        continue when one.end <= at
        break when one.start >= end
        let from = if one.start > at { one.start } else { at }
        let to = if one.end < end { one.end } else { end }
        yield {text: part.text.byte_slice(at - base, length: from - at), style: part.style} when from > at
        yield {text: part.text.byte_slice(from - base, length: to - from), style: part.style + REVERSE}
        at = to
      }
      yield {text: part.text.byte_slice(at - base), style: part.style} when at < end
      base = end
    }
  }
}

pure styled(text: Str, style: Str) -> Str {
  if style == "" { text } else { f"{RESET}{style}{text}{RESET}" }
}

## The line wrapped into rows of at most `columns` cells, with what `search` finds shown in reverse. An empty line has one empty row.
export pure rows(line: Str, columns: Int, search: Regex? = null) -> List[Str] {
  let parts = if let pattern = search { highlighted(pieces(line), pattern) } else { pieces(line) }
  var out: List[Str] = []
  var row = ""
  var used = 0
  for part in parts {
    let ascii = PLAIN.matches(part.text)
    var rest = part.text
    var at = 0
    while at < rest.byte_len() {
      if used == columns {
        out += [row]
        row = ""
        used = 0
      }
      let room = columns - used
      if ascii {
        let left = rest.byte_len() - at
        let take = if left < room { left } else { room }
        row += styled(rest.byte_slice(at, length: take), part.style)
        used += take
        at += take
        continue
      }
      let ahead = rest.byte_slice(at)
      let fits = tui.cell_clip(ahead, room)
      if fits == "" {
        if used == 0 {
          return ["?"]
        }
        out += [row]
        row = ""
        used = 0
      } else if ahead.starts_with(fits) {
        row += styled(fits, part.style)
        used += tui.cell_width(fits)
        at += fits.byte_len()
      } else {
        # A mark that joined the glyph before the cut stands alone now.
        rest = tui.safe_single_line(ahead)
        at = 0
      }
    }
  }
  if row != "" or out.is_empty() { [@out, row] } else { out }
}
