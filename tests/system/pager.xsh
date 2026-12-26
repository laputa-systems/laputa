##! The pager: how it shows a line, how it finds lines, and what someone at a terminal sees. The terminal tests run it on a pseudo-terminal of its own and read the frames it paints.
use packages.laputa-pager.document as document
use packages.laputa-pager.text as text

const ESC = "\u{1b}"
const CONTROL = rx"\x1b\[[0-9;?]*[A-Za-z]"
const ROW = rx"\x1b\[[0-9]+;1H"
const LEFT = b"\x1b[?1049l"

# Attaches the program to the terminal as a session of its own, as a terminal emulator does.
const ATTACH = "tty=$1 input=$2; shift 2; exec 3<>\"$tty\" 3>&-; exec >\"$tty\" 2>\"$tty\"; if [ -n \"$input\" ]; then exec <\"$input\"; else exec <\"$tty\"; fi; exec \"$@\""

type Terminal = {pty: UnixPty, child: ProcessHandle, before: UnixTtyAttrs}

type Seen = {all: Bytes, rows: List[Str]}

proc start(ctx: TestContext, words: List[Str], input = "", rows = 10, cols = 40, less = "") -> Result[Terminal, Error] {
  let pty = unix.open_pty()?
  unix.set_window_size(rows, cols, fd: pty.replica)
  let before = unix.tty_attrs(pty.replica)?
  let program = fp"{path.absolute(p"packages/laputa-pager/less.xsh")?}"
  let child = spawn process.command_argv(
    "sh",
    ["sh", "-c", ATTACH, "sh", pty.name, input, ctx.xsh_bin.display(), program.display(), "--", @words],
    env: {LESS: less, TERM: "xterm-256color"},
    new_session: true,
  )?
  {pty, child, before}
}

proc finish(terminal: Terminal) {
  let _ = terminal.child.cancel()
  unix.close_fd(terminal.pty.master)
  unix.close_fd(terminal.pty.replica)
}

pure frame_of(all: Bytes) -> List[Str] {
  let frames = all.decode_lossy().split(f"{ESC}[?2026h")
  let frame = frames[-1].split(f"{ESC}[?2026l")[0]
  return [] when frames.len() == 1
  [CONTROL.replace(row, with: "") for row in ROW.replace(frame, with: "\u{0}").split("\u{0}")[1..]]
}

# Reads what the terminal gets until the last frame, or the raw output if there is none, holds `wanted`.
proc await_text(terminal: Terminal, before: Seen, wanted: Str, seconds = 10) -> Result[Seen, Error] {
  var all = before.all
  let limit = time.monotonic()? + seconds * 1000000000
  while true {
    let rows = frame_of(all)
    let settled = all.ends_with(b"\x1b[?2026l")
    return {all, rows} when settled and wanted in rows.join("\n")
    let left = (limit - time.monotonic()?) / 1000000
    guard left > 0 else { fail f"the pager never showed '{wanted}', but: {rows.join("|")} after {all.len()} bytes ending {all.decode_lossy().byte_len()}" }
    if ! unix.poll_fd(terminal.pty.master, ["readable"], timeout_ms: left)?.is_empty() {
      all = bytes.concat([all, unix.read_fd(terminal.pty.master, 65536)?])
    }
  }
}

# Types `keys` and reads until a frame painted after them has `top` as its first row.
proc after_keys(terminal: Terminal, before: Seen, keys: Str, top: Str) -> Result[Seen, Error] {
  while ! unix.poll_fd(terminal.pty.master, ["readable"], timeout_ms: 20)?.is_empty() {
    let _ = unix.read_fd(terminal.pty.master, 65536)?
  }
  press(terminal, keys)
  var seen = {...before, all: b""}
  let limit = time.monotonic()? + 10000000000
  while true {
    let left = (limit - time.monotonic()?) / 1000000
    guard left > 0 else { fail f"after {json.encode(keys)?} the first row was never '{top}', but: {seen.rows.join("|")}" }
    if ! unix.poll_fd(terminal.pty.master, ["readable"], timeout_ms: left)?.is_empty() {
      let all = bytes.concat([seen.all, unix.read_fd(terminal.pty.master, 65536)?])
      seen = {all, rows: frame_of(all)}
      return seen when all.ends_with(b"\x1b[?2026l") and seen.rows[0] == top
    }
  }
}

const NOTHING = Seen(all: b"", rows: [])

proc press(terminal: Terminal, keys: Str) {
  unix.write_all_fd(terminal.pty.master, bytes.from_text(keys))
}

