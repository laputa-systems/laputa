##! Helpers for XSH ports of Linux's Perl perlasm generators.
#
# The pinned upstream Perl scripts carry their assembly templates as
# heredocs. These helpers read those templates from the pinned source,
# interpolate Perl's scalar and array variables, evaluate the backtick
# arithmetic the scripts use, and post-process each output line.

## Failure family for perlasm template translation.
export error PerlasmError = Failed(kind: Str, message: Str)

type Parsed = {next: Int, value: Int}

## First-match replacement result, matching Perl's `s///` without `/g`.
export type FirstReplace = {matched: Bool, text: Str}

pure failure(kind: Str, message: Str) -> Error {
  PerlasmError.Failed(kind: kind, message: message)
}

pure is_space(code: Int) -> Bool {
  code == 32 or code == 9 or code == 10 or code == 13
}

pure is_digit(code: Int) -> Bool {
  code >= 48 and code <= 57
}

pure is_ident_start(code: Int) -> Bool {
  code == 95 or (code >= 65 and code <= 90) or (code >= 97 and code <= 122)
}

pure is_ident(code: Int) -> Bool {
  is_ident_start(code) or is_digit(code)
}

pure hex_value(code: Int) -> Int {
  if code >= 48 and code <= 57 {
    code - 48
  } else if code >= 65 and code <= 70 {
    code - 55
  } else if code >= 97 and code <= 102 {
    code - 87
  } else {
    -1
  }
}

## Extracts every `<<___ ... ___` heredoc body in source order from a Perl script.
export pure extract_heredocs(text: Str) -> Result[List[Str], Error] {
  var blocks: List[Str] = []
  var pos = 0
  let length = text.byte_len()
  while pos < length {
    var line_end = pos
    while line_end < length and (text.byte_at(line_end) ?? 10) != 10 {
      line_end += 1
    }
    let line = text.byte_slice(pos, line_end - pos)
    let next = if line_end < length { line_end + 1 } else { line_end }
    let marker = line.find("<<___")
    if marker != null and ! line.trim().starts_with("#") {
      let body_start = next
      var scan = body_start
      var found = -1
      while scan < length {
        var end = scan
        while end < length and (text.byte_at(end) ?? 10) != 10 {
          end += 1
        }
        let trimmed = text.byte_slice(scan, end - scan).trim()
        if trimmed == "___" {
          found = scan
          scan = if end < length { end + 1 } else { end }
          break
        }
        scan = if end < length { end + 1 } else { end }
      }
      guard found >= 0 else {
        return Err(failure("perlasm-heredoc", f"unterminated heredoc at byte {pos}"))
      }
      blocks += [text.byte_slice(body_start, found - body_start)]
      pos = scan
      continue
    }
    pos = next
  }
  blocks
}

## Copies a Perl script's leading comment block as C++ comments, as the scripts do.
export pure comment_header(text: Str) -> Str {
  var out = ""
  let lines = text.split("\n")
  var index = 0
  if lines.len() > 0 and lines[0].starts_with("#!") {
    index = 1
  }
  while index < lines.len() {
    let line = lines[index]
    if line.starts_with("#") {
      out += f"//{line.byte_slice(1)}\n"
      index += 1
      continue
    }
    if line.trim() == "" {
      out += "\n"
      index += 1
      continue
    }
    break
  }
  out
}

## Splits text into lines as Perl `split("\n", text)` does: trailing empties dropped.
export pure split_perl_lines(text: Str) -> List[Str] {
  let lines = text.split("\n")
  var end = lines.len()
  while end > 0 and lines[end - 1] == "" {
    end -= 1
  }
  lines[..end]
}

pure lookup_scalar(scalars: Map[Str], name: Str) -> Result[Str, Error] {
  guard name in scalars else {
    return Err(failure("perlasm-variable", "unknown scalar $" + name))
  }
  Ok(scalars.get(name) ?? "")
}

pure lookup_array(arrays: Map[List[Str]], name: Str, index: Int) -> Result[Str, Error] {
  guard name in arrays else {
    return Err(failure("perlasm-variable", f"unknown array @{name}"))
  }
  let values = arrays.get(name) ?? []
  guard index >= 0 and index < values.len() else {
    return Err(failure("perlasm-index", f"array @{name} index {index} out of range"))
  }
  Ok(values[index])
}

