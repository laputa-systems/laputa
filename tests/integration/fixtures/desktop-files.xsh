##! Inspect the packaged file browser and image viewer over Tinyland's remote connection.
use tinyland.xsh.tlr

proc press(child: ProcessHandle, key: Int) {
  tlr.key(child, key, true)
  tlr.key(child, key, false)
}

proc shortcut(child: ProcessHandle, key: Int) {
  tlr.key(child, 125, true)
  press(child, key)
  tlr.key(child, 125, false)
}

let binary = args.get(0)?
let dir = fp"{args.get(1)?}"
let font = args.get(2)?
let view = fp"{binary}".parent / "view"
let pictures = dir / "pictures"
pictures.mkdir()
# A single RGB pixel (240, 50, 9) encoded with img::png_stream.
let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4AWL6YMQJAAAA//8OLguYAAAABklEQVQDAANJAS4eUU5BAAAAAElFTkSuQmCC".base64_decode()?
(pictures / "sample image.png").write(png)
let config = dir / "files.conf"
config.write(f"bind super+q exit\nbind super+e spawn \"{view}\" --font \"{font}\" \"{pictures}\"\n")
let command = process.command_argv(binary, [binary, "--remote", "--width", "800", "--height", "600", "--socket", "wayland-test", "--desktop", config])
let child = tlr.start(command, 30s)?
let start = tlr.ready(child)?
let color = bytes.from_ints([9, 50, 240])?
shortcut(child, 18)
let grid = tlr.wait_pixel(child, start, 110, 104, color)?
press(child, 57)
let preview = tlr.wait_pixel(child, grid, 400, 300, color)?
press(child, 1)
let back = tlr.wait_pixel(child, preview, 110, 104, color)?
assert back.rows.get(300)?.slice(400 * 4, 3) != color
tlr.click(child, 110, 104)
tlr.click(child, 110, 104)
var screen = back
loop {
  screen = tlr.next_frame(child, screen)?
  let row = screen.rows.get(300)?
  break when row.slice(200 * 4, 3) == color or row.slice(600 * 4, 3) == color
}
press(child, 1)
let _ = tlr.wait_pixel(child, screen, 110, 104, color)?
shortcut(child, 16)
tlr.finish(child)