type Ending = {status: Status, all: Bytes}

proc ended(terminal: Terminal, seen: Seen) -> Result[Ending, Error] {
  var all = seen.all
  for _ in range(400) {
    while ! unix.poll_fd(terminal.pty.master, ["readable"], timeout_ms: 0)?.is_empty() {
      all = bytes.concat([all, unix.read_fd(terminal.pty.master, 65536)?])
    }
    if let done = process.wait_timeout([terminal.child], 25ms)? {
      while ! unix.poll_fd(terminal.pty.master, ["readable"], timeout_ms: 0)?.is_empty() {
        all = bytes.concat([all, unix.read_fd(terminal.pty.master, 65536)?])
      }
      return {status: done.status, all}
    }
  }
  fail "the pager did not end"
}

proc numbered(ctx: TestContext, count: Int) -> Result[Path, Error] {
  let file = fp"{test.temp_dir(ctx, name: "pager")?}/lines.txt"
  file.write_lines([f"line {index}" for index in range(1, count + 1)])
  file
}

test test_a_line_keeps_its_colors_and_wraps_into_rows_that_each_repeat_them [error] {
  assert text.rows("plain", 10) == ["plain"]
  assert text.rows("", 10) == [""]
  assert text.rows("abcdefghij", 5) == ["abcde", "fghij"]
  assert text.rows(f"{ESC}[31mabcdef{ESC}[mg", 4) == [f"{ESC}[0m{ESC}[31mabcd{ESC}[0m", f"{ESC}[0m{ESC}[31mef{ESC}[0mg"]
}

test test_only_colors_act_and_every_other_control_is_text [error] {
  for hostile in ["\u{1b}]0;title\u{7}", "\u{1b}[2J", "\u{1b}[?1049l", "\u{1b}Pq#0\u{1b}\\", "\u{9b}31m", "\u{1b}[5n", "\r", "\u{e}", "\u{1b}]8;;http://x\u{1b}\\y"] {
    let shown = text.rows(f"a{hostile}b", 80).join("")
    assert rx"[\x00-\x1f\x7f-\x9f]".find(shown).is_empty(), shown
  }
  assert text.rows("a\u{1b}[2Jb\r", 80) == ["a^[[2Jb^M"]
  assert text.rows("\u{9b}2J\u{7f}", 80) == ["<9B>2J^?"]
}

test test_text_that_reverses_direction_cannot_disguise_a_line [error] {
  assert "\u{202e}" not in text.rows("safe\u{202e}txt.exe", 80).join("")
}

test test_overstriking_is_bold_and_underline [error] {
  assert text.rows("N\u{8}NA\u{8}A x", 80) == [f"{ESC}[0m{ESC}[1mN{ESC}[0m{ESC}[0m{ESC}[1m{ESC}[22m{ESC}[1mA{ESC}[0m{ESC}[0m{ESC}[1m{ESC}[22m{ESC}[1m{ESC}[22m x{ESC}[0m"]
  assert CONTROL.replace(text.rows("_\u{8}f_\u{8}i", 80)[0], with: "") == "fi"
  assert text.searchable("N\u{8}NA\u{8}A") == "NA"
}

test test_tabs_and_wide_letters_take_the_cells_a_terminal_gives_them [error] {
  assert text.rows("ab\tc", 80) == ["ab      c"]
  assert text.rows("日本語", 5) == ["日本", "語"]
  assert text.rows("日", 1) == ["?"]
  assert text.rows("ae\u{301}b", 2) == ["ae\u{301}", "b"]
}

test test_matches_are_reversed_across_colors_and_rows [error] {
  let found = text.rows(f"ab{ESC}[31mcd{ESC}[0me", 3, search: regex.compile("bcd")?)
  assert [CONTROL.replace(row, with: "") for row in found] == ["abc", "de"]
  assert f"{ESC}[7mb" in found[0] and f"{ESC}[31m{ESC}[7mc" in found[0] and f"{ESC}[31m{ESC}[7md" in found[1]
  assert ! found[1].ends_with(f"{ESC}[7me{ESC}[0m")
}

proc starts(doc: document.Document) -> Result[List[Int], Error] {
  collect {
    var at = 0
    while true {
      guard let line = document.line_at(doc, at)? else { break }
      yield at
      at = line.next
    }
  }
}