pure tokenize(expr: Str) -> Result[List[Str], Error] {
  var tokens: List[Str] = []
  var index = 0
  let length = expr.byte_len()
  while index < length {
    let code = expr.byte_at(index) ?? 10
    if is_space(code) {
      index += 1
      continue
    }
    if is_digit(code) {
      let start = index
      if code == 48 and index + 1 < length {
        let next = expr.byte_at(index + 1) ?? 10
        if next == 120 or next == 88 {
          var value = 0
          index += 2
          var digits = 0
          while index < length {
            let digit = hex_value(expr.byte_at(index) ?? 10)
            if digit < 0 {
              break
            }
            value = value * 16 + digit
            digits += 1
            index += 1
          }
          guard digits > 0 else {
            return Err(failure("perlasm-expression", f"bad hex literal in '{expr}'"))
          }
          tokens += [f"{value}"]
          continue
        }
      }
      while index < length and is_digit(expr.byte_at(index) ?? 10) {
        index += 1
      }
      tokens += [expr.byte_slice(start, index - start)]
      continue
    }
    if code == 36 or code == 64 {
      let sigil = if code == 36 { "$" } else { "@" }
      index += 1
      guard index < length and is_ident_start(expr.byte_at(index) ?? 10) else {
        return Err(failure("perlasm-expression", f"bad variable in '{expr}'"))
      }
      let start = index
      while index < length and is_ident(expr.byte_at(index) ?? 10) {
        index += 1
      }
      tokens += [f"{sigil}{expr.byte_slice(start, index - start)}"]
      continue
    }
    if is_ident_start(code) {
      let start = index
      while index < length and is_ident(expr.byte_at(index) ?? 10) {
        index += 1
      }
      tokens += [expr.byte_slice(start, index - start)]
      continue
    }
    if index + 1 < length {
      let pair = expr.byte_slice(index, index + 2)
      if pair == "<<" or pair == ">>" {
        tokens += [pair]
        index += 2
        continue
      }
    }
    let single = expr.byte_slice(index, index + 1)
    guard single in ["+", "-", "*", "/", "%", "&", "|", "(", ")", "[", "]"] else {
      return Err(failure("perlasm-expression", f"unexpected character '{single}' in '{expr}'"))
    }
    tokens += [single]
    index += 1
  }
  Ok(tokens)
}

pure parse_int_text(text: Str) -> Result[Int, Error] {
  match text.parse_int() {
    Ok(value) => Ok(value)
    Err(_) => Err(failure("perlasm-expression", f"expected integer, got '{text}'"))
  }
}

pure parse_primary(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  guard pos < tokens.len() else {
    return Err(failure("perlasm-expression", "unexpected end of expression"))
  }
  let token = tokens[pos]
  if token == "(" {
    let inner = parse_or(tokens, pos + 1, scalars, arrays)?
    guard inner.next < tokens.len() and tokens[inner.next] == ")" else {
      return Err(failure("perlasm-expression", "missing ')'"))
    }
    return Ok(Parsed(next: inner.next + 1, value: inner.value))
  }
  if token == "-" {
    let inner = parse_primary(tokens, pos + 1, scalars, arrays)?
    return Ok(Parsed(next: inner.next, value: -inner.value))
  }
  if token == "+" {
    return parse_primary(tokens, pos + 1, scalars, arrays)
  }
  if token.starts_with("$") or token.starts_with("@") {
    let name = token.byte_slice(1)
    let next = pos + 1
    if next < tokens.len() and tokens[next] == "[" {
      let index_expr = parse_or(tokens, next + 1, scalars, arrays)?
      guard index_expr.next < tokens.len() and tokens[index_expr.next] == "]" else {
        return Err(failure("perlasm-expression", "missing ']'"))
      }
      let element = lookup_array(arrays, name, index_expr.value)?
      return Ok(Parsed(next: index_expr.next + 1, value: parse_int_text(element)?))
    }
    let scalar = lookup_scalar(scalars, name)?
    return Ok(Parsed(next: next, value: parse_int_text(scalar)?))
  }
  if is_ident_start(token.byte_at(0) ?? 10) {
    return Err(failure("perlasm-expression", f"unsupported function '{token}' in expression"))
  }
  Ok(Parsed(next: pos + 1, value: parse_int_text(token)?))
}

pure parse_mul(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  var left = parse_primary(tokens, pos, scalars, arrays)?
  while left.next < tokens.len() and tokens[left.next] in ["*", "/", "%"] {
    let op = tokens[left.next]
    let right = parse_primary(tokens, left.next + 1, scalars, arrays)?
    let value = if op == "*" {
      left.value * right.value
    } else if op == "/" {
      guard right.value != 0 else {
        return Err(failure("perlasm-expression", "division by zero"))
      }
      left.value / right.value
    } else {
      guard right.value != 0 else {
        return Err(failure("perlasm-expression", "modulo by zero"))
      }
      let remainder = left.value % right.value
      if right.value > 0 {
        ((remainder + right.value) % right.value)
      } else {
        remainder
      }
    }
    left = Parsed(next: right.next, value: value)
  }
  Ok(left)
}

