##! Behavior coverage for the screenshot checks that tell shaped glyphs from tofu.
use system.text_pixels

const black = 0
const white = 16777215
const band_width = 60
const band_height = 6
const page_green = 3394662
const page_yellow = 16763904
const page_pink = 13382502
const marker = 16711935
const document_blue = 3368652

proc ppm(columns: List[Int]) -> Result[Bytes, Error] {
  let header = bytes.from_text(f"P6\n{band_width} {band_height}\n255\n")
  let row = bytes.from_ints(
    [
      channel
      for column in columns
      for channel in [column / 65536, column / 256 % 256, column % 256]
    ],
  )?
  bytes.concat([header, row, row, row, row, row, row])
}

pure word(width: Int, ink: Int) -> List[Int] {
  [ink for _ in range(0, width)]
}

pure gap(width: Int) -> List[Int] {
  word(width, black)
}

pure line(words: List[List[Int]]) -> List[Int] {
  var columns: List[Int] = gap(2)
  for item in words { columns = [@columns, @item, @gap(4)] }
  columns + gap(band_width - columns.len())
}

proc words_of(columns: List[Int]) -> Result[List[text_pixels.Run], Error] {
  let screen = text_pixels.raster(ppm(columns)?)?
  text_pixels.runs(screen, 0, band_width, 0, band_height, [black])
}

test test_distinct_words_show_glyphs [error] {
  let found = words_of(line([word(9, white), word(5, white)]))?
  assert found.len() == 2
  assert text_pixels.shows_glyphs(found)
}

test test_repeated_boxes_are_tofu [error] {
  let found = words_of(line([word(7, white), word(7, white), word(7, white)]))?
  assert found.len() == 3
  assert ! text_pixels.shows_glyphs(found)
}

test test_antialiasing_between_repeated_boxes_is_still_tofu [error] {
  let found = words_of(line([word(10, white), word(9, white), word(10, white)]))?
  assert ! text_pixels.shows_glyphs(found)
}

test test_blank_or_merged_text_is_not_glyphs [error] {
  assert ! text_pixels.shows_glyphs(words_of(line([]))?)
  assert ! text_pixels.shows_glyphs(words_of(line([word(20, white)]))?)
}

test test_colored_pixels_are_counted_per_word [error] {
  let found = words_of(line([word(4, white), word(4, 16711680)]))?
  assert found[0].chroma == 0
  assert found[1].chroma == 4 * 3
}

test test_screenshot_must_be_a_complete_binary_ppm [error] {
  match text_pixels.raster(b"P5\n1 1\n255\nX") {
    Ok(_) => test.fail("accepted a non-P6 image")
    Err(problem) => assert "binary PPM" in problem.message, problem.message
  }
  match text_pixels.raster(b"P6\n2 2\n255\nXX") {
    Ok(_) => test.fail("accepted a truncated image")
    Err(problem) => assert "shorter" in problem.message, problem.message
  }
}

proc pixels(columns: List[Int]) -> Result[Bytes, Error] {
  bytes.from_ints([channel for column in columns for channel in [column / 65536, column / 256 % 256, column % 256]])?
}

proc echo_frame(widths: List[Int]) -> Result[Bytes] {
  let bar = pixels([@gap(4), @word(400, marker), @gap(4)])?
  let blank = gap(408) |> pixels(_)?
  var columns = gap(4)
  for width in widths { columns = [@columns, @word(width, white), @gap(10 - width)] }
  let echo = pixels([@columns, @gap(408 - columns.len())])?
  bytes.concat([b"P6\n408 80\n255\n", @[bar for _ in range(10)], @[blank for _ in range(50)], @[echo for _ in range(10)], @[blank for _ in range(10)]])
}

test test_terminal_echo_must_advance_past_a_cursor_or_partial_line [error] {
  assert !text_pixels.terminal_input_visible(echo_frame([10])?)?
  assert !text_pixels.terminal_input_visible(echo_frame([4, 7, 4, 5, 6, 7])?)?
  assert !text_pixels.terminal_input_visible(echo_frame([6, 6, 6, 6, 6, 6, 6])?)?
  assert text_pixels.terminal_input_visible(echo_frame([4, 7, 4, 5, 6, 7, 2])?)?
}

proc prompt_label(background: Int) -> Result[Bytes] {
  pixels([@word(80, background), @word(40, black), @word(20, background), @word(80, black), @word(420, background)])?
}

proc download_frame(width: Int, action: Int, labels = true) -> Result[Bytes] {
  let rule = pixels([@gap(640 - width), @word(width, 1792664)])?
  let title = word(640, 14216183) |> pixels(_)?
  let lower = word(640, action) |> pixels(_)?
  let name = if labels { prompt_label(14216183)? } else { title }
  let shortcut = if labels { prompt_label(action)? } else { lower }
  bytes.concat([
    b"P6\n640 84\n255\n", @[rule for _ in range(4)],
    @[title for _ in range(8)], @[name for _ in range(10)], @[title for _ in range(20)],
    @[lower for _ in range(12)], @[shortcut for _ in range(10)], @[lower for _ in range(20)],
  ])
}

test test_browser_download_needs_both_bands_and_a_wide_rule [error] {
  assert text_pixels.browser_download_visible(download_frame(600, 16316664)?)?
  assert !text_pixels.browser_download_visible(download_frame(600, 16316664, labels: false)?)?
  assert !text_pixels.browser_download_visible(download_frame(600, black)?)?
  assert !text_pixels.browser_download_visible(download_frame(400, 16316664)?)?
}

# A 640 by 480 desktop: the page's three colors in its columns, the terminal elsewhere with a marker on its first rows.
proc desktop_frame(page: List[Int], terminal: List[Int]) -> Result[Bytes, Error] {
  let blank = [black for _ in range(terminal.len())]
  let top = pixels([@page, @terminal])?
  let rest = pixels([@page, @blank])?
  bytes.concat([bytes.from_text("P6\n640 480\n255\n"), @[top for _ in range(40)], @[rest for _ in range(440)]])
}

test test_desktop_frame_needs_the_page_and_the_terminal_side_by_side [error] {
  let page = [@word(300, page_green), @word(20, page_yellow), @word(80, page_pink)]
  let terminal = word(240, marker)
  text_pixels.check_desktop_windows(desktop_frame(page, terminal)?)

  match text_pixels.check_desktop_windows(desktop_frame(page, word(240, white))?) {
    Ok(_) => test.fail("accepted a desktop without the terminal")
    Err(problem) => assert "terminal-marker" in problem.message, problem.message
  }
  match text_pixels.check_desktop_windows(desktop_frame(word(400, white), terminal)?) {
    Ok(_) => test.fail("accepted a desktop without the page")
    Err(problem) => assert "fixture-green" in problem.message, problem.message
  }
  let overlapped = [@word(100, page_green), @word(40, marker), @word(160, page_green), @word(20, page_yellow), @word(80, page_pink)]
  match text_pixels.check_desktop_windows(desktop_frame(overlapped, terminal)?) {
    Ok(_) => test.fail("accepted a terminal inside the page")
    Err(problem) => assert "inside the page" in problem.message, problem.message
  }
}

test test_document_frame_needs_the_page_of_the_document [error] {
  let shown = desktop_frame(word(400, document_blue), word(240, white))?
  text_pixels.check_browser_pdf(shown)
  match text_pixels.check_browser_pdf(desktop_frame(word(400, page_green), word(240, white))?) {
    Ok(_) => test.fail("accepted a frame without the document")
    Err(problem) => assert "document-blue" in problem.message, problem.message
  }
}