test test_lines_are_the_same_forward_and_backward { |ctx|
  let root = test.temp_dir(ctx, name: "lines")?
  let long = "x".repeat(32768)?
  for {key, content} in [
    {key: "short", content: "one\n\ntwo\nthree"},
    {key: "ended", content: "one\ntwo\n"},
    {key: "unbroken", content: long + long + long},
    {key: "exact", content: f"{long}\nshort\n{long}{long}\n\nlast\n"},
    {key: "shifted", content: f"head\n{long}{long}tail\n{long}"},
  ] {
    let file = fp"{root}/{key}"
    file.write(content)
    let fd = unix.open_fd(file)?
    let doc = document.open(key, fd)?
    let forward = starts(doc)?
    var back: List[Int] = []
    var at = doc.size
    while at > 0 {
      at = document.line_before(doc, at)?
      back = [at, @back]
    }
    unix.close_fd(fd)
    assert forward == back, f"{key}: {json.encode(forward)?} {json.encode(back)?}"
    for start in forward {
      assert start == 0 or content.byte_slice(start - 1, length: 1) == "\n" or start % 32768 == 0, key
    }
  }
}

test test_a_pipe_can_be_read_again_from_any_place { |ctx|
  let fifo = fp"{test.temp_dir(ctx, name: "pipe")?}/pipe"
  fs.mkfifo(fifo, 0o600)
  let wanted = bytes.from_text([f"line {index}\n" for index in range(20000)].join(""))
  let source = fp"{fifo}.source"
  source.write(wanted)
  let writer = spawn process.command_argv("sh", ["sh", "-c", "exec cat \"$1\" >\"$2\"", "sh", source.display(), fifo.display()])?
  let fd = unix.open_fd(fifo)?
  defer unix.close_fd(fd)
  var doc = document.open("", fd)?
  while ! doc.ended {
    let _ = unix.poll_fd(fd, ["readable"], timeout_ms: -1)?
    doc = document.more(doc)?
  }
  assert process.wait_timeout([writer], 5s)? != null
  assert document.read(doc, 0, doc.size)? == wanted
  assert document.read(doc, 65530, 20)? == wanted.slice(65530, length: 20)
  assert document.read(doc, doc.size - 5, 100)? == wanted.slice(wanted.len() - 5)
}

test test_output_that_is_no_terminal_gets_the_input_unchanged { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "copy")?}/raw"
  let raw = bytes.concat([b"a\x1b[2Jb\r\n\x00\xff", bytes.from_text("x".repeat(300000)?)])
  file.write(raw)
  let program = path.absolute(p"packages/laputa-pager/less.xsh")?
  let named = run.capture --bytes ${ctx.xsh_bin} $program "--" $file
  assert named.status.ok and named.stdout == raw
  let piped = process.capture(process.command_argv(ctx.xsh_bin, [ctx.xsh_bin.display(), program.display()], stdin: raw))?
  assert piped.status.ok and piped.stdout == raw
  let fifo = fp"{file}.pipe"
  fs.mkfifo(fifo, 0o600)
  let writer = spawn process.command_argv("sh", ["sh", "-c", "sleep 0.2; exec cat \"$1\" >\"$2\"", "sh", file.display(), fifo.display()])?
  let late = run.capture --bytes ${ctx.xsh_bin} $program "--" $fifo
  assert late.status.ok and late.stdout == raw
  assert process.wait_timeout([writer], 5s)? != null
}