pure parse_add(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  var left = parse_mul(tokens, pos, scalars, arrays)?
  while left.next < tokens.len() and tokens[left.next] in ["+", "-"] {
    let op = tokens[left.next]
    let right = parse_mul(tokens, left.next + 1, scalars, arrays)?
    let value = if op == "+" { left.value + right.value } else { left.value - right.value }
    left = Parsed(next: right.next, value: value)
  }
  Ok(left)
}

pure parse_shift(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  var left = parse_add(tokens, pos, scalars, arrays)?
  while left.next < tokens.len() and tokens[left.next] in ["<<", ">>"] {
    let op = tokens[left.next]
    let right = parse_add(tokens, left.next + 1, scalars, arrays)?
    guard right.value >= 0 and right.value < 64 else {
      return Err(failure("perlasm-expression", f"shift count {right.value} out of range"))
    }
    let shift = right.value
    let value = if op == "<<" {
      left.value.word_shl(shift)
    } else {
      left.value.word_shr(shift)
    }
    left = Parsed(next: right.next, value: value)
  }
  Ok(left)
}

pure parse_bitand(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  var left = parse_shift(tokens, pos, scalars, arrays)?
  while left.next < tokens.len() and tokens[left.next] == "&" {
    let right = parse_shift(tokens, left.next + 1, scalars, arrays)?
    left = Parsed(next: right.next, value: left.value.word_and(right.value))
  }
  Ok(left)
}

pure parse_or(
  tokens: List[Str],
  pos: Int,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Parsed, Error] {
  var left = parse_bitand(tokens, pos, scalars, arrays)?
  while left.next < tokens.len() and tokens[left.next] == "|" {
    let right = parse_bitand(tokens, left.next + 1, scalars, arrays)?
    left = Parsed(next: right.next, value: left.value.word_or(right.value))
  }
  Ok(left)
}

## Evaluates the integer arithmetic Perl's perlasm scripts use, including the log ratio.
export pure eval_expr(
  expr: Str,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Int, Error] {
  let trimmed = expr.trim()
  let split_at = trimmed.find(")/log(")
  if trimmed.starts_with("log(") and trimmed.ends_with(")") and split_at != null {
    let left_text = trimmed.byte_slice(4, split_at - 4)
    let right_text = trimmed.byte_slice(split_at + 6, trimmed.byte_len() - split_at - 7)
    let left = eval_expr(left_text, scalars, arrays)?
    let right = eval_expr(right_text, scalars, arrays)?
    let ratio = left.float().ln() / right.float().ln()
    return ratio.round()
  }
  let tokens = tokenize(trimmed)?
  let parsed = parse_or(tokens, 0, scalars, arrays)?
  guard parsed.next == tokens.len() else {
    return Err(failure("perlasm-expression", f"trailing tokens in '{expr}'"))
  }
  Ok(parsed.value)
}

