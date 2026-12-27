##! What the pager reads: a file by position, or a pipe as far as someone has scrolled.
##! A position is a byte offset. Lines start after a newline; text without one is cut at multiples of LONGEST, so the start of any line can be found from its neighborhood alone.

const LONGEST = 32768
const FIRST_READ = 4096
const BLOCK = 65536
## How much of a pipe is kept. Beyond it the pager stops reading.
export const KEPT = 268435456

## A document. A file has `fd` and no blocks; a pipe keeps what it read in full blocks and a last shorter one.
export type Document = {name: Str, fd: Int, seekable: Bool, size: Int, ended: Bool, blocks: List[Bytes]}

## One line: where it starts, where the next one starts, and its bytes without the newline.
export type Line = {start: Int, next: Int, data: Bytes}

## Takes an open descriptor. A directory is refused.
export proc open(name: Str, fd: Int) [process, error] -> Result[Document, Error] {
  let info = unix.fd_stat(fd)?
  guard info.kind != "dir" else { fail "is a directory" }
  # /proc files say they are empty.
  let seekable = info.kind == "file" and info.size > 0 and unix.seek_fd(fd, 0, whence: "current") == Ok(0)
  Ok({name, fd, seekable, size: if seekable { info.size } else { 0 }, ended: seekable, blocks: []})
}

## Up to `length` bytes from `offset`, fewer at the end of what is known.
export proc read(doc: Document, offset: Int, length: Int) [process, net, error] -> Result[Bytes, Error] {
  return b"" when offset >= doc.size or length <= 0
  let wanted = if offset + length > doc.size { doc.size - offset } else { length }
  if doc.seekable {
    let _ = unix.seek_fd(doc.fd, offset)?
    var parts: List[Bytes] = []
    var have = 0
    while have < wanted {
      let part = unix.read_fd(doc.fd, wanted - have)?
      break when part.is_empty()
      parts += [part]
      have += part.len()
    }
    return if parts.len() == 1 { parts[0] } else { bytes.concat(parts) }
  }

  let first = offset / BLOCK
  let last = (offset + wanted - 1) / BLOCK
  let start = offset - first * BLOCK
  return doc.blocks[first].slice(start, length: wanted) when first == last
  bytes.concat(doc.blocks[first..last + 1]).slice(start, length: wanted)
}

## Reads once from a pipe that has something to say.
export proc more(doc: Document) [process, net, error] -> Result[Document, Error] {
  return {...doc, ended: true} when doc.size >= KEPT
  let part = unix.read_fd(doc.fd, BLOCK)?
  return {...doc, ended: true} when part.is_empty()
  var blocks = doc.blocks
  var fresh = part
  if ! blocks.is_empty() and blocks[-1].len() < BLOCK {
    fresh = bytes.concat([blocks[-1], part])
    blocks = blocks[..blocks.len() - 1]
  }
  if fresh.len() > BLOCK {
    blocks += [fresh.slice(0, length: BLOCK)]
    fresh = fresh.slice(BLOCK)
  }
  {...doc, blocks: [@blocks, fresh], size: doc.size + part.len()}
}

## The line that starts at `start`, or null at the end of what is known.
export proc line_at(doc: Document, start: Int) [process, net, error] -> Result[Line?, Error] {
  return null when start >= doc.size
  for length in [FIRST_READ, 2 * LONGEST] {
    let data = read(doc, start, length)?
    let newline = data.find(b"\n")
    var cut = (start / LONGEST + 1) * LONGEST
    if (newline ?? length) + start >= cut and b"\n" in read(doc, cut - LONGEST, start - (cut - LONGEST))? {
      cut += LONGEST
    }
    if let at = newline {
      return {start, next: start + at + 1, data: data.slice(0, length: at)} when start + at < cut
    }
    return {start, next: cut, data: data.slice(0, length: cut - start)} when start + data.len() >= cut
    return {start, next: doc.size, data} when start + data.len() >= doc.size or data.len() < length
  }

  null
}

## Where the line before the one at `start` starts.
export proc line_before(doc: Document, start: Int) [process, net, error] -> Result[Int, Error] {
  return 0 when start <= 1
  let end = if read(doc, start - 1, 1)? == b"\n" { start - 1 } else { start }
  let cut = (start - 1) / LONGEST * LONGEST
  let lowest = if cut > LONGEST { cut - LONGEST } else { 0 }
  for length in [FIRST_READ, 2 * LONGEST] {
    let from = if end - length > lowest { end - length } else { lowest }
    let parts = read(doc, from, end - from)?.split(b"\n")
    return end - parts[-1].len() when parts.len() > 1
    return cut when from == lowest
  }

  cut
}

## The start of the line that holds the byte at `offset`.
export proc line_holding(doc: Document, offset: Int) [process, net, error] -> Result[Int, Error] {
  line_before(doc, offset + 1)?
}