test test_keys_move_by_line_half_screen_and_screen_and_the_ends_hold { |ctx|
  let terminal = start(ctx, [numbered(ctx, 100)?.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "line 9")?
  assert seen.rows[0] == "line 1" and seen.rows[8] == "line 9" and "%" in seen.rows[9]
  for step in [
    {keys: "j", top: 2}, {keys: "\u{1b}[B", top: 3}, {keys: "\u{1b}OA", top: 2}, {keys: "k", top: 1}, {keys: "k", top: 1},
    {keys: " ", top: 10}, {keys: "d", top: 14}, {keys: "u", top: 10}, {keys: "\u{1b}[6~", top: 19}, {keys: "\u{1b}[5~", top: 10},
    {keys: "b", top: 1}, {keys: "5j", top: 6}, {keys: "G", top: 92}, {keys: "j", top: 92}, {keys: " ", top: 92}, {keys: "g", top: 1},
    {keys: "50g", top: 50}, {keys: "\u{1b}[F", top: 92}, {keys: "\u{1b}[H", top: 1},
  ] {
    seen = after_keys(terminal, seen, step.keys, f"line {step.top}")?
  }
  press(terminal, "G")
  assert await_text(terminal, seen, "(END)")?.rows[8] == "line 100"
}

test test_search_goes_both_ways_and_says_when_there_is_nothing { |ctx|
  let terminal = start(ctx, [numbered(ctx, 5000)?.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "line 9")?
  for step in [
    {keys: "/line 4[27]00$\r", top: "line 4200"}, {keys: "n", top: "line 4700"}, {keys: "N", top: "line 4200"},
    {keys: "?999\r", top: "line 3999"}, {keys: "n", top: "line 2999"}, {keys: "N", top: "line 3999"},
  ] {
    seen = after_keys(terminal, seen, step.keys, step.top)?
  }
  press(terminal, "/no such text\r")
  seen = await_text(terminal, seen, "Pattern not found")?
  assert seen.rows[0] == "line 3999"
  press(terminal, "/(\r")
  seen = await_text(terminal, seen, "Not a regular expression")?
  press(terminal, "/wrong\u{15}line 77\u{7f}8$\r")
  seen = await_text(terminal, seen, "Pattern not found")?
}

test test_long_lines_wrap_and_resizing_wraps_them_again { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "wrap")?}/long"
  file.write(f"{"0123456789".repeat(10)?}\nshort\n")
  let terminal = start(ctx, [file.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "short")?
  assert seen.rows[..4] == ["0123456789".repeat(4)?, "0123456789".repeat(4)?, "0123456789".repeat(2)?, "short"]
  unix.set_window_size(6, 50, fd: terminal.pty.replica)
  while seen.rows.len() != 6 { seen = await_text(terminal, {...seen, all: bytes.concat([seen.all, unix.read_fd(terminal.pty.master, 65536)?])}, "short")? }
  assert seen.rows[..3] == ["0123456789".repeat(5)?, "0123456789".repeat(5)?, "short"]
}

test test_hostile_file_text_and_names_reach_the_terminal_as_text { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "hostile")?}/a\u{1b}]0;name\u{7}"
  file.write("\u{1b}]0;owned\u{7}\u{1b}[?1049l\u{1b}[6n\u{1b}[32mgreen\n")
  let terminal = start(ctx, [file.display()])?
  defer finish(terminal)
  let seen = await_text(terminal, NOTHING, "green")?
  assert seen.rows[0] == "^[]0;owned^G^[[?1049l^[[6ngreen"
  let raw = seen.all.decode_lossy()
  assert "\u{1b}]" not in raw and "\u{7}" not in raw and "\u{1b}[6n" not in raw and "\u{1b}[?1049l" not in raw
  assert f"{ESC}[32mgreen" in raw
}

test test_every_way_out_restores_the_terminal { |ctx|
  let file = numbered(ctx, 100)?
  for way in [
    {name: "q", signal: ""}, {name: "TERM", signal: "TERM"}, {name: "INT", signal: "INT"}, {name: "HUP", signal: "HUP"}, {name: "QUIT", signal: "QUIT"},
  ] {
    let terminal = start(ctx, [file.display()])?
    defer finish(terminal)
    let seen = await_text(terminal, NOTHING, "line 9")?
    assert unix.tty_attrs(terminal.pty.replica)?.lflag != terminal.before.lflag, "the pager did not take the terminal"
    if way.signal == "" { press(terminal, "q") } else { process.kill(terminal.child.pid, signal: way.signal) }
    let done = ended(terminal, seen)?
    assert if way.signal == "" { done.status.exited_with(0) } else { done.status.signaled() and done.status.shell_code()? == 128 + process.signal(way.signal)?.number }, f"{way.name}: {done.status.shell_code()?}"
    assert done.all.ends_with(LEFT) and b"\x1b[?25h" in done.all, way.name
    assert unix.tty_attrs(terminal.pty.replica)? == terminal.before, way.name
  }
}