## Expands a Perl heredoc body with scalar/array interpolation and string escapes.
export pure interpolate(
  template: Str,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Str, Error] {
  var parts: List[Str] = []
  var index = 0
  var literal_start = 0
  let length = template.byte_len()
  while index < length {
    let code = template.byte_at(index) ?? 0
    if code == 92 {
      guard index + 1 < length else {
        return Err(failure("perlasm-interpolate", "trailing backslash"))
      }
      parts += [template.byte_slice(literal_start, index - literal_start)]
      let escaped = template.byte_at(index + 1) ?? 0
      let text = if escaped == 92 {
        "\\"
      } else if escaped == 36 {
        "$"
      } else if escaped == 64 {
        "@"
      } else if escaped == 110 {
        "\n"
      } else if escaped == 116 {
        "\t"
      } else if escaped == 114 {
        "\r"
      } else if escaped == 102 {
        "\u{c}"
      } else if escaped == 97 {
        "\u{7}"
      } else if escaped == 98 {
        "\u{8}"
      } else if escaped == 101 {
        "\u{1b}"
      } else if escaped == 34 {
        "\""
      } else {
        # Perl drops a backslash before a character it does not escape.
        template.byte_slice(index + 1, 1)
      }
      parts += [text]
      index += 2
      literal_start = index
      continue
    }
    if code == 36 {
      parts += [template.byte_slice(literal_start, index - literal_start)]
      guard index + 1 < length else {
        return Err(failure("perlasm-interpolate", "trailing '$'"))
      }
      if (template.byte_at(index + 1) ?? 0) == 123 {
        var close = index + 2
        while close < length and (template.byte_at(close) ?? 0) != 125 {
          close += 1
        }
        guard close < length else {
          return Err(failure("perlasm-interpolate", r"""unterminated ${...}"""))
        }
        let name = template.byte_slice(index + 2, close - index - 2)
        parts += [lookup_scalar(scalars, name)?]
        index = close + 1
        literal_start = index
        continue
      }
      var end = index + 1
      while end < length and is_ident(template.byte_at(end) ?? 10) {
        end += 1
      }
      guard end > index + 1 else {
        return Err(failure("perlasm-interpolate", f"unsupported '$' at byte {index}"))
      }
      let name = template.byte_slice(index + 1, end - index - 1)
      if end < length and (template.byte_at(end) ?? 0) == 91 {
        var close = end + 1
        while close < length and (template.byte_at(close) ?? 0) != 93 {
          close += 1
        }
        guard close < length else {
          return Err(failure("perlasm-interpolate", "unterminated array index"))
        }
        let expr = template.byte_slice(end + 1, close - end - 1)
        let position = eval_expr(expr, scalars, arrays)?
        parts += [lookup_array(arrays, name, position)?]
        index = close + 1
        literal_start = index
        continue
      }
      parts += [lookup_scalar(scalars, name)?]
      index = end
      literal_start = index
      continue
    }
    if code == 64 {
      parts += [template.byte_slice(literal_start, index - literal_start)]
      var end = index + 1
      while end < length and is_ident(template.byte_at(end) ?? 10) {
        end += 1
      }
      guard end > index + 1 else {
        return Err(failure("perlasm-interpolate", f"unsupported '@' at byte {index}"))
      }
      let name = template.byte_slice(index + 1, end - index - 1)
      if end < length and (template.byte_at(end) ?? 0) == 91 {
        var close = end + 1
        while close < length and (template.byte_at(close) ?? 0) != 93 {
          close += 1
        }
        guard close < length else {
          return Err(failure("perlasm-interpolate", "unterminated array index"))
        }
        let expr = template.byte_slice(end + 1, close - end - 1)
        guard expr.find(",") == null else {
          return Err(failure("perlasm-interpolate", "array slices are not used by the ported templates"))
        }
        let position = eval_expr(expr, scalars, arrays)?
        parts += [lookup_array(arrays, name, position)?]
        index = close + 1
        literal_start = index
        continue
      }
      let values = if name in arrays { arrays.get(name) ?? [] } else { [] }
      guard name in arrays else {
        return Err(failure("perlasm-interpolate", f"unknown array @{name}"))
      }
      parts += [values.join(" ")]
      index = end
      literal_start = index
      continue
    }
    index += 1
  }
  parts += [template.byte_slice(literal_start, length - literal_start)]
  Ok(parts.join(""))
}

## Replaces each backtick expression in one line with its evaluated integer.
export pure eval_backticks(
  line: Str,
  scalars: Map[Str],
  arrays: Map[List[Str]],
) -> Result[Str, Error] {
  var out = ""
  var index = 0
  let length = line.byte_len()
  var plain_start = 0
  while index < length {
    if (line.byte_at(index) ?? 0) != 96 {
      index += 1
      continue
    }
    out += line.byte_slice(plain_start, index - plain_start)
    var close = index + 1
    while close < length and (line.byte_at(close) ?? 0) != 96 {
      close += 1
    }
    guard close < length else {
      return Err(failure("perlasm-backtick", f"unterminated backtick in '{line}'"))
    }
    let expr = line.byte_slice(index + 1, close - index - 1)
    out += f"{eval_expr(expr, scalars, arrays)?}"
    index = close + 1
    plain_start = index
  }
  out += line.byte_slice(plain_start, length - plain_start)
  Ok(out)
}

## Replaces the first regex match, as Perl's `s///` without `/g`.
export pure replace_first(text: Str, pattern: Regex, replacement: Str) -> FirstReplace {
  let found = pattern.find(text)
  if found.is_empty() {
    return FirstReplace(matched: false, text: text)
  }
  let m = found[0]
  let matched = pattern.replace(text.byte_slice(m.start, m.end - m.start), with: replacement)
  FirstReplace(
    matched: true,
    text: f"{text.byte_slice(0, m.start)}{matched}{text.byte_slice(m.end)}",
  )
}