test test_ctrl_c_alone_does_not_leave { |ctx|
  let terminal = start(ctx, [numbered(ctx, 100)?.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "line 9")?
  press(terminal, "\u{3}")
  press(terminal, "5j")
  seen = await_text(terminal, seen, "line 14")?
}

test test_a_pipe_shows_what_came_so_far_and_goes_on { |ctx|
  let fifo = fp"{test.temp_dir(ctx, name: "slow")?}/pipe"
  fs.mkfifo(fifo, 0o600)
  let terminal = start(ctx, [], input: fifo.display())?
  defer finish(terminal)
  let writer = unix.open_fd(fifo, write: true)?
  unix.write_all_fd(writer, b"first\nsecond\n")
  var seen = await_text(terminal, NOTHING, "second")?
  assert "(END)" not in seen.rows[9]
  unix.write_all_fd(writer, b"third\n")
  seen = await_text(terminal, seen, "third")?
  unix.close_fd(writer)
  seen = await_text(terminal, seen, "(END)")?
  press(terminal, "q")
  assert ended(terminal, seen)?.status.exited_with(0)
}

test test_an_endless_pipe_is_read_only_as_far_as_it_is_shown { |ctx|
  let fifo = fp"{test.temp_dir(ctx, name: "endless")?}/pipe"
  fs.mkfifo(fifo, 0o600)
  let terminal = start(ctx, [], input: fifo.display())?
  defer finish(terminal)
  let writer = spawn process.command_argv(ctx.xsh_bin, [ctx.xsh_bin.display(), endless(ctx)?.display()], stdout: fifo)?
  defer { let _ = writer.cancel() }
  var seen = await_text(terminal, NOTHING, "again")?
  press(terminal, "   j")
  time.sleep(300ms)
  let rss = fp"/proc/{terminal.child.pid}/statm".read_text()?.words()[1] as Int * 4096
  assert rss < 80000000, f"the pager holds {rss} bytes"
  press(terminal, "G")
  time.sleep(500ms)
  press(terminal, "\u{3}")
  seen = await_text(terminal, seen, "Interrupted")?
  press(terminal, "q")
  assert ended(terminal, seen)?.status.exited_with(0)
}

proc endless(ctx: TestContext) -> Result[Path, Error] {
  let program = fp"{test.temp_dir(ctx, name: "writer")?}/endless.xsh"
  program.write("let text = bytes.from_text(\"again\\n\".repeat(1000)?)\nwhile unix.write_all_fd(1, text) is Ok(_) {}\n")
  program
}

test test_a_large_file_opens_and_ends_without_being_read { |ctx|
  let file = fp"{test.temp_dir(ctx, name: "large")?}/log"
  file.write("start of the log\n")
  file.truncate(100000000)
  let tail = unix.open_fd(file, write: true, flags: ["append"])?
  unix.write_all_fd(tail, b"\nnext to last\nlast line\n")
  unix.close_fd(tail)
  let terminal = start(ctx, [file.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "start of the log")?
  press(terminal, "G")
  seen = await_text(terminal, seen, "last line")?
  let read = [line for line in fp"/proc/{terminal.child.pid}/io".read_lines()? if line.starts_with("rchar:")][0].words()[1] as Int
  assert read < 4000000, f"the pager read {read} bytes of a file of 100 MB"
}

test test_one_screen_is_printed_and_left_when_asked { |ctx|
  let file = numbered(ctx, 5)?
  let short = start(ctx, [file.display()], less: "FRX")?
  defer finish(short)
  let done = ended(short, NOTHING)?
  assert done.status.exited_with(0)
  assert done.all == b"line 1\r\nline 2\r\nline 3\r\nline 4\r\nline 5\r\n", done.all.decode_lossy()
  assert unix.tty_attrs(short.pty.replica)? == short.before
  let long = start(ctx, ["-F", numbered(ctx, 50)?.display()])?
  defer finish(long)
  let _ = await_text(long, NOTHING, "line 9")?
}

test test_several_files_a_tag_and_a_first_command { |ctx|
  let first = numbered(ctx, 100)?
  let root = test.temp_dir(ctx, name: "files")?
  let second = fp"{root}/second"
  second.write("the second file\n")
  let terminal = start(ctx, ["+/line 42", first.display(), second.display()])?
  defer finish(terminal)
  var seen = await_text(terminal, NOTHING, "line 50")?
  assert seen.rows[0] == "line 42"
  press(terminal, ":n\r")
  seen = await_text(terminal, seen, "the second file")?
  press(terminal, ":p\r")
  seen = await_text(terminal, seen, "line 50")?
  let tags = fp"{root}/tags"
  tags.write(f"other {first} 3\nseeking {first} 60\n")
  let tagged = start(ctx, ["-T", tags.display(), "-t", "seeking"])?
  defer finish(tagged)
  assert await_text(tagged, NOTHING, "line 68")?.rows[0] == "line 60"
}

test test_what_cannot_be_shown_is_named { |ctx|
  let program = path.absolute(p"packages/laputa-pager/less.xsh")?
  let root = test.temp_dir(ctx, name: "missing")?
  for case in [{argv: [f"{root}/none"], status: 1, says: "none"}, {argv: [f"{root}"], status: 1, says: "directory"}, {argv: ["-S", "x"], status: 2, says: "-S"}] {
    let argv = case.argv
    let failed = run.capture --text ${ctx.xsh_bin} $program "--" @argv
    assert failed.status.exited_with(case.status) and case.says in failed.stderr, failed.stderr
  }
}
